#Requires -Version 7.4
[CmdletBinding()]
param(
  [string]$BootstrapRepositoryPath,
  [string]$DestinationPath = (Join-Path $PSScriptRoot "temp\bootstrap-import")
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$commit = "ff0eecc8a98ea062ed5a6e6c772ecc1bee00b5b8" # Bootstrap v7.3.2
$destination = [IO.Path]::GetFullPath($DestinationPath, $PWD.ProviderPath)
$output = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot "output"))
if ($destination -eq $output -or $destination.StartsWith("$output\", [StringComparison]::OrdinalIgnoreCase)) {
  throw "Do not prepare over deployment output. Use a separate empty staging directory."
}
if ((Test-Path $destination) -and (Get-ChildItem $destination -Force | Select-Object -First 1)) {
  throw "Destination is not empty: $destination. Reuse it if unchanged, or choose a new empty -DestinationPath. No files were overwritten."
}
if (Test-Path (Join-Path $output "bootstrap")) {
  Write-Warning "Existing bootstrap output detected. Back up state and inspect the active cache before selecting this override. ALZ uses bootstrap\local; it does not migrate versioned state or refresh an existing local cache automatically."
}

if ($BootstrapRepositoryPath) {
  $source = (Resolve-Path $BootstrapRepositoryPath).Path
  $actualCommit = & git -C $source rev-parse HEAD
  if ($LASTEXITCODE -ne 0 -or $actualCommit -ne $commit) {
    throw "BootstrapRepositoryPath must be a checkout of bootstrap v7.3.2 ($commit)."
  }
  $changes = & git -C $source status --porcelain --untracked-files=normal
  if ($LASTEXITCODE -ne 0 -or $changes) {
    throw "BootstrapRepositoryPath must be clean, including untracked files."
  }
  New-Item -ItemType Directory -Path $destination -Force | Out-Null
  Get-ChildItem $source -Force | Where-Object Name -NE ".git" |
    Copy-Item -Destination $destination -Recurse -Force
} else {
  & git -c advice.detachedHead=false clone --quiet --depth 1 --branch v7.3.2 `
    https://github.com/Azure/accelerator-bootstrap-modules.git $destination
  if ($LASTEXITCODE -ne 0) { throw "Bootstrap clone failed. Inspect the incomplete staging directory before retrying." }
  $actualCommit = & git -C $destination rev-parse HEAD
  if ($LASTEXITCODE -ne 0 -or $actualCommit -ne $commit) {
    throw "Bootstrap v7.3.2 did not resolve to the expected commit $commit."
  }
}

$overlay = Join-Path $PSScriptRoot "config\bootstrap"
$files = @{
  "variables.image-import.root.tf" = @("alz\azuredevops\variables.image-import.tf")
  "variables.image-import.tf" = @("modules\azure\variables.image-import.tf")
  "container_registry.tf" = @("modules\azure\container_registry.tf")
  "container_instances.tf" = @("modules\azure\container_instances.tf")
}
foreach ($required in @(".config\ALZ-Powershell.config.json", "alz\azuredevops\main.tf", "modules\azure\resource_providers.tf", "modules\azure\container_registry.tf", "modules\azure\container_instances.tf")) {
  if (-not (Test-Path (Join-Path $destination $required) -PathType Leaf)) {
    throw "Pinned bootstrap layout is missing $required. No overlay has been applied."
  }
}
$mainPath = Join-Path $destination "alz\azuredevops\main.tf"
$resourceProvidersPath = Join-Path $destination "modules\azure\resource_providers.tf"
$mainText = [IO.File]::ReadAllText($mainPath)
$resourceProvidersText = [IO.File]::ReadAllText($resourceProvidersPath)
$callPattern = '(?m)^module "azure" \{(?<nl>\r?\n)'
$providerLoop = "for resource_provider in var.resource_providers :"
if ([regex]::Matches($mainText, $callPattern).Count -ne 1 -or $mainText.Contains("agent_image_source_")) {
  throw "Expected exactly one unpatched module ""azure"" call in alz\azuredevops\main.tf. No overlay has been applied."
}
if ([regex]::Matches($resourceProvidersText, [regex]::Escape($providerLoop)).Count -ne 1) {
  throw "Expected exactly one resource provider registration loop in modules\azure\resource_providers.tf. No overlay has been applied."
}
foreach ($file in $files.Keys) {
  foreach ($target in $files[$file]) {
    Copy-Item (Join-Path $overlay $file) (Join-Path $destination $target) -Force
  }
}

# Microsoft.CustomProviders is no longer allowed by Azure provider-registration policy.
$resourceProvidersText = $resourceProvidersText.Replace(
  $providerLoop,
  'for resource_provider in setsubtract(toset(var.resource_providers), toset(["Microsoft.CustomProviders"])) :'
)
[IO.File]::WriteAllText($resourceProvidersPath, $resourceProvidersText, [Text.UTF8Encoding]::new($false))

# Terraform override files do not merge module arguments, so forward the inputs in the module call itself.
$mainText = [regex]::Replace($mainText, $callPattern, {
    param($m)
    $nl = $m.Groups['nl'].Value
    "module `"azure`" {$nl  agent_image_source_registry_uri = var.agent_image_source_registry_uri$nl  agent_image_source_image        = var.agent_image_source_image$nl"
  })
[IO.File]::WriteAllText($mainPath, $mainText, [Text.UTF8Encoding]::new($false))

Write-Host "Prepared bootstrap v7.3.2 image-import override: $destination"
$destination
