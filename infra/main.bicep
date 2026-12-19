targetScope = 'resourceGroup'

@description('Region supporting Azure Managed Grafana Standard and Application Insights.')
param location string = resourceGroup().location

@minLength(2)
@maxLength(20)
param namePrefix string = 'ai-observe'

@description('Microsoft Entra object ID of the user, group, or service principal receiving Grafana Admin access.')
@minLength(36)
@maxLength(36)
param grafanaAdminObjectId string

@allowed(['User', 'Group', 'ServicePrincipal'])
param grafanaAdminPrincipalType string = 'User'

@description('Alert email recipient. Supply at deployment time; do not commit personal addresses.')
@minLength(3)
param notificationEmail string

type SecureWebhook = {
  @minLength(8)
  serviceUri: string
  @minLength(36)
  @maxLength(36)
  objectId: string
  @minLength(36)
  @maxLength(36)
  tenantId: string
  @minLength(1)
  identifierUri: string
}

@description('Optional Entra-authenticated HTTPS action-group receiver. Use the receiver app registration object ID and identifier URI; do not put credentials, a query, or a fragment in serviceUri.')
param notificationSecureWebhook SecureWebhook?

@description('Reject an invalid secure webhook URL or incomplete authentication configuration.')
@allowed([true])
param notificationSecureWebhookConfigured bool = any(notificationSecureWebhook == null ? true : (startsWith(toLower(notificationSecureWebhook!.serviceUri), 'https://') && !contains(notificationSecureWebhook!.serviceUri, '?') && !contains(notificationSecureWebhook!.serviceUri, '#') && !contains(notificationSecureWebhook!.serviceUri, '\\') && !contains(notificationSecureWebhook!.serviceUri, ' ') && !contains(notificationSecureWebhook!.serviceUri, '\t') && !contains(notificationSecureWebhook!.serviceUri, '\n') && !contains(notificationSecureWebhook!.serviceUri, '\r') && !contains(split(replace(toLower(notificationSecureWebhook!.serviceUri), 'https://', ''), '/')[0], '@') && length(split(replace(toLower(notificationSecureWebhook!.serviceUri), 'https://', ''), '/')[0]) > 0 && notificationSecureWebhook!.objectId != '00000000-0000-0000-0000-000000000000' && notificationSecureWebhook!.tenantId != '00000000-0000-0000-0000-000000000000' && !empty(trim(notificationSecureWebhook!.identifierUri))))

@description('Select a currently supported Grafana major version for the deployment region.')
param grafanaMajorVersion string = '12'

@minValue(30)
@maxValue(730)
param retentionInDays int = 30

@minValue(1)
param dailyQuotaGb int = 1

type AccountTarget = {
  subscriptionId: string
  resourceGroup: string
  name: string
  ptuDeployments: string[]
}

type WorkspaceTarget = {
  subscriptionId: string
  resourceGroup: string
  name: string
}

type Principal = {
  principalId: string
  principalType: string
}

type DashboardAccount = {
  subscriptionId: string
  resourceGroup: string
  name: string
  region: string
  deployment: string
}

@description('Existing Foundry/Azure OpenAI accounts. An empty ptuDeployments list skips PTU alerts for that account.')
param monitoredAccounts AccountTarget[] = []

@description('Existing Log Analytics workspaces used by your agents; the new workspace is authorized automatically.')
param existingTelemetryWorkspaces WorkspaceTarget[] = []

@description('Existing Entra users, groups, or service principals to grant Grafana Viewer access.')
param grafanaViewerPrincipals Principal[] = []

@description('Existing Entra principals allowed to publish to the new Application Insights resource.')
param telemetryPublisherPrincipals Principal[] = []

@description('PTU alerts require metric definitions and named provisioned deployments to exist already.')
param enablePtuAlerts bool = true

@minValue(1)
@maxValue(100)
param ptuUtilizationThreshold int = 85

@description('Enable agent alerts only after verifying the telemetry schema and expected traffic.')
param enableAgentAlerts bool = false

@description('Minimum sampled agent runs with a known outcome in ten minutes before calculating a failure rate.')
@minValue(1)
param agentMinimumRunsForFailureRate int = 20

@minValue(1)
@maxValue(100)
param agentFailureRateThresholdPercent int = 10

@minValue(1)
param agentP95LatencyThresholdMs int = 5000

@minValue(1)
param agentExpectedRunsPer15m int = 1

@description('A positive amount enables a monthly budget for the monitored accounts in the subscription billing currency.')
@minValue(0)
param monthlyAiCostBudgetAmount int = 0

param costBudgetStartDate string = ''
param costBudgetEndDate string = ''

@minValue(1)
@maxValue(100)
param costBudgetThresholdPercent int = 80

@description('Provision the Business overview dashboard (agent and PTU signals) when Grafana is provisioned from dashboardConfiguration. It has no cost panels.')
param enableBusinessOverview bool = false

@description('Opt in to direct Cost Management queries from Grafana through the Infinity plugin. This template creates the app registration and service principal (needs an Entra role that can create applications) and grants it one read-only action. It is NOT secretless: Infinity supports only a client secret, which Bicep cannot create, so the Grafana provisioning step creates it with your own sign-in and never returns it to this template.')
param enableCostInfinity bool = false

@description('Where Infinity may query cost: subscription or resourceGroupManaged (each monitored resource group). Both grant a custom role whose only action is Microsoft.CostManagement/query/read.')
@allowed(['subscription', 'resourceGroupManaged'])
param costInfinityScope string = 'subscription'

@description('Reject incomplete Infinity settings before any application or role is created.')
@allowed([true])
param costInfinityConfigured bool = any(!enableCostInfinity || costInfinityScope == 'subscription' || length(monitoredAccounts) > 0)

@description('With enableCostInfinity, have the Grafana provisioning step create an alert rule that fires when the Infinity data source can no longer query Cost Management (for example an expired client secret). It still needs a contact point that routes component=cost-infinity.')
param enableCostInfinityAlert bool = true

@description('How often the Infinity alert rule queries Cost Management, in minutes. Every evaluation is one Cost Management query.')
@minValue(5)
@maxValue(1440)
param costInfinityAlertIntervalMinutes int = 60

@description('How long the Infinity query must keep failing before the alert fires, in minutes. It absorbs Cost Management throttling (HTTP 429) and one-off failures.')
@minValue(0)
@maxValue(1440)
param costInfinityAlertPendingMinutes int = 60

@description('Initial account controls for the Foundry overview dashboard.')
param foundryDashboardAccount DashboardAccount?

@description('Initial account and deployment controls for the OpenAI PTU dashboard.')
param ptuDashboardAccount DashboardAccount?

@description('Existing telemetry workspace ARM ID for dashboards and agent alerts, or empty to use the new monitoring workspace. Required when createMonitoringWorkspace is false.')
param dashboardTelemetryWorkspaceResourceId string = ''

@description('Create a new Log Analytics workspace and Application Insights resource. Set to false to reuse an existing Log Analytics workspace listed in existingTelemetryWorkspaces and dashboardTelemetryWorkspaceResourceId.')
param createMonitoringWorkspace bool = true

@description('Reject incomplete workspace reuse settings before resources are deployed.')
@allowed([true])
param monitoringWorkspaceConfigured bool = any(createMonitoringWorkspace || (!empty(dashboardTelemetryWorkspaceResourceId) && empty(telemetryPublisherPrincipals)))

@description('Control public network access to Azure Managed Grafana. Disabled requires grafanaPrivateEndpointSubnetId.')
@allowed(['Enabled', 'Disabled'])
param grafanaPublicNetworkAccess string = 'Enabled'

@description('Optional subnet ARM resource ID in the monitoring subscription for an inbound Azure Managed Grafana Private Endpoint.')
param grafanaPrivateEndpointSubnetId string = ''

@description('Optional Azure region for the Grafana Private Endpoint when the target VNet is in another region. Defaults to location.')
param grafanaPrivateEndpointLocation string = ''

@description('Optional existing privatelink.grafana.azure.com Private DNS zone ARM resource ID to attach to the Grafana Private Endpoint. Mutually exclusive with createGrafanaPrivateDnsZone.')
param grafanaPrivateDnsZoneId string = ''

@description('Create a privatelink.grafana.azure.com Private DNS zone in the monitoring resource group and link it to the Private Endpoint VNet plus grafanaPrivateDnsZoneVnetIds. Mutually exclusive with grafanaPrivateDnsZoneId.')
param createGrafanaPrivateDnsZone bool = false

@description('Additional virtual network ARM resource IDs to link when createGrafanaPrivateDnsZone is true. The Private Endpoint VNet is linked automatically.')
param grafanaPrivateDnsZoneVnetIds string[] = []

@description('Optional Azure Monitor Private Link Scope (AMPLS) ARM resource ID for an outbound Managed Private Endpoint from Azure Managed Grafana. Approve the pending connection on the AMPLS and refresh Grafana Managed Private Endpoints after deployment.')
param monitorPrivateLinkScopeId string = ''

@description('Reject incomplete or conflicting private networking settings before resources are deployed.')
@allowed([true])
param privateNetworkingConfigured bool = any((grafanaPublicNetworkAccess == 'Enabled' || !empty(grafanaPrivateEndpointSubnetId)) && (empty(grafanaPrivateEndpointLocation) || !empty(grafanaPrivateEndpointSubnetId)) && (!createGrafanaPrivateDnsZone || !empty(grafanaPrivateEndpointSubnetId)) && (empty(grafanaPrivateDnsZoneId) || !empty(grafanaPrivateEndpointSubnetId)) && !(createGrafanaPrivateDnsZone && !empty(grafanaPrivateDnsZoneId)) && (empty(grafanaPrivateDnsZoneVnetIds) || createGrafanaPrivateDnsZone))

var suffix = uniqueString(resourceGroup().id)
var monitoringReaderRole = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '43d0d8ad-25c7-4714-9337-8ba259a9fe05')
var logAnalyticsReaderRole = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '73c42c96-874c-492b-b04d-ab87d138a893')
var grafanaAdminRole = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '22926164-76b3-42b3-bc55-97df8dab3e41')
var grafanaViewerRole = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '60921a7e-fef1-4a43-9b16-a26c52ad4769')
var metricsPublisherRole = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '3913510d-42f4-4e42-8a64-420c390055eb')
var effectiveWorkspaceResourceId = createMonitoringWorkspace ? workspace.id : dashboardTelemetryWorkspaceResourceId
var telemetryWorkspaceResourceId = empty(dashboardTelemetryWorkspaceResourceId) ? effectiveWorkspaceResourceId : dashboardTelemetryWorkspaceResourceId
var grafanaPrivateEndpointEnabled = !empty(grafanaPrivateEndpointSubnetId)
var effectiveGrafanaPrivateEndpointLocation = empty(grafanaPrivateEndpointLocation) ? location : grafanaPrivateEndpointLocation
var grafanaPeSubnetSegments = split(grafanaPrivateEndpointSubnetId, '/')
var grafanaPeVnetId = grafanaPrivateEndpointEnabled && length(grafanaPeSubnetSegments) >= 9 ? join(take(grafanaPeSubnetSegments, 9), '/') : ''
var grafanaDnsExtraVnetIds = [for id in grafanaPrivateDnsZoneVnetIds: toLower(id)]
var grafanaDnsVnetCandidates = createGrafanaPrivateDnsZone ? concat(!empty(grafanaPeVnetId) ? [toLower(grafanaPeVnetId)] : [], grafanaDnsExtraVnetIds) : []
var grafanaDnsVnetLinks = union(grafanaDnsVnetCandidates, [])
var effectiveGrafanaPrivateDnsZoneId = createGrafanaPrivateDnsZone ? grafanaPrivateDnsZone.id : grafanaPrivateDnsZoneId
var monitoredAccountIds = [for account in monitoredAccounts: resourceId(account.subscriptionId, account.resourceGroup, 'Microsoft.CognitiveServices/accounts', account.name)]
var costAccountGroupTargets = [for account in monitoredAccounts: {
  subscriptionId: toLower(account.subscriptionId)
  name: toLower(account.resourceGroup)
}]
var costAccountGroups = union(costAccountGroupTargets, [])
var agentAlertRules = [
  {
    name: 'failure-rate'
    description: 'Agent failure rate exceeded its threshold after the minimum known-outcome run count was observed.'
    query: replace(loadTextContent('../queries/alerts/agent-failure-rate.kql'), '\${minimum_agent_runs}', string(agentMinimumRunsForFailureRate))
    measure: 'FailureRatePercent'
    operator: 'GreaterThan'
    threshold: agentFailureRateThresholdPercent
    window: 'PT10M'
    dimensions: [{ name: 'Agent', operator: 'Include', values: ['*'] }]
  }
  {
    name: 'p95-latency'
    description: 'Retained-span p95 agent run latency exceeded its threshold.'
    query: loadTextContent('../queries/alerts/agent-p95-latency.kql')
    measure: 'P95Ms'
    operator: 'GreaterThan'
    threshold: agentP95LatencyThresholdMs
    window: 'PT10M'
    dimensions: [{ name: 'Agent', operator: 'Include', values: ['*'] }]
  }
  {
    name: 'heartbeat'
    description: 'Expected agent telemetry was not observed in the last fifteen minutes.'
    query: loadTextContent('../queries/alerts/agent-heartbeat.kql')
    measure: 'ObservedRuns'
    operator: 'LessThan'
    threshold: agentExpectedRunsPer15m
    window: 'PT15M'
    dimensions: []
  }
]

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = if (createMonitoringWorkspace && monitoringWorkspaceConfigured) {
  name: '${namePrefix}-logs-${suffix}'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: retentionInDays
    workspaceCapping: {
      dailyQuotaGb: dailyQuotaGb
    }
    publicNetworkAccessForIngestion: 'Enabled'
    publicNetworkAccessForQuery: 'Enabled'
  }
}

resource insights 'Microsoft.Insights/components@2020-02-02' = if (createMonitoringWorkspace && monitoringWorkspaceConfigured) {
  name: '${namePrefix}-appinsights'
  location: location
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: workspace.id
    DisableLocalAuth: true
    publicNetworkAccessForIngestion: 'Enabled'
    publicNetworkAccessForQuery: 'Enabled'
  }
}

resource grafana 'Microsoft.Dashboard/grafana@2025-08-01' = {
  name: '${namePrefix}-${take(suffix, 8)}'
  location: location
  identity: {
    type: 'SystemAssigned'
  }
  sku: {
    name: 'Standard'
  }
  properties: {
    grafanaMajorVersion: grafanaMajorVersion
    apiKey: 'Disabled'
    creatorCanAdmin: 'Disabled'
    publicNetworkAccess: grafanaPublicNetworkAccess
    deterministicOutboundIP: 'Disabled'
    zoneRedundancy: 'Disabled'
    grafanaPlugins: enableCostInfinity ? {
      'yesoreyeram-infinity-datasource': {}
    } : null
    grafanaConfigurations: {
      snapshots: {
        externalEnabled: false
      }
      users: {
        viewersCanEdit: false
        editorsCanAdmin: false
      }
    }
  }
}

resource grafanaPrivateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = if (createGrafanaPrivateDnsZone && privateNetworkingConfigured) {
  name: 'privatelink.grafana.azure.com'
  location: 'global'
}

resource grafanaPrivateDnsZoneVnetLinks 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [for vnetId in grafanaDnsVnetLinks: if (createGrafanaPrivateDnsZone && privateNetworkingConfigured) {
  parent: grafanaPrivateDnsZone
  name: 'vnet-${uniqueString(vnetId)}'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: {
      id: vnetId
    }
  }
}]

resource grafanaPrivateEndpoint 'Microsoft.Network/privateEndpoints@2024-05-01' = if (grafanaPrivateEndpointEnabled && privateNetworkingConfigured) {
  name: '${grafana.name}-pe'
  location: effectiveGrafanaPrivateEndpointLocation
  properties: {
    subnet: {
      id: grafanaPrivateEndpointSubnetId
    }
    privateLinkServiceConnections: [
      {
        name: '${grafana.name}-psc'
        properties: {
          privateLinkServiceId: grafana.id
          groupIds: [
            'grafana'
          ]
        }
      }
    ]
  }
}

resource grafanaPrivateDnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-05-01' = if (grafanaPrivateEndpointEnabled && privateNetworkingConfigured && (createGrafanaPrivateDnsZone || !empty(grafanaPrivateDnsZoneId))) {
  parent: grafanaPrivateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'privatelink-grafana-azure-com'
        properties: {
          privateDnsZoneId: effectiveGrafanaPrivateDnsZoneId
        }
      }
    ]
  }
}

resource grafanaAmplsManagedPrivateEndpoint 'Microsoft.Dashboard/grafana/managedPrivateEndpoints@2025-08-01' = if (!empty(monitorPrivateLinkScopeId)) {
  parent: grafana
  name: 'ampls-mpe'
  location: location
  properties: {
    groupIds: [
      'azuremonitor'
    ]
    privateLinkResourceId: monitorPrivateLinkScopeId
    requestMessage: 'Azure Managed Grafana private query access for Azure AI observability'
  }
}

resource grafanaAdmin 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(grafana.id, grafanaAdminObjectId, grafanaAdminRole)
  scope: grafana
  properties: {
    principalId: grafanaAdminObjectId
    principalType: grafanaAdminPrincipalType
    roleDefinitionId: grafanaAdminRole
  }
}

resource grafanaViewers 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for principal in grafanaViewerPrincipals: {
  name: guid(grafana.id, principal.principalId, grafanaViewerRole)
  scope: grafana
  properties: {
    principalId: principal.principalId
    principalType: principal.principalType
    roleDefinitionId: grafanaViewerRole
  }
}]

resource telemetryPublishers 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for principal in telemetryPublisherPrincipals: if (createMonitoringWorkspace && monitoringWorkspaceConfigured) {
  name: guid(insights.id, principal.principalId, metricsPublisherRole)
  scope: insights
  properties: {
    principalId: principal.principalId
    principalType: principal.principalType
    roleDefinitionId: metricsPublisherRole
  }
}]

resource workspaceReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (createMonitoringWorkspace && monitoringWorkspaceConfigured) {
  name: guid(workspace.id, grafana.id, logAnalyticsReaderRole)
  scope: workspace
  properties: {
    principalId: grafana.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: logAnalyticsReaderRole
  }
}

resource insightsReader 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (createMonitoringWorkspace && monitoringWorkspaceConfigured) {
  name: guid(insights.id, grafana.id, monitoringReaderRole)
  scope: insights
  properties: {
    principalId: grafana.identity.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: monitoringReaderRole
  }
}

resource actionGroup 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: '${namePrefix}-alerts'
  location: 'global'
  properties: {
    groupShortName: 'AIObserve'
    enabled: true
    emailReceivers: [
      {
        name: 'operator'
        emailAddress: notificationEmail
        useCommonAlertSchema: true
      }
    ]
    webhookReceivers: notificationSecureWebhookConfigured && notificationSecureWebhook != null ? [
      {
        name: 'secure-webhook'
        serviceUri: notificationSecureWebhook!.serviceUri
        useCommonAlertSchema: true
        useAadAuth: true
        objectId: notificationSecureWebhook!.objectId
        tenantId: notificationSecureWebhook!.tenantId
        identifierUri: notificationSecureWebhook!.identifierUri
      }
    ] : []
  }
}

module accounts 'modules/account.bicep' = [for account in monitoredAccounts: {
  name: 'account-${uniqueString(account.subscriptionId, account.resourceGroup, account.name)}'
  scope: resourceGroup(account.subscriptionId, account.resourceGroup)
  params: {
    accountName: account.name
    grafanaPrincipalId: grafana.identity.principalId
    actionGroupId: actionGroup.id
    ptuDeployments: account.ptuDeployments
    enableAlerts: enablePtuAlerts
    utilizationThreshold: ptuUtilizationThreshold
  }
}]

module telemetryReaders 'modules/workspace-reader.bicep' = [for target in existingTelemetryWorkspaces: {
  name: 'logs-${uniqueString(target.subscriptionId, target.resourceGroup, target.name)}'
  scope: resourceGroup(target.subscriptionId, target.resourceGroup)
  params: {
    workspaceName: target.name
    grafanaPrincipalId: grafana.identity.principalId
  }
}]

resource agentAlerts 'Microsoft.Insights/scheduledQueryRules@2023-12-01' = [for rule in agentAlertRules: if (enableAgentAlerts) {
  name: '${namePrefix}-${take(suffix, 8)}-agent-${rule.name}'
  location: location
  kind: 'LogAlert'
  properties: {
    description: rule.description
    enabled: true
    evaluationFrequency: 'PT5M'
    windowSize: rule.window
    scopes: [telemetryWorkspaceResourceId]
    severity: 2
    autoMitigate: true
    skipQueryValidation: false
    criteria: {
      allOf: [{
        query: rule.query
        metricMeasureColumn: rule.measure
        timeAggregation: 'Average'
        operator: rule.operator
        threshold: rule.threshold
        dimensions: rule.dimensions
      }]
    }
    actions: {
      actionGroups: [actionGroup.id]
    }
  }
}]

module costInfinityPrincipal 'modules/cost-infinity-principal.bicep' = if (enableCostInfinity && costInfinityConfigured) {
  name: '${namePrefix}-cost-infinity-principal'
  params: {
    displayName: '${namePrefix}-cost-query'
    uniqueName: '${namePrefix}-cost-query-${uniqueString(tenant().tenantId, subscription().id, resourceGroup().id)}'
    ownerObjectId: deployer().objectId
  }
}

module costInfinitySubscriptionQuery 'modules/cost-subscription-query.bicep' = if (enableCostInfinity && costInfinityScope == 'subscription') {
  name: '${namePrefix}-cost-infinity-subscription'
  scope: subscription()
  params: {
    stackResourceGroupId: resourceGroup().id
    namePrefix: namePrefix
    principalId: costInfinityPrincipal!.outputs.servicePrincipalObjectId
  }
}

module costInfinityGroupReaders 'modules/cost-group-reader.bicep' = [for group in costAccountGroups: if (enableCostInfinity && costInfinityScope == 'resourceGroupManaged') {
  name: '${namePrefix}-cost-infinity-rg-${uniqueString(resourceGroup().id, namePrefix, group.name)}'
  scope: subscription()
  params: {
    resourceGroupName: group.name
    stackResourceGroupId: resourceGroup().id
    namePrefix: namePrefix
    principalId: costInfinityPrincipal!.outputs.servicePrincipalObjectId
    subscriptionMatches: group.subscriptionId == toLower(subscription().subscriptionId)
    roleLabel: 'infinity-cost'
  }
}]

module budget 'modules/budget.bicep' = if (monthlyAiCostBudgetAmount > 0) {
  name: '${namePrefix}-budget'
  scope: subscription()
  params: {
    name: '${namePrefix}-ai-accounts-monthly'
    accountIds: monitoredAccountIds
    amount: monthlyAiCostBudgetAmount
    startDate: costBudgetStartDate
    endDate: costBudgetEndDate
    thresholdPercent: costBudgetThresholdPercent
    notificationEmail: notificationEmail
    actionGroupId: actionGroup.id
  }
}

output grafanaEndpoint string = grafana.properties.endpoint
output grafanaName string = grafana.name
output grafanaPrincipalId string = grafana.identity.principalId
output workspaceResourceId string = effectiveWorkspaceResourceId
output applicationInsightsResourceId string = createMonitoringWorkspace ? insights.id : ''
output actionGroupResourceId string = actionGroup.id
output grafanaPrivateEndpointId string = grafanaPrivateEndpointEnabled ? grafanaPrivateEndpoint.id : ''
output grafanaPrivateDnsZoneId string = effectiveGrafanaPrivateDnsZoneId
output grafanaAmplsManagedPrivateEndpointId string = !empty(monitorPrivateLinkScopeId) ? grafanaAmplsManagedPrivateEndpoint.id : ''
output dashboardConfiguration object = {
  monitoringWorkspaceResourceId: effectiveWorkspaceResourceId
  telemetryWorkspaceResourceId: telemetryWorkspaceResourceId
  foundryAccount: foundryDashboardAccount
  ptuAccount: ptuDashboardAccount
  alertThresholds: {
    ptuUtilizationThreshold: ptuUtilizationThreshold
    agentFailureRateThresholdPercent: agentFailureRateThresholdPercent
    agentP95LatencyThresholdMs: agentP95LatencyThresholdMs
  }
  enableBusinessOverview: enableBusinessOverview
  enableCostInfinityDashboard: enableCostInfinity
  enableCostInfinityAlert: enableCostInfinity && enableCostInfinityAlert
  costInfinityAlertIntervalMinutes: costInfinityAlertIntervalMinutes
  costInfinityAlertPendingMinutes: costInfinityAlertPendingMinutes
  costInfinityTenantId: enableCostInfinity ? tenant().tenantId : ''
  costInfinityClientId: enableCostInfinity && costInfinityConfigured ? costInfinityPrincipal!.outputs.clientId : ''
  costInfinityScope: enableCostInfinity ? (costInfinityScope == 'subscription' || length(monitoredAccounts) == 0 ? subscription().id : '${subscription().id}/resourceGroups/${monitoredAccounts[0].resourceGroup}') : ''
}
