# Scenario 6: Saudi hub-and-spoke with Azure Firewall and Azure DevOps

This is a reduced Saudi Arabia East adaptation of [scenario 6](https://azure.github.io/Azure-Landing-Zones/accelerator/starter-terraform/scenarios/single-region-hub-and-spoke-vnet-with-azure-firewall/). It uses Azure Firewall Premium rather than an NVA. It has not been verified by an Azure deployment; offline tests do not establish service availability or traffic flow.

This runbook is standalone. Follow it in order: choose a bootstrap option, prepare inputs and permissions, validate locally, then bootstrap and review the generated platform deployment. Paths are relative to this scenario folder unless a command says otherwise.

## Contents

- [Design and limitations](#design-and-limitations)
- [Prerequisites and inputs](#prerequisites-and-inputs)
- [Platform configuration and policy](#platform-configuration-and-policy)
- [Offline validation](#offline-validation)
- [Bootstrap and deploy](#bootstrap-and-deploy)
- [Operations and troubleshooting](#operations-and-troubleshooting)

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

The firewall and management subnet prefixes are `10.0.0.0/26` and `10.0.0.192/26`, within the hub's `10.0.0.0/22`; review all addresses for overlap. Generated user-subnet and firewall route tables use the firewall rather than an NVA IP. No spokes or workload-specific firewall rules are supplied. Add approved firewall rules, peer spokes, associate the appropriate route table to spoke subnets, and verify traffic before relying on this design.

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

These are defaults, not approved customer ranges. Check them against corporate networks, VPN, bootstrap, existing hubs and future spokes. Change the related `primary_*` replacements together before deploying, and adapt the profile-specific address, route and DNS assertions in both [tests](tests/saudi_profile.tftest.hcl) and [the validation runner](tests/Invoke-StagedValidation.ps1) to the approved values. The generated user-subnet route table sends the default route and regional summary to the firewall private IP; it is not automatically associated with separately created spoke subnets. The firewall subnet has its own generated route table. Review the actual plan and effective routes before associating any spoke subnet.

The firewall policy contains no workload-specific allow rules in this profile. Define and approve the required network and application rules, including DNS traffic, before moving workloads. The resolver subnet must remain dedicated and delegated to `Microsoft.Network/dnsResolvers`. The default firewall DNS configuration uses the inbound endpoint address derived from that subnet; recalculate and verify it if the address changes. Link the intended private zones to the appropriate VNet and verify both private and public resolution from clients.

### Firewall SKU choice

The tracked `primary_firewall_sku_tier` is `Premium`; its replacement supplies both the firewall SKU and firewall policy SKU. To evaluate Standard, set that one replacement to `"Standard"` in [platform-landing-zone.tfvars](config/platform-landing-zone.tfvars). Standard supports DNS proxy and custom DNS, but does not provide Premium TLS inspection, IDPS or full URL-path filtering. Review the [Microsoft SKU comparison](https://learn.microsoft.com/en-us/azure/firewall/features-by-sku), applicable security requirements, regional availability and cost before selecting it.

The scenario's mocked test currently asserts **Premium**, so update the two SKU assertions and their error message in [saudi_profile.tftest.hcl](tests/saudi_profile.tftest.hcl) for a Standard variant; rerun validation. Do not mix the policy and firewall SKUs. For an existing firewall or policy, inspect an authenticated plan and migration guidance, including replacement, downtime and rule compatibility, before approval.

This is not a production-ready baseline. Firewall, Private DNS Resolver, VPN, Bastion, public IPs and other services can incur significant charges. Before deploying, verify Saudi subscription access, Private DNS Resolver and Firewall **Premium** availability, management IP, public-IP and zone support, capacity, provider registration, quotas, inherited policies, RBAC, network topology and cost. The firewall and public IPs use the pinned module's region-derived zone defaults; Bastion and its public IP explicitly use no zones. These settings are not proof that a particular zone configuration is available.

Bootstrap state and agents may contain sensitive infrastructure metadata. The default imports a public agent image from outside Saudi Arabia; UAE North hosts policy identities, and Azure DevOps has its own data location. Obtain data-residency approval, including storage replication and external image sources.

## Prerequisites and inputs

Use PowerShell 7.4+, Azure CLI, Git, ALZ PowerShell `7.1.5`, and the [Azure DevOps accelerator prerequisites](https://azure.github.io/Azure-Landing-Zones/accelerator/1_prerequisites/azuredevops/). Prepare the management, connectivity, identity and security subscriptions, parent management group, Azure DevOps organization/project, service connections, approvers, self-hosted parallel-job capacity and required permissions. Inherited location policies must allow the intended locations. Follow the upstream prerequisites for the two PATs and their scopes; never commit them.

### Permissions and PATs

- Record the tenant, bootstrap and platform subscription IDs and the parent management-group ID. The bootstrap identity needs the necessary management-group/subscription permissions, including `Owner` where required for hierarchy, role assignments and resource deployment. Activate time-limited PIM roles where applicable.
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

For A/B, verify Saudi ACR Premium, private networking, trusted-service image import, ACI capacity, registry access, NAT/egress and DNS. The bootstrap caller needs permission to import to the destination registry. The registry source must allow anonymous pulls and be reachable by the ACR service; private source credentials are not supported by this overlay. The default [inputs.yaml](config/inputs.yaml) pins the public `ghcr.io/elkadeem/azdo-agent-aci` image by digest, with destination tag `57a937f`. Verify that the package remains public and the digest is correct. The image must support the upstream Azure DevOps ACI agent contract, including `AZP_URL`, `AZP_POOL`, `AZP_AGENT_NAME` and `AZP_TOKEN`.

For B, set `agent_image_source_registry_uri` to the registry **host only**, `agent_image_source_image` to the repository plus immutable digest or tag **without the host**, and `agent_container_image_tag` to a version-specific destination tag. For C, set `bootstrap_location` to the selected region, remove the two `agent_image_source_*` values and omit the override; `agent_container_image_tag` is then the upstream image-build Git ref. Never enable public networking merely to work around an import or task failure.

Residency review must cover the image source, Azure DevOps organization data location, bootstrap state/agents/registry, storage replication and UAE North policy identities. Option C also puts the bootstrap resources outside Saudi Arabia. Availability remains subscription-specific; neither the published image nor the mocked tests establish that a live import, agent registration or Azure service deployment works.

### Complete the inputs

1. Edit [inputs.yaml](config/inputs.yaml): fill in subscription IDs, organization, project and approver; select the bootstrap subscription and parent management group deliberately. Empty bootstrap subscription means the current Azure CLI subscription; an empty parent selects the tenant root.
2. Review [platform-landing-zone.tfvars](config/platform-landing-zone.tfvars), subscription placement, address ranges, policy exceptions and enabled resources. Security placement is enabled: supply its subscription ID or remove its entire placement block for a deliberate three-subscription design.
3. Keep the complete [library](config/lib), [module overlays](config/modules), and [networking overlay](config/main.connectivity.hub.and.spoke.virtual.network.tf) together. The hub overlay selects a local patched Private DNS module; the starter short name and Corp policy map alone do not repair that module's region metadata.
4. Configure the inputs for the selected bootstrap option A, B or C described above.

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

## Platform configuration and policy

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

## Offline validation

The checks download the pinned public starter, bootstrap, modules and providers if not cached, but do not authenticate to Azure or deploy resources:

```powershell
$scenario = ".\devops\single-region-hub-and-spoke-vnet-with-azure-firewall"
$terraform = "<path-to-terraform-1.14.9.exe>"
& "$scenario\tests\Invoke-StagedValidation.ps1" -TerraformPath $terraform
& "$scenario\tests\bootstrap\Invoke-BootstrapValidation.ps1" -TerraformPath $terraform
```

The first overlays the scenario on the pinned starter and runs Terraform formatting, initialization without a backend, validation and mocked tests. The second checks bootstrap preparation, dependencies and mocked image-import lifecycle. These tests are not an authenticated plan and cannot validate Azure policies, permissions, quotas, regional availability, agent startup, DNS or packet forwarding.

On Windows, if Git reports `Filename too long`, enable Git long paths for the test process or use a shorter checkout path. For example, in a fresh PowerShell session without existing `GIT_CONFIG_*` overrides, set `$env:GIT_CONFIG_COUNT = "1"`, `$env:GIT_CONFIG_KEY_0 = "core.longpaths"`, and `$env:GIT_CONFIG_VALUE_0 = "true"` before running the checks; remove those environment variables afterward. This does not change global Git settings.

The staged runner checks the generated firewall policy, DNS resolver and inbound endpoint, DNS proxy target, route wiring and other profile assertions using mocked providers. The bootstrap test checks preparation safeguards, import dependencies and mocked image updates. For a known clean pinned starter checkout, pass `-StarterRepositoryPath "<checkout-path>"`; for inspection, `-KeepStage` retains temporary files that must be protected and cleaned up.

### Preflight

Before any bootstrap, verify tenant/subscription selections with the actual deployment identity:

```powershell
az login --tenant "<tenant-id>" --use-device-code
az account set --subscription "<bootstrap-subscription-id>"
az account show --query "{tenantId:tenantId,subscriptionId:id,name:name}" --output table
az account list-locations --query "[?name=='saudiarabiaeast' || name=='uaenorth'].{Name:name,DisplayName:displayName}" --output table
```

Region visibility alone does not establish service, SKU, zone, quota or capacity availability. Check Azure Firewall Premium, Firewall Policy, resolver/inbound endpoint, DNS zones, VPN, Bastion, ACR, ACI, storage, private endpoints and the chosen bootstrap option in the relevant subscriptions. Confirm actual policies, required provider registrations and role assignments with the pipeline identities.

- [ ] Tenant, parent, subscription placement and bootstrap subscription are correct.
- [ ] PAT scopes, lifetimes, pool access, self-hosted parallel jobs, approvers and service connections are ready.
- [ ] Bootstrap option, private networking, image source/digest, network ranges, outbound access and residency are approved.
- [ ] Firewall SKU, firewall policy, resolver subnet, DNS design, routes, rules, zone settings, quotas and costs are reviewed.
- [ ] Saudi DNS code, Corp policy map, local modules, custom library and disabled-service policy dependencies are consistent.
- [ ] Monitoring, Defender, DDoS and access alternatives are approved; no tenant-specific values or secrets will be committed.
- [ ] Any existing bootstrap and platform state is backed up and the active cache/backend is understood before changing source or location.

## Bootstrap and deploy

The following commands provision Azure and Azure DevOps resources and incur costs. Use only after approval and preflight; local validation is not authorization to deploy.

```powershell
Set-Location "<repository-root>"
$scenario = ".\devops\single-region-hub-and-spoke-vnet-with-azure-firewall"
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

Run **one** of the commands below. Default Saudi image import:

```powershell
Deploy-Accelerator `
  -bootstrapModuleOverrideFolderPath $bootstrapOverride `
  -inputs "$scenario\config\inputs.yaml", "$scenario\config\platform-landing-zone.tfvars" `
  -starterAdditionalFiles "$scenario\config\lib", "$scenario\config\modules", "$scenario\config\main.connectivity.hub.and.spoke.virtual.network.tf" `
  -output "$scenario\output"
```

Alternative unmodified bootstrap in another supported region:

```powershell
Deploy-Accelerator `
  -inputs "$scenario\config\inputs.yaml", "$scenario\config\platform-landing-zone.tfvars" `
  -starterAdditionalFiles "$scenario\config\lib", "$scenario\config\modules", "$scenario\config\main.connectivity.hub.and.spoke.virtual.network.tf" `
  -output "$scenario\output"
```

Review the bootstrap plan and preserve its state and output securely. For existing or failed bootstrap deployments, back up state and inspect the active cache before changing the region or override: ALZ's local override cache does not automatically migrate state or refresh an existing cache. Do not apply against empty state or delete resources to force a retry. Confirm agents register and can reach the private backend. For image import, confirm the destination digest and ACI image references.

For A/B, check that the plan uses the intended image-import action, not an ACR build task, and that both ACI groups reference the destination Saudi ACR and register in the expected pool. Inspect private endpoint approval, DNS links, registry pull permissions, egress and agent logs if registration fails. For C, expect the upstream ACR build task and confirm it can reach its source. For any failure, correct the specific issue and retry using the same reviewed configuration and preserved state.

When updating an imported image, change the source digest **and** use a new `agent_container_image_tag`; then review the ACI changes. Import is an action, not continuous image-existence monitoring. If the destination image is deleted out of band, review a bootstrap-root plan with `-replace='module.azure.azapi_resource_action.agent_image_import[0]'` and apply only after approval from the same initialized cache/state. Replacing the registry also triggers reimport; do not run this replacement against the platform root.

After bootstrap, remove `ARM_PROVIDER_ENHANCED_VALIDATION` from the local session. For a confirmed AzureRM location-metadata limitation, configure `ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS=false` in each affected generated pipeline job or its variable group, when supported by the locked provider; never combine it with the legacy global setting. This does not bypass Azure-side validation. Review the exact platform repository branch and confirm the library, two module overlays, networking file and tfvars are present before running its CI and CD pipelines.

For AzureRM 4.77+ the location-only setting can be added to the generated CI/CD variable group or to **every** affected Terraform task environment:

```yaml
env:
  ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS: "false"
```

For an older provider that lacks the location-specific setting, use the broader `ARM_PROVIDER_ENHANCED_VALIDATION=false` only with explicit approval. It also disables resource-provider enhanced validation. Never combine it with either location-specific or resource-specific setting; neither option bypasses Azure Policy, RBAC, quota or Azure-side validation. Remove the exception when the locked provider supports the region without it.

### Verify the generated pipeline

1. In Azure DevOps, confirm both agents are online, service connections use the intended identities/subscriptions, the agent pool is authorized and apply approvers are correct.
2. Inspect the exact platform repository branch and commit used by CI/CD. Confirm `config-templating`, the complete library, both local module trees, networking source, Saudi DNS lookup and generated `platform-landing-zone.auto.tfvars`. Confirm both local module source calls omit `version`.
3. Check the `corp` Saudi DNS map, enabled resolver and firewall settings, policy-identity region, subscription placement, Bastion zones and lowercase SQL override. Deliver missing files through the platform repository's normal review process.
4. Run CI and **02 Azure landing zone Continuous Delivery** on the intended branch. Authorize only the required repositories, connections, variable groups, pool and environments. Keep apply behind its approval gate.
5. In a generated platform checkout, `terraform fmt -check -recursive`, `terraform init -backend=false -input=false` and `terraform validate` can check the local configuration without an authenticated backend. Preserve its provider lock file; do not use `-upgrade` as a workaround for this version-specific overlay. The real delivery pipeline must initialize the actual backend and produce a reviewed plan.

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

## Operations and troubleshooting

After an approved apply, verify the hierarchy and subscription placement, policy compliance/remediation, firewall and resolver health, private zone links, DNS answers from actual clients, effective routes, application connectivity and a subsequent drift plan. Establish firewall diagnostics and approved monitoring/security controls separately: the tracked management bundle and automatic Defender enablement remain disabled. Test failover and recovery as part of the production design; a single-region hub does not provide regional disaster recovery.

| Symptom | Checks and response |
| --- | --- |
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
