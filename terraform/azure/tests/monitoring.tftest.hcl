mock_provider "azapi" {}

mock_provider "time" {}

mock_provider "azuread" {
  mock_data "azuread_client_config" {
    defaults = {
      object_id = "00000000-0000-0000-0000-0000000000b1"
    }
  }
}

mock_provider "azurerm" {
  mock_data "azurerm_resource_group" {
    defaults = {
      id   = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/monitoring"
      name = "monitoring"
    }
  }
  mock_resource "azurerm_log_analytics_workspace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/monitoring/providers/Microsoft.OperationalInsights/workspaces/logs"
    }
  }
  mock_resource "azurerm_application_insights" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/monitoring/providers/Microsoft.Insights/components/insights"
    }
  }
  mock_resource "azurerm_monitor_action_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/monitoring/providers/Microsoft.Insights/actionGroups/alerts"
    }
  }
  mock_resource "azurerm_dashboard_grafana" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/monitoring/providers/Microsoft.Dashboard/grafana/grafana"
      identity = {
        principal_id = "00000000-0000-0000-0000-000000000006"
        tenant_id    = "00000000-0000-0000-0000-000000000007"
      }
    }
  }
  mock_resource "azurerm_private_endpoint" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/monitoring/providers/Microsoft.Network/privateEndpoints/grafana-pe"
    }
  }
  mock_resource "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/monitoring/providers/Microsoft.Network/privateDnsZones/privatelink.grafana.azure.com"
    }
  }
  mock_resource "azurerm_dashboard_grafana_managed_private_endpoint" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/monitoring/providers/Microsoft.Dashboard/grafana/grafana/managedPrivateEndpoints/ampls-mpe"
    }
  }
}

variables {
  subscription_id         = "00000000-0000-0000-0000-000000000000"
  resource_group_name     = "monitoring"
  location                = "eastus"
  grafana_admin_object_id = "00000000-0000-0000-0000-000000000001"
  notification_email      = "demo@example.invalid"
}

run "ptu_alerts_for_provisioned_deployments" {
  command = plan
  variables {
    monitored_accounts = {
      foundry = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/foundry/providers/Microsoft.CognitiveServices/accounts/foundry"
        ptu_deployments = []
      }
      ptu = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/openai/providers/Microsoft.CognitiveServices/accounts/openai"
        ptu_deployments = ["gpt-ptu"]
      }
    }
  }
  assert {
    condition     = length(azurerm_monitor_metric_alert.utilization) == 1 && length(azurerm_monitor_metric_alert.throttling) == 1
    error_message = "Only accounts with provisioned deployments should receive alerts."
  }
  assert {
    condition     = one(azurerm_monitor_metric_alert.utilization["ptu"].criteria).metric_name == "AzureOpenAIProvisionedManagedUtilizationV2"
    error_message = "Utilization alert must use the current V2 metric."
  }
  assert {
    condition = anytrue([
      for dimension in one(azurerm_monitor_metric_alert.throttling["ptu"].criteria).dimension :
      dimension.name == "StatusCode" && contains(dimension.values, "429")
    ])
    error_message = "Throttling alert must filter on HTTP 429."
  }
}

run "alerts_can_be_disabled" {
  command = plan
  variables {
    enable_ptu_alerts = false
    monitored_accounts = {
      ptu = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/openai/providers/Microsoft.CognitiveServices/accounts/openai"
        ptu_deployments = ["gpt-ptu"]
      }
    }
  }
  assert {
    condition     = length(azurerm_monitor_metric_alert.utilization) == 0 && length(azurerm_monitor_metric_alert.throttling) == 0
    error_message = "Disabling alerts must omit both PTU rules."
  }
}

run "secure_webhook_is_opt_in_and_keeps_email" {
  command = plan
  assert {
    condition = (
      length(azurerm_monitor_action_group.notifications.webhook_receiver) == 0 &&
      one(azurerm_monitor_action_group.notifications.email_receiver).name == "operator" &&
      one(azurerm_monitor_action_group.notifications.email_receiver).use_common_alert_schema
    )
    error_message = "Email must remain enabled with no webhook by default."
  }
}

run "secure_webhook_uses_entra_and_common_alert_schema" {
  command = plan
  variables {
    notification_secure_webhook = {
      service_uri    = "https://receiver.example.com/alerts"
      object_id      = "11111111-1111-1111-1111-111111111111"
      tenant_id      = "22222222-2222-2222-2222-222222222222"
      identifier_uri = "api://33333333-3333-3333-3333-333333333333"
    }
  }
  assert {
    condition = (
      one(azurerm_monitor_action_group.notifications.webhook_receiver).name == "secure-webhook" &&
      one(azurerm_monitor_action_group.notifications.webhook_receiver).service_uri == var.notification_secure_webhook.service_uri &&
      one(azurerm_monitor_action_group.notifications.webhook_receiver).use_common_alert_schema &&
      one(one(azurerm_monitor_action_group.notifications.webhook_receiver).aad_auth).object_id == var.notification_secure_webhook.object_id &&
      one(one(azurerm_monitor_action_group.notifications.webhook_receiver).aad_auth).tenant_id == var.notification_secure_webhook.tenant_id &&
      one(one(azurerm_monitor_action_group.notifications.webhook_receiver).aad_auth).identifier_uri == var.notification_secure_webhook.identifier_uri &&
      length(azurerm_monitor_action_group.notifications.email_receiver) == 1
    )
    error_message = "The action group must retain email and configure the optional secure webhook and Entra authentication."
  }
}

run "reject_secure_webhook_url_with_query" {
  command = plan
  variables {
    notification_secure_webhook = {
      service_uri    = "https://receiver.example.com/alerts?token=value"
      object_id      = "11111111-1111-1111-1111-111111111111"
      tenant_id      = "22222222-2222-2222-2222-222222222222"
      identifier_uri = "api://33333333-3333-3333-3333-333333333333"
    }
  }
  expect_failures = [var.notification_secure_webhook]
}

run "reject_secure_webhook_missing_auth" {
  command = plan
  variables {
    notification_secure_webhook = {
      service_uri    = "https://receiver.example.com/alerts"
      object_id      = "00000000-0000-0000-0000-000000000000"
      tenant_id      = "22222222-2222-2222-2222-222222222222"
      identifier_uri = "api://33333333-3333-3333-3333-333333333333"
    }
  }
  expect_failures = [var.notification_secure_webhook]
}

run "agent_alerts_are_opt_in" {
  command = plan
  assert {
    condition = (
      length(azurerm_monitor_scheduled_query_rules_alert_v2.agent_failure_rate) == 0 &&
      length(azurerm_monitor_scheduled_query_rules_alert_v2.agent_p95_latency) == 0 &&
      length(azurerm_monitor_scheduled_query_rules_alert_v2.agent_heartbeat) == 0
    )
    error_message = "Agent log alerts must remain disabled until telemetry and traffic expectations are validated."
  }
}

run "agent_alerts_use_explicit_windows_and_action_group" {
  command = apply
  variables {
    enable_agent_alerts = true
  }
  assert {
    condition = (
      length(azurerm_monitor_scheduled_query_rules_alert_v2.agent_failure_rate) == 1 &&
      length(azurerm_monitor_scheduled_query_rules_alert_v2.agent_p95_latency) == 1 &&
      length(azurerm_monitor_scheduled_query_rules_alert_v2.agent_heartbeat) == 1
    )
    error_message = "Enabling agent alerting must create failure-rate, p95 latency, and heartbeat rules."
  }
  assert {
    condition = (
      one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_failure_rate).window_duration == "PT10M" &&
      one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_heartbeat).window_duration == "PT15M"
    )
    error_message = "Agent alerts must use bounded windows matching their KQL query periods."
  }
  assert {
    condition = (
      one(one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_failure_rate).scopes) == azurerm_log_analytics_workspace.monitoring[0].id &&
      one(one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_p95_latency).scopes) == azurerm_log_analytics_workspace.monitoring[0].id &&
      one(one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_heartbeat).scopes) == azurerm_log_analytics_workspace.monitoring[0].id &&
      output.agent_alerts_workspace_resource_id == azurerm_log_analytics_workspace.monitoring[0].id
    )
    error_message = "Without an override, agent alerts must target the monitoring workspace created by this stack."
  }
  assert {
    condition = output.alert_thresholds == {
      ptu_utilization_threshold            = 85
      agent_failure_rate_threshold_percent = 10
      agent_p95_latency_threshold_ms       = 5000
    }
    error_message = "alert_thresholds output must expose the configured alert thresholds."
  }
}

run "agent_alerts_can_target_an_existing_telemetry_workspace" {
  command = plan
  variables {
    enable_agent_alerts                  = true
    existing_telemetry_workspace_ids     = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/apps/providers/Microsoft.OperationalInsights/workspaces/agents"]
    agent_alerts_workspace_resource_id   = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/apps/providers/Microsoft.OperationalInsights/workspaces/agents"
    ptu_utilization_threshold            = 90
    agent_failure_rate_threshold_percent = 15
    agent_p95_latency_threshold_ms       = 3000
  }
  assert {
    condition = (
      one(one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_failure_rate).scopes) == var.agent_alerts_workspace_resource_id &&
      one(one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_p95_latency).scopes) == var.agent_alerts_workspace_resource_id &&
      one(one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_heartbeat).scopes) == var.agent_alerts_workspace_resource_id &&
      output.agent_alerts_workspace_resource_id == var.agent_alerts_workspace_resource_id
    )
    error_message = "Agent alerts must target the configured existing telemetry workspace when agent_alerts_workspace_resource_id is set."
  }
  assert {
    condition = output.alert_thresholds == {
      ptu_utilization_threshold            = 90
      agent_failure_rate_threshold_percent = 15
      agent_p95_latency_threshold_ms       = 3000
    }
    error_message = "alert_thresholds output must reflect overridden alert threshold variables."
  }
}

run "reject_invalid_agent_alerts_workspace_id" {
  command = plan
  variables {
    agent_alerts_workspace_resource_id = "not-a-workspace-arm-id"
  }
  expect_failures = [var.agent_alerts_workspace_resource_id]
}

run "reject_unlisted_agent_alerts_workspace" {
  command = plan
  variables {
    enable_agent_alerts                = true
    agent_alerts_workspace_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/apps/providers/Microsoft.OperationalInsights/workspaces/agents"
  }
  expect_failures = [var.agent_alerts_workspace_resource_id]
}

run "ai_cost_budget_is_opt_in_and_scoped_to_accounts" {
  command = plan
  variables {
    monthly_ai_cost_budget_amount = 500
    cost_budget_start_date        = "2026-01-01T00:00:00Z"
    cost_budget_end_date          = "2027-01-01T00:00:00Z"
    monitored_accounts = {
      foundry = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/foundry/providers/Microsoft.CognitiveServices/accounts/foundry"
        ptu_deployments = []
      }
      ptu = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/openai/providers/Microsoft.CognitiveServices/accounts/openai"
        ptu_deployments = ["gpt-ptu"]
      }
    }
  }
  assert {
    condition     = length(azurerm_consumption_budget_subscription.ai_accounts) == 1
    error_message = "A positive budget amount must create one subscription budget."
  }
  assert {
    condition = contains(
      one(one(one(azurerm_consumption_budget_subscription.ai_accounts).filter).dimension).values,
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/openai/providers/Microsoft.CognitiveServices/accounts/openai"
    )
    error_message = "The budget must include only the explicitly monitored account resource IDs."
  }
}

run "create_monitoring_resource_group" {
  command = plan
  variables {
    create_resource_group = true
    telemetry_publisher_principals = {
      agent = {
        principal_id = "00000000-0000-0000-0000-000000000003"
      }
    }
  }
  assert {
    condition     = length(azurerm_resource_group.monitoring) == 1 && azurerm_resource_group.monitoring[0].name == "monitoring" && azurerm_resource_group.monitoring[0].location == "eastus"
    error_message = "The monitoring resource group should be created when requested."
  }
  assert {
    condition     = length(data.azurerm_resource_group.monitoring) == 0
    error_message = "A managed resource group must not also be read as an existing group."
  }
  assert {
    condition     = azurerm_role_assignment.telemetry_publisher["agent"].role_definition_name == "Monitoring Metrics Publisher" && azurerm_role_assignment.telemetry_publisher["agent"].principal_type == "ServicePrincipal"
    error_message = "Configured agent identities must receive telemetry publishing permission."
  }
}

run "use_existing_resource_group_by_default" {
  command = plan
  assert {
    condition     = length(azurerm_resource_group.monitoring) == 0 && length(data.azurerm_resource_group.monitoring) == 1
    error_message = "Existing deployments must keep using their existing resource group by default."
  }
  assert {
    condition     = length(azurerm_role_assignment.telemetry_publisher) == 0
    error_message = "Telemetry publisher access must be opt-in."
  }
  assert {
    condition     = length(azurerm_role_assignment.grafana_viewer) == 0
    error_message = "Grafana Viewer access must be opt-in."
  }
  assert {
    condition     = local.suffix == substr(sha256(lower(data.azurerm_resource_group.monitoring[0].id)), 0, 8)
    error_message = "Existing resource names must retain their resource-group-based suffix."
  }
}

run "business_users_can_view_grafana" {
  command = apply
  variables {
    grafana_viewer_principals = {
      business_group = { principal_id = "00000000-0000-0000-0000-000000000004" }
      analyst = {
        principal_id   = "00000000-0000-0000-0000-000000000005"
        principal_type = "User"
      }
    }
  }
  assert {
    condition = (
      length(azurerm_role_assignment.grafana_viewer) == 2 &&
      azurerm_role_assignment.grafana_viewer["business_group"].role_definition_name == "Grafana Viewer" &&
      azurerm_role_assignment.grafana_viewer["business_group"].principal_type == "Group" &&
      azurerm_role_assignment.grafana_viewer["business_group"].scope == azurerm_dashboard_grafana.monitoring.id &&
      azurerm_role_assignment.grafana_viewer["analyst"].principal_type == "User"
    )
    error_message = "Configured groups and users must receive Grafana Viewer on the Grafana workspace only."
  }
}

run "grafana_hardening_matches_bicep" {
  command = plan
  assert {
    condition = (
      azapi_update_resource.grafana_hardening.type == "Microsoft.Dashboard/grafana@2025-08-01" &&
      azapi_update_resource.grafana_hardening.resource_id == azurerm_dashboard_grafana.monitoring.id &&
      azapi_update_resource.grafana_hardening.body.properties.creatorCanAdmin == "Disabled" &&
      azapi_update_resource.grafana_hardening.body.properties.grafanaConfigurations.snapshots.externalEnabled == false &&
      azapi_update_resource.grafana_hardening.body.properties.grafanaConfigurations.users.viewersCanEdit == false &&
      azapi_update_resource.grafana_hardening.body.properties.grafanaConfigurations.users.editorsCanAdmin == false
    )
    error_message = "Terraform must apply the same Grafana creator, snapshot and user hardening as Bicep."
  }
}

run "reject_duplicate_grafana_viewers" {
  command = plan
  variables {
    grafana_viewer_principals = {
      first  = { principal_id = "00000000-0000-0000-0000-000000000004" }
      second = { principal_id = "00000000-0000-0000-0000-000000000004" }
    }
  }
  expect_failures = [var.grafana_viewer_principals]
}

run "reject_invalid_grafana_viewer" {
  command = plan
  variables {
    grafana_viewer_principals = {
      invalid = {
        principal_id   = "not-an-object-id"
        principal_type = "Application"
      }
    }
  }
  expect_failures = [var.grafana_viewer_principals]
}

run "reject_duplicate_telemetry_publishers" {
  command = plan
  variables {
    telemetry_publisher_principals = {
      first  = { principal_id = "00000000-0000-0000-0000-000000000003" }
      second = { principal_id = "00000000-0000-0000-0000-000000000003" }
    }
  }
  expect_failures = [var.telemetry_publisher_principals]
}

run "reject_invalid_telemetry_publisher" {
  command = plan
  variables {
    telemetry_publisher_principals = {
      invalid = {
        principal_id   = "not-an-object-id"
        principal_type = "Application"
      }
    }
  }
  expect_failures = [var.telemetry_publisher_principals]
}

run "reject_other_subscription" {
  command = plan
  variables {
    monitored_accounts = {
      other = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/openai/providers/Microsoft.CognitiveServices/accounts/openai"
        ptu_deployments = ["gpt-ptu"]
      }
    }
  }
  expect_failures = [var.monitored_accounts]
}

run "cost_infinity_group_role_rejects_parent_scope" {
  command = plan
  variables {
    enable_cost_infinity = true
    cost_infinity_scope  = "resourceGroupManaged"
    monitored_accounts = {
      invalid = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/../providers/Microsoft.CognitiveServices/accounts/foundry"
        ptu_deployments = []
      }
    }
  }
  expect_failures = [var.monitored_accounts]
}

run "cost_infinity_group_role_rejects_escaped_scope" {
  command = plan
  variables {
    enable_cost_infinity = true
    cost_infinity_scope  = "resourceGroupManaged"
    monitored_accounts = {
      invalid = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/foundry%2fother/providers/Microsoft.CognitiveServices/accounts/foundry"
        ptu_deployments = []
      }
    }
  }
  expect_failures = [var.monitored_accounts]
}

run "cost_infinity_group_role_rejects_query_delimiter" {
  command = plan
  variables {
    enable_cost_infinity = true
    cost_infinity_scope  = "resourceGroupManaged"
    monitored_accounts = {
      invalid = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/foundry?other/providers/Microsoft.CognitiveServices/accounts/foundry"
        ptu_deployments = []
      }
    }
  }
  expect_failures = [var.monitored_accounts]
}

run "cost_infinity_group_role_rejects_fragment_delimiter" {
  command = plan
  variables {
    enable_cost_infinity = true
    cost_infinity_scope  = "resourceGroupManaged"
    monitored_accounts = {
      invalid = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/foundry#other/providers/Microsoft.CognitiveServices/accounts/foundry"
        ptu_deployments = []
      }
    }
  }
  expect_failures = [var.monitored_accounts]
}

run "cost_infinity_group_role_rejects_backslash_scope" {
  command = plan
  variables {
    enable_cost_infinity = true
    cost_infinity_scope  = "resourceGroupManaged"
    monitored_accounts = {
      invalid = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/foundry\\other/providers/Microsoft.CognitiveServices/accounts/foundry"
        ptu_deployments = []
      }
    }
  }
  expect_failures = [var.monitored_accounts]
}

run "cost_infinity_group_role_rejects_control_character_scope" {
  command = plan
  variables {
    enable_cost_infinity = true
    cost_infinity_scope  = "resourceGroupManaged"
    monitored_accounts = {
      invalid = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/foundry\u0001other/providers/Microsoft.CognitiveServices/accounts/foundry"
        ptu_deployments = []
      }
    }
  }
  expect_failures = [var.monitored_accounts]
}

run "cost_infinity_is_opt_in" {
  command = plan
  assert {
    condition = (
      length(azapi_update_resource.grafana_infinity_plugin) == 0 &&
      length(azuread_application.cost_infinity) == 0 &&
      length(azuread_service_principal.cost_infinity) == 0 &&
      length(azuread_application_password.cost_infinity) == 0 &&
      length(time_rotating.cost_infinity_secret) == 0 &&
      length(azurerm_role_definition.cost_infinity_query) == 0 &&
      length(azurerm_role_assignment.cost_infinity_query) == 0 &&
      output.cost_infinity_scope == null &&
      output.cost_infinity_client_id == null &&
      output.cost_infinity_client_secret == null &&
      output.cost_infinity_tenant_id == null
    )
    error_message = "The Infinity plugin, its principal, its roles and its outputs must be opt-in."
  }
}

run "cost_infinity_subscription_scope_installs_the_plugin_and_creates_a_query_only_principal" {
  command = plan
  variables {
    enable_cost_infinity = true
  }
  override_resource {
    target          = azuread_application.cost_infinity[0]
    override_during = plan
    values = {
      id        = "/applications/00000000-0000-0000-0000-0000000000a0"
      client_id = "00000000-0000-0000-0000-0000000000a1"
    }
  }
  override_resource {
    target          = azuread_service_principal.cost_infinity[0]
    override_during = plan
    values = {
      object_id = "00000000-0000-0000-0000-0000000000a2"
    }
  }
  override_resource {
    target          = time_rotating.cost_infinity_secret[0]
    override_during = plan
    values = {
      id               = "2027-02-11T00:00:00Z"
      rotation_rfc3339 = "2027-02-11T00:00:00Z"
    }
  }
  override_resource {
    target          = azuread_application_password.cost_infinity[0]
    override_during = plan
    values = {
      value = "mock-secret-value"
    }
  }
  override_resource {
    target          = azurerm_role_definition.cost_infinity_query["/subscriptions/00000000-0000-0000-0000-000000000000"]
    override_during = plan
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/00000000-0000-0000-0000-000000000021"
    }
  }
  assert {
    condition = (
      azapi_update_resource.grafana_infinity_plugin[0].type == "Microsoft.Dashboard/grafana@2025-08-01" &&
      azapi_update_resource.grafana_infinity_plugin[0].body.properties.grafanaPlugins == { "yesoreyeram-infinity-datasource" = {} }
    )
    error_message = "The plugin must be installed through the Grafana workspace's grafanaPlugins property."
  }
  assert {
    condition = (
      azuread_application.cost_infinity[0].sign_in_audience == "AzureADMyOrg" &&
      azuread_application.cost_infinity[0].display_name == "ai-observe-cost-query" &&
      azuread_application_password.cost_infinity[0].display_name == "grafana-infinity" &&
      time_rotating.cost_infinity_secret[0].rotation_days == 90 &&
      azuread_application_password.cost_infinity[0].end_date == "2027-03-13T00:00:00Z"
    )
    error_message = "Terraform must create a single-tenant application and a secret that expires 30 days after its 90-day rotation."
  }
  assert {
    condition = (
      length(azurerm_role_definition.cost_infinity_query) == 1 &&
      length(azurerm_role_assignment.cost_infinity_query) == 1 &&
      azurerm_role_assignment.cost_infinity_query["/subscriptions/00000000-0000-0000-0000-000000000000"].scope == "/subscriptions/00000000-0000-0000-0000-000000000000" &&
      azurerm_role_assignment.cost_infinity_query["/subscriptions/00000000-0000-0000-0000-000000000000"].principal_id == "00000000-0000-0000-0000-0000000000a2" &&
      azurerm_role_assignment.cost_infinity_query["/subscriptions/00000000-0000-0000-0000-000000000000"].principal_type == "ServicePrincipal"
    )
    error_message = "Subscription scope must assign one custom role to the created service principal."
  }
  assert {
    condition = alltrue([
      for scope, role in azurerm_role_definition.cost_infinity_query :
      length(role.assignable_scopes) == 1 && role.assignable_scopes[0] == scope &&
      length(role.permissions) == 1 &&
      length(role.permissions[0].actions) == 1 &&
      role.permissions[0].actions[0] == "Microsoft.CostManagement/query/read" &&
      length(role.permissions[0].not_actions) == 0 &&
      length(role.permissions[0].data_actions) == 0 &&
      length(role.permissions[0].not_data_actions) == 0
    ])
    error_message = "The subscription role must contain only the Cost Management query action, not a built-in reader role."
  }
  assert {
    condition = (
      output.cost_infinity_scope == "/subscriptions/00000000-0000-0000-0000-000000000000" &&
      output.cost_infinity_client_id == "00000000-0000-0000-0000-0000000000a1" &&
      output.cost_infinity_client_secret == "mock-secret-value"
    )
    error_message = "The outputs must carry the values the Grafana stage needs."
  }
}

run "cost_infinity_group_scope_grants_a_query_only_role_per_deduplicated_group" {
  command = plan
  variables {
    enable_cost_infinity = true
    cost_infinity_scope  = "resourceGroupManaged"
    monitored_accounts = {
      first = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/Foundry/providers/Microsoft.CognitiveServices/accounts/first"
        ptu_deployments = []
      }
      second = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/foundry/providers/Microsoft.CognitiveServices/accounts/second"
        ptu_deployments = []
      }
      third = {
        resource_id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/openai/providers/Microsoft.CognitiveServices/accounts/third"
        ptu_deployments = []
      }
    }
  }
  override_resource {
    target          = azuread_service_principal.cost_infinity[0]
    override_during = plan
    values = {
      object_id = "00000000-0000-0000-0000-0000000000a2"
    }
  }
  override_resource {
    target          = azurerm_role_definition.cost_infinity_query["/subscriptions/00000000-0000-0000-0000-000000000000/resourcegroups/foundry"]
    override_during = plan
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/00000000-0000-0000-0000-000000000021"
    }
  }
  override_resource {
    target          = azurerm_role_definition.cost_infinity_query["/subscriptions/00000000-0000-0000-0000-000000000000/resourcegroups/openai"]
    override_during = plan
    values = {
      role_definition_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/00000000-0000-0000-0000-000000000022"
    }
  }
  assert {
    condition = (
      length(azurerm_role_definition.cost_infinity_query) == 2 &&
      length(azurerm_role_assignment.cost_infinity_query) == 2 &&
      !contains(keys(azurerm_role_definition.cost_infinity_query), "/subscriptions/00000000-0000-0000-0000-000000000000")
    )
    error_message = "Group scope must omit the subscription role and deduplicate groups."
  }
  assert {
    condition = alltrue([
      for scope, role in azurerm_role_definition.cost_infinity_query :
      length(role.assignable_scopes) == 1 && role.assignable_scopes[0] == scope &&
      length(role.permissions) == 1 &&
      length(role.permissions[0].actions) == 1 &&
      role.permissions[0].actions[0] == "Microsoft.CostManagement/query/read" &&
      length(role.permissions[0].not_actions) == 0 &&
      length(role.permissions[0].data_actions) == 0 &&
      length(role.permissions[0].not_data_actions) == 0 &&
      startswith(role.name, "AI Observatory Cost Query infinity-cost ")
    ])
    error_message = "Each custom role must be assignable only in its group and contain only the Cost Management query action."
  }
  assert {
    condition = alltrue([
      for scope, assignment in azurerm_role_assignment.cost_infinity_query :
      assignment.principal_id == "00000000-0000-0000-0000-0000000000a2" &&
      assignment.principal_type == "ServicePrincipal" &&
      assignment.role_definition_id == azurerm_role_definition.cost_infinity_query[scope].role_definition_resource_id
    ])
    error_message = "Each assignment must bind the matching group role to the Infinity service principal."
  }
  assert {
    condition     = output.cost_infinity_scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/Foundry"
    error_message = "The default dashboard scope must be the first monitored resource group."
  }
}

run "cost_infinity_rejects_unknown_scope" {
  command = plan
  variables {
    cost_infinity_scope = "resourceGroup"
  }
  expect_failures = [var.cost_infinity_scope]
}

run "cost_infinity_rejects_unsafe_secret_rotation" {
  command = plan
  variables {
    cost_infinity_secret_rotation_days = 3
  }
  expect_failures = [var.cost_infinity_secret_rotation_days]
}

run "cost_infinity_group_scope_requires_monitored_accounts" {
  command = plan
  variables {
    enable_cost_infinity = true
    cost_infinity_scope  = "resourceGroupManaged"
  }
  expect_failures = [azapi_update_resource.grafana_infinity_plugin]
}

run "private_networking_is_opt_in_by_default" {
  command = plan
  assert {
    condition = (
      azurerm_dashboard_grafana.monitoring.public_network_access_enabled == true &&
      length(azurerm_log_analytics_workspace.monitoring) == 1 &&
      length(azurerm_application_insights.monitoring) == 1 &&
      length(azurerm_role_assignment.existing_monitoring_workspace_reader) == 0 &&
      length(azurerm_private_endpoint.grafana) == 0 &&
      length(azurerm_private_dns_zone.grafana) == 0 &&
      length(azurerm_private_dns_zone_virtual_network_link.grafana) == 0 &&
      length(azurerm_dashboard_grafana_managed_private_endpoint.ampls) == 0 &&
      output.grafana_private_endpoint_id == null &&
      output.grafana_private_dns_zone_id == null &&
      output.grafana_ampls_managed_private_endpoint_id == null
    )
    error_message = "Private networking must remain opt-in and default deployments must preserve public access and workspace creation."
  }
}

run "reuse_existing_monitoring_workspace_and_scope_agent_alerts" {
  command = plan
  variables {
    create_monitoring_workspace      = false
    existing_monitoring_workspace_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs"
    enable_agent_alerts              = true
  }
  assert {
    condition = (
      length(azurerm_log_analytics_workspace.monitoring) == 0 &&
      length(azurerm_application_insights.monitoring) == 0 &&
      length(azurerm_role_assignment.workspace_reader) == 0 &&
      length(azurerm_role_assignment.insights_reader) == 0 &&
      length(azurerm_role_assignment.existing_monitoring_workspace_reader) == 1 &&
      azurerm_role_assignment.existing_monitoring_workspace_reader[0].role_definition_name == "Log Analytics Reader" &&
      azurerm_role_assignment.existing_monitoring_workspace_reader[0].scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs"
    )
    error_message = "Reusing an existing workspace must omit new Log Analytics and Application Insights resources and grant Log Analytics Reader on the reused workspace."
  }
  assert {
    condition = (
      output.workspace_resource_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs" &&
      output.agent_alerts_workspace_resource_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs" &&
      output.application_insights_resource_id == null &&
      one(one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_failure_rate).scopes) == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs" &&
      one(one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_p95_latency).scopes) == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs" &&
      one(one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_heartbeat).scopes) == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs"
    )
    error_message = "Outputs and agent alert rules must target the reused workspace when create_monitoring_workspace is false."
  }
}

run "reuse_existing_monitoring_workspace_accepts_matching_agent_alerts_override" {
  command = plan
  variables {
    create_monitoring_workspace        = false
    existing_monitoring_workspace_id   = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs"
    agent_alerts_workspace_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/Platform-RG/providers/Microsoft.OperationalInsights/workspaces/platform-logs"
    enable_agent_alerts                = true
  }
  assert {
    condition = (
      output.agent_alerts_workspace_resource_id == var.agent_alerts_workspace_resource_id &&
      one(one(azurerm_monitor_scheduled_query_rules_alert_v2.agent_failure_rate).scopes) == var.agent_alerts_workspace_resource_id
    )
    error_message = "agent_alerts_workspace_resource_id matching existing_monitoring_workspace_id must be accepted without duplicating it in existing_telemetry_workspace_ids."
  }
}

run "reuse_existing_monitoring_workspace_avoids_duplicate_reader_role" {
  command = plan
  variables {
    create_monitoring_workspace      = false
    existing_monitoring_workspace_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/Platform-RG/providers/Microsoft.OperationalInsights/workspaces/platform-logs"
    existing_telemetry_workspace_ids = [
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs"
    ]
  }
  assert {
    condition = (
      length(azurerm_role_assignment.existing_monitoring_workspace_reader) == 0 &&
      length(azurerm_role_assignment.existing_workspace_reader) == 1
    )
    error_message = "Reusing a workspace already listed in existing_telemetry_workspace_ids must not create a duplicate Log Analytics Reader assignment."
  }
}

run "private_grafana_with_managed_dns_and_ampls_mpe" {
  command = plan
  variables {
    grafana_public_network_access_enabled = false
    grafana_private_endpoint_subnet_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet"
    grafana_private_endpoint_location     = "eastus2"
    create_grafana_private_dns_zone       = true
    grafana_private_dns_zone_vnet_ids = [
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/Network-RG/providers/Microsoft.Network/virtualNetworks/App-Vnet",
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/hub-rg/providers/Microsoft.Network/virtualNetworks/hub-vnet"
    ]
    monitor_private_link_scope_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.Insights/privateLinkScopes/platform-ampls"
  }
  override_resource {
    target          = azurerm_private_dns_zone.grafana[0]
    override_during = plan
    values = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/monitoring/providers/Microsoft.Network/privateDnsZones/privatelink.grafana.azure.com"
    }
  }
  assert {
    condition = (
      azurerm_dashboard_grafana.monitoring.public_network_access_enabled == false &&
      length(azurerm_private_endpoint.grafana) == 1 &&
      azurerm_private_endpoint.grafana[0].location == "eastus2" &&
      azurerm_private_endpoint.grafana[0].subnet_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet" &&
      one(one(azurerm_private_endpoint.grafana[0].private_service_connection).subresource_names) == "grafana" &&
      length(azurerm_private_endpoint.grafana[0].private_dns_zone_group) == 1 &&
      one(one(azurerm_private_endpoint.grafana[0].private_dns_zone_group).private_dns_zone_ids) == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/monitoring/providers/Microsoft.Network/privateDnsZones/privatelink.grafana.azure.com"
    )
    error_message = "Private Grafana must disable public network access and create an inbound Private Endpoint with the grafana subresource and DNS zone group."
  }
  assert {
    condition = (
      length(azurerm_private_dns_zone.grafana) == 1 &&
      azurerm_private_dns_zone.grafana[0].name == "privatelink.grafana.azure.com" &&
      length(azurerm_private_dns_zone_virtual_network_link.grafana) == 2
    )
    error_message = "Managed Private DNS must create privatelink.grafana.azure.com and deduplicate VNet links case-insensitively."
  }
  assert {
    condition = (
      length(azurerm_dashboard_grafana_managed_private_endpoint.ampls) == 1 &&
      azurerm_dashboard_grafana_managed_private_endpoint.ampls[0].name == "ampls-mpe" &&
      one(azurerm_dashboard_grafana_managed_private_endpoint.ampls[0].group_ids) == "azuremonitor" &&
      azurerm_dashboard_grafana_managed_private_endpoint.ampls[0].private_link_resource_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.Insights/privateLinkScopes/platform-ampls"
    )
    error_message = "AMPLS outbound access must create an ampls-mpe Managed Private Endpoint with group_ids = [\"azuremonitor\"]."
  }
}

run "private_grafana_with_existing_dns_zone" {
  command = plan
  variables {
    grafana_private_endpoint_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet"
    grafana_private_dns_zone_id        = "/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/dns-rg/providers/Microsoft.Network/privateDnsZones/privatelink.grafana.azure.com"
  }
  assert {
    condition = (
      length(azurerm_private_endpoint.grafana) == 1 &&
      azurerm_private_endpoint.grafana[0].location == "eastus" &&
      length(azurerm_private_dns_zone.grafana) == 0 &&
      length(azurerm_private_dns_zone_virtual_network_link.grafana) == 0 &&
      one(one(azurerm_private_endpoint.grafana[0].private_dns_zone_group).private_dns_zone_ids) == "/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/dns-rg/providers/Microsoft.Network/privateDnsZones/privatelink.grafana.azure.com" &&
      output.grafana_private_dns_zone_id == "/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/dns-rg/providers/Microsoft.Network/privateDnsZones/privatelink.grafana.azure.com"
    )
    error_message = "An existing Private DNS zone must attach to the Private Endpoint without creating a duplicate DNS zone."
  }
}

run "private_grafana_without_dns_zone_group_for_policy_dns" {
  command = plan
  variables {
    grafana_private_endpoint_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet"
  }
  assert {
    condition = (
      length(azurerm_private_endpoint.grafana) == 1 &&
      length(azurerm_private_endpoint.grafana[0].private_dns_zone_group) == 0 &&
      output.grafana_private_dns_zone_id == null
    )
    error_message = "Omitting both DNS zone inputs must leave private_dns_zone_group empty for Azure Policy DNS management."
  }
}

run "reject_workspace_reuse_without_existing_id" {
  command = plan
  variables {
    create_monitoring_workspace = false
  }
  expect_failures = [var.existing_monitoring_workspace_id]
}

run "reject_existing_monitoring_workspace_when_creating_workspace" {
  command = plan
  variables {
    create_monitoring_workspace      = true
    existing_monitoring_workspace_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs"
  }
  expect_failures = [var.existing_monitoring_workspace_id]
}

run "reject_telemetry_publishers_when_reusing_workspace" {
  command = plan
  variables {
    create_monitoring_workspace      = false
    existing_monitoring_workspace_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/platform-logs"
    telemetry_publisher_principals = {
      agent = {
        principal_id = "00000000-0000-0000-0000-000000000003"
      }
    }
  }
  expect_failures = [var.telemetry_publisher_principals]
}

run "reject_private_grafana_without_subnet" {
  command = plan
  variables {
    grafana_public_network_access_enabled = false
  }
  expect_failures = [var.grafana_public_network_access_enabled]
}

run "reject_private_endpoint_subnet_in_other_subscription" {
  command = plan
  variables {
    grafana_private_endpoint_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet"
  }
  expect_failures = [var.grafana_private_endpoint_subnet_id]
}

run "reject_both_existing_and_managed_grafana_dns_zone" {
  command = plan
  variables {
    grafana_private_endpoint_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet"
    create_grafana_private_dns_zone    = true
    grafana_private_dns_zone_id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/dns-rg/providers/Microsoft.Network/privateDnsZones/privatelink.grafana.azure.com"
  }
  expect_failures = [var.grafana_private_dns_zone_id]
}

run "reject_dns_vnet_links_without_managed_dns_zone" {
  command = plan
  variables {
    grafana_private_endpoint_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet"
    grafana_private_dns_zone_vnet_ids = [
      "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/hub-rg/providers/Microsoft.Network/virtualNetworks/hub-vnet"
    ]
  }
  expect_failures = [var.grafana_private_dns_zone_vnet_ids]
}

run "reject_invalid_grafana_dns_zone_name" {
  command = plan
  variables {
    grafana_private_endpoint_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/network-rg/providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet"
    grafana_private_dns_zone_id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/dns-rg/providers/Microsoft.Network/privateDnsZones/privatelink.monitor.azure.com"
  }
  expect_failures = [var.grafana_private_dns_zone_id]
}

run "reject_invalid_ampls_resource_id" {
  command = plan
  variables {
    monitor_private_link_scope_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/platform-rg/providers/Microsoft.OperationalInsights/workspaces/not-an-ampls"
  }
  expect_failures = [var.monitor_private_link_scope_id]
}

