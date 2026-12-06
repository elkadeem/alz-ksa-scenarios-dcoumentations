#Requires -Version 7.4
[CmdletBinding()]
param(
  [string]$TerraformPath = "terraform",
  [string]$BootstrapRepositoryPath,
  [switch]$KeepStage
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$scenario = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$terraform = (Get-Command $TerraformPath -ErrorAction Stop).Source
$version = (& $terraform version -json | ConvertFrom-Json).terraform_version
if ($LASTEXITCODE -ne 0 -or $version -ne "1.14.9") {
  throw "Use Terraform 1.14.9 to match the pipeline. Pass -TerraformPath with the pinned executable."
}

function Invoke-Terraform([string]$Root, [string[]]$Arguments) {
  & $terraform "-chdir=$Root" @Arguments
  if ($LASTEXITCODE -ne 0) { throw "Terraform $($Arguments -join ' ') failed (exit $LASTEXITCODE)." }
}

function Assert-PreparationFails([hashtable]$Parameters, [string]$Message) {
  try {
    & (Join-Path $scenario "Prepare-BootstrapOverride.ps1") @Parameters | Out-Null
  } catch {
    if ($_.Exception.Message -like "*$Message*") { return }
    throw
  }
  throw "Preparation unexpectedly accepted: $Message"
}

$stage = Join-Path $scenario ("temp\bootstrap-validation-" + [guid]::NewGuid().ToString("N"))
try {
  foreach ($script in @((Join-Path $scenario "Prepare-BootstrapOverride.ps1"), $PSCommandPath)) {
    $tokens = $null
    $parseErrors = $null
    [Management.Automation.Language.Parser]::ParseFile($script, [ref]$tokens, [ref]$parseErrors) | Out-Null
    if ($parseErrors) { throw ($parseErrors | Out-String) }
  }
  $parameters = @{ DestinationPath = $stage }
  if ($BootstrapRepositoryPath) { $parameters.BootstrapRepositoryPath = $BootstrapRepositoryPath }
  & (Join-Path $scenario "Prepare-BootstrapOverride.ps1") @parameters | Out-Null

  $metadata = Join-Path $stage ".config\ALZ-Powershell.config.json"
  $before = (Get-FileHash $metadata).Hash
  $sentinel = Join-Path $stage "terraform.tfstate"
  Set-Content $sentinel '{"test":"preserve-me"}'
  $stateHash = (Get-FileHash $sentinel).Hash
  Assert-PreparationFails $parameters "Destination is not empty"
  if ((Get-FileHash $metadata).Hash -ne $before -or (Get-FileHash $sentinel).Hash -ne $stateHash) {
    throw "Repeated preparation changed existing files/state."
  }
  Remove-Item -LiteralPath $sentinel
  Assert-PreparationFails @{ DestinationPath = (Join-Path $scenario "output\must-not-create") } "Do not prepare over deployment output"
  Assert-PreparationFails @{
    DestinationPath = (Join-Path $stage "must-not-create")
    BootstrapRepositoryPath = (Join-Path $stage "missing-source")
  } "does not exist"

  Invoke-Terraform (Join-Path $scenario "config\bootstrap") @("fmt", "-check", "-no-color")
  Invoke-Terraform $PSScriptRoot @("fmt", "-check", "-no-color")
  $root = Join-Path $stage "alz\github"
  Invoke-Terraform $root @("init", "-backend=false", "-input=false", "-no-color")
  Invoke-Terraform $root @("validate", "-no-color")

  $workflowFiles = Get-ChildItem (Join-Path $root "actions\terraform\templates\workflows") -Filter "*-template.yaml"
  $fixCount = 0
  foreach ($workflowFile in $workflowFiles) {
    $fixCount += ([regex]::Matches((Get-Content $workflowFile.FullName -Raw), '(?m)^\s+ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS: "false"\r?\n\s+ARM_CLIENT_ID:')).Count
    if ((Get-Content $workflowFile.FullName -Raw) -match 'ARM_PROVIDER_ENHANCED_VALIDATION:') { throw "$($workflowFile.Name) sets the legacy validation variable." }
  }
  if ($fixCount -ne 3) { throw "Expected the location-validation fix in exactly 3 jobs, found $fixCount." }

  # -WorkflowFixOnly keeps the upstream ACR build task and must not add the image-import overlay.
  $onlyStage = "$stage-workflow-only"
  $onlyParameters = @{ DestinationPath = $onlyStage; WorkflowFixOnly = $true }
  if ($BootstrapRepositoryPath) { $onlyParameters.BootstrapRepositoryPath = $BootstrapRepositoryPath }
  & (Join-Path $scenario "Prepare-BootstrapOverride.ps1") @onlyParameters | Out-Null
  $onlyFix = 0
  foreach ($workflowFile in Get-ChildItem (Join-Path $onlyStage "alz\github\actions\terraform\templates\workflows") -Filter "*-template.yaml") {
    $onlyFix += ([regex]::Matches((Get-Content $workflowFile.FullName -Raw), '(?m)^\s+ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS: "false"\r?\n\s+ARM_CLIENT_ID:')).Count
  }
  if ($onlyFix -ne 3) { throw "-WorkflowFixOnly must still patch exactly 3 jobs, found $onlyFix." }
  if ((Get-Content (Join-Path $onlyStage "alz\github\main.tf") -Raw).Contains("agent_image_source_") -or
    (Test-Path (Join-Path $onlyStage "alz\github\variables.image-import.tf")) -or
    (Select-String -Path (Join-Path $onlyStage "modules\azure\container_registry.tf") -Pattern "agent_image_import" -Quiet) -or
    -not (Select-String -Path (Join-Path $onlyStage "modules\azure\container_registry.tf") -Pattern "azurerm_container_registry_task" -Quiet)) {
    throw "-WorkflowFixOnly must keep the upstream ACR build task and add no image-import code."
  }

  $azure = Join-Path $stage "modules\azure"
  $tests = Join-Path $azure "tests"
  New-Item -ItemType Directory -Path $tests -Force | Out-Null
  Copy-Item (Join-Path $PSScriptRoot "bootstrap_image_import.tftest.hcl") $tests
  Invoke-Terraform $azure @("init", "-backend=false", "-input=false", "-no-color", "-plugin-dir=$(Join-Path $root '.terraform\providers')")
  Invoke-Terraform $azure @("validate", "-no-color")
  $graph = & $terraform "-chdir=$azure" graph
  if ($LASTEXITCODE -ne 0) { throw "Terraform graph failed." }
  $graphText = $graph -join "`n"
  foreach ($dependency in @(
    "azapi_resource_action.agent_image_import",
    "azurerm_role_assignment.container_registry_pull_for_container_instance",
    "azurerm_private_endpoint.alz",
    "azurerm_private_dns_zone_virtual_network_link.alz",
    "azurerm_subnet_nat_gateway_association.container_instances",
    "azurerm_nat_gateway_public_ip_association.alz"
  )) {
    if (-not $graphText.Contains("`"azurerm_container_group.alz`" -> `"$dependency`"")) {
      throw "ACI is missing a dependency on $dependency."
    }
  }
  if ($graphText -match "container_registry_task|network_rule_bypass_allowed_for_tasks|container_registry_push_for_task") {
    throw "The bootstrap still contains ACR Task resources."
  }

  $testOutput = & $terraform "-chdir=$azure" test -json -verbose -no-color
  $testExit = $LASTEXITCODE
  $events = @($testOutput | ForEach-Object { $_ | ConvertFrom-Json })
  foreach ($event in $events | Where-Object { $_.type -in @("test_run", "test_summary") -or ($testExit -ne 0 -and $_.type -eq "diagnostic") }) {
    Write-Host $event.'@message'
    if ($event.type -eq "diagnostic") { Write-Host ($event.diagnostic | ConvertTo-Json -Depth 10) }
  }
  if ($testExit -ne 0) { throw "Mocked bootstrap tests failed (exit $testExit)." }
  $unchanged = $events | Where-Object { $_.type -eq "test_plan" -and $_.'@testrun' -eq "unchanged_import" }
  if (-not $unchanged) { throw "Missing unchanged-import plan evidence." }
  $addresses = @("azapi_resource_action.agent_image_import[0]", 'azurerm_container_group.alz["agent_01"]', 'azurerm_container_group.alz["agent_02"]')
  foreach ($address in $addresses) {
    $change = $unchanged.test_plan.resource_changes | Where-Object address -EQ $address
    if (-not $change -or ($change.change.actions -join ",") -ne "no-op") {
      throw "Expected an explicit no-op for unchanged resource $address."
    }
  }
  $changes = @($unchanged.test_plan.resource_changes | Where-Object { ($_.change.actions -join ",") -ne "no-op" })
  if ($changes) { throw "Unchanged bootstrap unexpectedly plans changes: $($changes.address -join ', ')" }
  $update = $events | Where-Object { $_.type -eq "test_plan" -and $_.'@testrun' -eq "update_image" }
  foreach ($address in $addresses) {
    $change = $update.test_plan.resource_changes | Where-Object address -EQ $address
    if (-not $change -or ($change.change.actions -join ",") -eq "no-op") {
      throw "Image update did not plan a change to $address."
    }
  }
  $replacement = $events | Where-Object { $_.type -eq "test_plan" -and $_.'@testrun' -eq "replace_registry" }
  $importReplacement = $replacement.test_plan.resource_changes | Where-Object address -EQ "azapi_resource_action.agent_image_import[0]"
  if (-not $importReplacement -or "create" -notin $importReplacement.change.actions -or "delete" -notin $importReplacement.change.actions) {
    throw "Replacing the destination registry must force a fresh import."
  }
  Write-Host "PASS: staged root, workflow fix, preparation safeguards, import/ACI dependency graph, and mocked lifecycle tests. No Azure operations were performed."
} finally {
  if ($KeepStage) { Write-Host "Stage retained at $stage" }
  elseif (Test-Path $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
  if (-not $KeepStage -and (Test-Path "$stage-workflow-only")) { Remove-Item -LiteralPath "$stage-workflow-only" -Recurse -Force }
}
