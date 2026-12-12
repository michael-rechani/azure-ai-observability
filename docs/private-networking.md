# Private networking and existing workspace reuse

By default, both the Terraform and Bicep paths create a public Azure Managed Grafana endpoint, a new Log Analytics workspace, and a new Application Insights resource. For network-isolated Azure AI environments (for example a private Microsoft Foundry landing zone whose Log Analytics workspace disables public queries behind an Azure Monitor Private Link Scope), both deployment paths provide **opt-in** controls to:

- Reuse an existing Log Analytics workspace instead of creating a new workspace and Application Insights resource.
- Create an outbound **Managed Private Endpoint** from Azure Managed Grafana to an existing **Azure Monitor Private Link Scope (AMPLS)** so Grafana can query private Log Analytics workspaces.
- Deploy an inbound **Private Endpoint** for Azure Managed Grafana, optionally attach or create the `privatelink.grafana.azure.com` Private DNS zone, and disable Grafana's public network access.

All private-networking and workspace-reuse settings are off by default so existing public starter deployments remain unchanged. Existing Foundry and Azure OpenAI inference network settings are never modified.

> **Validation status: not verified live.** These private-networking and workspace-reuse paths have offline validation (`terraform validate`, `terraform test`, `az bicep build`, `az bicep build-params`, and PowerShell parameter/helper unit tests), and have **not** been deployed live against Azure Private Endpoints or an AMPLS yet. Validate in a nonproduction VNet before production rollout.

## Which traffic paths need Private Link

| Data flow | Needs Private Link? | How this stack handles it |
| --- | --- | --- |
| Browser and dashboard-provisioning API access to Managed Grafana (`*.grafana.azure.com`) | Yes, if public Grafana access must be disabled | Optional inbound Private Endpoint (`grafana` subresource) + `privatelink.grafana.azure.com` Private DNS + `publicNetworkAccess = Disabled` |
| Grafana KQL queries to a private Log Analytics workspace (`publicNetworkAccessForQuery = Disabled` or `PrivateOnly` AMPLS) | Yes | Optional outbound Managed Private Endpoint (`ampls-mpe`, `groupIds = ["azuremonitor"]`) from Managed Grafana to your AMPLS |
| Grafana queries for Azure OpenAI / PTU platform metrics and Azure Resource Graph inventory | No | Queried against Azure Resource Manager (`management.azure.com`) using Grafana's managed identity; does not connect to Foundry inference endpoints |
| Agent OpenTelemetry trace ingestion into Log Analytics / Application Insights | Handled by your workload VNet / AMPLS | Set `create_monitoring_workspace = false` (`createMonitoringWorkspace = false`) to reuse your workload's existing private workspace instead of creating a second public workspace |
| Optional Infinity billed-cost dashboard | Queries `management.azure.com` | Uses Cost Management Query API over ARM with its client-secret service principal, not AMPLS |

## Configuration reference (Terraform and Bicep)

| Setting | Terraform (`terraform/azure`) | Bicep (`infra/main.bicep`) | Default |
| --- | --- | --- | --- |
| Reuse existing Log Analytics workspace | `create_monitoring_workspace = false` and `existing_monitoring_workspace_id` | `createMonitoringWorkspace = false`, list workspace in `existingTelemetryWorkspaces`, and set `dashboardTelemetryWorkspaceResourceId` | Create new workspace (`true`) |
| Disable public access to Managed Grafana | `grafana_public_network_access_enabled = false` | `grafanaPublicNetworkAccess = 'Disabled'` | Public enabled (`true` / `'Enabled'`) |
| Inbound Grafana Private Endpoint subnet | `grafana_private_endpoint_subnet_id` | `grafanaPrivateEndpointSubnetId` | Unset (no Private Endpoint) |
| Private Endpoint region override (if VNet is in another region) | `grafana_private_endpoint_location` | `grafanaPrivateEndpointLocation` | Monitoring `location` |
| Attach an existing `privatelink.grafana.azure.com` DNS zone | `grafana_private_dns_zone_id` | `grafanaPrivateDnsZoneId` | Unset |
| Create a stack-managed `privatelink.grafana.azure.com` DNS zone | `create_grafana_private_dns_zone = true` | `createGrafanaPrivateDnsZone = true` | `false` |
| Additional VNets linked to the managed DNS zone | `grafana_private_dns_zone_vnet_ids` | `grafanaPrivateDnsZoneVnetIds` | `[]` (PE VNet is linked automatically) |
| Outbound Managed Private Endpoint target AMPLS | `monitor_private_link_scope_id` | `monitorPrivateLinkScopeId` | Unset (no Managed Private Endpoint) |

### Private DNS options for the inbound Grafana Private Endpoint

Choose one of three DNS patterns whenever `grafana_private_endpoint_subnet_id` (`grafanaPrivateEndpointSubnetId`) is set:

1. **Attach an existing central or hub zone (recommended for landing zones).** Set `grafana_private_dns_zone_id` (`grafanaPrivateDnsZoneId`) to your existing `privatelink.grafana.azure.com` Private DNS zone ARM ID. The stack creates the `default` Private DNS zone group on the Private Endpoint and does not create a duplicate zone.
2. **Create a stack-managed zone.** Set `create_grafana_private_dns_zone = true` (`createGrafanaPrivateDnsZone = true`). The stack creates `privatelink.grafana.azure.com` in the monitoring resource group, links it automatically to the Private Endpoint's VNet (deduplicated case-insensitively), links any additional VNets listed in `grafana_private_dns_zone_vnet_ids` (`grafanaPrivateDnsZoneVnetIds`), and attaches the zone group to the Private Endpoint.
3. **Azure Policy managed DNS.** Leave both DNS zone inputs unset. The stack creates the Private Endpoint without a `privateDnsZoneGroup` block so your organization's `DeployIfNotExists` policy can attach the central DNS zone without conflicting with Terraform or Bicep.

`grafana_private_dns_zone_id` and `create_grafana_private_dns_zone` are mutually exclusive.

## Post-deployment steps for AMPLS Managed Private Endpoints

When `monitor_private_link_scope_id` (`monitorPrivateLinkScopeId`) is configured, Azure Managed Grafana creates a Managed Private Endpoint named `ampls-mpe` targeting the `azuremonitor` subresource of your AMPLS. Azure requires explicit approval on the AMPLS side and a refresh on the Grafana side before KQL queries flow over the private link:

1. **Approve the pending private endpoint connection on the AMPLS** (run with an identity that has approval permission on the AMPLS):

```powershell
# List pending connections on the AMPLS and note the connection name.
az monitor private-link-scope private-endpoint-connection list `
  --resource-group "<ampls-rg>" `
  --scope-name "<ampls-name>" `
  --query "[].{Name:name,Status:properties.privateLinkServiceConnectionState.status,Description:properties.privateLinkServiceConnectionState.description}" `
  --output table

# Approve the connection requested by Managed Grafana.
az monitor private-link-scope private-endpoint-connection approve `
  --resource-group "<ampls-rg>" `
  --scope-name "<ampls-name>" `
  --name "<pending-connection-name>" `
  --description "Approved for Azure Managed Grafana observability queries"
```

2. **Refresh Grafana's Managed Private Endpoints** so Grafana picks up the approved state and DNS routing:

```powershell
az grafana mpe refresh `
  --resource-group "<monitoring-rg>" `
  --workspace-name "<grafana-name>"
```

3. **Confirm the connection state is `Approved`**:

```powershell
az grafana mpe list `
  --resource-group "<monitoring-rg>" `
  --workspace-name "<grafana-name>" `
  --output table
```

Until both approval and `az grafana mpe refresh` complete, Azure Monitor KQL panels against a `PrivateOnly` workspace will fail with network or access errors even when Log Analytics Reader RBAC is already in place.

## Provisioning dashboards when Grafana public access is disabled

Deploying Azure resources (`terraform/azure` or `infra/main.bicep`) only calls Azure Resource Manager (`management.azure.com`). Provisioning dashboards (`terraform/grafana` or `scripts/provision_grafana.ps1`) calls the Grafana data-plane API at `https://<grafana>.<region>.grafana.azure.com`.

When `grafana_public_network_access_enabled = false` (`grafanaPublicNetworkAccess = 'Disabled'`), run dashboard provisioning from a host that can resolve `privatelink.grafana.azure.com` and reach the Grafana Private Endpoint IP (for example a VNet-connected jumpbox, Azure Bastion host, self-hosted CI runner, or VPN/ExpressRoute workstation):

### Bicep two-step workflow

1. **Step 1 (ARM deployment, can run from outside the VNet):** Pass `-SkipGrafanaProvisioning` to `scripts/deploy_bicep.ps1`:

```powershell
pwsh -NoProfile -File .\scripts\deploy_bicep.ps1 `
  -SubscriptionId "<subscription-id>" `
  -ResourceGroup "<monitoring-rg>" `
  -ParametersFile .\infra\main.local.bicepparam `
  -SkipGrafanaProvisioning
```

2. **Step 2 (AMPLS approval + Grafana provisioning from a VNet-connected host):** Approve the AMPLS connection and run `az grafana mpe refresh` (if using AMPLS), then read the deployment outputs and invoke `scripts/provision_grafana.ps1` from inside the VNet:

```powershell
$outputs = az deployment group show `
  --resource-group "<monitoring-rg>" `
  --name ai-observability `
  --subscription "<subscription-id>" `
  --query properties.outputs `
  --output json | ConvertFrom-Json -AsHashtable -Depth 100

pwsh -NoProfile -File .\scripts\provision_grafana.ps1 `
  -Endpoint $outputs.grafanaEndpoint.value `
  -SubscriptionId "<subscription-id>" `
  -DashboardConfiguration $outputs.dashboardConfiguration.value
```

### Terraform two-stage workflow

1. **Stage 1 (`terraform/azure`):** Run `terraform init`, `plan`, and `apply` from any environment with Azure Resource Manager access.
2. **AMPLS approval and refresh (if configured):** Approve the pending connection on the AMPLS and run `az grafana mpe refresh`.
3. **Stage 2 (`terraform/grafana`):** Run `terraform init`, `plan`, and `apply` from a VNet-connected host or self-hosted runner that resolves and reaches the private `grafana_endpoint`.

## Worked example: monitoring a private Microsoft Foundry landing zone

This pattern applies to private Foundry architectures (such as `foundry-agent-accelerator` or hub-and-spoke AI landing zones) that already provision a VNet, a private-endpoint subnet, an existing Log Analytics workspace with `publicNetworkAccessForQuery = Disabled`, and a `PrivateOnly` AMPLS.

### Terraform (`terraform/azure/local.tfvars`)

```hcl
subscription_id         = "00000000-0000-0000-0000-000000000000"
resource_group_name     = "rg-ai-observability"
location                = "eastus"
grafana_admin_object_id = "00000000-0000-0000-0000-000000000000"
notification_email      = "alerts@example.invalid"

# Reuse the landing zone's existing private Log Analytics workspace instead of creating a new public workspace.
create_monitoring_workspace      = false
existing_monitoring_workspace_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs"

# Outbound private query path from Managed Grafana to the landing zone's AMPLS.
monitor_private_link_scope_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.Insights/privateLinkScopes/platform-ampls"

# Inbound Private Endpoint for Grafana with public access disabled.
grafana_public_network_access_enabled = false
grafana_private_endpoint_subnet_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet"
# Attach an existing hub privatelink.grafana.azure.com zone (or replace with create_grafana_private_dns_zone = true).
grafana_private_dns_zone_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/dns-rg/providers/Microsoft.Network/privateDnsZones/privatelink.grafana.azure.com"

monitored_accounts = {
  foundry = {
    resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/foundry-rg/providers/Microsoft.CognitiveServices/accounts/foundry-account"
    ptu_deployments = []
  }
}
```

### Bicep (`infra/main.local.bicepparam`)

```bicep
using './main.bicep'

param location = 'eastus'
param grafanaAdminObjectId = '00000000-0000-0000-0000-000000000000'
param notificationEmail = 'alerts@example.invalid'

// Reuse the landing zone's existing private Log Analytics workspace.
param createMonitoringWorkspace = false
param existingTelemetryWorkspaces = [
  {
    subscriptionId: '00000000-0000-0000-0000-000000000000'
    resourceGroup: 'platform-rg'
    name: 'platform-logs'
  }
]
param dashboardTelemetryWorkspaceResourceId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs'

// Outbound private query path from Managed Grafana to the landing zone's AMPLS.
param monitorPrivateLinkScopeId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.Insights/privateLinkScopes/platform-ampls'

// Inbound Private Endpoint for Grafana with public access disabled.
param grafanaPublicNetworkAccess = 'Disabled'
param grafanaPrivateEndpointSubnetId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet'
// Attach an existing hub privatelink.grafana.azure.com zone (or replace with createGrafanaPrivateDnsZone = true).
param grafanaPrivateDnsZoneId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/dns-rg/providers/Microsoft.Network/privateDnsZones/privatelink.grafana.azure.com'

param monitoredAccounts = [
  {
    subscriptionId: '00000000-0000-0000-0000-000000000000'
    resourceGroup: 'foundry-rg'
    name: 'foundry-account'
    ptuDeployments: []
  }
]

param foundryDashboardAccount = {
  subscriptionId: '00000000-0000-0000-0000-000000000000'
  resourceGroup: 'foundry-rg'
  name: 'foundry-account'
  region: 'eastus'
  deployment: '*'
}
```

## Permissions, constraints, and lifecycle notes

- **Additional permissions needed:** Creating the inbound Private Endpoint requires subnet join permission (`Microsoft.Network/virtualNetworks/subnets/join/action`) on the target subnet, Private Endpoint write permission in the monitoring resource group, and Private DNS zone write/link permissions when attaching or creating `privatelink.grafana.azure.com`. Approving the outbound Managed Private Endpoint requires approval permissions on the target AMPLS.
- **Same-subscription subnet:** `grafana_private_endpoint_subnet_id` (`grafanaPrivateEndpointSubnetId`) must be in the monitoring subscription. If the target VNet is in a different region than `location`, set `grafana_private_endpoint_location` (`grafanaPrivateEndpointLocation`) to the VNet's region.
- **AMPLS SKU and regional support:** Managed Private Endpoints require Azure Managed Grafana **Standard** SKU (already used by this stack) in a region that supports Managed Private Endpoints. Confirm regional availability before deploying.
- **Workspace reuse behavior:** When `create_monitoring_workspace = false` (`createMonitoringWorkspace = false`), no Log Analytics workspace or Application Insights resource is created, `application_insights_resource_id` (`applicationInsightsResourceId`) is empty/null, `telemetry_publisher_principals` (`telemetryPublisherPrincipals`) must remain empty, and optional agent log alerts (`enable_agent_alerts = true` / `enableAgentAlerts = true`) automatically scope to the reused workspace (unless `agent_alerts_workspace_resource_id` in Terraform targets another workspace listed in `existing_telemetry_workspace_ids`).
- **Upgrading existing Terraform deployments:** `terraform/azure/main.tf` includes `moved` blocks for the conditional workspace, Application Insights, and reader role assignments so existing Terraform state upgrades cleanly without replacing those resources when `create_monitoring_workspace` stays `true`.
- **Do not disable public access without a private path:** Both Terraform and Bicep reject `grafana_public_network_access_enabled = false` (`grafanaPublicNetworkAccess = 'Disabled'`) unless a Private Endpoint subnet is also configured.
