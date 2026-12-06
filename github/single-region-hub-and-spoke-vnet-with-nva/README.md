# Scenario 8: Saudi Arabia landing zone with Terraform and GitHub

Deploy a **single-region hub and spoke virtual network prepared for a Network Virtual Appliance (NVA)** with the Azure Landing Zones accelerator, private bootstrap networking, and self-hosted GitHub Actions runners on Azure Container Instances (ACI).

This runbook is self-contained: it includes the platform configuration, policy rationale, GitHub prerequisites, and deployment procedures. No other scenario needs to be read or deployed first.

This is a configuration and deployment runbook, not proof of a successful Azure deployment. It was **cross-checked against** [moselim200/saudi-alz-github-hub-spoke-nva](https://github.com/moselim200/saudi-alz-github-hub-spoke-nva), whose owner reports a verified GitHub deployment (section 10). No deployment was run from this repository.

> **Prefer a ready-made package with less manual editing?** See [section 11](#11-alternative-for-teams-that-prefer-less-manual-work): Mohamed Selim's repository ships a prewired package and a launcher script.

## Contents

- [1. Select the configuration and understand the regional split](#1-select-the-configuration-and-understand-the-regional-split)
  - [Bootstrap options](#bootstrap-options)
  - [Configuration files](#configuration-files)
- [2. Prepare permissions, tools, and GitHub](#2-prepare-permissions-tools-and-github)
  - [Azure prerequisites](#azure-prerequisites)
  - [GitHub prerequisites](#github-prerequisites)
  - [Tools and scenario generation](#tools-and-scenario-generation)
  - [Two fine-grained personal access tokens](#two-fine-grained-personal-access-tokens)
- [3. Edit config/inputs.yaml once](#3-edit-configinputsyaml-once)
  - [Runner image (Options A and B)](#runner-image-options-a-and-b)
- [4. Review config/platform-landing-zone.tfvars and the library](#4-review-configplatform-landing-zonetfvars-and-the-library)
  - [Resource flags, addressing, and DNS](#resource-flags-addressing-and-dns)
  - [Policy defaults and Defender guardrails](#policy-defaults-and-defender-guardrails)
  - [Custom library and coordinated re-enablement](#custom-library-and-coordinated-re-enablement)
  - [Existing-deployment implications](#existing-deployment-implications)
  - [Network module overlay](#network-module-overlay)
- [5. Provider-validation workaround for GitHub Actions](#5-provider-validation-workaround-for-github-actions)
  - [Delivery path 1: bake it in before bootstrap (recommended)](#delivery-path-1-bake-it-in-before-bootstrap-recommended)
  - [Delivery path 2: pull request after bootstrap (already-generated repositories, or untouched upstream bootstrap)](#delivery-path-2-pull-request-after-bootstrap-already-generated-repositories-or-untouched-upstream-bootstrap)
- [6. Validate files and complete preflight](#6-validate-files-and-complete-preflight)
  - [Source checks](#source-checks)
  - [Authentication and design gates](#authentication-and-design-gates)
- [7. Bootstrap, then verify the exact workflow checkout](#7-bootstrap-then-verify-the-exact-workflow-checkout)
  - [Options A and B: prepare the custom bootstrap and run it](#options-a-and-b-prepare-the-custom-bootstrap-and-run-it)
  - [Option C: run the default bootstrap in another region](#option-c-run-the-default-bootstrap-in-another-region)
  - [Verify the workflow checkout (all options)](#verify-the-workflow-checkout-all-options)
  - [Platform apply acceptance checks](#platform-apply-acceptance-checks)
  - [Existing generated repository: fallback delivery](#existing-generated-repository-fallback-delivery)
- [8. Operations and version control](#8-operations-and-version-control)
- [9. Troubleshooting](#9-troubleshooting)
- [10. Cross-check with Mohamed Selim's GitHub repository](#10-cross-check-with-mohamed-selims-github-repository)
- [11. Alternative for teams that prefer less manual work](#11-alternative-for-teams-that-prefer-less-manual-work)
- [References](#references)

## 1. Select the configuration and understand the regional split

Paths are relative to this scenario folder unless stated otherwise.

| Component | Setting |
| --- | --- |
| Bootstrap resources, runners, registry, and Terraform backend | Saudi Arabia East: `saudiarabiaeast` (default, Options A/B); another region for Option C |
| Regional platform landing-zone resources | Saudi Arabia East: `saudiarabiaeast` |
| Policy-assignment managed identities | UAE North (identity-only exception; Saudi creation failed in the DevOps test and in the colleague's GitHub deployment) |
| Version control and pipelines | GitHub organization, GitHub Actions |
| Runners | Self-hosted, ACI (image imported into the bootstrap ACR for Options A/B; built by ACR Tasks for Option C) |
| Bootstrap networking | Private endpoints and a dedicated VNet |
| Pinned starter / Terraform / ALZ module / bootstrap | `v17.7.0` / `1.14.9` / `7.1.5` / `v7.3.2` (local override for Options A/B and the workflow fix; upstream plus the workflow fix for Option C) |

The scenario does **not** deploy an NVA, vendor licenses, production spokes, an ExpressRoute circuit, or an on-premises VPN device.

### Bootstrap options

The standard accelerator bootstrap builds the runner image with **ACR Tasks**, which is reported not to work in the Saudi region. That does not establish that ACR itself is unavailable, so this runbook offers three ways to proceed. Choose one **before** editing `config/inputs.yaml`: it determines `bootstrap_location`, the image inputs, and the bootstrap commands in section 7. The tracked files are set up for Option A.

| Option | Bootstrap region | Bootstrap code | Runner image | Choose when |
| --- | --- | --- | --- | --- |
| **A. Custom bootstrap with the published public image** (default) | `saudiarabiaeast` | Local override of bootstrap `v7.3.2`, prepared by [Prepare-BootstrapOverride.ps1](Prepare-BootstrapOverride.ps1) | Imported from the public package `ghcr.io/elkadeem/github-runner-aci` | You want bootstrap, runners, registry, and state in Saudi Arabia and accept an image source outside it |
| **B. Custom bootstrap with your own image** | `saudiarabiaeast` | Same as A | A compatible image you publish to a **public** registry, imported anonymously | You maintain your own image or version, or do not want to depend on this repository's package |
| **C. Default bootstrap in another region** | A region where ACR Tasks works, for example `uaenorth` | Upstream bootstrap `v7.3.2`, with only the workflow fix (`-WorkflowFixOnly`) or none | Built by ACR Tasks in that region from the upstream Dockerfile | You prefer no custom image-import code and accept bootstrap resources, state, and runners outside Saudi Arabia |

Options A and B use the same commands and differ only in three `inputs.yaml` values. Option C keeps the upstream ACR build task. GitHub-hosted runners (`use_self_hosted_runners: false`) avoid the registry but cannot use the private bootstrap network, so they are not covered here.

**Option A: published public image.** No input change except the image tag/digest decision below: the tracked [inputs.yaml](config/inputs.yaml) already selects it. ACR imports `ghcr.io/elkadeem/github-runner-aci:57a937f`, the upstream [runner Dockerfile and scripts](https://github.com/Azure/avm-container-images-cicd-agents-and-runners/tree/57a937f/github-runner-aci) at commit `57a937f` built for `linux/amd64` with **one change**: the build step `RUN ["pwsh", "InstallAgent.ps1"]` is replaced by `curl`/`jq`/`tar` doing the same thing (latest `actions-runner-linux-x64` release extracted in `/actions-runner`), because `pwsh` crashes under amd64 emulation on ARM64 build hosts. The runtime script `ConfigureAndRun.ps1` is unchanged. The package must stay **public**. After publishing, replace the tag in `runner_image_source_image` with the digest (`@sha256:...`) so the import is immutable.

**Option B: your own image.** Publish a compatible Linux x64 runner image to a public registry that supports anonymous pulls (GHCR, Docker Hub, or another), then change three inputs:

```yaml
runner_image_source_registry_uri: "ghcr.io"                    # registry host name only
runner_image_source_image: "<owner>/<image>@sha256:<digest>"   # or <owner>/<image>:<tag>; no hostname
runner_container_image_tag: "<version>"                        # destination tag in the bootstrap ACR
```

The image must follow the upstream contract (`GH_RUNNER_URL`, `GH_RUNNER_NAME`, `GH_RUNNER_GROUP` for runner groups only, `GH_RUNNER_TOKEN`; the runner software plus PowerShell, Azure CLI, Git, and Node.js); a plain Ubuntu or Azure CLI image is not sufficient. The override imports **anonymously**: private registries and registry credentials are not supported, because credentials would end up in Terraform state and the overlay would need extending. To build and publish from the upstream source on a **native amd64** machine (for example an Ubuntu host or CI runner):

```powershell
$src = Join-Path $env:TEMP "avm-agents"
git clone https://github.com/Azure/avm-container-images-cicd-agents-and-runners.git $src
git -C $src -c advice.detachedHead=false checkout 57a937f
docker build --platform linux/amd64 -t "ghcr.io/<owner>/github-runner-aci:57a937f" "$src\github-runner-aci"
gh auth refresh -h github.com -s write:packages
gh auth token | docker login ghcr.io -u <owner> --password-stdin
docker push "ghcr.io/<owner>/github-runner-aci:57a937f"
docker buildx imagetools inspect "ghcr.io/<owner>/github-runner-aci:57a937f" --format '{{.Manifest.Digest}}'
```

On an **ARM64 Docker host** this Dockerfile's `pwsh` step crashes under emulation (`AccessViolationException`). Build on an amd64 machine, or replace only that step in a **temporary copy** of the folder with the `curl`/`jq`/`tar` equivalent from Option A (then state the change wherever you document the image). Set the package to **public** (GitHub > Packages > the package > Package settings) and put its digest in `runner_image_source_image`. Use your registry's own login and push commands if you do not use GHCR. Image names must be lowercase. The image is built from a moving base image and the latest runner release, so rebuilds differ; the digest pin keeps the import reproducible.

**Option C: default bootstrap in another region.** The upstream bootstrap builds the image with ACR Tasks, so bootstrap must run in a region where ACR Tasks and ACI work, for example UAE North. In `config/inputs.yaml`, set `bootstrap_location` to that region and delete (or comment out) the two import inputs `runner_image_source_registry_uri` and `runner_image_source_image`: the standard bootstrap does not declare them, and ALZ `7.1.5` ignores keys the bootstrap does not declare, so leftovers would be harmless but misleading. `runner_container_image_tag` is also an upstream input (the Git ref whose Dockerfile ACR Tasks builds); keep `"57a937f"` or delete it to use the same default. Keep `bootstrap_module_version: "v7.3.2"`. Run `Prepare-BootstrapOverride.ps1 -WorkflowFixOnly` (recommended: it adds only the workflow fix and keeps the upstream ACR build task) or use the untouched upstream bootstrap and merge the workflow fix by pull request (section 5). The Saudi platform region and the UAE North policy identities are unchanged. Inherited allowed-location policies must permit the bootstrap region.

**Gates for every option**

- **Availability:** verify ACR Premium (needed for private networking), ACI and private networking, storage replication, regional access, capacity, and zone support in the chosen bootstrap region. Options A/B also need server-side image import in Saudi Arabia East, which local tests do not certify; if import is unavailable, stop and choose Option C or another design rather than enabling public networking. Option C also needs ACR Tasks in its region.
- **Data residency approval:** with A/B the registry, runner execution, and backend are in Saudi Arabia, but the source image can originate outside it. With C the bootstrap resources, state, container images, and runner execution are also outside Saudi Arabia. In every option GitHub hosts the repositories, workflow logs, and artifacts in its own data location, policy identities remain in UAE North, and storage replication needs separate review. Private endpoints alone do not establish residency compliance.
- **Switching options later:** changing the bootstrap region or bootstrap code on a deployed or partially deployed bootstrap changes computed names and the active bootstrap cache, and can replace resources. Preserve state as described in section 7 and review the plan; it is not an in-place migration.

### Configuration files

Use the files in this scenario folder:

| Path | Content |
| --- | --- |
| [config/platform-landing-zone.tfvars](config/platform-landing-zone.tfvars) | Regions, resource flags, policy defaults and modifications, hub/NVA addressing |
| [config/lib/](config/lib/) | Custom ALZ library and policy-removal lists |
| [config/modules/](config/modules/) and [config/main.connectivity.hub.and.spoke.virtual.network.tf](config/main.connectivity.hub.and.spoke.virtual.network.tf) | 48-file hub-and-spoke `v0.17.2` / private DNS `v0.23.2` overlay with the Saudi DNS fix |
| [Prepare-BootstrapOverride.ps1](Prepare-BootstrapOverride.ps1) and [config/bootstrap/](config/bootstrap/) | Pinned bootstrap `v7.3.2` override: image import instead of the ACR build task, plus the location-validation workflow fix |
| [tests/](tests/) | Offline validation of the prepared bootstrap and its mocked import/ACI lifecycle |

The configuration rationale and required checks are included below. Only [config/inputs.yaml](config/inputs.yaml) and the delivery procedures depend on GitHub.

## 2. Prepare permissions, tools, and GitHub

### Azure prerequisites

Prepare four platform subscriptions (Management, Connectivity, Identity, Security) in one Microsoft Entra tenant, an existing parent management group (or the Tenant Root Group), and an account with `Owner` on that management group and every platform subscription, including bootstrap. Record tenant/subscription IDs and activate PIM roles first. Inherited allowed-location policies must permit Saudi Arabia East (bootstrap and platform) and the UAE North policy-identity exception, or have approved scope-specific exemptions.

### GitHub prerequisites

- A **GitHub organization**. Personal accounts are not supported and the bootstrap fails on apply.
- **Plan matters.** On a **GitHub Free** organization the bootstrap makes the repositories **public** (required for the features it uses). Public repositories with privileged self-hosted runners are not production-hardened: require approval for all outside-contributor workflow runs and never approve untrusted fork runs. For private repositories, use a paid plan (Team or Enterprise Cloud). Runner groups (`use_runner_group`) only apply to Enterprise-licensed organizations.
- For GitHub Enterprise Cloud with data residency, uncomment `github_organization_domain_name` in `inputs.yaml`.
- The bootstrap account must be an **organization owner** (it creates repositories, a team, environments, and branch protection).
- Confirm the default repository names are free: `<service_name>-<environment_name>` (`alz-mgmt`) and `<service_name>-<environment_name>-templates` (`alz-mgmt-templates`).

### Tools and scenario generation

Use PowerShell **7.4 or newer**, Azure CLI **2.55.0 or newer**, Git, and optionally VS Code. Allow access to Azure, GitHub, PowerShell Gallery, and Terraform provider/module download endpoints. Cloud Shell and corporate-proxy operation are not explicitly supported.

```powershell
$PSVersionTable.PSVersion
az version
git --version

Set-Location "D:\workarea\Source\alz\terraform"
$alzModule = Get-InstalledPSResource -Name ALZ -ErrorAction SilentlyContinue
if (-not $alzModule) {
    Install-PSResource -Name ALZ
} else {
    Update-PSResource -Name ALZ
}
Import-Module ALZ
Get-Module ALZ | Select-Object Name, Version

$iacType = "terraform"
$versionControl = "github"
$scenarioNumber = 8
$targetFolderPath = ".\github\single-region-hub-and-spoke-vnet-with-nva"
```

**The scenario already exists in this workspace. Skip generation.** For a new, empty destination only:

```powershell
New-AcceleratorFolderStructure `
    -iacType $iacType `
    -versionControl $versionControl `
    -scenarioNumber $scenarioNumber `
    -targetFolderPath $targetFolderPath
```

### Two fine-grained personal access tokens

Create both under **GitHub > Settings > Developer settings > Personal access tokens > Fine-grained tokens**, with **Resource owner** set to your organization and **Repository access** set to **All repositories** (you can narrow the runner token after bootstrap).

| Token | Permissions | Lifetime |
| --- | --- | --- |
| **Token 1: bootstrap** | Repository: Actions, Administration, Contents, Environments, Secrets, Variables, Workflows (all Read and write). Organization: Members (Read and write); Self-hosted runners (Read and write, only for runner groups) | Short (for example tomorrow's date) |
| **Token 2: runner registration** | Repository: Administration (Read and write). Organization: Self-hosted runners (Read and write, only for runner groups) | Long-lived, but establish a renewal and runner-recreation process before expiry; when it expires the runners go offline |

In the PowerShell terminal that will run bootstrap:

```powershell
$env:TF_VAR_github_personal_access_token = Read-Host "Bootstrap PAT (token 1)" -MaskInput
$env:TF_VAR_github_runners_personal_access_token = Read-Host "Runner registration PAT (token 2)" -MaskInput
```

Never print or commit token values. Keep both YAML PAT entries commented out: explicit file values can take precedence over environment variables. In a new terminal, restore authentication, the variables, and the selected folder.

## 3. Edit `config/inputs.yaml` once

Open [inputs.yaml](config/inputs.yaml). Complete all entries, then save.

| Entry | Required update | Reason |
| --- | --- | --- |
| `bootstrap_location` | Option A/B: keep `"saudiarabiaeast"`. Option C: a region where ACR Tasks works, for example `"uaenorth"` | A/B use an imported image instead of Saudi ACR Tasks; C uses the upstream bootstrap build elsewhere. |
| `root_parent_management_group_id` | Existing management-group ID, or `""` for Tenant Root Group | Choose the hierarchy parent; not a full resource ID. |
| `subscription_ids` | Fill Management, Connectivity, Identity, and Security IDs | Replacements and placement depend on them. |
| `bootstrap_subscription_id` | **Set** the management subscription ID (the file ships with `""`) | Avoid relying on the current Azure CLI subscription. |
| `service_name`, `environment_name`, `postfix_number` | Keep `"alz"`, `"mgmt"`, `1`, or approved values | These also form the default repository names (`alz-mgmt`, `alz-mgmt-templates`) and the environments (`...-plan`, `...-apply`). Keep them when rerunning. |
| `use_self_hosted_runners`, `use_private_networking` | Both `true` | Run workflows against private backend/registry endpoints. |
| `runner_image_source_registry_uri` | A/B: keep `"ghcr.io"` (or your public registry). Option C: delete | Public registry the runner image is imported from; host name only. |
| `runner_image_source_image` | A: keep `"elkadeem/github-runner-aci:57a937f"`; pin by `@sha256:<digest>` after publishing. B: your `repository:tag` / `repository@sha256:<digest>`. Option C: delete | No registry hostname; an immutable digest is recommended. |
| `runner_container_image_tag` | A: keep `"57a937f"`. B: your version-specific tag. Option C: keep `"57a937f"` or delete | A/B: ACI and the import use the same destination repository/tag; change the tag when updating image content. C: the upstream Git ref that ACR Tasks builds. |
| `allow_storage_access_from_my_ip` | `false` | Do not add a workstation public-IP exception. |
| `virtual_network_address_space` and the two subnet prefixes | `10.250.0.0/24`, `10.250.0.0/26`, `10.250.0.64/26` after IPAM approval | Separate bootstrap addressing from the Saudi hub (`10.0.0.0/16`). `10.250.0.128/25` stays unallocated. |
| `github_organization_name` | Organization name only, not a URL | The part of the URL after `github.com/`. |
| `github_organization_domain_name` | Only for GHE.com data residency | Leave commented otherwise. |
| `apply_approvers` | **Required: at least one** GitHub username, or `org/team-name` | See the warning below. |
| Both PAT entries | Keep commented out | Use the environment variables from section 2. |
| `bootstrap_module_version`, `starter_module_version`, `terraform_version` | `"v7.3.2"`, `"v17.7.0"`, `"1.14.9"` | Match the version-specific bootstrap and starter overlays (the bootstrap pin applies to every option). |
| `iac_type`, `bootstrap_module_name`, `starter_module_name` | `"terraform"`, `"alz_github"`, `"platform_landing_zone"` | Retain the GitHub deployment mode. |

> [!WARNING]
> **Do not leave `apply_approvers` empty.** The generated CD workflow (`02 Azure Landing Zones Continuous Delivery`) triggers on **every push to `main`**, and the approval gate on the apply environment is the only human control before changes reach Azure. The colleague's lab package ships `apply_approvers: []`, which disables that control; do not copy it into a shared or production tenant. Approvers on **private** repositories require a plan that supports environment protection rules.

Private networking is not air-gapped: the bootstrap includes NAT Gateway/public-IP egress. Runners need outbound HTTPS to GitHub, Entra ID, ARM, and package sources, plus private DNS/routing to backend storage and ACR. Preserve ACI subnet delegation and DNS links. `allow_storage_access_from_my_ip: false` does not give a workstation private connectivity; use the self-hosted runners for platform Terraform runs.

### Runner image (Options A and B)

The image source, the image contract, and how to publish your own are described in [Bootstrap options](#bootstrap-options). The default is the **public** package `ghcr.io/elkadeem/github-runner-aci:57a937f`; pin it by digest once published. The package must be **public**: the override imports anonymously and supports no registry credentials, so image import adds no registry PAT to Terraform state. The runner registration PAT is still stored in bootstrap state through ACI secure environment variables; protect state as credential-bearing data.

The **bootstrap caller**, not the ACI identity, performs the import, and needs permission to import into the destination registry it creates (its creator and subscription `Owner`). Public-registry import to a registry with a private endpoint needs the destination to allow trusted services, which the bootstrap retains (`network_rule_bypass_option = "AzureServices"`, public access disabled); see [ACR image import prerequisites](https://learn.microsoft.com/en-us/azure/container-registry/container-registry-import-images). The ACR service performs the import, so the source must be reachable from Azure's network, not from your workstation. No source credentials or registry admin account are added to Terraform.

## 4. Review `config/platform-landing-zone.tfvars` and the library

Open [platform-landing-zone.tfvars](config/platform-landing-zone.tfvars) and review all settings before saving. The tracked profile is already configured; make only deliberate changes, merge into existing blocks without duplicate top-level maps, and preserve `$${...}` replacement tokens.

| Area | Required state |
| --- | --- |
| `starter_locations`, `starter_locations_short` | `["saudiarabiaeast"]`, `sae` |
| `management_group_settings.location` | `"uaenorth"` (policy identities only) |
| `management_resources_enabled` | `false`; keep the matching removal lists in `lib` active |
| NVA subnet `route_table.assign_generated_route_table` | `false` |
| Bastion host and public IP `zones` | `[]` on both |
| Corp DNS map | `dnzZoneRegionShortNames.saudiarabiaeast = "sae"` |
| DDoS | Disabled in source; flag, plan-ID default, and both `Enable-DDoS-VNET` removals must agree |
| Security subscription placement | Supply the ID, or comment out the whole placement block for three subscriptions |
| MCAPS public-IP tags (`FirstPartyUsage`) | Opt-in only when applied policies require them |

Never edit `.terraform`, and preserve `$${...}` replacement tokens.

### Resource flags, addressing, and DNS

Keep `management_groups_enabled = true` and `management_group_settings.architecture_name = "alz_custom"`. Disabling `management_resources_enabled` removes the entire management bundle (resource group, workspace, AMA identity, DCRs, and solutions), not bootstrap storage.

Under `custom_replacements.names`, keep VPN, Bastion, private zones, and private DNS auto-registration enabled; ExpressRoute and Private DNS Resolver disabled. Keep `hub_virtual_networks.primary.enabled_resources.firewall = false`; this is an NVA foundation, not Azure Firewall.

| Address replacement | Default |
| --- | --- |
| Regional routing space | `10.0.0.0/16` |
| Hub VNet | `10.0.0.0/22` |
| NVA subnet / next hop | `10.0.0.0/26` / `10.0.0.4` |
| Bastion subnet | `10.0.0.64/26` |
| Gateway subnet | `10.0.0.128/27` |
| Retained resolver subnet, resolver disabled | `10.0.0.160/28` |

Approve overlap checks against bootstrap, on-premises, and future spokes; update related `primary_*` replacements together. Keep the NVA subnet's `route_table.assign_generated_route_table = false`: otherwise the generated user-subnet default/summary routes point the appliance's own traffic back to itself.

Keep `hub_virtual_networks.primary.bastion.zones = []` and `bastion.bastion_public_ip.zones = []`. Saudi Bastion zonal creation failed with `BastionRegionAzNotSupported`; both lists must be empty to avoid inherited defaults. This is not zone-redundant Bastion and does not change gateway zones/SKUs.

Keep private zones, intended VNet links, and auto-registration (`saudiarabiaeast.azure.local`) enabled. Disabling Resolver does not disable zones or bootstrap DNS, but supplies no replacement forwarder. Approve an NVA/on-premises DNS path separately. Consider a customer-owned suffix instead of `.local`, which can conflict with multicast DNS.

**MCAPS only:** if applied policies require `FirstPartyUsage = "/Unprivileged"`, uncomment `ip_tags` inside **both** `virtual_network_gateways.vpn.ip_configurations.active_active_1.public_ip` and `active_active_2.public_ip`, and `bastion.bastion_public_ip`, all under `hub_virtual_networks.primary`. Place the tag in each public-IP object, not ordinary resource tags; retain empty Bastion zones. Verify all three IPs in the plan. Do not apply this tag indiscriminately.

### Policy defaults and Defender guardrails

Policy identity creation in Saudi Arabia East failed in a manual test and an independent deployment. Keep `management_group_settings.location = "uaenorth"` as an approved identity-only exception; changing it may replace assignments, identities, and role assignments. Keep Saudi resource locations unchanged.

Inside `management_group_settings.policy_default_values`:

| Entries | Required state and reason |
| --- | --- |
| `ama_change_tracking_data_collection_rule_id`, `ama_mdfc_sql_data_collection_rule_id`, `ama_vm_insights_data_collection_rule_id`, `ama_user_assigned_managed_identity_id`, `ama_user_assigned_managed_identity_name`, `log_analytics_workspace_id` | Commented out because the dependent resources and assignments are disabled. |
| `ddos_protection_plan_id` | Commented out for source-disabled DDoS. |
| `resource_group_name_mdfc`, `email_security_contact` | Commented out because automatic Defender configuration is excluded. |
| `resource_group_location`, `resource_group_name_service_health_alerts` | Active for the independent service-health policy; location stays on the Saudi replacement. |
| `private_dns_zone_subscription_id` | `"$${subscription_id_connectivity}"`. |
| `private_dns_zone_region` | `"$${starter_location_01}"` (full region, not `sae`). |
| `private_dns_zone_resource_group_name` | `"$${dns_resource_group_name}"`. |

In the existing `policy_assignments_to_modify` map, keep `corp.policy_assignments.Deploy-Private-DNS-Zones.parameters.dnzZoneRegionShortNames = { saudiarabiaeast = "sae" }`. The initiative must construct the same Backup zone ID as Terraform: `privatelink.sae.backup.windowsazure.com`. This replaces the entire default region map; extend it before adding another DNS region. If the Corp management-group ID changes, update the modification key. Do not remove the Corp DNS assignment.

Keep the entire `alz.policy_assignments.Deploy-MDFC-Config-H224` modification commented out because its assignment is excluded. Under **both** `platform.policy_assignments` and `landingzones.policy_assignments`, retain:

| Assignment | Parameter | Value |
| --- | --- | --- |
| `Enforce-GR-MySQL0` | `mySqlAdvThreatProtection` | `"Disabled"` |
| `Enforce-GR-PostgreSQL0` | `postgreSqlAdvThreatProtection` | `"Disabled"` |
| `Enforce-GR-Storage0` | `storageThreatProtection` | `"Disabled"` |
| `Enforce-GR-Synapse0` | `synapseDefender` | `"Disabled"` |
| `Enforce-GR-SQL0` | `sqlManagedDefender` | `"Disabled"` |

For `Enforce-GR-SQL0` in **both scopes**, also keep the `policyEffect` override with lowercase `value = "disabled"` and selector `kind = "policyDefinitionReferenceId"`, `in = ["Dine-Sql-Adv-Data"]`. That initiative member independently enables Advanced Data Security without an exposed effect parameter. Parameters use `"Disabled"`; overrides use `"disabled"`. Preserve other enforcement settings.

### Custom library and coordinated re-enablement

In [config/lib/archetype_definitions/](config/lib/archetype_definitions/), preserve other fields and keep these complete `policy_assignments_to_remove` lists active. Commenting out a removal **re-enables** an inherited assignment.

| Override file | Complete removal list | Reason |
| --- | --- | --- |
| [root_custom](config/lib/archetype_definitions/root_custom.alz_archetype_override.yaml) | `Deploy-AzActivity-Log`, `Deploy-Diag-LogsCat`, `Deploy-MDFC-Config-H224`, `Deploy-MDFC-OssDb`, `Deploy-MDFC-SqlAtp`, `Deploy-MDEndpoints`, `Deploy-MDEndpointsAMA` | Remove workspace log forwarding and automatic Defender/endpoint configuration. |
| [platform_custom](config/lib/archetype_definitions/platform_custom.alz_archetype_override.yaml) | `DenyAction-DeleteUAMIAMA`, `Deploy-MDFC-DefSQL-AMA`, `Deploy-VM-ChangeTrack`, `Deploy-VM-Monitoring`, `Deploy-vmArc-ChangeTrack`, `Deploy-vmHybr-Monitoring`, `Deploy-VMSS-ChangeTrack`, `Deploy-VMSS-Monitoring` | Remove disabled AMA identity protection and dependent deployments. |
| [landing_zones_custom](config/lib/archetype_definitions/landing_zones_custom.alz_archetype_override.yaml) | `Deploy-AzSqlDb-Auditing`, `Deploy-MDFC-DefSQL-AMA`, `Deploy-SQL-Threat`, `Deploy-VM-ChangeTrack`, `Deploy-VM-Monitoring`, `Deploy-vmArc-ChangeTrack`, `Deploy-vmHybr-Monitoring`, `Deploy-VMSS-ChangeTrack`, `Deploy-VMSS-Monitoring`, `Enable-DDoS-VNET` | Remove workspace auditing, monitoring, SQL threat protection, and attachment to a disabled DDoS plan. |
| [connectivity_custom](config/lib/archetype_definitions/connectivity_custom.alz_archetype_override.yaml) | `Enable-DDoS-VNET` | Do not attach connectivity VNets to a disabled plan. |

Preserve [corp_custom](config/lib/archetype_definitions/corp_custom.alz_archetype_override.yaml) with `base_archetype: corp` and no removal of `Deploy-Private-DNS-Zones`, the [custom architecture](config/lib/architecture_definitions/alz_custom.alz_architecture_definition.yaml), [metadata](config/lib/alz_library_metadata.json), and remaining archetypes. A three-subscription test can retain an empty Security management group; remove its whole placement block, not the architecture.

For an approved enabled-DDoS variant, set `custom_replacements.names.ddos_protection_plan_enabled = true`, activate the policy default `ddos_protection_plan_id = "$${ddos_protection_plan_id}"`, remove only `Enable-DDoS-VNET` from the landing-zones removal list, and set the connectivity removal list to `[]`. Keep all monitoring/Defender removals and verify Saudi DDoS availability first.

To re-enable monitoring, restore the management bundle, its policy defaults, and dependent library assignments together. Before Defender re-enablement, review the complete retained source block and replace `defender_email_security_contact`. If Log Analytics stays off, retain `parameters.logAnalytics = ""` and the disabled override selecting `["ascExport", "defenderforKubernetes"]`; an empty workspace is not an alternative logging destination.

### Existing-deployment implications

- Management removal can delete a workspace, DCRs, identity, and resource group. Review retention/export, shared resources, deletion protection, and dependencies. Policy removal does not clean up agents, diagnostics, DCR associations, SQL auditing, or export automations.
- Removing Defender policies does not set existing plans to `Free`, remove integrations, or stop billing. Inventory existing protection, inherited policy, and automation separately.
- Removing a DDoS plan removes enhanced Network Protection, not baseline infrastructure protection; review VNet associations. IP Protection is not enabled automatically.
- Resolver deletion can break forwarding; Bastion/public-IP or gateway changes can replace resources and interrupt access. Review the exact plan.
- This reduced profile lacks centralized Log Analytics, VM Insights, AMA change tracking, SQL audit destination, and automatic Defender enablement. Obtain security/monitoring/compliance approval and alternatives. Remaining audit policies can still report noncompliance.

### Network module overlay

The [root networking overlay](config/main.connectivity.hub.and.spoke.virtual.network.tf) selects `source = "./modules/hub-and-spoke-vnet"` without `version`. The [hub module](config/modules/hub-and-spoke-vnet/main.tf) selects `source = "../private-link-private-dns-zones"` without `version`. The [DNS lookup](config/modules/private-link-private-dns-zones/locals.tf) returns `"sae"` only for normalized `saudiarabiaeast`, preserving upstream lookups for other regions: the upstream Saudi `geo_code` is null, which makes `replace` fail.

Keep all 48 source files, licenses, moved blocks, outputs, variables, and nested modules from hub-and-spoke `v0.17.2` and private DNS `v0.23.2`. The starter short name, Corp policy map, and module patch fix three separate lookups; all are required. Pass `lib`, `modules`, and the networking file to bootstrap (section 7); adjacent folders are not copied automatically. Preserve the starter's `modules\config-templating`.

## 5. Provider-validation workaround for GitHub Actions

The starter constrains AzureRM to `~> 4.0`, whose enhanced validation can reject `saudiarabiaeast` as unknown before ARM sees a request. The location-only switch below fixes that without disabling resource-provider validation:

```yaml
env:
  ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS: "false"
```

GitHub has no Azure DevOps-style variable group. The setting must be in the `env:` block of **each of the three Terraform jobs** in the generated **templates repository**: the CI plan job in `ci-template.yaml`, and the plan and apply jobs in `cd-template.yaml` (separate jobs do not share it). The two other places you might try do **not** work: an `env:` block in the caller workflows (`ci.yaml`/`cd.yaml` in the platform repository) is not passed to the reusable template jobs, and a repository or organization Actions *variable* is only readable through the `vars` context, not exported as an environment variable. Never set the legacy `ARM_PROVIDER_ENHANCED_VALIDATION=false` alongside it (the provider rejects the combination). It does not bypass Azure Policy, RBAC, quota, or ARM validation, and it does not fix DNS geo-code metadata.

Choose one delivery path (these are separate from the bootstrap Options A, B, and C):

### Delivery path 1: bake it in before bootstrap (recommended)

[Prepare-BootstrapOverride.ps1](Prepare-BootstrapOverride.ps1) applies this fix when it prepares the pinned bootstrap `v7.3.2` override (section 7), with or without the image-import overlay. Upstream's `v7.3.2` templates already contain an `env:` block beginning with `ARM_CLIENT_ID` in all three Terraform jobs; the script inserts the line above it and **fails unless it finds exactly three** (one in `ci-template.yaml`, two in `cd-template.yaml`). For Options A/B the override is required anyway for the image import, so there is no separate manual edit; for Option C use `-WorkflowFixOnly`, which adds only this fix and keeps the upstream ACR build task. The prepared folder is a full copy of upstream with its licenses and is ignored by Git (`temp/`).

> [!NOTE]
> The colleague's package pins the bootstrap commit `7887040f`, which is **one commit ahead of the `v7.3.2` release**. Use the tag unless you have reviewed that extra commit.

### Delivery path 2: pull request after bootstrap (already-generated repositories, or untouched upstream bootstrap)

For a templates repository that was generated **without** the fix, open a pull request against `<organization>/<service>-<environment>-templates` (default `alz-mgmt-templates`) adding the same line to the three jobs in `.github/workflows/ci-template.yaml` and `cd-template.yaml`, and merge it **before** the first deliberate CI/CD run. Branch protection requires the pull request.

Without the fix, expect the **automatic first CD run triggered by bootstrap's push to `main` to fail at the plan stage** with a location-validation error. That failure is harmless, but the apply approval must still stay enabled (section 3); do not approve any apply from a run that did not use the reviewed plan.

## 6. Validate files and complete preflight

### Source checks

```powershell
$targetFolderPath = "D:\workarea\Source\alz\terraform\github\single-region-hub-and-spoke-vnet-with-nva"
# For a private, ignored copy, point at its folder instead:
# $targetFolderPath = "...\single-region-hub-and-spoke-vnet-with-nva\.local-tests"

$requiredPaths = @(
    "$targetFolderPath\config\inputs.yaml"
    "$targetFolderPath\config\platform-landing-zone.tfvars"
    "$targetFolderPath\config\lib"
    "$targetFolderPath\config\modules"
    "$targetFolderPath\config\main.connectivity.hub.and.spoke.virtual.network.tf"
)
foreach ($path in $requiredPaths) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Required configuration path is missing: $path"
    }
}

terraform fmt -check -recursive "$targetFolderPath\config"
if ($LASTEXITCODE -ne 0) {
    throw "Terraform formatting/syntax check failed."
}
```

Formatting parses Terraform files, not YAML, ALZ semantics, backend access, or Azure availability. This overlay is **not** a complete Terraform root; do not run `terraform validate` or plan here.

### Authentication and design gates

```powershell
az login --tenant "<tenant-id>" --use-device-code
az account set --subscription "<management-subscription-id>"
az account show --query "{tenantId:tenantId,subscriptionId:id,name:name}" --output table
az account list-locations `
    --query "[?name=='saudiarabiaeast' || name=='uaenorth'].{Name:name,DisplayName:displayName}" `
    --output table
```

Repeat service/SKU/quota checks in the relevant subscriptions; region visibility alone is insufficient. For enabled DDoS, check the connectivity subscription explicitly:

```powershell
az provider show `
    --subscription "<connectivity-subscription-id>" `
    --namespace Microsoft.Network `
    --query "resourceTypes[?resourceType=='ddosProtectionPlans'].{Type:resourceType,Locations:locations}" `
    --output json
az network ddos-protection list `
    --subscription "<connectivity-subscription-id>" `
    --query "[?location=='saudiarabiaeast'].{Name:name,Location:location,ResourceGroup:resourceGroup}" `
    --output table
```

Before bootstrap, confirm:

- [ ] Folder, subscription inputs, placements, bootstrap subscription, tenant, and parent management group agree.
- [ ] Azure permissions/PIM, provider registrations, GitHub organization-owner rights, repository-name availability, and both PAT variables are ready.
- [ ] The GitHub plan, repository visibility (public on Free), and outside-contributor workflow approval policy are approved.
- [ ] `apply_approvers` contains real approvers.
- [ ] A bootstrap option (A, B, or C) is chosen and `inputs.yaml` matches it: A/B keep Saudi bootstrap and the three image inputs; C sets another bootstrap region and has no import inputs.
- [ ] Bootstrap and platform placement, remaining cross-border dependencies, policy exceptions, SKUs/availability (import for A/B, ACR Tasks for C), capacity, and address ranges are approved.
- [ ] Options A/B: the published or own runner image exists on its registry, is **public**, and (preferably) is pinned by digest in `inputs.yaml`; importing from outside Saudi Arabia is approved.
- [ ] Options A/B: the pinned bootstrap override is prepared (section 7). Option C: either `-WorkflowFixOnly` or the untouched upstream bootstrap is chosen. Any existing bootstrap state/cache has been inspected and backed up.
- [ ] Provider-validation workaround delivery (delivery path 1 or 2) is chosen.
- [ ] Bastion zones are `[]`; VPN and Bastion deployment are approved.
- [ ] DDoS flag, plan-ID default, and both removal lists agree; any required MCAPS tags are on all three public IPs.
- [ ] Monitoring, Defender, and resolver removals include dependent policy updates and approved alternatives.
- [ ] Corp DNS map, full DNS region, starter short name, library, and all overlay paths are present.
- [ ] No state, credentials, generated caches, or tenant-specific files are staged.

## 7. Bootstrap, then verify the exact workflow checkout

Run bootstrap with the commands for the option you chose in [Bootstrap options](#bootstrap-options): **A or B** (custom bootstrap) or **C** (default bootstrap in another region). Every option needs the same terminal setup, which you must restore in a new terminal:

```powershell
Set-Location "D:\workarea\Source\alz\terraform"
$targetFolderPath = ".\github\single-region-hub-and-spoke-vnet-with-nva"
az login --tenant "<tenant-id>"
az account set --subscription "<bootstrap-subscription-id>"
$env:TF_VAR_github_personal_access_token = Read-Host "Bootstrap PAT (token 1)" -MaskInput
$env:TF_VAR_github_runners_personal_access_token = Read-Host "Runner registration PAT (token 2)" -MaskInput
Import-Module ALZ
```

### Options A and B: prepare the custom bootstrap and run it

[Prepare-BootstrapOverride.ps1](Prepare-BootstrapOverride.ps1) materializes bootstrap `v7.3.2` at commit `ff0eecc8a98ea062ed5a6e6c772ecc1bee00b5b8`, preserves `.config` and relative module paths, applies the small [bootstrap overlay](config/bootstrap/), forwards the runner image inputs in the bootstrap's `module "azure"` call, and adds the location-validation fix to the workflow templates. It fails if the pinned layout, the single module call, or the three job `env:` blocks are not found as expected. The full upstream repository is not committed here. Preparation does not authenticate to Azure or deploy resources.

```powershell
$bootstrapOverride = & "$targetFolderPath\Prepare-BootstrapOverride.ps1"
```

By default this creates the ignored `temp\bootstrap-import` folder. For an existing **clean** pinned checkout, pass `-BootstrapRepositoryPath "<checkout-path>"`. A nonempty destination is rejected without overwriting it; reuse an unchanged prepared directory with `Resolve-Path`, or pass a new empty `-DestinationPath` after changing the overlay. Never point preparation at deployment output.

**Existing or failed bootstrap: preserve state before switching.** Back up the entire output securely, including state/backups, lock files, input files, and version metadata. ALZ `7.1.5` copies overrides to `output\bootstrap\local`; it does **not** migrate state from `output\bootstrap\v7.3.2`, and an existing `local` cache is not refreshed automatically. Do not apply against a new empty state when resources already exist. Reconcile the active bootstrap cache/backend and move or restore its state through a reviewed recovery procedure before selecting the new cache. If refreshing an existing local cache, copy only the reviewed overlay files to their matching paths while preserving state and generated inputs, then reinitialize and review the plan. Avoid blanket `-replaceFiles` because it also affects starter files.

Changing the bootstrap region can change computed names and replace deployed resources, even after a failed run. Stop on unapproved replacements; this is not an in-place migration of a working bootstrap.

**Run this one command** after preparation/preflight, with the selected `$targetFolderPath`, `$bootstrapOverride`, and both PAT variables still set.

Set `ARM_PROVIDER_ENHANCED_VALIDATION` in the same PowerShell session before `Deploy-Accelerator` so its local Terraform processes inherit the bootstrap validation workaround. Ensure `ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS` and `ARM_PROVIDER_ENHANCED_VALIDATION_RESOURCES` are unset first: AzureRM rejects combining them with this setting. This disables enhanced location and resource-provider validation, not Terraform syntax checks or Azure-side validation. After bootstrap, remove the session setting with `Remove-Item Env:\ARM_PROVIDER_ENHANCED_VALIDATION`. Local environment variables do not configure the generated GitHub workflow jobs; those use the workflow fix (section 5).

```powershell
$env:ARM_PROVIDER_ENHANCED_VALIDATION = 'false'

Deploy-Accelerator `
    -inputs "$targetFolderPath\config\inputs.yaml", "$targetFolderPath\config\platform-landing-zone.tfvars" `
    -starterAdditionalFiles "$targetFolderPath\config\lib", `
                            "$targetFolderPath\config\modules", `
                            "$targetFolderPath\config\main.connectivity.hub.and.spoke.virtual.network.tf" `
    -output "$targetFolderPath\output" `
    -bootstrapModuleOverrideFolderPath $bootstrapOverride
```

ALZ `7.1.5` copies additional folders by folder name and files by filename before bootstrap Terraform runs, overwriting matching starter content. Pass all three paths: only `lib` omits the Saudi workaround, and modules without the networking file leaves the registry hub active. Adjacent folders are not included automatically. Do not omit `-bootstrapModuleOverrideFolderPath`: the standard bootstrap still creates ACR Tasks. The YAML version pin alone does not activate the overlay.

Review the plan before confirming apply: Saudi resources, the approved `10.250.0.*` layout, private endpoints, runners, one `azapi_resource_action.agent_image_import`, and **no** ACR build task, task run, task `AcrPush` assignment, or task-only preview bypass update (existing task-only resources in preserved state may be removed; review that alongside any regional replacements). Also review the two repositories and their visibility, the approval team and environments, and no unexpected changes. Bootstrap creates the delivery foundation, not the platform. Protect and back up its output/state; if it fails, fix the specific cause and rerun with the **same configuration, output, and preserved state**. Do not delete state or repositories to force regeneration.

The import uses ARM `importImage` (`2023-07-01`), pulls anonymously from the public source `registryUri`, and waits for completion. `mode = "Force"` lets a retry restore the selected destination tag. ACI waits for import, `AcrPull`, private endpoint/DNS links, and NAT associations. RBAC/DNS propagation can still delay a live pull; inspect the actual error before retrying. No arbitrary sleep or fallback to ACR Tasks is used.

Verify and maintain the image (Options A and B):

- Inspect the destination repository/tag and compare its manifest digest with the intended source (for multi-platform images, distinguish the index digest from the selected platform manifest).
- Confirm both ACI groups reference the **Saudi ACR login server** and pull successfully, and that both runners come online (below).
- Review a second bootstrap plan for stability. Unchanged import inputs do not deliberately rerun the action on each plan.
- For a new image, change the source digest/tag **and** use a new `runner_container_image_tag`. This updates the ACI image reference rather than silently overwriting the content behind an unchanged tag.
- Import is an action, not continuous image-existence monitoring. If someone deletes the destination image outside Terraform, review a bootstrap-root plan using `-replace='module.azure.azapi_resource_action.agent_image_import[0]'`, then apply only that approved plan from the same initialized cache/state. Registry replacement also forces reimport. Destroying the action does not call an image-delete API; deleting the registry still deletes its contents.

Offline checks (no Azure deployment) run with the pinned Terraform executable:

```powershell
& "$targetFolderPath\tests\bootstrap\Invoke-BootstrapValidation.ps1" -TerraformPath "<path-to-terraform-1.14.9>"
```

They validate the prepared root, the workflow fix (including `-WorkflowFixOnly`), the import/ACI dependency graph, and mocked import lifecycle tests. They do not prove Saudi service availability or a real runner startup.

### Option C: run the default bootstrap in another region

Use this option when you set `bootstrap_location` to a region where ACR Tasks works (for example `uaenorth`) and deleted the two import inputs (section 3). There is no image-import code: ACR Tasks builds the runner image, as upstream intends. Choose one of two ways to deliver the provider-validation workflow fix (section 5):

**C1 (recommended): upstream bootstrap plus only the workflow fix.** Prepare the override with `-WorkflowFixOnly`, then run bootstrap with it:

The same PowerShell environment-setting precautions and post-bootstrap cleanup described for Options A and B apply to both C1 and C2.

```powershell
$env:ARM_PROVIDER_ENHANCED_VALIDATION = 'false'
$bootstrapOverride = & "$targetFolderPath\Prepare-BootstrapOverride.ps1" -WorkflowFixOnly
Deploy-Accelerator `
    -inputs "$targetFolderPath\config\inputs.yaml", "$targetFolderPath\config\platform-landing-zone.tfvars" `
    -starterAdditionalFiles "$targetFolderPath\config\lib", `
                            "$targetFolderPath\config\modules", `
                            "$targetFolderPath\config\main.connectivity.hub.and.spoke.virtual.network.tf" `
    -output "$targetFolderPath\output" `
    -bootstrapModuleOverrideFolderPath $bootstrapOverride
```

**C2: completely untouched upstream bootstrap.** Omit the preparation and `-bootstrapModuleOverrideFolderPath`; ALZ downloads bootstrap `v7.3.2` itself, and you merge the workflow fix by pull request after bootstrap (delivery path 2 in section 5):

```powershell
$env:ARM_PROVIDER_ENHANCED_VALIDATION = 'false'

Deploy-Accelerator `
    -inputs "$targetFolderPath\config\inputs.yaml", "$targetFolderPath\config\platform-landing-zone.tfvars" `
    -starterAdditionalFiles "$targetFolderPath\config\lib", `
                            "$targetFolderPath\config\modules", `
                            "$targetFolderPath\config\main.connectivity.hub.and.spoke.virtual.network.tf" `
    -output "$targetFolderPath\output"
```

The state-preservation and additional-files notes above apply. Review bootstrap's plan: resources in the chosen bootstrap region, the approved `10.250.0.*` layout, private endpoints, the repositories and environments, and the upstream `image-build-task` with its run, which builds the image from the public upstream repository (ACR Tasks needs outbound access to GitHub). If the task run fails because ACR Tasks is unavailable in that region, pick another region or switch to Option A/B; do not enable public networking as a workaround. Confirm both ACI groups pull from the ACR in the chosen region and both runners come online.

### Verify the workflow checkout (all options)

After bootstrap:

1. Confirm the two self-hosted runners are online (**Settings > Actions > Runners** in the platform repository, or the runner group on Enterprise).
2. Confirm the `<service>-<environment>-plan` and `-apply` environments exist, the apply environment lists the intended reviewers, and branch protection on `main` is active.
3. Inspect the exact `main` commit: both module sources are local without a `version` argument, the Saudi lookup is present, all 48 module files and licenses are committed, and `config-templating` and the custom library are intact.
4. Confirm the three `ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS` entries are present in the templates repository (and that none of them also sets the legacy variable).
5. Run **01 Azure Landing Zones Continuous Integration** through a pull request or manual dispatch and review the authenticated plan. Then run **02 Azure Landing Zones Continuous Delivery** with `apply`, using the approval gate. Do not push to `main` merely to inspect a plan: the push starts CD.

From a generated platform checkout, local syntax validation can run these **individually**, stopping on failure:

```powershell
terraform fmt -check -recursive
terraform init -backend=false -input=false
terraform validate
```

Keep the lock file and avoid `-upgrade`. CI/CD must initialize the real backend and run the reviewed plan.

### Platform apply acceptance checks

- No null `replace` or SQL casing errors.
- Backup zone is `privatelink.sae.backup.windowsazure.com` and the Corp policy constructs the same ID; auto-registration is `saudiarabiaeast.azure.local`, with intended VNet links and bootstrap DNS intact.
- Platform and bootstrap resources are in Saudi Arabia East, and policy identities in the approved identity region (UAE North). Global resources have no regional location.
- No management workspace, DCRs, or AMA identity; removed monitoring/Defender assignments are absent, and both guardrail scopes retain disabled Defender settings.
- No Private DNS Resolver/endpoints or ExpressRoute gateway; VPN and Bastion remain enabled, with both Bastion zone lists empty.
- DDoS resource/assignments match the chosen variant; MCAPS tags are on all three public IPs when required.
- No unexpected deletions, replacements, resource-address changes, subscription moves, or permission changes.

Only an authorized approver approves the acceptable plan. Bootstrap success or local validation does not replace these checks.

### Existing generated repository: fallback delivery

If bootstrap already completed without the overlay, **do not rerun it just for DNS**. In the generated **platform repository** (`<service>-<environment>`), not the templates repository:

1. Create a change branch.
2. Compare starter/hub/DNS versions against the pins above.
3. Copy the two tracked module folders into the existing `modules` folder, preserving `config-templating`.
4. Change the hub module source in the root networking file to `"./modules/hub-and-spoke-vnet"` and remove that call's `version` argument.
5. Merge all applicable tfvars changes into `platform-landing-zone.auto.tfvars`, and deliver the library changes.
6. Open a pull request, let CI run, and merge only after reviewing the plan. Retain the provider lock file.

## 8. Operations and version control

After apply, verify hierarchy and subscription placement, regional resources, runner access to private backend/registry, federated credentials (OIDC), apply approvals, policy compliance, and a drift plan.

Deploy and license the NVA separately; align its IP with `10.0.0.4`, configure IP forwarding, routing, inspection, and the replacement DNS path, add and peer spokes, and test end-to-end traffic. A route to an undeployed appliance is not a functioning NVA path.

Clear the local tokens after bootstrap and revoke the short-lived bootstrap token:

```powershell
Remove-Item Env:\TF_VAR_github_personal_access_token
Remove-Item Env:\TF_VAR_github_runners_personal_access_token
```

Clearing variables does not revoke tokens already given to runners; keep the runner-token renewal process.

Use the [workspace root](../../) as the single Git repository and keep the root and [scenario ignore rules](.gitignore) excluding output, temp, local tests, state, plans, caches, and credentials:

```powershell
Set-Location "D:\workarea\Source\alz\terraform"
git add -- github\single-region-hub-and-spoke-vnet-with-nva
git diff --cached --check
git diff --cached --stat
# Inspect staged content for credentials and unintended changes before committing.
```

These steps do not publish anything to the generated GitHub repositories; ongoing platform changes go through pull requests there. Remove the temporary overlay only after a verified upstream release fixes the dependency actually consumed by the hub module, and drop the provider-validation workaround only after confirming the provider's region metadata.

## 9. Troubleshooting

| Symptom | Action |
| --- | --- |
| Null `replace` still fails | Check the exact workflow checkout's two local module sources and Saudi DNS lookup; reinitialize. Never patch `.terraform`. |
| `Module not installed` / source changed | Run `terraform init`; remove `version` only from calls switched to local sources. |
| `BastionRegionAzNotSupported` | Set both host and public-IP zones to `[]`; inspect provisioning/state before recovery, not blind deletion/import. |
| SQL override rejects `"Disabled"` | Overrides use lowercase `"disabled"`; initiative parameters use `"Disabled"`. |
| DNS policy cannot index region map | Keep full `saudiarabiaeast` in defaults, its `sae` map entry, and the actual Corp management-group key. |
| DNS zones/links unexpectedly replaced | Preserve block names and instance keys; investigate rather than approve. |
| ACR build task still appears (Options A/B) | The override was omitted or ALZ reused an old local cache. Inspect the selected root, preserve state, and refresh only the reviewed overlay files. |
| ACR build task or its run fails (Option C) | ACR Tasks is unavailable or restricted in that region, or it cannot reach the upstream repository. Choose a region where it works or use Option A/B; do not enable public networking as a shortcut. |
| Image import fails (Options A/B) | Check that the GHCR package (or your public image) allows anonymous pull and the tag/digest exists, the source host is reachable from Azure, the caller can import into the destination, trusted-service access is enabled, and Saudi import availability. Do not enable public ACR access or fall back to Tasks silently. |
| ACI zone error | Check zone support; if approved, set `runner_container_zone_support: false`; assess registry zone redundancy separately. |
| Invalid Security placement | Supply its subscription ID or comment out the entire placement block for a three-subscription test. |
| Region/SKU denied or unavailable | Check subscription access, policy, capacity, and zones with the workflow identity; approve design changes rather than silently relocating resources. |
| NVA next hop unreachable | Deploy/license the appliance, align its IP with the next hop, and test routing and DNS. |
| `saudiarabiaeast` rejected as an invalid location | Check the three template jobs have `ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS: "false"` and not the legacy variable; verify access with the same OIDC identity. |
| Runners offline / jobs queued | Check runner token expiry and scope, ACI logs, image pull, DNS/egress, and runner group/repository assignment. For an expired token, use the accelerator's recovery steps. |
| Backend access denied/timed out | Check the plan/apply managed-identity roles, private endpoint approval, routing, and DNS; do not enable public access. |
| `Resource not accessible by integration` / 403 on bootstrap | Check token 1 permissions, resource owner, repository access, and organization-owner rights. |
| Bootstrap fails creating repositories as private | Free plan forces public; use an eligible paid plan for private repositories. |
| CD ran immediately after bootstrap | Expected: bootstrap pushes to `main`. Verify the apply environment has reviewers and cancel any unreviewed run. |
| Apply never prompts | `apply_approvers` was empty, or the environment protection is unavailable on the plan. Fix it before any apply. |
| OIDC `AADSTS70021` / no matching federated credential | Environment or repository names changed after bootstrap; keep `service_name`/`environment_name` stable. |
| `alz_custom` missing | Pass the complete library in `-starterAdditionalFiles`. |
| Source edit does not affect the workflow | Deliver it to the generated platform repository by pull request; rerunning bootstrap does not republish a different local folder. |
| ALZ prerequisite check fails on `Find-PSResource` (private Azure Artifacts feed) | Re-run with `-skipAlzModuleVersionRequirementsCheck` on `Deploy-Accelerator` after importing the exact ALZ version. This skips only the online latest-version lookup. |
| Long-path errors on Windows | Use a short folder path and process-only `git -c core.longpaths=true`; do not change global Git settings. |

## 10. Cross-check with Mohamed Selim's GitHub repository

Compared on 22 November 2026 with [moselim200/saudi-alz-github-hub-spoke-nva](https://github.com/moselim200/saudi-alz-github-hub-spoke-nva) (commit `7f39b81`): `alz_github`, starter `v17.7.0`, Terraform `1.14.9`, ALZ `7.1.5`, library `platform/alz@2026.11.0`. The owner's publication status is **customer-reported verified**; no independent run evidence, traffic test, security certification, or production-readiness claim accompanies it. This guide was compared file by file and was not deployed.

| Area | Result |
| --- | --- |
| Hub-and-spoke `v0.17.2` and private DNS `v0.23.2` modules | **Match.** The runtime `.tf` files are identical except the hub module's DNS source (`../private-dns-zones` there, `../private-link-private-dns-zones` here), the networking overlay's source path (`./modules/vendor/hub-and-spoke-vnet` there, `./modules/hub-and-spoke-vnet` here), trailing blank lines in three files, and the DNS `locals.tf` (`lookup()` versus a conditional; both give `sae` for Saudi Arabia East and the upstream value otherwise). Their extra files are documentation, a mocked test, and `.terraform-docs` metadata. |
| Saudi DNS | **Match.** `saudiarabiaeast` maps to `sae` (`privatelink.sae.backup.windowsazure.com`); Corp `dnzZoneRegionShortNames.saudiarabiaeast = "sae"`. |
| Bastion | **Match.** Host and public IP use `zones = []`. |
| Policy-identity location | **Match.** `management_group_settings.location = "uaenorth"`; Saudi policy-resource locations are unchanged. |
| NVA subnet | **Match.** `assign_generated_route_table = false`. Their explicit `route_table_*_enabled = true`, `nat_gateway = false`, and `default_outbound_access_enabled = false` equal this module's defaults, so there is no functional difference. |
| Bootstrap | **Historical UAE match only**: that package used `uaenorth`. This scenario now targets Saudi bootstrap with image import; the colleague's result does not validate this change. The private-network layout, `allow_storage_access_from_my_ip: false`, explicit bootstrap subscription, and four distinct subscriptions still match. |
| Provider validation | **Match.** `ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS: "false"` in all three jobs (CI plan, CD plan, CD apply) via a patched bootstrap source; the launcher also clears the legacy variable. Delivery path 1 here does the same from a pinned release tag. |
| Policy removals | **Differs, by design.** They remove only `Deploy-AzActivity-Log`, `Deploy-Diag-LogsCat`, and `Deploy-MDFC-Config-H224` at the root and keep the SQL and endpoint Defender assignments. This guide removes the broader Defender and workspace-dependent set; that is a security decision, not an error. They also omit the Defender guardrail parameter overrides (`policy_assignments_to_modify` for `platform` and `landingzones`) that this guide keeps. |
| VPN gateway | **Not validated.** They set `primary_virtual_network_gateway_vpn_enabled = false` and their tfvars has no `virtual_network_gateways` block, so their deployment gives no evidence for this guide's VPN gateway. |
| DDoS, Log Analytics, Private DNS Resolver | Same disabled profile; they report Azure rejected Resolver (and Log Analytics) in Saudi Arabia East. Recheck per subscription. |
| Hub addressing | **Differs.** Theirs: `10.0.4.0/22`, NVA `10.0.4.64/26`, next hop `10.0.4.68`. Here: `10.0.0.0/22`, NVA `10.0.0.0/26`, next hop `10.0.0.4`. Both are samples that need IPAM approval. |
| Auto-registration zone | **Differs.** `<region>.customer.internal` there; `saudiarabiaeast.azure.local` here. `.local` is reserved for multicast DNS and can conflict with on-premises name resolution; consider a customer-owned suffix before production (update the name consistently). |
| `apply_approvers` | **Differs, and this guide is safer.** They ship `[]` for the lab, which disables the apply gate. |
| Bootstrap source | **Differs.** They pin a commit one ahead of `v7.3.2`; this guide uses the release tag. |
| Public-IP tags (`FirstPartyUsage`) | They do not use them; here they remain opt-in for MCAPS. |

Follow-ups from the comparison: the `.local` suffix and the empty-approver default are the two items worth acting on. Their mocked-plan test (`terraform test`, 192 resources) and launcher are useful references and are not adopted here.

## 11. Alternative for teams that prefer less manual work

This guide is deliberately file-by-file. If your team does not want to edit and assemble these files manually, use Mohamed Selim's prewired package instead:

**[moselim200/saudi-alz-github-hub-spoke-nva](https://github.com/moselim200/saudi-alz-github-hub-spoke-nva)** (a combined catalogue with the other scenarios is at [moselim200/saudi-alz-scenario-packages](https://github.com/moselim200/saudi-alz-scenario-packages)).

What it does for you:

- Ships the topology, custom library, Saudi DNS overlay, and a patched bootstrap source already wired together (no overlay or topology swapping).
- Provides `Start-CustomerBootstrap.ps1`, which runs offline checks (`-CheckOnly`), rejects unresolved placeholders and invalid subscription IDs, pins ALZ `7.1.5`, sets only the location-validation variable, and calls `Deploy-Accelerator` with every additional path.
- You normally edit two files: `config\inputs.yaml` and `config\platform-landing-zone.tfvars`.
- Includes a Word customer guide, a checklist, and a mocked-plan test.

Typical use: download the repository ZIP into a short path such as `C:\ALZ\HSNVA`, fill `config\inputs.yaml`, install Terraform `1.14.9` and the ALZ module, set the two token variables, run `.\Start-CustomerBootstrap.ps1 -CheckOnly -TerraformPath $tf`, then the same command without `-CheckOnly`.

Know the limits before choosing it:

- Its status is **customer-reported verified**, not independently verified, and it makes no production-readiness claim. It disables VPN, DDoS, Firewall, Resolver, and central monitoring.
- It is one fixed profile. Changes such as enabling the VPN gateway, a different policy-removal set, or a different region split require editing its Terraform, at which point this guide's rationale applies.
- Before bootstrapping, set at least one `apply_approvers` entry and review the repository visibility (public on GitHub Free), outside-contributor policy, hub addressing, and the `.local` suffix noted in section 10. Its launcher requires the PAT placeholders to stay literal and the tokens to come from `TF_VAR_*` variables, and it requires four distinct subscriptions.
- It pins a bootstrap commit one ahead of `v7.3.2`; review that or accept it explicitly.

## References

Recheck all of these before deployment:

- [Scenario 8: hub and spoke with NVA](https://azure.github.io/Azure-Landing-Zones/accelerator/starter-terraform/scenarios/single-region-hub-and-spoke-vnet-with-nva/)
- [GitHub prerequisites and tokens](https://azure.github.io/Azure-Landing-Zones/accelerator/1_prerequisites/github/)
- [Planning](https://azure.github.io/Azure-Landing-Zones/accelerator/0_planning/)
- [Tooling prerequisites](https://azure.github.io/Azure-Landing-Zones/accelerator/1_prerequisites/)
- [Platform subscriptions and permissions](https://azure.github.io/Azure-Landing-Zones/accelerator/1_prerequisites/platform-subscriptions/)
- [Advanced bootstrap commands](https://azure.github.io/Azure-Landing-Zones/accelerator/2_bootstrap/advanced/)
- [Deployment pipeline](https://azure.github.io/Azure-Landing-Zones/accelerator/3_run/)
- [Accelerator troubleshooting](https://azure.github.io/Azure-Landing-Zones/accelerator/troubleshooting/)
- [GitHub bootstrap variables](https://github.com/Azure/accelerator-bootstrap-modules/blob/v7.3.2/alz/github/variables.tf)
- [GitHub workflow templates at v7.3.2](https://github.com/Azure/accelerator-bootstrap-modules/tree/v7.3.2/alz/github/actions/terraform/templates/workflows)
- [AzureRM 4.77 enhanced-validation controls](https://github.com/hashicorp/terraform-provider-azurerm/blob/v4.77.0/internal/features/enhanced_validation.go)
- [Hub-and-spoke source v0.17.2](https://github.com/Azure/terraform-azurerm-avm-ptn-alz-connectivity-hub-and-spoke-vnet/tree/v0.17.2)
- [Private DNS source v0.23.2](https://github.com/Azure/terraform-azurerm-avm-ptn-network-private-link-private-dns-zones/tree/v0.23.2)
- [Colleague's GitHub package](https://github.com/moselim200/saudi-alz-github-hub-spoke-nva)
