# Alerting and response

## Included Azure Monitor metric alerts

| Rule | Default | Scope |
| --- | --- | --- |
| PTU utilization | Average utilization V2 >= 85% over five minutes, evaluated every minute | Each configured deployment dimension |
| PTU throttling | Total requests with StatusCode `429` > 0 over five minutes, evaluated every minute | Each configured deployment dimension |
| Agent failure rate | Optional; more than configured threshold after minimum known-outcome run count, evaluated every five minutes | Agent name in `AppRequests` or `AppDependencies` (configured telemetry workspace) |
| Agent p95 latency | Optional; retained-span p95 above configured milliseconds, evaluated every five minutes | Agent name in `AppRequests` or `AppDependencies` (configured telemetry workspace) |
| Agent heartbeat | Optional; fewer than expected runs in 15 minutes, evaluated every five minutes | Configured telemetry workspace (monitoring workspace by default) |

These are stateful Azure Monitor alerts with auto-mitigation and an email action group. The utilization threshold is configurable. Multiple named deployments are evaluated as separate time series, not an average that hides a saturated deployment. Deployment dimension values must be explicit provisioned deployment names.

The default utilization rule averages other dimensions (including stream type); the dashboard's maximum panel complements it. Adjust the aggregation or dimensions if your traffic mix requires a different saturation signal. Tune 429 thresholds for expected bursts and retry policy to reduce noise.

The dashboards colour their summary tiles and dashed chart threshold lines from these same thresholds (by default: 85% and 100% for PTU utilization, 5% and 10% for failure rate, 2.5 s and 5 s for p95 latency, and 1 for any 429). When deployed via Bicep (`scripts/provision_grafana.ps1`) or Terraform (`terraform/grafana` with `alert_thresholds`), those threshold lines and tile colours automatically follow any custom PTU utilization, failure-rate, or p95 latency thresholds you configure. Manually imported JSON keeps the committed defaults. See [Reading the dashboards](setup.md#reading-the-dashboards).

**Live behaviour.** Each stack creates two PTU rules, utilization and throttling. In an earlier Lab run on a real provisioned deployment, both rules fired on both the Bicep and the Terraform stack. A later run on the Terraform stack, against a small `GlobalProvisionedManaged` deployment, measured the timing:

- **No false positive.** About three minutes of light traffic (every request succeeded, utilization near 20%) fired nothing.
- **Throttling** fired about three and a half minutes after a burst of concurrent requests began returning 429.
- **Utilization** fired about seven minutes into the same burst. It averages over five minutes, so it needs sustained overload: utilization peaked at 176%, then sat near 96 to 100%. A brief spike that the maximum panel shows will not necessarily page anyone.
- **Auto-resolve.** Both alerts cleared on their own after the load stopped: utilization after about six minutes, throttling after about ten. Allow roughly ten minutes, not one, for the throttling alert to clear.

These are single-run observations that include Azure Monitor's own metric and evaluation delay, not guarantees. Not tested: email delivery (the action group used a placeholder address), and the Bicep rules were not re-run (their definitions are unchanged since the run in which they fired).

## Optional Secure Webhook delivery

The same Azure Monitor action group can also send the [common alert schema](https://learn.microsoft.com/azure/azure-monitor/alerts/alerts-common-schema) to an existing Entra-protected HTTPS API. Email remains enabled. Configure `notification_secure_webhook` in Terraform or `notificationSecureWebhook` in Bicep:

| Terraform | Bicep | Value |
| --- | --- | --- |
| `service_uri` | `serviceUri` | Publicly reachable HTTPS endpoint, without credentials, query parameters or fragments. Do not put a signature or secret in the URL. |
| `object_id` | `objectId` | **Object ID** of the receiver's Entra **app registration**, not its application/client ID or service-principal object ID. |
| `tenant_id` | `tenantId` | Tenant containing that registration. |
| `identifier_uri` | `identifierUri` | Receiver's exposed Application ID URI, for example `api://<receiver-client-id>`. |

Register the receiver API as a daemon-accessible application with application permissions, not delegated permissions; configure it to accept v2 access tokens. Follow [Configure authentication for Secure webhook](https://learn.microsoft.com/azure/azure-monitor/alerts/action-groups#configure-authentication-for-secure-webhook): an Entra Application Administrator must grant the Azure Monitor action-group service principal (`AzNS AAD Webhook`) the receiver's application role. The caller that creates, modifies or tests the secure action must be an **owner of the receiver app registration**. The infrastructure here configures only the action group; it does not create the receiver, its Entra role, or the role assignment. The endpoint must validate the token issuer, audience and role. The webhook URL and identifiers are visible to Azure resource readers and in Terraform state; they are not credentials.

Use **Azure Monitor > Alerts > Action groups > Test** to verify delivery and an authenticated `2xx` response; also exercise a real alert firing and resolution in nonproduction. The receiver must accept and handle the common alert schema; implement deduplication for retries. For Teams, route through your own Logic App or receiver that transforms the payload; the repo does not hard-code a Teams endpoint. The optional Grafana Infinity rule uses a separate Grafana contact point, not this Azure action group.

## Included Grafana alert rule (Infinity cost path only)

When the opt-in Infinity cost dashboard is deployed, the repo also creates one Grafana-managed rule, **Infinity cost data source cannot query Cost Management**, in the **AI observability alerts** folder. It fires when the Cost Management query fails, for example after the client secret expires or is revoked. It evaluates hourly and fires after a second consecutive failure by default, and it carries the labels `component = cost-infinity` and `severity = warning`.

Unlike the metric alerts above, it does not use the Azure Monitor action group. Azure Managed Grafana's default contact point has no integration, so add a Grafana contact point and a notification policy that routes `component = cost-infinity`, or nothing is delivered. It cannot warn before the secret expires. Settings, ownership rules and limits are in [Get alerted when the secret fails](costs.md#get-alerted-when-the-secret-fails).

## Capacity runbook

1. Confirm the correct account, provisioned deployment, model/SKU, and matching metric dimensions.
2. Compare utilization average and maximum with 429s, token volume, cache match rate, and latency.
3. Inspect agent/model traces for workload changes, longer prompts, concurrency, tools, retries, and upstream errors.
4. Reduce unnecessary context/output, improve caching, bound concurrency, and honor provider retry guidance where appropriate.
5. Benchmark representative traffic before recommending capacity changes. Check regional capacity, quota, model minimums/increments, and cost impact through Azure management tools.

This repository never resizes or deletes deployments. Reducing deployment capacity does **not** cancel a PTU reservation. Deployment allocation, quota, available regional capacity, and reservation billing are separate concerns.

## Foundry alerts to configure after instrumentation

Agent log alerts are disabled by default. To enable them, set `enable_agent_alerts = true` in Terraform or `enableAgentAlerts = true` in Bicep only after confirming the logged operation name, agent property, run success semantics, sampling behavior, and expected traffic in your workspace. Failure-rate minimum counts and latency thresholds are configurable. The heartbeat rule is appropriate only where traffic is guaranteed; otherwise silence may be normal. Ingestion caps, sampling, and pipeline delays can make it fire even when the agent is healthy.

The failure-rate alert and dashboard both exclude `invoke_agent` spans with unknown `Success`. The minimum count applies only to runs with a known outcome, and `ItemCount` still weights retained runs. An absent or unknown outcome is not a success or evidence of a healthy agent; use the separate [telemetry freshness panel](setup.md#reading-the-dashboards) to inspect recency.

The KQL rules read both `AppRequests` and `AppDependencies` and match spans with `Properties["gen_ai.operation.name"] == "invoke_agent"` and an optional `Properties["gen_ai.agent.name"]`. Both tables are needed: the Azure AI Projects SDK records an agent invocation as a **client** span, which Application Insights stores in `AppDependencies`, whereas a service that hosts the agent records it as a server span in `AppRequests`. The earlier `AppRequests`-only rules never saw SDK-originated runs, so the heartbeat fired even while the agent was running. Validate the schema and the behavior of your instrumentation before enabling notifications (see [agent telemetry](telemetry.md)). Their query periods are explicit rather than Grafana macros. These examples do not cover every Foundry telemetry/exporter format.

No server-side Foundry spans were observed in the connected Application Insights resource in the Lab test (see [agent telemetry](telemetry.md#what-foundry-did-and-did-not-emit)), so these rules measure the calling application's instrumentation. An agent invoked by an uninstrumented caller is invisible to them.

By default, the included agent rules query the active monitoring workspace (`existing_monitoring_workspace_id` / `dashboardTelemetryWorkspaceResourceId` when `create_monitoring_workspace` / `createMonitoringWorkspace` is `false`, otherwise the new monitoring workspace), and both deployment paths also let you align them with an existing telemetry workspace so alerts and dashboards inspect the same logs:

- **Bicep:** When `dashboardTelemetryWorkspaceResourceId` is set, the agent alert rules automatically target that workspace instead of the new monitoring workspace (and setting `createMonitoringWorkspace = false` reuses that workspace without creating a new one).
- **Terraform:** Set `agent_alerts_workspace_resource_id` in `terraform/azure` (must be listed in `existing_telemetry_workspace_ids` or match `existing_monitoring_workspace_id`) to target an existing telemetry workspace; leave it `null` to target the active monitoring workspace (`existing_monitoring_workspace_id` when `create_monitoring_workspace = false`, or the new monitoring workspace).

If your agents send data to a different workspace than the one targeted by the alert rules, the heartbeat rule can still report missing runs incorrectly.

Evaluation pass-rate regression and dependency failures are visible through workspace queries/dashboards but are not provisioned as alert rules; after confirming the relevant evaluator/dependency event schema, configure Azure Monitor scheduled-query rules or Grafana alert rules for:

- Evaluation pass-rate regression, with evaluator scale and sample-size requirements.
- Dependency failures for AI Search, memory/storage, or external tools actually used.

## Cost budget

The optional `monthly_ai_cost_budget_amount` in Terraform or `monthlyAiCostBudgetAmount` in Bicep creates a subscription-level Azure Cost Management budget filtered to the explicitly configured AI account resource IDs. It defaults to zero (disabled) and requires UTC start/end dates and at least one account. The notification threshold is configurable; the existing action group delivers email and optionally the secure webhook. Budgets are alerts, not hard spending caps, and Cost Management data can be delayed. This budget is account-scoped, not deployment/PTU-specific, and should not be interpreted as reservation charges. Use Cost Analysis and reservation reporting for billed detail.

The PTU dashboard lists the deployments that report utilization, but neither Azure Monitor nor Azure Resource Graph exposes a deployment's allocated PTUs, its price or the available regional quota. Read allocated capacity from the deployment itself (portal, `az cognitiveservices account deployment show`, or ARM) and quota from Azure Quotas. Billed cost is not estimated from utilization. Read it in the Azure portal's Cost Management, or in Grafana through the opt-in Infinity dashboard (see [billed cost options](costs.md)), which has its own limitations. There is no alert for a missing or delayed cost dashboard, apart from the opt-in alert for a failing Infinity secret.

The checked-in dashboard KQL uses Grafana `$__timeFilter` / `$__interval` macros. Native averages should not be mislabeled p95/p99.

Use a nonproduction environment for controlled failure and notification testing. Do not generate expensive synthetic model traffic or overload production deployments just to test an alert.
