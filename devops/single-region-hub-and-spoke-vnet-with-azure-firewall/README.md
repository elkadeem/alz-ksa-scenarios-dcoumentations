# Scenario 6: Saudi hub-and-spoke with Azure Firewall and Azure DevOps

This is a reduced Saudi Arabia East adaptation of [scenario 6](https://azure.github.io/Azure-Landing-Zones/accelerator/starter-terraform/scenarios/single-region-hub-and-spoke-vnet-with-azure-firewall/). It uses Azure Firewall Premium rather than an NVA. It has not been verified by an Azure deployment; offline tests do not establish service availability or traffic flow.

This is the implementation runbook for running the scenario at a customer site. It is standalone: follow the phases in order. Paths are relative to this scenario folder (your [working copy](#get-the-code-and-create-a-working-copy)) unless a command says otherwise. Commands are PowerShell 7.

> [!IMPORTANT]
> Rehearse the whole runbook in a lab tenant before the customer visit. No step that changes Azure or Azure DevOps has been executed end to end for this scenario; only the [offline validation](#offline-validation) has.

## Contents

- [Delivery plan](#delivery-plan)
- [Design and limitations](#design-and-limitations)
- [Phase 1: Collect customer information](#phase-1-collect-customer-information)
- [Phase 2: Prepare the workstation](#phase-2-prepare-the-workstation)
- [Phase 3: Prepare the tenant and Azure DevOps](#phase-3-prepare-the-tenant-and-azure-devops)
- [Phase 4: Configure the platform](#phase-4-configure-the-platform)
- [Phase 5: Validate before touching the tenant](#phase-5-validate-before-touching-the-tenant)
- [Phase 6: Bootstrap](#phase-6-bootstrap)
- [Phase 7: Deploy through the pipeline](#phase-7-deploy-through-the-pipeline)
- [Phase 8: Connect workloads](#phase-8-connect-workloads)
- [Phase 9: Verify and hand over](#phase-9-verify-and-hand-over)
- [Roll back or remove](#roll-back-or-remove)
- [Troubleshooting](#troubleshooting)

## Delivery plan

| Phase | Who must be available | Done when |
| --- | --- | --- |
| 1. Collect information (before the visit) | Customer cloud, network, security and DevOps owners | Every worksheet row has a value and an owner |
| 2. Prepare workstation | Implementer | Tool versions match and the working copy exists |
| 3. Prepare tenant | Global Administrator or existing `Owner`, Azure DevOps administrator | Roles, providers, availability, organization and PATs are confirmed |
| 4. Configure | Implementer, network owner | No `<...>` placeholder remains and address ranges are approved |
| 5. Validate | Implementer | Both local test scripts pass and preflight is signed off |
| 6. Bootstrap | Implementer, approver of the plan | Agents are online and the platform repository exists |
| 7. Deploy | Implementer and a second person as approver | CD pipeline apply succeeds and resources match the expected list |
| 8. Connect workloads | Network and application owners | Test spoke resolves DNS and follows firewall rules |
| 9. Hand over | Customer operations | Acceptance tests pass and state, tokens and access are handed over |

Do not start Phase 6 until Phases 1 to 5 are complete: bootstrap already changes the customer's management group hierarchy.

## Design and limitations

| Component | Tracked setting |
| --- | --- |
| Platform region | `saudiarabiaeast` |
| Policy-assignment managed identities | `uaenorth`; Saudi creation failed in earlier management-group tests |
| Bootstrap | Saudi Arabia East by default, with a custom image-import override; another region is an alternative |
| Firewall | Premium firewall and Premium policy; dedicated firewall and management subnets and public IPs |
| Other networking | Private DNS zones, Private DNS Resolver, VPN gateway and Bastion enabled; ExpressRoute gateway and DDoS plan disabled |
| Management | Management resource bundle and automatic Defender enablement disabled; management groups enabled |
| Versions | ALZ PowerShell `7.1.5`, bootstrap `v7.3.2`, starter `v17.7.0`, Terraform `1.14.9` |

The firewall and management subnet prefixes are `10.0.0.0/26` and `10.0.0.192/26`, within the hub's `10.0.0.0/22`; review all addresses for overlap. Generated user-subnet and firewall route tables use the firewall rather than an NVA IP. No spokes or workload-specific firewall rules are supplied. [Phase 8](#phase-8-connect-workloads) adds firewall rules, peers a spoke, gives the spoke its own route table and verifies traffic.

The DNS resolver uses a dedicated `10.0.0.160/28` subnet and a default inbound endpoint at `10.0.0.164`. With the tracked firewall and private DNS zones enabled, the hub module configures the firewall policy DNS proxy to forward to that endpoint. Spoke DNS settings are not configured automatically: configure and test client DNS, firewall rules and network connectivity before relying on this path. No outbound resolver endpoint or forwarding rules are configured; hybrid or custom-domain forwarding requires additional design. Private DNS zones use the Saudi Backup zone code `sae`; the Corp policy and local DNS module overlay must remain consistent.

### Addressing and traffic

| Purpose | Tracked value |
| --- | --- |
| Regional routing space | `10.0.0.0/16` |
| Hub VNet | `10.0.0.0/22` |
| `AzureFirewallSubnet` | `10.0.0.0/26` |
| `AzureFirewallManagementSubnet` | `10.0.0.192/26` |
| `AzureBastionSubnet` | `10.0.0.64/26` |
| `GatewaySubnet` | `10.0.0.128/27` |
| Delegated resolver subnet / default inbound IP | `10.0.0.160/28` / `10.0.0.164` |

These are defaults, not approved customer ranges. Check them against corporate networks, VPN, bootstrap, existing hubs and future spokes. Change the related `primary_*` replacements together before deploying, and adapt the profile-specific address, route and DNS assertions in both [tests](tests/saudi_profile.tftest.hcl) and [the validation runner](tests/Invoke-StagedValidation.ps1) to the approved values. The generated user-subnet route table sends the default route and regional summary to the firewall private IP; it is not automatically associated with separately created spoke subnets. Azure only allows a route table on subnets in the same subscription and region, so spokes in other subscriptions need their own route table. The firewall subnet has its own generated route table. Review the actual plan and effective routes before associating any spoke subnet.

The firewall policy contains no workload-specific allow rules in this profile. Define and approve the required network and application rules, including DNS traffic, before moving workloads. The resolver subnet must remain dedicated and delegated to `Microsoft.Network/dnsResolvers`. The default firewall DNS configuration uses the inbound endpoint address derived from that subnet; recalculate and verify it if the address changes. Link the intended private zones to the appropriate VNet and verify both private and public resolution from clients.

### Firewall SKU choice

The tracked `primary_firewall_sku_tier` is `Premium`; its replacement supplies both the firewall SKU and firewall policy SKU. To evaluate Standard, set that one replacement to `"Standard"` in [platform-landing-zone.tfvars](config/platform-landing-zone.tfvars). Standard supports DNS proxy and custom DNS, but does not provide Premium TLS inspection, IDPS or full URL-path filtering. Selecting Premium does not turn these features on: the tracked profile configures no IDPS or TLS inspection (see [Turn on Premium inspection](#turn-on-premium-inspection)). Review the [Microsoft SKU comparison](https://learn.microsoft.com/en-us/azure/firewall/features-by-sku), applicable security requirements, regional availability and cost before selecting it.

The scenario's mocked test currently asserts **Premium**, so update the two SKU assertions and their error message in [saudi_profile.tftest.hcl](tests/saudi_profile.tftest.hcl) for a Standard variant; rerun validation. Do not mix the policy and firewall SKUs. For an existing firewall or policy, inspect an authenticated plan and migration guidance, including replacement, downtime and rule compatibility, before approval.

This is not a production-ready baseline. Firewall, Private DNS Resolver, VPN, Bastion, public IPs and other services can incur significant charges. Before deploying, verify Saudi subscription access, Private DNS Resolver and Firewall **Premium** availability, management IP, public-IP and zone support, capacity, provider registration, quotas, inherited policies, RBAC, network topology and cost. The firewall and public IPs use the pinned module's region-derived zone defaults; Bastion and its public IP explicitly use no zones. These settings are not proof that a particular zone configuration is available.

Bootstrap state and agents may contain sensitive infrastructure metadata. The default imports a public agent image from outside Saudi Arabia; UAE North hosts policy identities, and Azure DevOps has its own data location. Obtain data-residency approval, including storage replication and external image sources.

## Phase 1: Collect customer information

Send this worksheet to the customer before the visit. Do not record secrets in it.

| # | Information | Example | Used in |
| --- | --- | --- | --- |
| 1 | Entra tenant ID | GUID | Azure sign-in |
| 2 | Parent management group ID, or tenant root | `contoso-root` or empty | `root_parent_management_group_id` |
| 3 | Management subscription ID (also hosts bootstrap) | GUID | `subscription_ids.management`, `bootstrap_subscription_id` |
| 4 | Connectivity subscription ID | GUID | `subscription_ids.connectivity` |
| 5 | Identity subscription ID | GUID | `subscription_ids.identity` |
| 6 | Security subscription ID, or approval for a three-subscription design | GUID | `subscription_ids.security` |
| 7 | Azure DevOps organization name (connected to the same tenant) | `contoso-cloud` | `azure_devops_organization_name` |
| 8 | Azure DevOps project name, new or existing | `alz-platform` | `azure_devops_project_name` |
| 9 | At least two pipeline approvers (user principal names) | `ops1@contoso.com` | `apply_approvers` |
| 10 | Regional and hub address ranges with no overlap | `10.0.0.0/16`, `10.0.0.0/22` | tfvars `primary_*` |
| 11 | Bootstrap network range with no overlap | `10.250.0.0/24` | `inputs.yaml` |
| 12 | Planned spoke ranges and required spoke-to-spoke flows | `10.0.8.0/24` to `10.0.9.0/24:443` | Firewall rules, routes |
| 13 | Required outbound destinations (FQDNs, ports) | Windows Update, package feeds | Firewall rules |
| 14 | VPN: on-premises device public IP, address ranges, IKE/IPsec requirements, owner of the pre-shared key | `203.0.113.10`, `192.168.0.0/16` | [VPN configuration](#connect-on-premises-over-vpn) |
| 15 | On-premises or custom DNS domains Azure must resolve | `corp.contoso.com` | Extra design; not included |
| 16 | Log Analytics workspace resource ID for firewall logs | Resource ID | [Firewall logs](#collect-firewall-logs) |
| 17 | Firewall SKU decision | Premium or Standard | tfvars |
| 18 | Inherited policies: allowed locations, public-IP tags, required resource tags | Must allow `saudiarabiaeast` and `uaenorth` | Phase 3 |
| 19 | Data-residency approval for image source, state, agents, DevOps data and UAE North identities | Signed approval | Bootstrap option |
| 20 | Workstation restrictions (proxy, device-code sign-in, software installs) | Firewall allow list | Phase 2 |

## Phase 2: Prepare the workstation

### Install the tools

```powershell
winget install --id Microsoft.PowerShell --exact
winget install --id Microsoft.AzureCLI --exact
winget install --id Git.Git --exact
```

Open a new **PowerShell 7** window, then:

```powershell
Install-PSResource -Name ALZ -Version 7.1.5 -TrustRepository
Install-PSResource -Name powershell-yaml -TrustRepository
az extension add --name azure-firewall
az extension add --name dns-resolver

$tfDir = "C:\alz\tools\terraform-1.14.9"
Invoke-WebRequest "https://releases.hashicorp.com/terraform/1.14.9/terraform_1.14.9_windows_amd64.zip" -OutFile "$env:TEMP\terraform-1.14.9.zip"
Expand-Archive "$env:TEMP\terraform-1.14.9.zip" $tfDir -Force
$env:PATH = "$tfDir;$env:PATH"

$PSVersionTable.PSVersion; az version; git --version; terraform version
Get-InstalledPSResource -Name ALZ
```

Expect PowerShell 7.4 or newer, Terraform `1.14.9` and ALZ `7.1.5`. The `PATH` change applies to the current window only; repeat it in new windows.

The workstation needs outbound HTTPS to `github.com`, `objects.githubusercontent.com`, `releases.hashicorp.com`, `registry.terraform.io`, `www.powershellgallery.com`, `login.microsoftonline.com`, `management.azure.com`, `graph.microsoft.com` and `dev.azure.com`. A proxy may require more destinations.

### Get the code and create a working copy

The source repository is **public**. Never enter customer IDs in a clone you can push from. Copy the scenario to a private folder with a short path and do all editing and deployment there:

```powershell
git clone https://github.com/elkadeem/alz-ksa-scenarios-dcoumentations.git C:\alz\source
# Until the scenario is merged into main:
git -C C:\alz\source switch feat/saudi-firewall-scenario-6

$scenario = "C:\alz\contoso"   # one folder per customer
if (Test-Path $scenario) { throw "$scenario already exists; reuse it instead of overwriting." }
Copy-Item "C:\alz\source\devops\single-region-hub-and-spoke-vnet-with-azure-firewall" $scenario -Recurse
git -C C:\alz\source rev-parse HEAD | Set-Content "$scenario\SOURCE_COMMIT.txt"
```

`$scenario` is used by every later command; set it again in each new window. If the customer wants this folder under version control, use a **private** repository and exclude `output/`, `temp/`, state, plans and provider caches.

## Phase 3: Prepare the tenant and Azure DevOps

Also read the upstream [Azure DevOps accelerator prerequisites](https://azure.github.io/Azure-Landing-Zones/accelerator/1_prerequisites/azuredevops/).

### Set the variables used in this phase

```powershell
$tenantId = "<tenant-id>"
$parentMg = "<parent-management-group-id>"   # the tenant ID when using tenant root
$subs = [ordered]@{
  management   = "<management-subscription-id>"
  connectivity = "<connectivity-subscription-id>"
  identity     = "<identity-subscription-id>"
  security     = "<security-subscription-id>"
}
az login --tenant $tenantId
foreach ($id in $subs.Values) {
  az account show --subscription $id --query "{name:name,id:id,state:state,tenant:tenantId}" --output table
}
```

Every subscription must be `Enabled` in the expected tenant. Use dedicated platform subscriptions, preferably empty: new policies apply to anything already in them.

### Grant the implementer access

The person running bootstrap needs `Owner` on the parent management group, which the subscriptions inherit when they already sit under it. Otherwise also grant `Owner` on each subscription. For tenant root, a Global Administrator first enables **Microsoft Entra ID > Properties > Access management for Azure resources**, then assigns the role and turns that switch off.

```powershell
$me = az ad signed-in-user show --query id --output tsv
az role assignment create --assignee-object-id $me --assignee-principal-type User --role Owner `
  --scope "/providers/Microsoft.Management/managementGroups/$parentMg"
foreach ($id in $subs.Values) {
  "--- $id"
  az role assignment list --assignee $me --scope "/subscriptions/$id" --include-inherited --query "[].roleDefinitionName" --output tsv
}
```

Each subscription must list `Owner`. Role changes can take several minutes; sign in again if needed. A role limited by conditions may block the pipeline identity assignments.

### Record the current hierarchy and check for conflicts

```powershell
az account management-group entities list `
  --query "[?type=='/subscriptions'].{Subscription:displayName,Id:name,Parent:parent.id}" --output table |
  Tee-Object "$scenario\original-subscription-placement.txt"

$wanted = "alz","platform","landingzones","corp","online","local","sandbox","security","management","connectivity","identity","decommissioned"
$existing = az account management-group list --query "[].name" --output tsv
$wanted | Where-Object { $_ -in $existing }
```

The last command must return **nothing**. Management group IDs are unique across the tenant. If any already exists, stop: this scenario creates a new hierarchy, and reusing or adopting an existing one needs a separate design. Keep the placement file for rollback.

### Register resource providers

The platform Terraform does not register providers (`resource_provider_registrations = "none"`).
The prepared bootstrap override also omits `Microsoft.CustomProviders` from its registration loop to avoid Azure's `DisallowedProvider` failure; other configured namespaces are unchanged.

```powershell
$namespaces = "Microsoft.Authorization","Microsoft.Management","Microsoft.PolicyInsights","Microsoft.Network",
  "Microsoft.Insights","Microsoft.ManagedIdentity","Microsoft.Storage","Microsoft.ContainerRegistry",
  "Microsoft.ContainerInstance","Microsoft.Compute"
foreach ($id in $subs.Values) {
  foreach ($namespace in $namespaces) { az provider register --namespace $namespace --subscription $id }
}
# Repeat until every line shows Registered.
foreach ($id in $subs.Values) {
  foreach ($namespace in $namespaces) {
    "$id $namespace " + (az provider show --namespace $namespace --subscription $id --query registrationState --output tsv)
  }
}
```

### Check availability and quota in Saudi Arabia East

```powershell
az provider show --subscription $subs.connectivity --namespace Microsoft.Network `
  --query "resourceTypes[?resourceType=='azureFirewalls' || resourceType=='firewallPolicies' || resourceType=='dnsResolvers' || resourceType=='bastionHosts' || resourceType=='virtualNetworkGateways'].{Type:resourceType,SaudiEast:contains(locations,'Saudi Arabia East')}" `
  --output table
az network list-usages --location saudiarabiaeast --subscription $subs.connectivity --output table
```

Every type must show `True`. The platform needs five Standard public IPs (two firewall, two VPN, one Bastion); bootstrap needs one more for NAT in the management subscription. A `True` result does not guarantee the SKU, zones or capacity; confirm Firewall **Premium** and the VPN SKU with Azure support if in doubt.

### Prepare Azure DevOps

1. Create or choose an organization connected to the customer tenant (**Organization settings > Microsoft Entra**).
2. Under **Organization settings > Parallel jobs**, confirm at least one self-hosted parallel job.
3. Under **Organization settings > Users**, add every approver with at least Basic access. Bootstrap silently leaves out approvers it cannot find, so after Phase 6 open **Project settings > Permissions > `alz-mgmt-approvers` > Members** and confirm each one is listed.
4. Plan for **two or more approvers**. With two or more, the person who starts a run cannot approve it and pull requests need a reviewer other than the author. With one, that person can approve their own run and no reviewer policy is created.
5. Create the two PATs below.

### Permissions and PATs

- The bootstrap identity needs the management-group and subscription permissions described above. Activate time-limited PIM roles where applicable.
- Confirm rights to create or manage the Azure DevOps project, repositories, pipelines, service connections, environments and organization-level agent pool. Confirm self-hosted parallel-job entitlement: registering agents alone does not provide pipeline concurrency.
- Allow the chosen bootstrap region, Saudi Arabia East platform resources and UAE North policy-assignment identities in inherited location policies, or obtain approved scope-specific exceptions. Verify provider registration and access in each relevant subscription using the intended identities.
- Create two organization-scoped Azure DevOps PATs under **User settings > Personal access tokens**. Confirm the current accelerator prerequisites before granting these scopes:

| Bootstrap administration PAT | Permission |
| --- | --- |
| Agent Pools | Read & manage |
| Build | Read & execute |
| Code | Full |
| Environment | Read & manage |
| Graph | Read & manage |
| Pipeline Resources | Use & manage |
| Project and Team | Read, write & manage |
| Service Connections | Read, query & manage |
| Variable Groups | Read, create & manage |

The separate agent-registration PAT needs **Agent Pools > Read & manage**. Use short lifetimes and plan renewal and agent recreation. Keep both PAT entries in YAML commented out; supply the values via the environment variables in the bootstrap commands below. Never print or commit PATs. State and generated artifacts can still contain sensitive metadata and require protected storage.

### Bootstrap options

| Option | Bootstrap region | Image and module | When to use |
| --- | --- | --- | --- |
| A: default public image | `saudiarabiaeast` | Custom `v7.3.2` override imports the digest-pinned public image into Saudi ACR | Saudi bootstrap is required and the external image source is approved |
| B: your public image | `saudiarabiaeast` | Same override, using your compatible public registry image | You manage the image or do not want the default package |
| C: upstream bootstrap | Another region where ACR Tasks and ACI work, for example `uaenorth` | Unmodified `v7.3.2` bootstrap builds the image using ACR Tasks | ACR import in Saudi is unavailable or cross-region bootstrap is preferred |

For A/B, verify Saudi ACR Premium, private networking, trusted-service image import, ACI capacity, registry access, NAT/egress and DNS. The bootstrap caller needs permission to import to the destination registry. The registry source must allow anonymous pulls and be reachable by the ACR service; private source credentials are not supported by this overlay. The default [inputs.yaml](config/inputs.yaml) pins the public `ghcr.io/elkadeem/azdo-agent-aci:57a937f-lf` image by digest, with destination tag `57a937f-lf`. It is based on upstream commit `57a937f`, with a Dockerfile step that normalizes `start.sh` to LF. Verify that the package remains public and the digest is correct. The image must support the upstream Azure DevOps ACI agent contract, including `AZP_URL`, `AZP_POOL`, `AZP_AGENT_NAME` and `AZP_TOKEN`. Existing deployments using the old digest need a reviewed bootstrap plan to import the new image and recreate the agents; editing this file alone does not update running containers.

For B, set `agent_image_source_registry_uri` to the registry **host only**, `agent_image_source_image` to the repository plus immutable digest or tag **without the host**, and `agent_container_image_tag` to a version-specific destination tag. For C, set `bootstrap_location` to the selected region, remove the two `agent_image_source_*` values and omit the override; set `agent_container_image_tag` to `57a937f` or remove it because it is then the upstream image-build Git ref, not the `57a937f-lf` package tag. Never enable public networking merely to work around an import or task failure.

Residency review must cover the image source, Azure DevOps organization data location, bootstrap state/agents/registry, storage replication and UAE North policy identities. Option C also puts the bootstrap resources outside Saudi Arabia. Availability remains subscription-specific; neither the published image nor the mocked tests establish that a live import, agent registration or Azure service deployment works.

## Phase 4: Configure the platform

### Complete the inputs

1. Edit [inputs.yaml](config/inputs.yaml) in your working copy: fill in subscription IDs, organization, project and approvers; select the bootstrap subscription and parent management group deliberately. Empty bootstrap subscription means the current Azure CLI subscription; an empty parent selects the tenant root.
2. Review [platform-landing-zone.tfvars](config/platform-landing-zone.tfvars), subscription placement, address ranges, policy exceptions and enabled resources. Security placement is enabled: supply its subscription ID or remove its entire placement block for a deliberate three-subscription design.
3. Keep the complete [library](config/lib), [module overlays](config/modules), and [networking overlay](config/main.connectivity.hub.and.spoke.virtual.network.tf) together. The hub overlay selects a local patched Private DNS module; the starter short name and Corp policy map alone do not repair that module's region metadata.
4. Configure the inputs for the selected bootstrap option A, B or C described above.

The customer-specific lines of a completed file look like this (all other lines stay as tracked):

```yaml
root_parent_management_group_id: "contoso-root"
subscription_ids:
  management: "11111111-1111-1111-1111-111111111111"
  identity: "22222222-2222-2222-2222-222222222222"
  connectivity: "33333333-3333-3333-3333-333333333333"
  security: "44444444-4444-4444-4444-444444444444"
bootstrap_subscription_id: "11111111-1111-1111-1111-111111111111"
azure_devops_organization_name: "contoso-cloud"
azure_devops_project_name: "alz-platform"
apply_approvers: ["ops1@contoso.com", "ops2@contoso.com"]
```

Add the four bootstrap network lines shown after the table. Then confirm no placeholder remains; this must return nothing:

```powershell
Select-String -Path "$scenario\config\inputs.yaml" -Pattern '<[a-z][a-z-]*>' | Where-Object Line -notmatch '^\s*#'
```

| Input | Action |
| --- | --- |
| `root_parent_management_group_id` | Set an existing management-group ID, or leave empty only if tenant root is intended. |
| `subscription_ids` | Enter management, connectivity, identity and security IDs consistent with the placement blocks. |
| `bootstrap_subscription_id` | Set the approved bootstrap subscription explicitly rather than relying on the CLI default. |
| `service_name`, `environment_name`, `postfix_number` | Review names before the first deployment; preserve existing values when resuming an existing bootstrap. |
| `use_self_hosted_agents`, `use_private_networking` | Keep `true` for the tracked private backend and agent design. |
| `azure_devops_organization_name`, `azure_devops_project_name`, `apply_approvers` | Enter the organization name, project name and approved user principal names. |
| PAT YAML entries | Keep commented; use the two environment variables shown below. |
| Version and module settings | Keep the pinned versions and `terraform`, `alz_azuredevops`, `platform_landing_zone` module names. |

For an existing project, evaluate `azure_devops_create_project: false` after checking permissions and name conflicts. Do not regenerate this already-tracked scenario with `New-AcceleratorFolderStructure`; generation is for a new empty destination and can overwrite customizations.

For private bootstrap networking, choose nonoverlapping ranges and configure the bootstrap network explicitly; the following is an example, not a preconfigured or approved layout:

```yaml
virtual_network_address_space: "10.250.0.0/24"
virtual_network_subnet_address_prefix_container_instances: "10.250.0.0/26"
virtual_network_subnet_address_prefix_private_endpoints: "10.250.0.64/26"
allow_storage_access_from_my_ip: false
```

This example leaves `10.250.0.128/25` unallocated. Private networking is not air-gapped: agents need approved outbound HTTPS to Azure DevOps, Entra ID, ARM and dependency sources, and private DNS/routing to the backend and registry. Private workstation access still needs approved routing and DNS. For existing bootstrap resources, review the actual network and plan before changing ranges.

### Change address ranges and firewall SKU

In [platform-landing-zone.tfvars](config/platform-landing-zone.tfvars), change only the values under `custom_replacements.names`; every resource reads them from there. Every subnet prefix must sit inside `primary_hub_virtual_network_address_space`, which sits inside `primary_hub_address_space`. Azure requires at least `/26` for both firewall subnets and Bastion. The resolver inbound IP is the fifth address of its subnet (`.160/28` gives `.164`).

### Configuration checklist

The tracked [platform-landing-zone.tfvars](config/platform-landing-zone.tfvars) is an accelerator input, not a complete Terraform root. Preserve the `$${...}` replacement tokens and merge edits into existing maps rather than duplicating blocks.

| Setting | Tracked behavior |
| --- | --- |
| `starter_locations`, `starter_locations_short` | Saudi Arabia East and `sae` |
| `management_groups_enabled`, `architecture_name` | Enabled, using `alz_custom` and the complete library |
| `management_group_settings.location` | `uaenorth` for policy-assignment identities; policy-created regional resources still use Saudi Arabia East |
| `management_resources_enabled` | `false`; workspace, AMA identity and management DCR bundle are not deployed |
| Firewall / firewall policy | Enabled, Premium, with management IP and dedicated subnets |
| Private DNS zones / auto-registration / resolver | Enabled; resolver has the default inbound endpoint |
| VPN / Bastion | Enabled; Bastion and its public IP have explicit empty zone sets |
| ExpressRoute gateway / DDoS plan | Disabled |
| Security subscription placement | Enabled; provide its ID or deliberately remove the complete placement block |

The custom [Corp policy override](config/lib/archetype_definitions/corp_custom.alz_archetype_override.yaml) keeps `Deploy-Private-DNS-Zones`. The `corp` policy modification in the tfvars sets `dnzZoneRegionShortNames.saudiarabiaeast = "sae"`; it replaces the default region map, so extend it if other DNS regions are added. Keep `private_dns_zone_region` as the **full** region name and the `corp` key aligned with the architecture. This and the local module patch both produce `privatelink.sae.backup.windowsazure.com`.

### Library and reduced protection

The [library](config/lib) is required. Its tracked removal lists are deliberate, active overrides, not comments to remove casually:

| File | Removed assignments and purpose |
| --- | --- |
| [root_custom](config/lib/archetype_definitions/root_custom.alz_archetype_override.yaml) | `Deploy-AzActivity-Log`, `Deploy-Diag-LogsCat`, `Deploy-MDFC-Config-H224`, `Deploy-MDFC-OssDb`, `Deploy-MDFC-SqlAtp`, `Deploy-MDEndpoints`, `Deploy-MDEndpointsAMA`: workspace/Defender-dependent deployments |
| [platform_custom](config/lib/archetype_definitions/platform_custom.alz_archetype_override.yaml) | `DenyAction-DeleteUAMIAMA`, `Deploy-MDFC-DefSQL-AMA`, VM/VMSS/Arc/Hybrid monitoring and change-tracking deployments: disabled AMA/monitoring dependencies |
| [landing_zones_custom](config/lib/archetype_definitions/landing_zones_custom.alz_archetype_override.yaml) | SQL auditing/threat, AMA monitoring/change tracking and `Enable-DDoS-VNET`: disabled workspace/Defender/DDoS dependencies |
| [connectivity_custom](config/lib/archetype_definitions/connectivity_custom.alz_archetype_override.yaml) | `Enable-DDoS-VNET`: avoids attaching VNets to a disabled plan |

The tfvars also retains disabled Defender guardrail parameter values at both `platform` and `landingzones` scopes; the SQL initiative override uses lowercase `"disabled"` while its parameter uses `"Disabled"`. The main `Deploy-MDFC-Config-H224` modification and disabled-resource IDs are retained as comments. Keep the remaining architecture and archetype files intact.

This reduced profile does not provide centralized Log Analytics, AMA monitoring/change tracking or automatic Defender enablement. Obtain approved alternatives and review the full policy implications before production. Existing resources, Defender plans, agents, diagnostic settings and charges are not automatically removed by excluding an assignment. Re-enabling management, Defender or DDoS requires coordinated resource, policy default and library changes; for DDoS specifically, enable the plan and its ID and reconcile `Enable-DDoS-VNET` at **both** connectivity and landing-zones scopes. Review the resulting plan and policy effects rather than changing a single flag.

For subscriptions whose applied MCAPS policies require `FirstPartyUsage = "/Unprivileged"`, review the commented `ip_tags` settings on both VPN public IPs and the Bastion public IP in the tfvars. Apply only where the actual policy requires it, and independently check firewall public-IP requirements. Preserve both Bastion `zones = []` settings; inspect potential replacement/access impact before applying to an existing deployment.

### Local module overlay

The [networking overlay](config/main.connectivity.hub.and.spoke.virtual.network.tf) selects `./modules/hub-and-spoke-vnet`; that module selects the sibling [private DNS module](config/modules/private-link-private-dns-zones). Both local module calls omit `version`. The DNS module supplies `sae` for Saudi Arabia East where the pinned upstream metadata lacks the Backup DNS geo code. Preserve the full module trees, nested modules, licenses, and the starter's existing `modules\config-templating`. All three additional paths—`lib`, `modules`, and the networking file—must be passed to bootstrap; adjacent files are not included automatically.

If a generated platform repository already exists without the overlay, do not assume rerunning bootstrap republishes it. Compare its versions and existing customizations, preserve state, then deliver the complete reviewed variables, library, local modules and networking source change to its actual branch through normal review. Reinitialize and inspect the plan; do not edit `.terraform` or assume that a source change alone requires or avoids state migration.

## Phase 5: Validate before touching the tenant

### Offline validation

The checks download the pinned public starter, bootstrap, modules and providers if not cached, but do not authenticate to Azure or deploy resources. Run them against your edited working copy:

```powershell
$terraform = "C:\alz\tools\terraform-1.14.9\terraform.exe"
& "$scenario\tests\Invoke-StagedValidation.ps1" -TerraformPath $terraform
& "$scenario\tests\bootstrap\Invoke-BootstrapValidation.ps1" -TerraformPath $terraform
```

Both scripts must end with a `PASS:` line. A failure after you changed addresses or SKU usually means the [test assertions](tests/saudi_profile.tftest.hcl) still expect the tracked defaults.

The first overlays the scenario on the pinned starter and runs Terraform formatting, initialization without a backend, validation and mocked tests. The second checks bootstrap preparation, dependencies and mocked image-import lifecycle. These tests are not an authenticated plan and cannot validate Azure policies, permissions, quotas, regional availability, agent startup, DNS or packet forwarding.

On Windows, if Git reports `Filename too long`, enable Git long paths for the test process or use a shorter checkout path. For example, in a fresh PowerShell session without existing `GIT_CONFIG_*` overrides, set `$env:GIT_CONFIG_COUNT = "1"`, `$env:GIT_CONFIG_KEY_0 = "core.longpaths"`, and `$env:GIT_CONFIG_VALUE_0 = "true"` before running the checks; remove those environment variables afterward. This does not change global Git settings.

The staged runner checks the generated firewall policy, DNS resolver and inbound endpoint, DNS proxy target, route wiring and other profile assertions using mocked providers. The bootstrap test checks preparation safeguards, import dependencies and mocked image updates. For a known clean pinned starter checkout, pass `-StarterRepositoryPath "<checkout-path>"`; for inspection, `-KeepStage` retains temporary files that must be protected and cleaned up.

### Preflight

Before any bootstrap, complete the Phase 3 checks with the actual deployment identity, confirm `az account show` returns the intended tenant and bootstrap subscription, and sign off this list. Region visibility alone does not establish service, SKU, zone, quota or capacity availability.

- [ ] Tenant, parent, subscription placement and bootstrap subscription are correct.
- [ ] The customer approved moving the four subscriptions under `alz`, and no management group ID conflicts exist.
- [ ] Implementer roles, provider registrations and quota checks are complete.
- [ ] PAT scopes, lifetimes, pool access, self-hosted parallel jobs and approvers are ready.
- [ ] Bootstrap option, private networking, image source/digest, network ranges, outbound access and residency are approved.
- [ ] Firewall SKU, firewall policy, resolver subnet, DNS design, routes, rules, zone settings, quotas and costs are reviewed.
- [ ] Saudi DNS code, Corp policy map, local modules, custom library and disabled-service policy dependencies are consistent.
- [ ] Monitoring, Defender, DDoS and access alternatives are approved; no tenant-specific values or secrets will be committed.
- [ ] Any existing bootstrap and platform state is backed up and the active cache/backend is understood before changing source or location.

## Phase 6: Bootstrap

The following commands provision Azure and Azure DevOps resources and incur costs. Use only after approval and preflight; local validation is not authorization to deploy.

### What bootstrap changes immediately

- Creates the `alz` management group (**Azure Landing Zones**) under the parent and **moves all four platform subscriptions into it**, before any pipeline runs. They then inherit that group's access and policy.
- Creates the plan and apply managed identities, and grants them `Reader` and `Owner` on `alz`.
- Creates the bootstrap resources in the bootstrap subscription.
- Creates the Azure DevOps project (unless disabled), repositories, pipelines, agent pool, environments and service connections.

With the tracked names and postfix `1`:

| Item | Name |
| --- | --- |
| Resource groups | `rg-alz-mgmt-{state,identity,agents,network}-saudiarabiaeast-001` |
| Container instances (agents) | `aci-alz-mgmt-saudiarabiaeast-001`, `-002` (`agent-alz-mgmt-001`, `-002`) |
| Storage account / registry | `stoalzmgmsau001<random>` / `acralzmgmtsau001<random>` |
| Managed identities | `id-alz-mgmt-saudiarabiaeast-plan-001`, `-apply-001` |
| Repositories | `alz-mgmt` (platform code), `alz-mgmt-templates` (pipeline templates) |
| Agent pool / variable group | `alz-mgmt` / `alz-mgmt` |
| Environments / service connections | `alz-mgmt-plan`, `alz-mgmt-apply` / `sc-alz-mgmt-plan`, `sc-alz-mgmt-apply` |
| Pipelines | `01 Azure Landing Zones Continuous Integration`, `02 Azure Landing Zones Continuous Delivery` |

### Run the bootstrap

```powershell
Set-Location $scenario
az login --tenant "<tenant-id>"
az account set --subscription "<bootstrap-subscription-id>"
Import-Module ALZ -RequiredVersion 7.1.5
$env:TF_VAR_azure_devops_personal_access_token = Read-Host "Bootstrap PAT" -MaskInput
$env:TF_VAR_azure_devops_agents_personal_access_token = Read-Host "Agent PAT" -MaskInput
```

For the default Saudi bootstrap, prepare the override once into a new empty directory:

```powershell
$bootstrapOverride = & "$scenario\Prepare-BootstrapOverride.ps1"
```

The script checks out bootstrap `v7.3.2` at its pinned commit, preserves the upstream structure and applies [config/bootstrap](config/bootstrap). It refuses a nonempty destination and deployment output. For a clean checkout at the pinned commit, pass `-BootstrapRepositoryPath "<checkout-path>"`; for a new staging location, pass `-DestinationPath "<empty-path>"`. Reuse an unchanged prepared directory rather than overwriting it. Option C does not use this script or an override.

For an existing or failed bootstrap, back up output, state/backups, lock files, inputs and metadata securely **before** switching. ALZ `7.1.5` uses an `output\bootstrap\local` cache for an override; it does not automatically migrate state from a versioned cache or refresh a pre-existing local cache. Reconcile the active backend/cache and use a reviewed state-recovery procedure before changing it. A bootstrap-region change can alter names and replace resources; do not treat it as an in-place migration.

For either bootstrap approach, first unset `ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS` and `ARM_PROVIDER_ENHANCED_VALIDATION_RESOURCES` if set. The following temporary bootstrap setting disables enhanced provider and location validation; Azure still enforces its own checks:

```powershell
$env:ARM_PROVIDER_ENHANCED_VALIDATION = "false"
```

> [!CAUTION]
> `Deploy-Accelerator` shows a Terraform plan and then asks **Confirm Terraform plan**. The default answer is **Yes**, so pressing Enter applies it. Read the plan, then answer deliberately. If the apply fails, ALZ retries it up to five times with `-auto-approve`; stop it with Ctrl+C only if the error is clearly not transient, and keep the state.

`-skip_alz_module_version_requirements_check` is required once a newer ALZ module is published, because ALZ otherwise refuses to run the pinned `7.1.5`.

Run **one** of the commands below. Default Saudi image import:

```powershell
Deploy-Accelerator `
  -skip_alz_module_version_requirements_check `
  -bootstrapModuleOverrideFolderPath $bootstrapOverride `
  -inputs "$scenario\config\inputs.yaml", "$scenario\config\platform-landing-zone.tfvars" `
  -starterAdditionalFiles "$scenario\config\lib", "$scenario\config\modules", "$scenario\config\main.connectivity.hub.and.spoke.virtual.network.tf" `
  -output "$scenario\output"
```

Alternative unmodified bootstrap in another supported region:

```powershell
Deploy-Accelerator `
  -skip_alz_module_version_requirements_check `
  -inputs "$scenario\config\inputs.yaml", "$scenario\config\platform-landing-zone.tfvars" `
  -starterAdditionalFiles "$scenario\config\lib", "$scenario\config\modules", "$scenario\config\main.connectivity.hub.and.spoke.virtual.network.tf" `
  -output "$scenario\output"
```

The bootstrap Terraform state is a **local file** under `$scenario\output`. Back up that folder to approved, encrypted storage as soon as the run finishes; without it the bootstrap cannot be changed or removed cleanly. Do not apply against empty state or delete resources to force a retry.

### Verify the bootstrap

```powershell
$bootstrapSub = "<bootstrap-subscription-id>"
az group list --subscription $bootstrapSub --query "[?starts_with(name,'rg-alz-mgmt-')].name" --output tsv
foreach ($n in "001","002") {
  az container show --subscription $bootstrapSub --resource-group "rg-alz-mgmt-agents-saudiarabiaeast-001" `
    --name "aci-alz-mgmt-saudiarabiaeast-$n" --query "{name:name,state:instanceView.state,image:containers[0].image}" --output table
}
az storage account list --subscription $bootstrapSub --resource-group "rg-alz-mgmt-state-saudiarabiaeast-001" `
  --query "[].{name:name,publicNetworkAccess:publicNetworkAccess}" --output table
az account management-group show --name alz --expand --query "children[].name" --output tsv
```

Expect four resource groups, both agents `Running`, storage public access `Disabled` and the four subscription IDs under `alz` (option C uses the chosen region in the resource names). In Azure DevOps, **Organization settings > Agent pools > alz-mgmt > Agents** must show both agents **Online**.

For A/B, check that the plan uses the intended image-import action, not an ACR build task, and that both ACI groups reference the destination Saudi ACR and register in the expected pool. Inspect private endpoint approval, DNS links, registry pull permissions, egress and agent logs if registration fails. For C, expect the upstream ACR build task and confirm it can reach its source. For any failure, correct the specific issue and retry using the same reviewed configuration and preserved state.

When updating an imported image, change the source digest **and** use a new `agent_container_image_tag`; then review the ACI changes. Import is an action, not continuous image-existence monitoring. If the destination image is deleted out of band, review a bootstrap-root plan with `-replace='module.azure.azapi_resource_action.agent_image_import[0]'` and apply only after approval from the same initialized cache/state. Replacing the registry also triggers reimport; do not run this replacement against the platform root.

After bootstrap, remove `ARM_PROVIDER_ENHANCED_VALIDATION` from the local session. For a confirmed AzureRM location-metadata limitation, configure `ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS=false` in each affected generated pipeline job or its variable group, when supported by the locked provider; never combine it with the legacy global setting. This does not bypass Azure-side validation. Review the exact platform repository branch and confirm the library, two module overlays, networking file and tfvars are present before running its CI and CD pipelines.

For AzureRM 4.77+ the location-only setting can be added to the generated CI/CD variable group or to **every** affected Terraform task environment:

```yaml
env:
  ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS: "false"
```

For an older provider that lacks the location-specific setting, use the broader `ARM_PROVIDER_ENHANCED_VALIDATION=false` only with explicit approval. It also disables resource-provider enhanced validation. Never combine it with either location-specific or resource-specific setting; neither option bypasses Azure Policy, RBAC, quota or Azure-side validation. Remove the exception when the locked provider supports the region without it.

## Phase 7: Deploy through the pipeline

### Check the generated project and run the pipelines

1. In Azure DevOps, confirm both agents are online, service connections use the intended identities/subscriptions, the agent pool is authorized and apply approvers are correct.
2. Inspect the exact platform repository branch and commit used by CI/CD. Confirm `config-templating`, the complete library, both local module trees, networking source, Saudi DNS lookup and generated `platform-landing-zone.auto.tfvars`. Confirm both local module source calls omit `version`.
3. Check the `corp` Saudi DNS map, enabled resolver and firewall settings, policy-identity region, subscription placement, Bastion zones and lowercase SQL override. Deliver missing files through the platform repository's normal review process.
4. In a generated platform checkout, `terraform fmt -check -recursive`, `terraform init -backend=false -input=false` and `terraform validate` can check the local configuration without an authenticated backend. Preserve its provider lock file; do not use `-upgrade` as a workaround for this version-specific overlay. The real delivery pipeline must initialize the actual backend and produce a reviewed plan.
5. Open **Pipelines > 01 Azure Landing Zones Continuous Integration > Run pipeline** on `main`. It must succeed before continuing. If Azure DevOps asks to **Permit** access to a resource, permit only the ones listed in the table in Phase 6.
6. Open **02 Azure Landing Zones Continuous Delivery > Run pipeline**. Keep **Terraform Action** `apply` (never `destroy` here) and **Terraform CLI Version** `1.14.9`.
7. In the **Plan** stage, open the step **Show the Plan for Review** and check it against [Plan acceptance](#plan-acceptance).
8. The **Apply** stage waits for approval. A second approver selects **Review > Approve**. Apply uses the saved plan from that run; VPN gateway creation is usually the longest step.
9. If apply fails, fix the cause and start a **new** run so a new plan is produced. Do not rerun only the apply stage with an old plan.

A merge to `main` starts the CD pipeline automatically. Make later changes on a branch, open a pull request (CI validates it), squash-merge, then review and approve the CD run.

Review the authenticated plan for intended subscriptions, region and policy placement, firewall and policy SKU, resolver endpoint, subnets, routes, public IPs and unexpected replacements before authorizing an apply. Enabling the resolver also changes the firewall policy DNS configuration; review the impact on existing DNS clients before applying. After deployment verify policy compliance, private DNS links, resolver and firewall DNS forwarding, firewall rules and diagnostics, spoke routing and real traffic; establish approved monitoring and security controls for the disabled baseline services.

### Plan acceptance

- The firewall and firewall policy have the selected matching SKU; the expected firewall/management subnets and public IPs are present. Review any zone, SKU, address, replacement or downtime changes.
- The resolver and its inbound endpoint use Saudi Arabia East and the intended dedicated subnet/IP. The firewall policy DNS proxy targets the endpoint; no unintended outbound endpoint or forwarding rules are created.
- The Saudi Backup DNS zone is `privatelink.sae.backup.windowsazure.com`; Corp policy, VNet links and auto-registration zone `saudiarabiaeast.azure.local` agree.
- The generated user-subnet and firewall routes use the intended next hops. Planned spoke associations, DNS settings and firewall rules match the approved traffic design; the profile alone does not deploy spokes or workload rules.
- Bastion/public-IP zone settings and any required subscription-specific IP tags are correct; VPN and ExpressRoute settings match the approved design.
- UAE North policy-identity location, Saudi platform location, subscription placement and enabled/disabled services match the approved profile. Investigate unexpected deletes, replacements, role changes or policy removals before approval.

Only an authorized approver should approve an acceptable plan. Offline tests and a successful bootstrap do not authorize a platform apply.

Clear PAT environment variables after use and revoke or rotate the tokens according to policy:

```powershell
Remove-Item Env:\TF_VAR_azure_devops_personal_access_token
Remove-Item Env:\TF_VAR_azure_devops_agents_personal_access_token
```

Never commit credentials, generated output, provider caches, plans or state.

### Expected platform resources

| Resource group (connectivity subscription) | Resources |
| --- | --- |
| `rg-hub-saudiarabiaeast` | `vnet-hub-…`, `fw-hub-…`, `fwp-hub-…`, `pip-fw-hub-…`, `pip-fw-hub-mgmt-…`, `rt-hub-fw-…`, `rt-hub-std-…`, `vgw-hub-vpn-…` with two public IPs, `pdr-hub-dns-…`, `bas-hub-…` with its public IP (`…` = `saudiarabiaeast`) |
| `rg-hub-dns-saudiarabiaeast` | Private Link DNS zones and `saudiarabiaeast.azure.local` |

```powershell
$hub = "rg-hub-saudiarabiaeast"
az account set --subscription "<connectivity-subscription-id>"
az network firewall show -g $hub -n fw-hub-saudiarabiaeast --query "{state:provisioningState,tier:sku.tier,privateIp:ipConfigurations[0].privateIPAddress}" --output table
az network firewall policy show -g $hub -n fwp-hub-saudiarabiaeast --query "{tier:sku.tier,dnsProxy:dnsSettings.enableProxy,dnsServers:dnsSettings.servers}" --output json
az dns-resolver inbound-endpoint list --dns-resolver-name pdr-hub-dns-saudiarabiaeast -g $hub --query "[].{name:name,ip:ipConfigurations[0].privateIpAddress,state:provisioningState}" --output table
az network vnet-gateway show -g $hub -n vgw-hub-vpn-saudiarabiaeast --query "{state:provisioningState,sku:sku.name,activeActive:activeActive}" --output table
az network private-dns zone list -g rg-hub-dns-saudiarabiaeast --query "length(@)"
az account management-group show --name connectivity --expand --query "children[].name" --output tsv
```

Expect `Succeeded`, the chosen tier, DNS proxy `true` pointing to `10.0.0.164`, and the connectivity subscription under the `connectivity` management group.

## Phase 8: Connect workloads

The hub alone carries no traffic: the firewall policy has no rules, so the firewall denies traffic sent through it by default. The examples below use spoke `10.0.8.0/24`; replace it with approved ranges. The Terraform and tfvars examples pass `terraform validate` or a mocked plan against the pinned starter, but none has been applied to Azure.

### Add firewall rules

In a branch of the `alz-mgmt` repository, create `main.firewall-rules.tf` in the root folder, next to the other `main.*.tf` files:

```hcl
resource "azurerm_firewall_policy_rule_collection_group" "workloads" {
  provider = azurerm.connectivity

  name               = "rcg-workloads"
  firewall_policy_id = module.hub_and_spoke_vnet[0].firewall_policies["primary"].id
  priority           = 500

  application_rule_collection {
    name     = "allow-web"
    priority = 500
    action   = "Allow"

    rule {
      name              = "allow-microsoft"
      source_addresses  = ["10.0.8.0/24"]
      destination_fqdns = ["www.microsoft.com"]
      protocols {
        type = "Https"
        port = 443
      }
    }
  }

  network_rule_collection {
    name     = "allow-spoke-to-spoke"
    priority = 600
    action   = "Allow"

    rule {
      name                  = "web-to-app"
      source_addresses      = ["10.0.8.0/24"]
      destination_addresses = ["10.0.9.0/24"]
      destination_ports     = ["443"]
      protocols             = ["TCP"]
    }
  }
}
```

Open a pull request, merge and approve the CD run as in Phase 7. Manage all rules this way; portal edits are overwritten or cause drift.

### Onboard a test spoke

Use a landing zone subscription, moved under the `corp` or `online` management group, with `Microsoft.Network` and `Microsoft.Compute` registered. This CLI spoke is for acceptance testing; build production spokes with the customer's IaC or subscription vending.

```powershell
$hubSub = "<connectivity-subscription-id>"
$spokeSub = "<landing-zone-subscription-id>"
$hub = "rg-hub-saudiarabiaeast"
$rg = "rg-spoke-test-saudiarabiaeast"
$fwIp = az network firewall show --subscription $hubSub -g $hub -n fw-hub-saudiarabiaeast --query "ipConfigurations[0].privateIPAddress" --output tsv
$hubVnetId = az network vnet show --subscription $hubSub -g $hub -n vnet-hub-saudiarabiaeast --query id --output tsv

az account set --subscription $spokeSub
az group create -n $rg -l saudiarabiaeast
az network nsg create -g $rg -n nsg-spoke-test -l saudiarabiaeast
az network route-table create -g $rg -n rt-spoke-test -l saudiarabiaeast --disable-bgp-route-propagation true
az network route-table route create -g $rg --route-table-name rt-spoke-test -n default-to-firewall `
  --address-prefix 0.0.0.0/0 --next-hop-type VirtualAppliance --next-hop-ip-address $fwIp
az network vnet create -g $rg -n vnet-spoke-test -l saudiarabiaeast --address-prefixes 10.0.8.0/24 --dns-servers $fwIp
az network vnet subnet create -g $rg --vnet-name vnet-spoke-test -n snet-test --address-prefixes 10.0.8.0/26 `
  --network-security-group nsg-spoke-test --route-table rt-spoke-test
$spokeVnetId = az network vnet show -g $rg -n vnet-spoke-test --query id --output tsv

az network vnet peering create --subscription $hubSub -g $hub --vnet-name vnet-hub-saudiarabiaeast -n hub-to-spoke-test `
  --remote-vnet $spokeVnetId --allow-vnet-access --allow-forwarded-traffic --allow-gateway-transit
az network vnet peering create -g $rg --vnet-name vnet-spoke-test -n spoke-test-to-hub `
  --remote-vnet $hubVnetId --allow-vnet-access --allow-forwarded-traffic --use-remote-gateways
az network vnet peering list -g $rg --vnet-name vnet-spoke-test --query "[].{name:name,state:peeringState}" --output table
```

The peering must show `Connected`. `--use-remote-gateways` requires the hub VPN gateway to be provisioned.

### Test DNS and egress

```powershell
az network private-dns record-set a add-record --subscription $hubSub -g rg-hub-dns-saudiarabiaeast `
  -z saudiarabiaeast.azure.local -n fwtest -a 10.0.8.4
az network nic create -g $rg -n nic-test --vnet-name vnet-spoke-test --subnet snet-test
az vm create -g $rg -n vm-test -l saudiarabiaeast --image Ubuntu2404 --size Standard_B2s `
  --nics nic-test --admin-username azureuser --generate-ssh-keys
az vm run-command invoke -g $rg -n vm-test --command-id RunShellScript --query "value[0].message" --output tsv `
  --scripts "nslookup fwtest.saudiarabiaeast.azure.local; curl -sSI --max-time 20 https://www.microsoft.com | head -n 1; curl -sSI --max-time 20 https://example.org || echo BLOCKED"
az network nic show-effective-route-table -g $rg -n nic-test --output table
```

| Check | Pass |
| --- | --- |
| Private name | `fwtest` resolves to `10.0.8.4` (spoke → firewall proxy → resolver → private zone) |
| Allowed site | The first `curl` prints an `HTTP/...` status line |
| Unlisted site | The second `curl` fails and prints `BLOCKED` |
| Effective routes | `0.0.0.0/0` next hop is the firewall IP |

VM size availability and policy can differ; choose an approved size if `Standard_B2s` is refused. Remove the test afterwards:

```powershell
az group delete -n $rg --subscription $spokeSub --yes
az network vnet peering delete --subscription $hubSub -g $hub --vnet-name vnet-hub-saudiarabiaeast -n hub-to-spoke-test
az network private-dns record-set a delete --subscription $hubSub -g rg-hub-dns-saudiarabiaeast -z saudiarabiaeast.azure.local -n fwtest --yes
```

### Connect on-premises over VPN

The profile creates the gateway only, with no connection. In `platform-landing-zone.auto.tfvars` in `alz-mgmt`, add `local_network_gateways` inside the existing `virtual_network_gateways.vpn` block:

```hcl
      vpn = {
        name = "$${primary_virtual_network_gateway_vpn_name}"
        local_network_gateways = {
          onprem = {
            name            = "lgw-onprem-$${starter_location_01}"
            gateway_address = "203.0.113.10"       # on-premises device public IP
            address_space   = ["192.168.0.0/16"]   # on-premises ranges
            connection = {
              name = "con-onprem-$${starter_location_01}"
              type = "IPsec"
            }
          }
        }
        # keep the existing ip_configurations
      }
```

Do **not** put `shared_key` in the tfvars or any repository. After the apply, set the agreed key and configure the same value on the on-premises device:

```powershell
$key = Read-Host "VPN pre-shared key" -MaskInput
az network vpn-connection shared-key update -g rg-hub-saudiarabiaeast --connection-name con-onprem-saudiarabiaeast --value $key --subscription "<connectivity-subscription-id>"
az network vpn-connection show -g rg-hub-saudiarabiaeast -n con-onprem-saudiarabiaeast --query connectionStatus --subscription "<connectivity-subscription-id>"
```

The status becomes `Connected` when both sides match. Agree custom IKE/IPsec policy or BGP with the network owner before applying.

By default, traffic arriving from on-premises goes **directly** to peered spokes and bypasses the firewall, while replies go through it. To inspect both directions, add these lines to `virtual_network_gateways`, with one route per spoke range, and add matching firewall rules:

```hcl
    virtual_network_gateways = {
      subnet_address_prefix                     = "$${primary_gateway_subnet_address_prefix}"
      route_table_creation_enabled              = true
      route_table_bgp_route_propagation_enabled = true   # must stay true on GatewaySubnet
      route_table_custom_routes = {
        spoke_web = {
          name           = "to-spoke-web"
          address_prefix = "10.0.8.0/24"
        }
      }
      # keep the existing express_route and vpn blocks
    }
```

The next hop defaults to the firewall private IP. Confirm symmetric routing with effective routes and firewall logs.

### Collect firewall logs

No diagnostics are configured. With the customer's workspace ID, add `main.firewall-diagnostics.tf` to `alz-mgmt`:

```hcl
resource "azurerm_monitor_diagnostic_setting" "firewall" {
  provider = azurerm.connectivity

  name                           = "diag-fw-hub"
  target_resource_id             = module.hub_and_spoke_vnet[0].firewall_resource_ids["primary"]
  log_analytics_workspace_id     = "/subscriptions/<subscription-id>/resourceGroups/<resource-group>/providers/Microsoft.OperationalInsights/workspaces/<workspace-name>"
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category_group = "allLogs"
  }
}
```

The apply identity needs permission to join the workspace; a workspace outside the `alz` hierarchy needs a role assignment such as `Log Analytics Contributor` for `id-alz-mgmt-saudiarabiaeast-apply-001`. A workspace in another region needs residency approval. Query in the workspace:

```kusto
union AZFWApplicationRule, AZFWNetworkRule, AZFWDnsQuery
| where TimeGenerated > ago(1h)
| order by TimeGenerated desc
```

### Turn on Premium inspection

In the tfvars, extend the existing `firewall_policy` block. Start IDPS in `Alert`, review the logs, then move to `Deny`:

```hcl
    firewall_policy = {
      name = "$${primary_firewall_policy_name}"
      sku  = "$${primary_firewall_sku_tier}"
      intrusion_detection = {
        mode = "Alert"
      }
      threat_intelligence_mode = "Deny"
    }
```

TLS inspection additionally needs a CA certificate in Key Vault and a managed identity on the policy; design it separately. Remove `intrusion_detection` for a Standard firewall.

## Phase 9: Verify and hand over

### Acceptance

- [ ] CI and CD succeed, and a new CD plan shows no unexpected changes.
- [ ] [Expected resources](#expected-platform-resources) are `Succeeded`; management groups and subscription placement are correct.
- [ ] Azure Policy compliance and remediation were reviewed with the security owner.
- [ ] [DNS and egress tests](#test-dns-and-egress) pass and temporary test resources are removed.
- [ ] VPN is `Connected` and inspected routing is confirmed, if in scope.
- [ ] Firewall logs arrive in the workspace.

### Handover

- [ ] Transfer `$scenario\output` (bootstrap state) and the working folder to approved customer storage, then delete the local copies.
- [ ] Revoke the bootstrap PAT. Record the agent PAT expiry and owner; agents cannot re-register after it expires.
- [ ] Remove the implementer's temporary `Owner` assignments and turn off any elevated access.
- [ ] Walk operations through the pull request and approval flow.
- [ ] Record the source commit (`SOURCE_COMMIT.txt`), chosen options, deviations and the disabled controls (monitoring, Defender, DDoS) with their risk owner.

## Roll back or remove

Removal deletes platform networking and policy. Use it for a failed rehearsal or an approved decommission, in this order:

1. Remove spokes' peerings, test resources and anything created outside Terraform in the hub resource groups.
2. Run **02 Azure Landing Zones Continuous Delivery** with **Terraform Action** `destroy`. Review the destroy plan before approving.
3. Only after step 2 succeeds, remove the bootstrap with the same inputs, output folder and override used to create it, by adding `-destroy` to the [bootstrap command](#run-the-bootstrap). This also deletes the state storage and Azure DevOps resources it created.
4. Compare subscription placement with `original-subscription-placement.txt` and move subscriptions back (`az account management-group subscription add --name <group> --subscription <id>`).
5. Check for leftovers: policy-created resource groups (for example service health alerts), role assignments and management groups.

To roll back a single change, revert the pull request and approve the resulting CD plan.

## Troubleshooting

Monitoring and Defender controls remain disabled in this profile, and a single-region hub provides no regional disaster recovery; record both as open items with the customer.

| Symptom | Checks and response |
| --- | --- |
| `ALZ module is not the latest version` | Add `-skip_alz_module_version_requirements_check`; keep `7.1.5`. |
| Management group already exists, or `AuthorizationFailed` on management groups | Repeat the Phase 3 conflict and role checks; wait for role propagation and sign in again. |
| `MissingSubscriptionRegistration` | Register the named provider in that subscription, then start a new run. |
| Cannot approve the pipeline run | The requester cannot approve when two or more approvers exist; use the other approver. |
| `Saved plan is stale` | State changed after the plan. Start a new run. |
| Spoke has no connectivity | Peering `Connected`, route table on the subnet, spoke DNS set to the firewall IP, matching firewall rule, NSG, then firewall logs. |
| DNS `replace` fails on null region code, or Corp policy cannot construct the zone | Verify the pipeline's committed local hub/DNS sources, Saudi `sae` module patch, full region name and Corp policy map; reinitialize. Do not patch `.terraform`. |
| DNS queries fail through the firewall | Check resolver inbound endpoint/IP and dedicated delegated subnet, firewall policy DNS proxy target, client DNS settings, private-zone VNet links, firewall rules and effective routes. Inspect real logs and test both private and public names; do not assume offline tests proved packet flow. |
| Expected on-premises/custom-domain forwarding is missing | The tracked profile has no outbound endpoint or forwarding ruleset. Design and approve the additional endpoint, subnet, forwarding rules and links; avoid forwarding loops. |
| Firewall or resolver deployment reports unavailable | Check the actual subscription's region access, SKU, quota, provider registration, capacity, policy and zones. Obtain approval for a design change rather than silently relocating resources. |
| `BastionRegionAzNotSupported` | Confirm both Bastion and public-IP `zones = []`. Review state and access impact before recovery; do not blindly delete or import. |
| AzureRM rejects the region locally | Verify the locked provider and deployment identity, then use the approved location-only exception above where supported. Do not combine validation environment variables. |
| ACR build task appears with A/B, or image import fails | Verify the override and active cache, preserved state, public source/digest, import permissions, trusted-service setting and Saudi import availability. Inspect before refreshing a cache; never delete state or expose the registry as a shortcut. |
| ACR Tasks fails with C | Check regional support and outbound access to the source repository; choose another approved region or option A/B if supported. |
| Agents offline, pipeline queued, or backend unavailable | Check image pull, ACI logs, PAT expiry/scopes, pool authorization, parallel-job entitlement, private endpoints, DNS/routing, egress and identity roles. |
| Policy error for SQL override or `alz_custom` | Keep SQL override effect lowercase `"disabled"`, initiative parameters `"Disabled"`, and include the complete library. |
| Unexpected resource deletion or replacement | Stop; compare the exact branch, variables, state/backend, addresses and module versions. Do not apply until the change and recovery plan are approved. |

Use the workspace's existing Git repository and normal review process. Never force-add ignored state, output, local tests or credentials. A source change here does not update an already-generated Azure DevOps platform repository; publish reviewed changes to the actual pipeline checkout separately.

## References

- [Azure Landing Zones Terraform scenario 6](https://azure.github.io/Azure-Landing-Zones/accelerator/starter-terraform/scenarios/single-region-hub-and-spoke-vnet-with-azure-firewall/)
- [Azure DevOps accelerator prerequisites](https://azure.github.io/Azure-Landing-Zones/accelerator/1_prerequisites/azuredevops/)
- [Azure Firewall SKU features](https://learn.microsoft.com/en-us/azure/firewall/features-by-sku)
- [Azure DNS Private Resolver overview](https://learn.microsoft.com/en-us/azure/dns/dns-private-resolver-overview)
- [ACR image import prerequisites](https://learn.microsoft.com/en-us/azure/container-registry/container-registry-import-images)
