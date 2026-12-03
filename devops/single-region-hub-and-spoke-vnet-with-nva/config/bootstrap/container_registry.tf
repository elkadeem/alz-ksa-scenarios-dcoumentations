resource "azurerm_container_registry" "alz" {
  count                         = var.use_self_hosted_agents ? 1 : 0
  name                          = var.container_registry_name
  resource_group_name           = azurerm_resource_group.agents[0].name
  location                      = var.azure_location
  sku                           = var.use_private_networking ? "Premium" : "Basic"
  public_network_access_enabled = !var.use_private_networking
  zone_redundancy_enabled       = var.use_private_networking && var.container_registry_zone_redundancy_enabled
  network_rule_bypass_option    = var.use_private_networking ? "AzureServices" : "None"
}

resource "azapi_resource_action" "agent_image_import" {
  count       = var.use_self_hosted_agents ? 1 : 0
  type        = "Microsoft.ContainerRegistry/registries@2023-07-01"
  resource_id = azurerm_container_registry.alz[0].id
  action      = "importImage"
  method      = "POST"
  when        = "apply"
  body = {
    source = {
      registryUri = var.agent_image_source_registry_uri
      sourceImage = var.agent_image_source_image
    }
    targetTags = ["${var.container_registry_image_name}:${var.container_registry_image_tag}"]
    mode       = "Force"
  }

  lifecycle {
    replace_triggered_by = [azurerm_container_registry.alz[0]]
    precondition {
      condition     = var.container_registry_image_tag != "temp" && can(regex("^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$", var.container_registry_image_tag))
      error_message = "Replace the temporary agent_container_image_tag with a version-specific destination tag."
    }
  }
}

resource "azurerm_role_assignment" "container_registry_pull_for_container_instance" {
  count                = var.use_self_hosted_agents ? 1 : 0
  scope                = azurerm_container_registry.alz[0].id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.container_instances[0].principal_id
}
