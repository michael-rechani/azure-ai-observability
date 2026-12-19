variable "subscription_id" {
  description = "Subscription containing monitoring resources and monitored accounts."
  type        = string
  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.subscription_id))
    error_message = "subscription_id must be a UUID."
  }
}

variable "resource_group_name" {
  description = "Resource group for the monitoring stack and alert rules."
  type        = string
}

variable "create_resource_group" {
  description = "Create and manage the monitoring resource group instead of using an existing one."
  type        = bool
  default     = false
}

variable "location" {
  description = "Azure region supporting Managed Grafana and Application Insights."
  type        = string
}

variable "name_prefix" {
  description = "Lowercase alphanumeric prefix for globally unique monitoring names."
  type        = string
  default     = "ai-observe"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,18}[a-z0-9]$", var.name_prefix))
    error_message = "name_prefix must be 2-20 lowercase letters, digits or hyphens, beginning with a letter and ending with a letter or digit."
  }
}

variable "grafana_admin_object_id" {
  description = "Entra object ID of Grafana administrator; the Terraform dashboard caller needs Grafana Admin."
  type        = string
  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.grafana_admin_object_id))
    error_message = "grafana_admin_object_id must be a UUID."
  }
}

variable "grafana_admin_principal_type" {
  type    = string
  default = "User"
  validation {
    condition     = contains(["User", "Group", "ServicePrincipal"], var.grafana_admin_principal_type)
    error_message = "grafana_admin_principal_type must be User, Group, or ServicePrincipal."
  }
}

variable "grafana_viewer_principals" {
  description = "Existing Entra principals to grant Grafana Viewer access; use object IDs and stable map keys."
  type = map(object({
    principal_id   = string
    principal_type = optional(string, "Group")
  }))
  default = {}
  validation {
    condition = alltrue([
      for principal in values(var.grafana_viewer_principals) :
      can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", principal.principal_id)) &&
      contains(["User", "Group", "ServicePrincipal"], principal.principal_type)
    ])
    error_message = "Each Grafana viewer needs an Entra object ID and a User, Group, or ServicePrincipal type."
  }
  validation {
    condition     = length(distinct([for principal in values(var.grafana_viewer_principals) : try(lower(principal.principal_id), "")])) == length(var.grafana_viewer_principals)
    error_message = "Each Grafana viewer principal must be listed only once."
  }
}

variable "notification_email" {
  description = "Email recipient for the action group; never commit your actual tfvars."
  type        = string
  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.notification_email))
    error_message = "notification_email must be a valid email address."
  }
}

variable "notification_secure_webhook" {
  description = "Optional Entra-authenticated HTTPS action-group receiver. Supply the receiver app registration's object ID and identifier URI; use a URL without credentials, query or fragment."
  type = object({
    service_uri    = string
    object_id      = string
    tenant_id      = string
    identifier_uri = string
  })
  default = null
  validation {
    condition = var.notification_secure_webhook == null ? true : (
      can(regex("(?i)^https://(\\[[0-9A-Fa-f:.]+\\]|[^/?#@:\\s]+)(:[0-9]+)?(/[^?#\\s]*)?$", var.notification_secure_webhook.service_uri)) &&
      !strcontains(var.notification_secure_webhook.service_uri, "\\")
    )
    error_message = "notification_secure_webhook.service_uri must be HTTPS with a host and no credentials, query, fragment, or whitespace."
  }
  validation {
    condition = var.notification_secure_webhook == null ? true : (
      can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.notification_secure_webhook.object_id)) &&
      can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.notification_secure_webhook.tenant_id)) &&
      var.notification_secure_webhook.object_id != "00000000-0000-0000-0000-000000000000" &&
      var.notification_secure_webhook.tenant_id != "00000000-0000-0000-0000-000000000000" &&
      trimspace(var.notification_secure_webhook.identifier_uri) != ""
    )
    error_message = "notification_secure_webhook requires nonzero object_id and tenant_id GUIDs and a nonempty identifier_uri."
  }
}

variable "grafana_major_version" {
  description = "Grafana major version supported by the locked AzureRM provider and target region."
  type        = number
  default     = 12
}

variable "retention_in_days" {
  type    = number
  default = 30
  validation {
    condition     = var.retention_in_days >= 30 && var.retention_in_days <= 730 && floor(var.retention_in_days) == var.retention_in_days
    error_message = "retention_in_days must be an integer between 30 and 730."
  }
}

variable "daily_quota_gb" {
  description = "Log Analytics daily ingestion cap; not a complete spending limit."
  type        = number
  default     = 1
  validation {
    condition     = var.daily_quota_gb >= 1
    error_message = "daily_quota_gb must be at least 1."
  }
}

variable "monitored_accounts" {
  description = "Existing accounts in the monitoring subscription. Stable map keys identify Terraform resources."
  type = map(object({
    resource_id     = string
    ptu_deployments = set(string)
  }))
  default = {}
  validation {
    condition = alltrue([
      for account in values(var.monitored_accounts) :
      can(regex("^/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+/providers/Microsoft\\.CognitiveServices/accounts/[^/]+$", account.resource_id)) &&
      alltrue([for deployment in account.ptu_deployments : can(regex("^[A-Za-z0-9_.-]+$", deployment))])
    ])
    error_message = "Each account needs an AI account ARM resource ID and concrete PTU deployment names (no wildcard)."
  }
  validation {
    condition     = alltrue([for account in values(var.monitored_accounts) : lower(split("/", account.resource_id)[2]) == lower(var.subscription_id)])
    error_message = "All monitored accounts must be in subscription_id. Deploy another stack for a different subscription."
  }
  validation {
    condition = alltrue([
      for account in values(var.monitored_accounts) : try(
        !contains([".", ".."], split("/", account.resource_id)[4]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", account.resource_id)[4])),
        false
      )
    ])
    error_message = "Each account must have a valid resource group name without path traversal, URI delimiters, backslashes, or control characters."
  }
  validation {
    condition     = length(distinct([for account in values(var.monitored_accounts) : lower(account.resource_id)])) == length(var.monitored_accounts)
    error_message = "Each monitored account must be listed only once."
  }
}

variable "existing_telemetry_workspace_ids" {
  description = "Existing workspace ARM IDs requiring Log Analytics Reader for Grafana."
  type        = set(string)
  default     = []
  validation {
    condition = alltrue([
      for id in var.existing_telemetry_workspace_ids :
      can(regex("^/subscriptions/[0-9a-fA-F-]{36}/resourceGroups/[^/]+/providers/Microsoft\\.OperationalInsights/workspaces/[^/]+$", id))
    ])
    error_message = "existing_telemetry_workspace_ids must contain valid workspace ARM IDs."
  }
}

variable "telemetry_publisher_principals" {
  description = "Stable map of existing Entra principals allowed to publish to the new Application Insights resource."
  type = map(object({
    principal_id   = string
    principal_type = optional(string, "ServicePrincipal")
  }))
  default = {}
  validation {
    condition = alltrue([
      for principal in values(var.telemetry_publisher_principals) :
      can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", principal.principal_id)) &&
      contains(["User", "Group", "ServicePrincipal"], principal.principal_type)
    ])
    error_message = "Each telemetry publisher needs an Entra object ID and a User, Group, or ServicePrincipal type."
  }
  validation {
    condition     = length(distinct([for principal in values(var.telemetry_publisher_principals) : lower(principal.principal_id)])) == length(var.telemetry_publisher_principals)
    error_message = "Each telemetry publisher principal must be listed only once."
  }
  validation {
    condition     = var.create_monitoring_workspace || length(var.telemetry_publisher_principals) == 0
    error_message = "telemetry_publisher_principals requires create_monitoring_workspace = true because no Application Insights resource is created when reusing an existing workspace."
  }
}

variable "create_monitoring_workspace" {
  description = "Create a new Log Analytics workspace and Application Insights resource. Set to false and supply existing_monitoring_workspace_id to reuse an existing workspace (such as a private landing-zone workspace)."
  type        = bool
  default     = true
}

variable "existing_monitoring_workspace_id" {
  description = "Existing Log Analytics workspace ARM resource ID used when create_monitoring_workspace is false."
  type        = string
  default     = null
  validation {
    condition = var.existing_monitoring_workspace_id == null || (
      can(regex("^/subscriptions/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/resourceGroups/[^/]+/providers/Microsoft\\.OperationalInsights/workspaces/[^/]+$", var.existing_monitoring_workspace_id)) &&
      try(
        !contains([".", ".."], split("/", var.existing_monitoring_workspace_id)[4]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", var.existing_monitoring_workspace_id)[4])) &&
        !contains([".", ".."], split("/", var.existing_monitoring_workspace_id)[8]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", var.existing_monitoring_workspace_id)[8])),
        false
      )
    )
    error_message = "existing_monitoring_workspace_id must be a valid Log Analytics workspace ARM resource ID."
  }
  validation {
    condition     = var.create_monitoring_workspace || var.existing_monitoring_workspace_id != null
    error_message = "existing_monitoring_workspace_id is required when create_monitoring_workspace is false."
  }
  validation {
    condition     = var.existing_monitoring_workspace_id == null || !var.create_monitoring_workspace
    error_message = "existing_monitoring_workspace_id can only be set when create_monitoring_workspace is false. Use existing_telemetry_workspace_ids for extra workspaces when creating a new monitoring workspace."
  }
}

variable "grafana_public_network_access_enabled" {
  description = "Allow public network access to Azure Managed Grafana. Set to false only with grafana_private_endpoint_subnet_id configured."
  type        = bool
  default     = true
  validation {
    condition     = var.grafana_public_network_access_enabled || var.grafana_private_endpoint_subnet_id != null
    error_message = "grafana_private_endpoint_subnet_id is required when grafana_public_network_access_enabled is false."
  }
}

variable "grafana_private_endpoint_subnet_id" {
  description = "Optional subnet ARM resource ID in subscription_id for an inbound Azure Managed Grafana Private Endpoint."
  type        = string
  default     = null
  validation {
    condition = var.grafana_private_endpoint_subnet_id == null || (
      can(regex("^/subscriptions/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+/subnets/[^/]+$", var.grafana_private_endpoint_subnet_id)) &&
      try(
        !contains([".", ".."], split("/", var.grafana_private_endpoint_subnet_id)[4]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", var.grafana_private_endpoint_subnet_id)[4])) &&
        !contains([".", ".."], split("/", var.grafana_private_endpoint_subnet_id)[8]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", var.grafana_private_endpoint_subnet_id)[8])) &&
        !contains([".", ".."], split("/", var.grafana_private_endpoint_subnet_id)[10]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", var.grafana_private_endpoint_subnet_id)[10])),
        false
      )
    )
    error_message = "grafana_private_endpoint_subnet_id must be a valid Azure subnet ARM resource ID."
  }
  validation {
    condition     = var.grafana_private_endpoint_subnet_id == null || try(lower(split("/", var.grafana_private_endpoint_subnet_id)[2]) == lower(var.subscription_id), false)
    error_message = "grafana_private_endpoint_subnet_id must be in subscription_id."
  }
}

variable "grafana_private_endpoint_location" {
  description = "Optional Azure region for the Grafana Private Endpoint when the target VNet is in a different region from var.location. Defaults to var.location."
  type        = string
  default     = null
  validation {
    condition     = var.grafana_private_endpoint_location == null || can(regex("^[A-Za-z0-9-]+$", var.grafana_private_endpoint_location))
    error_message = "grafana_private_endpoint_location must be a valid Azure region name."
  }
  validation {
    condition     = var.grafana_private_endpoint_location == null || var.grafana_private_endpoint_subnet_id != null
    error_message = "grafana_private_endpoint_location requires grafana_private_endpoint_subnet_id."
  }
}

variable "grafana_private_dns_zone_id" {
  description = "Optional existing privatelink.grafana.azure.com Private DNS zone ARM resource ID to attach to the Grafana Private Endpoint. Mutually exclusive with create_grafana_private_dns_zone."
  type        = string
  default     = null
  validation {
    condition = var.grafana_private_dns_zone_id == null || (
      can(regex("(?i)^/subscriptions/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/resourceGroups/[^/]+/providers/Microsoft\\.Network/privateDnsZones/privatelink\\.grafana\\.azure\\.com$", var.grafana_private_dns_zone_id)) &&
      try(
        !contains([".", ".."], split("/", var.grafana_private_dns_zone_id)[4]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", var.grafana_private_dns_zone_id)[4])),
        false
      )
    )
    error_message = "grafana_private_dns_zone_id must be a valid ARM resource ID for the privatelink.grafana.azure.com Private DNS zone."
  }
  validation {
    condition     = var.grafana_private_dns_zone_id == null || var.grafana_private_endpoint_subnet_id != null
    error_message = "grafana_private_dns_zone_id requires grafana_private_endpoint_subnet_id."
  }
  validation {
    condition     = var.grafana_private_dns_zone_id == null || !var.create_grafana_private_dns_zone
    error_message = "Set either grafana_private_dns_zone_id or create_grafana_private_dns_zone, not both."
  }
}

variable "create_grafana_private_dns_zone" {
  description = "Create a privatelink.grafana.azure.com Private DNS zone in the monitoring resource group and link it to the Private Endpoint VNet plus grafana_private_dns_zone_vnet_ids. Mutually exclusive with grafana_private_dns_zone_id."
  type        = bool
  default     = false
  validation {
    condition     = !var.create_grafana_private_dns_zone || var.grafana_private_endpoint_subnet_id != null
    error_message = "create_grafana_private_dns_zone requires grafana_private_endpoint_subnet_id."
  }
}

variable "grafana_private_dns_zone_vnet_ids" {
  description = "Additional virtual network ARM resource IDs to link when create_grafana_private_dns_zone is true. The Private Endpoint VNet is linked automatically."
  type        = set(string)
  default     = []
  validation {
    condition = alltrue([
      for id in var.grafana_private_dns_zone_vnet_ids :
      can(regex("^/subscriptions/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/resourceGroups/[^/]+/providers/Microsoft\\.Network/virtualNetworks/[^/]+$", id)) &&
      try(
        !contains([".", ".."], split("/", id)[4]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", id)[4])) &&
        !contains([".", ".."], split("/", id)[8]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", id)[8])),
        false
      )
    ])
    error_message = "grafana_private_dns_zone_vnet_ids must contain valid Azure virtual network ARM resource IDs."
  }
  validation {
    condition     = length(var.grafana_private_dns_zone_vnet_ids) == 0 || var.create_grafana_private_dns_zone
    error_message = "grafana_private_dns_zone_vnet_ids requires create_grafana_private_dns_zone = true."
  }
  validation {
    condition     = length(distinct([for id in var.grafana_private_dns_zone_vnet_ids : lower(id)])) == length(var.grafana_private_dns_zone_vnet_ids)
    error_message = "Each virtual network in grafana_private_dns_zone_vnet_ids must be listed only once."
  }
}

variable "monitor_private_link_scope_id" {
  description = "Optional Azure Monitor Private Link Scope (AMPLS) ARM resource ID for an outbound Managed Private Endpoint from Azure Managed Grafana. Approve the pending connection on the AMPLS and refresh Grafana Managed Private Endpoints after deployment."
  type        = string
  default     = null
  validation {
    condition = var.monitor_private_link_scope_id == null || (
      can(regex("^/subscriptions/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/resourceGroups/[^/]+/providers/Microsoft\\.Insights/privateLinkScopes/[^/]+$", var.monitor_private_link_scope_id)) &&
      try(
        !contains([".", ".."], split("/", var.monitor_private_link_scope_id)[4]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", var.monitor_private_link_scope_id)[4])) &&
        !contains([".", ".."], split("/", var.monitor_private_link_scope_id)[8]) &&
        !can(regex("[\\\\%?#\\x00-\\x1f\\x7f]", split("/", var.monitor_private_link_scope_id)[8])),
        false
      )
    )
    error_message = "monitor_private_link_scope_id must be a valid Azure Monitor Private Link Scope (Microsoft.Insights/privateLinkScopes) ARM resource ID."
  }
}

variable "enable_ptu_alerts" {
  type    = bool
  default = true
}

variable "ptu_utilization_threshold" {
  type    = number
  default = 85
  validation {
    condition     = var.ptu_utilization_threshold >= 1 && var.ptu_utilization_threshold <= 100
    error_message = "ptu_utilization_threshold must be between 1 and 100 percent."
  }
}

variable "enable_agent_alerts" {
  description = "Create optional agent failure-rate, p95 latency, and expected-traffic heartbeat log alerts."
  type        = bool
  default     = false
}

variable "agent_alerts_workspace_resource_id" {
  description = "Optional existing Log Analytics workspace ARM ID for agent log alerts; when null, alerts target the active monitoring workspace (existing_monitoring_workspace_id when create_monitoring_workspace is false, otherwise the new workspace). Must be listed in existing_telemetry_workspace_ids or match existing_monitoring_workspace_id when set."
  type        = string
  default     = null
  validation {
    condition = var.agent_alerts_workspace_resource_id == null ? true : can(regex(
      "(?i)^/subscriptions/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/resourcegroups/[^/]+/providers/microsoft\\.operationalinsights/workspaces/[^/]+$",
      var.agent_alerts_workspace_resource_id
    ))
    error_message = "agent_alerts_workspace_resource_id must be a valid Log Analytics workspace ARM resource ID."
  }
  validation {
    condition = var.agent_alerts_workspace_resource_id == null ? true : contains(
      [for id in concat(
        tolist(var.existing_telemetry_workspace_ids),
        var.existing_monitoring_workspace_id != null ? [var.existing_monitoring_workspace_id] : []
      ) : lower(id)],
      lower(var.agent_alerts_workspace_resource_id)
    )
    error_message = "agent_alerts_workspace_resource_id must also be listed in existing_telemetry_workspace_ids or match existing_monitoring_workspace_id so Grafana has Log Analytics Reader access on the same workspace."
  }
}

variable "agent_minimum_runs_for_failure_rate" {
  description = "Minimum sampled agent runs with a known outcome in ten minutes before calculating a failure rate."
  type        = number
  default     = 20
  validation {
    condition     = var.agent_minimum_runs_for_failure_rate >= 1 && floor(var.agent_minimum_runs_for_failure_rate) == var.agent_minimum_runs_for_failure_rate
    error_message = "agent_minimum_runs_for_failure_rate must be a positive integer."
  }
}

variable "agent_failure_rate_threshold_percent" {
  description = "Alert when the ten-minute agent failure rate exceeds this percentage."
  type        = number
  default     = 10
  validation {
    condition     = var.agent_failure_rate_threshold_percent > 0 && var.agent_failure_rate_threshold_percent <= 100
    error_message = "agent_failure_rate_threshold_percent must be greater than 0 and no more than 100."
  }
}

variable "agent_p95_latency_threshold_ms" {
  description = "Alert when the ten-minute retained-span agent p95 exceeds this duration."
  type        = number
  default     = 5000
  validation {
    condition     = var.agent_p95_latency_threshold_ms > 0
    error_message = "agent_p95_latency_threshold_ms must be greater than 0."
  }
}

variable "agent_expected_runs_per_15m" {
  description = "Expected minimum sampled agent runs in 15 minutes; heartbeat alerts are only appropriate when traffic is guaranteed."
  type        = number
  default     = 1
  validation {
    condition     = var.agent_expected_runs_per_15m >= 1 && floor(var.agent_expected_runs_per_15m) == var.agent_expected_runs_per_15m
    error_message = "agent_expected_runs_per_15m must be a positive integer."
  }
}

variable "monthly_ai_cost_budget_amount" {
  description = "Optional monthly Azure Cost Management budget amount in subscription billing currency; zero disables the budget."
  type        = number
  default     = 0
  validation {
    condition     = var.monthly_ai_cost_budget_amount >= 0
    error_message = "monthly_ai_cost_budget_amount cannot be negative."
  }
}

variable "cost_budget_start_date" {
  description = "UTC ISO-8601 budget start date, required when a monthly AI cost budget is enabled."
  type        = string
  default     = null
  validation {
    condition     = var.cost_budget_start_date == null || can(regex("^\\d{4}-\\d{2}-\\d{2}T00:00:00Z$", var.cost_budget_start_date))
    error_message = "cost_budget_start_date must use YYYY-MM-DDT00:00:00Z."
  }
}

variable "cost_budget_end_date" {
  description = "UTC ISO-8601 budget end date, required when a monthly AI cost budget is enabled."
  type        = string
  default     = null
  validation {
    condition     = var.cost_budget_end_date == null || can(regex("^\\d{4}-\\d{2}-\\d{2}T00:00:00Z$", var.cost_budget_end_date))
    error_message = "cost_budget_end_date must use YYYY-MM-DDT00:00:00Z."
  }
}

variable "cost_budget_threshold_percent" {
  description = "Actual spend percentage at which the optional monthly account-scope budget sends a notification."
  type        = number
  default     = 80
  validation {
    condition     = var.cost_budget_threshold_percent > 0 && var.cost_budget_threshold_percent <= 100
    error_message = "cost_budget_threshold_percent must be greater than 0 and no more than 100."
  }
}

variable "enable_cost_infinity" {
  description = "Opt in to direct Cost Management queries through the Grafana Infinity plugin: installs the plugin and creates an app registration, service principal and client secret with one read-only cost query action. Adds no cluster or storage, but is NOT secretless: Infinity signs in with that client secret, which Terraform rotates and exposes only as a sensitive output for the Grafana stage. Needs an Entra role that can create applications."
  type        = bool
  default     = false
}

variable "cost_infinity_secret_rotation_days" {
  description = "Days before Terraform replaces the Infinity client secret. The first apply after this period creates a new secret; the old one stays valid for 30 more days. Apply this stage and then the Grafana stage."
  type        = number
  default     = 90
  validation {
    condition     = var.cost_infinity_secret_rotation_days == floor(var.cost_infinity_secret_rotation_days) && var.cost_infinity_secret_rotation_days >= 7 && var.cost_infinity_secret_rotation_days <= 300
    error_message = "cost_infinity_secret_rotation_days must be a whole number from 7 to 300."
  }
}

variable "cost_infinity_scope" {
  description = "Where the Infinity service principal may query cost: subscription, or resourceGroupManaged (each monitored account's resource group). Both grant a custom role whose only action is Microsoft.CostManagement/query/read."
  type        = string
  default     = "subscription"
  validation {
    condition     = contains(["subscription", "resourceGroupManaged"], var.cost_infinity_scope)
    error_message = "cost_infinity_scope must be subscription or resourceGroupManaged."
  }
}
