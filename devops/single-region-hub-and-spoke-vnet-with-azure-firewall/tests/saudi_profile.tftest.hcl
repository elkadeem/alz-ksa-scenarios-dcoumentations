mock_provider "alz" {}
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000001"
      subscription_id = "00000000-0000-0000-0000-000000000002"
    }
  }
}
mock_provider "azurerm" {
  alias = "connectivity"
}
mock_provider "azurerm" {
  alias = "management"
}
mock_provider "azapi" {
  mock_data "azapi_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000001"
      subscription_id = "00000000-0000-0000-0000-000000000002"
    }
  }
  mock_data "azapi_resource_action" {
    defaults = {
      output = {
        value = [{
          name        = "saudiarabiaeast"
          displayName = "Saudi Arabia East"
          metadata = {
            geography      = "Saudi Arabia"
            regionType     = "Physical"
            regionCategory = "Recommended"
            pairedRegion   = []
          }
          availabilityZoneMappings = [{ logicalZone = "1" }, { logicalZone = "2" }, { logicalZone = "3" }]
        }]
      }
    }
  }
}
mock_provider "azapi" {
  alias = "connectivity"
  mock_data "azapi_resource_action" {
    defaults = {
      output = {
        value = [{
          name        = "saudiarabiaeast"
          displayName = "Saudi Arabia East"
          metadata = {
            geography      = "Saudi Arabia"
            regionType     = "Physical"
            regionCategory = "Recommended"
            pairedRegion   = []
          }
          availabilityZoneMappings = [{ logicalZone = "1" }, { logicalZone = "2" }, { logicalZone = "3" }]
        }]
      }
    }
  }
}
mock_provider "local" {}
mock_provider "random" {}
mock_provider "time" {}

override_module {
  target = module.config.module.regions
  outputs = {
    regions_by_name = {
      saudiarabiaeast = {
        geo_code   = null
        short_name = "sae"
      }
    }
  }
}

variables {
  subscription_ids = {
    management   = "00000000-0000-0000-0000-000000000002"
    connectivity = "00000000-0000-0000-0000-000000000003"
    identity     = "00000000-0000-0000-0000-000000000004"
    security     = "00000000-0000-0000-0000-000000000005"
  }
  root_parent_management_group_id = "00000000-0000-0000-0000-000000000001"
  management_groups_enabled       = false
  enable_telemetry                = false
}

run "saudi_firewall_profile" {
  command = plan

  assert {
    condition     = length(module.hub_and_spoke_vnet) == 1 && length(module.virtual_wan) == 0
    error_message = "Only hub-and-spoke connectivity must be active."
  }

  assert {
    condition = (
      module.config.outputs.management_group_settings.location == "uaenorth" &&
      module.config.outputs.hub_virtual_networks.primary.location == "saudiarabiaeast" &&
      jsondecode(local.policy_default_values.resource_group_location).value == "saudiarabiaeast"
    )
    error_message = "Policy identities use UAE North; networking and policy-created resource groups use Saudi Arabia East."
  }

  assert {
    condition = (
      jsondecode(local.policy_assignments_to_modify.corp.policy_assignments["Deploy-Private-DNS-Zones"].parameters.dnzZoneRegionShortNames).value.saudiarabiaeast == "sae" &&
      module.hub_and_spoke_vnet[0].private_link_private_dns_zones_maps["primary"]["azure_backup"].zone_name == "privatelink.sae.backup.windowsazure.com"
    )
    error_message = "Both the Corp policy and DNS module must use the Saudi Backup DNS code."
  }

  assert {
    condition = (
      module.config.outputs.hub_virtual_networks.primary.enabled_resources.firewall &&
      module.config.outputs.hub_virtual_networks.primary.firewall.sku_tier == "Premium" &&
      module.config.outputs.hub_virtual_networks.primary.firewall_policy.sku == "Premium" &&
      module.config.outputs.hub_virtual_networks.primary.firewall.management_ip_enabled &&
      try(module.config.outputs.hub_virtual_networks.primary.hub_virtual_network.hub_router_ip_address, null) == null &&
      length(module.config.outputs.hub_virtual_networks.primary.hub_virtual_network.subnets) == 0 &&
      module.config.outputs.hub_virtual_networks.primary.firewall.subnet_address_prefix == "10.0.0.0/26" &&
      module.config.outputs.hub_virtual_networks.primary.firewall.management_subnet_address_prefix == "10.0.0.192/26"
    )
    error_message = "The hub must enable a Premium firewall and policy with separate firewall and management subnets."
  }

  assert {
    condition = (
      module.config.outputs.hub_virtual_networks.primary.enabled_resources.private_dns_zones &&
      module.config.outputs.hub_virtual_networks.primary.enabled_resources.private_dns_resolver &&
      module.config.outputs.hub_virtual_networks.primary.private_dns_resolver.subnet_address_prefix == "10.0.0.160/28" &&
      !module.config.outputs.hub_virtual_networks.primary.enabled_resources.virtual_network_gateway_express_route &&
      module.config.outputs.hub_virtual_networks.primary.enabled_resources.virtual_network_gateway_vpn &&
      module.config.outputs.hub_virtual_networks.primary.enabled_resources.bastion &&
      length(module.config.outputs.hub_virtual_networks.primary.bastion.zones) == 0 &&
      length(module.config.outputs.hub_virtual_networks.primary.bastion.bastion_public_ip.zones) == 0 &&
      !var.management_resources_enabled
    )
    error_message = "The selected reduced Saudi profile must be preserved."
  }

  assert {
    condition = (
      length(module.hub_and_spoke_vnet[0].firewall_resource_ids) == 1 &&
      length(module.hub_and_spoke_vnet[0].firewall_policies) == 1 &&
      length(module.hub_and_spoke_vnet[0].dns_resolver_resource_ids) == 1 &&
      length(module.hub_and_spoke_vnet[0].route_tables_user_subnets) == 1 &&
      length(module.hub_and_spoke_vnet[0].route_tables_firewall) == 1
    )
    error_message = "The generated topology must include the firewall, policy, DNS resolver, and both route tables."
  }
}

run "firewall_route_wiring" {
  command = plan

  override_module {
    target          = module.hub_and_spoke_vnet[0].module.hub_and_spoke_vnet.module.hub_firewalls["primary"]
    override_during = plan
    outputs = {
      resource_id = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/mock/providers/Microsoft.Network/azureFirewalls/mock"
      resource = {
        name             = "mock-firewall"
        ip_configuration = [{ private_ip_address = "10.0.0.10" }]
      }
    }
  }

  assert {
    condition     = module.hub_and_spoke_vnet[0].firewall_private_ip_addresses["primary"] == "10.0.0.10"
    error_message = "The generated hub must expose the mocked firewall's private IP."
  }
}

run "firewall_policy_wiring" {
  command = plan

  override_module {
    target          = module.hub_and_spoke_vnet[0].module.hub_and_spoke_vnet.module.fw_policies["primary"]
    override_during = plan
    outputs = {
      resource_id = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/mock/providers/Microsoft.Network/firewallPolicies/mock"
      resource    = { name = "mock-policy" }
    }
  }

  assert {
    condition     = module.hub_and_spoke_vnet[0].firewall_policies["primary"].id == "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/mock/providers/Microsoft.Network/firewallPolicies/mock"
    error_message = "The generated hub must expose the mocked firewall policy ID."
  }
}
