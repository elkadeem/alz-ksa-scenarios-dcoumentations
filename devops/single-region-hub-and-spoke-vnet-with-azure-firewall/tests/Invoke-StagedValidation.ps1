#Requires -Version 7.0
<#
.SYNOPSIS
Offline validation of this scenario's configuration against the pinned starter. No Azure sign-in needed.

.DESCRIPTION
Clones the pinned starter into a temporary folder, overlays config\lib, config\modules, the networking file and
the tfvars (as the accelerator bootstrap does), then runs fmt, init -backend=false, validate and the mocked
terraform tests (the starter's own plus tests\saudi_profile.tftest.hcl). Nothing in this repository is changed.
#>
[CmdletBinding()]
param(
  [string]$TerraformPath = "terraform",
  [string]$StarterVersion = "v17.7.0",
  [string]$TerraformVersion = "1.14.9",
  [string]$StarterRepositoryPath,
  [switch]$KeepStage
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$scenario = Split-Path -Parent $PSScriptRoot
$config = Join-Path $scenario "config"
$terraform = (Get-Command $TerraformPath -ErrorAction Stop).Source

$installed = (& $terraform version -json | ConvertFrom-Json).terraform_version
if ($installed -ne $TerraformVersion) {
  throw "Terraform $TerraformVersion is required to match the pipeline (found $installed). Pass -TerraformPath."
}

function Invoke-Step([string]$Name, [scriptblock]$Action) {
  Write-Host "== $Name"
  & $Action
  if ($LASTEXITCODE -ne 0) { throw "$Name failed (exit $LASTEXITCODE)." }
}

$work = Join-Path ([IO.Path]::GetTempPath()) ("alz-stage-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
try {
  New-Item -ItemType Directory $work -Force | Out-Null
  if ($StarterRepositoryPath) {
    $source = (Resolve-Path $StarterRepositoryPath).Path
    $actualVersion = & git -C $source describe --tags --exact-match 2>$null
    if ($LASTEXITCODE -ne 0 -or $actualVersion -ne $StarterVersion) {
      throw "StarterRepositoryPath must be checked out at $StarterVersion."
    }
    $changes = & git -C $source status --porcelain --untracked-files=normal
    if ($LASTEXITCODE -ne 0 -or $changes) {
      throw "StarterRepositoryPath must be clean, including untracked files."
    }
  } else {
    $source = Join-Path $work "src"
    Invoke-Step "Clone starter $StarterVersion" {
      git clone --quiet --depth 1 --branch $StarterVersion https://github.com/Azure/alz-terraform-accelerator.git $source
    }
  }
  $stage = Join-Path $work "platform_landing_zone"
  Copy-Item (Join-Path $source "templates\platform_landing_zone") $stage -Recurse

  # Match the bootstrap's additional-file handling: folders merge by name, files overwrite by filename.
  Copy-Item (Join-Path $config "lib\*") (Join-Path $stage "lib") -Recurse -Force
  Copy-Item (Join-Path $config "modules\*") (Join-Path $stage "modules") -Recurse -Force
  Get-ChildItem $config -Filter "main.*.tf" -File | Copy-Item -Destination $stage -Force
  Copy-Item (Join-Path $config "platform-landing-zone.tfvars") (Join-Path $stage "platform-landing-zone.auto.tfvars") -Force
  Copy-Item (Join-Path $PSScriptRoot "*.tftest.hcl") (Join-Path $stage "tests") -Force

  Invoke-Step "terraform fmt -check" { & $terraform "-chdir=$stage" fmt -check -recursive -no-color }
  Invoke-Step "terraform init -backend=false" { & $terraform "-chdir=$stage" init -backend=false -input=false -no-color }
  Invoke-Step "terraform validate" { & $terraform "-chdir=$stage" validate -no-color }
  Write-Host "== terraform test (mocked providers)"
  $testOutput = & $terraform "-chdir=$stage" test -json -verbose -no-color
  $testExit = $LASTEXITCODE
  $events = @($testOutput | ForEach-Object { $_ | ConvertFrom-Json -Depth 100 })
  foreach ($event in $events | Where-Object { $_.type -in @("test_run", "test_summary") -or ($testExit -ne 0 -and $_.type -eq "diagnostic") }) {
    Write-Host $event.'@message'
    if ($event.type -eq "diagnostic") { Write-Host ($event.diagnostic | ConvertTo-Json -Depth 10) }
  }
  if ($testExit -ne 0) { throw "Terraform mocked tests failed (exit $testExit)." }
  $profilePlan = $events | Where-Object { $_.type -eq "test_plan" -and $_.'@testrun' -eq "saudi_firewall_profile" }
  if (-not $profilePlan) { throw "Missing Saudi profile test plan." }
  $changes = @($profilePlan.test_plan.resource_changes)
  $resolvers = @($changes | Where-Object { $_.type -eq "azurerm_private_dns_resolver" })
  $endpoints = @($changes | Where-Object { $_.type -eq "azurerm_private_dns_resolver_inbound_endpoint" })
  $outbound = @($changes | Where-Object { $_.type -eq "azurerm_private_dns_resolver_outbound_endpoint" })
  $policies = @($changes | Where-Object { $_.type -eq "azurerm_firewall_policy" })
  if ($resolvers.Count -ne 1 -or $resolvers[0].change.after.location -ne "saudiarabiaeast" -or
      $endpoints.Count -ne 1 -or $endpoints[0].change.after.ip_configurations[0].private_ip_address -ne "10.0.0.164" -or
      $endpoints[0].change.after.ip_configurations[0].private_ip_allocation_method -ne "Static" -or $outbound.Count -ne 0) {
    throw "Expected a Saudi DNS resolver with a static inbound endpoint and no outbound endpoint."
  }
  if ($policies.Count -ne 1 -or -not $policies[0].change.after.dns[0].proxy_enabled -or
      @($policies[0].change.after.dns[0].servers).Count -ne 1 -or
      $policies[0].change.after.dns[0].servers[0] -ne "10.0.0.164") {
    throw "The firewall DNS proxy must forward to the resolver inbound endpoint."
  }
  $routePlan = $events | Where-Object { $_.type -eq "test_plan" -and $_.'@testrun' -eq "firewall_route_wiring" }
  $policyPlan = $events | Where-Object { $_.type -eq "test_plan" -and $_.'@testrun' -eq "firewall_policy_wiring" }
  if (-not $routePlan -or -not $policyPlan) { throw "Missing firewall wiring test plans." }
  $routes = @($routePlan.test_plan.resource_changes | Where-Object {
      $_.type -eq "azurerm_route" -and $_.address -match '\.azurerm_route\.user_subnets\['
    })
  foreach ($prefix in @("0.0.0.0/0", "10.0.0.0/16")) {
    $route = @($routes | Where-Object { $_.change.after.address_prefix -eq $prefix })
    if ($route.Count -ne 1 -or $route[0].change.after.next_hop_type -ne "VirtualAppliance" -or $route[0].change.after.next_hop_in_ip_address -ne "10.0.0.10") {
      throw "Expected a user-subnet route for $prefix to the mocked firewall private IP."
    }
  }
  $firewalls = @($policyPlan.test_plan.resource_changes | Where-Object { $_.type -eq "azurerm_firewall" })
  $policyId = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/mock/providers/Microsoft.Network/firewallPolicies/mock"
  if ($firewalls.Count -ne 1 -or $firewalls[0].change.after.firewall_policy_id -ne $policyId) {
    throw "The generated firewall must reference the mocked firewall policy."
  }
  Write-Host "PASS: staged root validated. This is not an authenticated plan and does not check Azure availability."
}
finally {
  if ($KeepStage) { Write-Host "Stage kept at $work" }
  elseif (Test-Path $work) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
}
