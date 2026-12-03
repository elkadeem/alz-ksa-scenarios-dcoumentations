mock_provider "azurerm" {
  mock_resource "azurerm_container_registry" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-agents/providers/Microsoft.ContainerRegistry/registries/saudibootstrapacr"
      login_server = "saudibootstrapacr.azurecr.io"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-agents/providers/Microsoft.ManagedIdentity/userAssignedIdentities/agent"
      principal_id = "00000000-0000-0000-0000-000000000002"
    }
  }
  mock_resource "azurerm_subnet" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-network/providers/Microsoft.Network/virtualNetworks/bootstrap/subnets/agents"
    }
  }
  mock_resource "azurerm_public_ip" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-network/providers/Microsoft.Network/publicIPAddresses/bootstrap"
    }
  }
  mock_resource "azurerm_nat_gateway" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-network/providers/Microsoft.Network/natGateways/bootstrap"
    }
  }
  mock_resource "azurerm_virtual_network" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-network/providers/Microsoft.Network/virtualNetworks/bootstrap"
    }
  }
  mock_resource "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-network/providers/Microsoft.Network/privateDnsZones/privatelink.azurecr.io"
    }
  }
}
mock_provider "azapi" {}
mock_provider "http" {}

override_module {
  target = module.regions
  outputs = {
    regions_by_name = {
      saudiarabiaeast = { name = "saudiarabiaeast", display_name = "Saudi Arabia East", zones = [] }
    }
  }
}

variables {
  azure_location                                      = "saudiarabiaeast"
  user_assigned_managed_identities                    = {}
  resource_group_identity_name                        = "rg-identity"
  resource_group_agents_name                          = "rg-agents"
  resource_group_network_name                         = "rg-network"
  resource_group_state_name                           = "rg-state"
  storage_account_name                                = "unusedstate"
  storage_container_name                              = "tfstate"
  create_storage_account                              = false
  target_subscriptions                                = []
  root_parent_management_group_id                     = "root"
  intermediate_root_management_group_id               = "alz"
  intermediate_root_management_group_display_name     = "ALZ"
  intermediate_root_management_group_creation_enabled = false
  custom_role_definitions                             = {}
  role_assignments                                    = {}
  use_self_hosted_agents                              = true
  use_private_networking                              = true
  virtual_network_name                                = "bootstrap"
  virtual_network_subnet_name_container_instances     = "agents"
  virtual_network_subnet_name_private_endpoints       = "endpoints"
  public_ip_name                                      = "bootstrap"
  nat_gateway_name                                    = "bootstrap"
  container_registry_name                             = "saudibootstrapacr"
  container_registry_private_endpoint_name            = "acr"
  container_registry_image_name                       = "destination/agent"
  container_registry_image_tag                        = "agent-v1"
  agent_container_instance_managed_identity_name      = "agent"
  agent_organization_url                              = "https://dev.azure.com/example"
  agent_image_source_registry_uri                     = "ghcr.io"
  agent_image_source_image                            = "elkadeem/azdo-agent-aci@sha256:009ad59e418003a0e4005b2b42477ae615b655e504c215f5de04919c9534fd54"
  agent_name_environment_variable                     = "AZP_AGENT_NAME"
  agent_pool_environment_variable                     = "AZP_POOL"
  agent_organization_environment_variable             = "AZP_URL"
  agent_token_environment_variable                    = "AZP_TOKEN"
  agent_pool_name                                     = "bootstrap"
  agent_token                                         = "mock-token-not-a-credential"
  agent_container_instances = {
    agent_01 = { container_instance_name = "agent01", agent_name = "agent01" }
    agent_02 = { container_instance_name = "agent02", agent_name = "agent02" }
  }
}

run "import_and_start_agents" {
  command = apply

  assert {
    condition = (
      azapi_resource_action.agent_image_import[0].body.source.registryUri == "ghcr.io" &&
      azapi_resource_action.agent_image_import[0].body.source.sourceImage == "elkadeem/azdo-agent-aci@sha256:009ad59e418003a0e4005b2b42477ae615b655e504c215f5de04919c9534fd54" &&
      !can(azapi_resource_action.agent_image_import[0].body.source.credentials) &&
      !can(azapi_resource_action.agent_image_import[0].body.source.resourceId) &&
      azapi_resource_action.agent_image_import[0].body.targetTags == ["destination/agent:agent-v1"] &&
      azapi_resource_action.agent_image_import[0].resource_id == azurerm_container_registry.alz[0].id &&
      azapi_resource_action.agent_image_import[0].when == "apply"
    )
    error_message = "By default the published GHCR image must be imported anonymously by digest, only on apply, into the ACI destination."
  }
  assert {
    condition = (
      length(azurerm_container_group.alz) == 2 &&
      alltrue([for agent in azurerm_container_group.alz :
        agent.location == "saudiarabiaeast" &&
        one(agent.container).image == "saudibootstrapacr.azurecr.io/destination/agent:agent-v1" &&
        agent.ip_address_type == "Private" &&
        one(agent.image_registry_credential).user_assigned_identity_id == azurerm_user_assigned_identity.container_instances[0].id
      ]) &&
      !azurerm_container_registry.alz[0].public_network_access_enabled &&
      azurerm_container_registry.alz[0].network_rule_bypass_option == "AzureServices" &&
      azurerm_role_assignment.container_registry_pull_for_container_instance[0].role_definition_name == "AcrPull"
    )
    error_message = "Both Saudi agents must pull the imported image using their managed identity and private ACR."
  }
}

run "unchanged_import" {
  command = plan
}

run "update_image" {
  command = plan
  variables {
    agent_image_source_image     = "source/agent@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    container_registry_image_tag = "agent-v2"
  }
  assert {
    condition = (
      azapi_resource_action.agent_image_import[0].body.source.sourceImage == var.agent_image_source_image &&
      azapi_resource_action.agent_image_import[0].body.targetTags == ["destination/agent:agent-v2"] &&
      one(azurerm_container_group.alz["agent_01"].container).image == "saudibootstrapacr.azurecr.io/destination/agent:agent-v2"
    )
    error_message = "Changing image version must update both import and ACI image reference."
  }
}

run "no_self_hosted_agents" {
  command = plan
  variables {
    use_self_hosted_agents          = false
    agent_image_source_registry_uri = ""
    agent_image_source_image        = ""
    container_registry_image_tag    = "temp"
  }
  assert {
    condition = (
      length(azapi_resource_action.agent_image_import) == 0 &&
      length(azurerm_container_registry.alz) == 0 &&
      length(azurerm_container_group.alz) == 0 &&
      length(azurerm_role_assignment.container_registry_pull_for_container_instance) == 0
    )
    error_message = "Disabling self-hosted agents must not require source inputs or create registry/import/ACI resources."
  }
}

run "replace_registry" {
  command = plan
  plan_options {
    replace = [azurerm_container_registry.alz[0]]
  }
}

run "reject_registry_url" {
  command = plan
  variables {
    agent_image_source_registry_uri = "https://ghcr.io"
  }
  expect_failures = [var.agent_image_source_registry_uri]
}

run "reject_source_image_with_hostname" {
  command = plan
  variables {
    agent_image_source_image = "ghcr.io/elkadeem/azdo-agent-aci"
  }
  expect_failures = [var.agent_image_source_image]
}

run "reject_temporary_destination_tag" {
  command = plan
  variables {
    container_registry_image_tag = "temp"
  }
  expect_failures = [azapi_resource_action.agent_image_import]
}
