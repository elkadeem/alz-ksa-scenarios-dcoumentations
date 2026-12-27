# Scenario 6: Saudi hub-and-spoke with Azure Firewall and Azure DevOps

This is a reduced Saudi Arabia East adaptation of [scenario 6](https://azure.github.io/Azure-Landing-Zones/accelerator/starter-terraform/scenarios/single-region-hub-and-spoke-vnet-with-azure-firewall/). It uses Azure Firewall Premium rather than an NVA. It has not been verified by an Azure deployment; offline tests do not establish service availability or traffic flow.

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

This is not a production-ready baseline. Firewall, Private DNS Resolver, VPN, Bastion, public IPs and other services can incur significant charges. Before deploying, verify Saudi subscription access, Private DNS Resolver and Firewall **Premium** availability, management IP, public-IP and zone support, capacity, provider registration, quotas, inherited policies, RBAC, network topology and cost. The firewall and public IPs use the pinned module's region-derived zone defaults; Bastion and its public IP explicitly use no zones. These settings are not proof that a particular zone configuration is available.

Bootstrap state and agents may contain sensitive infrastructure metadata. The default imports a public agent image from outside Saudi Arabia; UAE North hosts policy identities, and Azure DevOps has its own data location. Obtain data-residency approval, including storage replication and external image sources.

## Prerequisites and inputs

Use PowerShell 7.4+, Azure CLI, Git, ALZ PowerShell `7.1.5`, and the [Azure DevOps accelerator prerequisites](https://azure.github.io/Azure-Landing-Zones/accelerator/1_prerequisites/azuredevops/). Prepare the management, connectivity, identity and security subscriptions, parent management group, Azure DevOps organization/project, service connections, approvers, self-hosted parallel-job capacity and required permissions. Inherited location policies must allow the intended locations. Follow the upstream prerequisites for the two PATs and their scopes; never commit them.

1. Edit [inputs.yaml](config/inputs.yaml): fill in subscription IDs, organization, project and approver; select the bootstrap subscription and parent management group deliberately. Empty bootstrap subscription means the current Azure CLI subscription; an empty parent selects the tenant root.
2. Review [platform-landing-zone.tfvars](config/platform-landing-zone.tfvars), subscription placement, address ranges, policy exceptions and enabled resources. Security placement is enabled: supply its subscription ID or remove its entire placement block for a deliberate three-subscription design.
3. Keep the complete [library](config/lib), [module overlays](config/modules), and [networking overlay](config/main.connectivity.hub.and.spoke.virtual.network.tf) together. The hub overlay selects a local patched Private DNS module; the starter short name and Corp policy map alone do not repair that module's region metadata.
4. Choose one bootstrap approach:
   - **Saudi bootstrap (default):** the pinned custom bootstrap imports the public image identified by digest in `inputs.yaml` into the private Saudi ACR. Verify image availability, trusted-service import, ACR/ACI capacity, networking and residency. To use your own compatible image, update `agent_image_source_registry_uri`, `agent_image_source_image` and `agent_container_image_tag`; the source must support anonymous public pulls.
   - **Other-region bootstrap:** choose a region where ACR Tasks and ACI work, set `bootstrap_location`, remove the two `agent_image_source_*` values and omit the override below. The unmodified upstream bootstrap builds the image there. State, agents and registry then reside in that region.

For private bootstrap networking, choose nonoverlapping ranges and configure the bootstrap network explicitly; the following is an example, not a preconfigured or approved layout:

```yaml
virtual_network_address_space: "10.250.0.0/24"
virtual_network_subnet_address_prefix_container_instances: "10.250.0.0/26"
virtual_network_subnet_address_prefix_private_endpoints: "10.250.0.64/26"
allow_storage_access_from_my_ip: false
```

Private workstation access still needs approved routing and DNS. For existing bootstrap resources, review the actual network and plan before changing ranges.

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

After bootstrap, remove `ARM_PROVIDER_ENHANCED_VALIDATION` from the local session. For a confirmed AzureRM location-metadata limitation, configure `ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS=false` in each affected generated pipeline job or its variable group, when supported by the locked provider; never combine it with the legacy global setting. This does not bypass Azure-side validation. Review the exact platform repository branch and confirm the library, two module overlays, networking file and tfvars are present before running its CI and CD pipelines.

Review the authenticated plan for intended subscriptions, region and policy placement, firewall and policy SKU, resolver endpoint, subnets, routes, public IPs and unexpected replacements before authorizing an apply. Enabling the resolver also changes the firewall policy DNS configuration; review the impact on existing DNS clients before applying. After deployment verify policy compliance, private DNS links, resolver and firewall DNS forwarding, firewall rules and diagnostics, spoke routing and real traffic; establish approved monitoring and security controls for the disabled baseline services.

Clear PAT environment variables after use and revoke or rotate the tokens according to policy:

```powershell
Remove-Item Env:\TF_VAR_azure_devops_personal_access_token
Remove-Item Env:\TF_VAR_azure_devops_agents_personal_access_token
```

Never commit credentials, generated output, provider caches, plans or state.
