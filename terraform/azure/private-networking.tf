# Opt-in private networking for Azure Managed Grafana:
# - Inbound Private Endpoint (subresource "grafana") with optional privatelink.grafana.azure.com Private DNS integration
# - Outbound Managed Private Endpoint to an Azure Monitor Private Link Scope (AMPLS, group ID "azuremonitor")
locals {
  grafana_private_endpoint_enabled  = var.grafana_private_endpoint_subnet_id != null
  grafana_private_endpoint_location = coalesce(var.grafana_private_endpoint_location, var.location)
  grafana_pe_vnet_id                = local.grafana_private_endpoint_enabled ? join("/", slice(split("/", var.grafana_private_endpoint_subnet_id), 0, 9)) : null
  grafana_private_dns_zone_id       = var.create_grafana_private_dns_zone ? azurerm_private_dns_zone.grafana[0].id : var.grafana_private_dns_zone_id

  grafana_dns_vnet_candidates = var.create_grafana_private_dns_zone ? {
    for id in concat(
      local.grafana_pe_vnet_id != null ? [local.grafana_pe_vnet_id] : [],
      tolist(var.grafana_private_dns_zone_vnet_ids)
    ) : lower(id) => id...
  } : {}
  grafana_dns_vnet_links = { for key, ids in local.grafana_dns_vnet_candidates : key => ids[0] }
}

resource "azurerm_private_dns_zone" "grafana" {
  count               = var.create_grafana_private_dns_zone ? 1 : 0
  name                = "privatelink.grafana.azure.com"
  resource_group_name = local.resource_group_name
}

resource "azurerm_private_dns_zone_virtual_network_link" "grafana" {
  for_each              = local.grafana_dns_vnet_links
  name                  = "vnet-${substr(sha256(each.key), 0, 12)}"
  resource_group_name   = local.resource_group_name
  private_dns_zone_name = azurerm_private_dns_zone.grafana[0].name
  virtual_network_id    = each.value
  registration_enabled  = false
}

resource "azurerm_private_endpoint" "grafana" {
  count               = local.grafana_private_endpoint_enabled ? 1 : 0
  name                = "${local.grafana_name}-pe"
  location            = local.grafana_private_endpoint_location
  resource_group_name = local.resource_group_name
  subnet_id           = var.grafana_private_endpoint_subnet_id

  private_service_connection {
    name                           = "${local.grafana_name}-psc"
    private_connection_resource_id = azurerm_dashboard_grafana.monitoring.id
    is_manual_connection           = false
    subresource_names              = ["grafana"]
  }

  dynamic "private_dns_zone_group" {
    for_each = local.grafana_private_dns_zone_id != null ? [local.grafana_private_dns_zone_id] : []
    content {
      name                 = "default"
      private_dns_zone_ids = [private_dns_zone_group.value]
    }
  }
}

resource "azurerm_dashboard_grafana_managed_private_endpoint" "ampls" {
  count                    = var.monitor_private_link_scope_id != null ? 1 : 0
  grafana_id               = azurerm_dashboard_grafana.monitoring.id
  name                     = "ampls-mpe"
  location                 = var.location
  private_link_resource_id = var.monitor_private_link_scope_id
  group_ids                = ["azuremonitor"]
  request_message          = "Azure Managed Grafana private query access for Azure AI observability"

  lifecycle {
    ignore_changes = [private_link_resource_region]
  }
}
