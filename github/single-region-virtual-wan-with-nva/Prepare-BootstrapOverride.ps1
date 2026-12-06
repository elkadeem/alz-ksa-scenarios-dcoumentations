#Requires -Version 7.4
[CmdletBinding()]
param(
  [string]$BootstrapRepositoryPath,
  [string]$DestinationPath = (Join-Path $PSScriptRoot "temp\bootstrap-import"),
  # Only add the location-validation workflow fix; keep the upstream ACR build task (default bootstrap in another region).
  [switch]$WorkflowFixOnly
)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $false
$commit = "ff0eecc8a98ea062ed5a6e6c772ecc1bee00b5b8" # Bootstrap v7.3.2
$destination = [IO.Path]::GetFullPath($DestinationPath, $PWD.ProviderPath)
$output = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot "output"))
if ($destination -eq $output -or $destination.StartsWith("$output$([IO.Path]::DirectorySeparatorChar)", [StringComparison]::OrdinalIgnoreCase)) {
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

$workflows = "alz\github\actions\terraform\templates\workflows"
foreach ($required in @(".config\ALZ-Powershell.config.json", "alz\github\main.tf", "modules\azure\container_registry.tf", "modules\azure\container_instances.tf", "$workflows\ci-template.yaml", "$workflows\cd-template.yaml")) {
  if (-not (Test-Path (Join-Path $destination $required) -PathType Leaf)) {
    throw "Pinned bootstrap layout is missing $required. No overlay has been applied."
  }
}

$mainPath = Join-Path $destination "alz\github\main.tf"
$callPattern = '(?m)^module "azure" \{(?<nl>\r?\n)'
if (-not $WorkflowFixOnly) {
  $mainText = [IO.File]::ReadAllText($mainPath)
  if ([regex]::Matches($mainText, $callPattern).Count -ne 1 -or $mainText.Contains("agent_image_source_")) {
    throw "Expected exactly one unpatched module ""azure"" call in alz\github\main.tf. No overlay has been applied."
  }
}

# Location-only provider validation switch: exactly one Terraform job in CI and two in CD.
$pattern = '(?m)^(?<indent>[ ]+)env:(?<nl>\r?\n)(?<next>[ ]+)ARM_CLIENT_ID:'
$patched = @{}
$count = 0
foreach ($name in "ci-template.yaml", "cd-template.yaml") {
  $path = Join-Path $destination "$workflows\$name"
  $text = [IO.File]::ReadAllText($path)
  $patched[$path] = [regex]::Replace($text, $pattern, {
      param($m)
      $script:count++
      "$($m.Groups['indent'].Value)env:$($m.Groups['nl'].Value)$($m.Groups['next'].Value)ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS: `"false`"$($m.Groups['nl'].Value)$($m.Groups['next'].Value)ARM_CLIENT_ID:"
    })
}
if ($count -ne 3) { throw "Expected exactly 3 Terraform job env blocks in the pinned workflow templates, found $count. No workflow files were changed." }
foreach ($path in $patched.Keys) { [IO.File]::WriteAllText($path, $patched[$path], [Text.UTF8Encoding]::new($false)) }

if ($WorkflowFixOnly) {
  Write-Host "Prepared bootstrap v7.3.2 with only the location-validation workflow fix (upstream ACR build task kept): $destination"
  $destination
  return
}

$overlay = Join-Path $PSScriptRoot "config\bootstrap"
$files = @{
  "variables.image-import.root.tf" = @("alz\github\variables.image-import.tf")
  "variables.image-import.tf"      = @("modules\azure\variables.image-import.tf")
  "container_registry.tf"          = @("modules\azure\container_registry.tf")
  "container_instances.tf"         = @("modules\azure\container_instances.tf")
}
foreach ($file in $files.Keys) {
  foreach ($target in $files[$file]) {
    Copy-Item (Join-Path $overlay $file) (Join-Path $destination $target) -Force
  }
}

# Terraform override files do not merge module arguments, so forward the inputs in the module call itself.
$mainText = [regex]::Replace($mainText, $callPattern, {
    param($m)
    $nl = $m.Groups['nl'].Value
    "module `"azure`" {$nl  agent_image_source_registry_uri = var.runner_image_source_registry_uri$nl  agent_image_source_image        = var.runner_image_source_image$nl"
  })
[IO.File]::WriteAllText($mainPath, $mainText, [Text.UTF8Encoding]::new($false))

Write-Host "Prepared bootstrap v7.3.2 with image import and the location-validation workflow fix: $destination"
$destination
