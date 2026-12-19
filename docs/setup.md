# Connect, validate, and troubleshoot

Use the [Terraform guide](terraform.md) or [Bicep guide](bicep.md) to deploy the monitoring resources and dashboards. Do not apply both tools to the same resources.

## Prerequisites

- Existing Foundry and/or Azure OpenAI accounts. PTU alerts need existing provisioned deployments.
- Azure CLI and PowerShell 7 for the Bicep helper, or Terraform for the Terraform path. Python 3.12+ is optional for the dashboard generators and offline tests.
- An Azure Managed Grafana-supported region and permission to deploy resources and assign roles.
- An Entra object ID for the intended Grafana administrator and an alert email recipient.

Do not commit connection strings, tokens, personal addresses, or your local configuration.

## Use existing monitoring infrastructure instead

Skip deployment entirely if you already have Grafana and telemetry storage. Grant the Grafana identity Monitoring Reader on target AI accounts and Log Analytics Reader on existing telemetry workspaces. Do not create a second telemetry pipeline unless you need a separate security/retention boundary.

## Manual data-source and dashboard import

The deployment guides provision these automatically. For an existing Grafana instance, or if you choose manual setup:

1. Open the Grafana endpoint and sign in as the assigned administrator. RBAC propagation can take several minutes.
2. Configure the built-in **Azure Monitor** data source for **Managed Identity** authentication. Run **Save & test**. No client secret is required.
3. Import `dashboards/foundry-overview.json`, `dashboards/foundry-agents.json`, and `dashboards/openai-ptu.json` using Grafana's dashboard import UI. Also import `dashboards/business-overview.json` if you want the optional Business overview. Select the Azure Monitor data source for each import. If you use the opt-in direct Cost Management query, deploy it through the Bicep or Terraform path rather than importing by hand: that path creates the service principal and its read-only custom role and configures the Infinity data source and the `dashboards/azure-ai-costs-infinity.json` dashboard (see [Costs](costs.md#direct-cost-management-queries-with-infinity-opt-in) for the secret-rotation requirement and the access caveat).
4. Set the top textbox controls to real values. `workspaceResourceId` is a **Log Analytics workspace ARM resource ID**, not a workspace GUID or an Application Insights ID; set it to the agent-telemetry workspace. The Business overview needs only that control. Resource/region values must match the target account. The optional `agent` control on the Foundry agents and Business overview dashboards is `*` (all agents) by default; the Foundry agents dashboard also has a `traceId` control for troubleshooting (see [Reading the dashboards](#reading-the-dashboards)).
5. Optionally generate personalized files using `config.local.json` and the Python dashboard generator. This is not required: the shared subscription default can be changed independently in each dashboard, and the workspace ARM ID can point to another subscription.

Managed Grafana APIs require their own Entra authentication and appropriate roles. This starter does not enable API keys or store a Grafana admin token.

## Reading the dashboards

**Summary tiles.** The Foundry agents, PTU and Business overview dashboards open with stat tiles that cover the whole selected time range: agent runs, failure rate, p95 latency, and **Last observed** (the timestamp of the latest matching agent run in the selected period, styled in neutral text); peak PTU utilization; and the 429 total. A tile with nothing to show reads **No data** in a neutral colour. That is not evidence of health: the agent may be idle, sampled out or uninstrumented, or the metric may be unavailable for that deployment.

**Telemetry freshness.** The Foundry agent operations and Foundry overview dashboards include a workspace-wide table for application spans, recognized GenAI spans, agent runs, model child spans and tool calls. It always looks back seven days from the current time, regardless of the dashboard's selected time range or agent filter; the Grafana target does not pass the dashboard range to Log Analytics. The **Telemetry freshness (minutes)** control defaults to 60; choose 15, 30, 60, 120, 240 or 1440 to fit the expected traffic. **Recent** means at or under that threshold, **Stale** means older, and **No data in 7d** means no retained spans in that lookback. The age is rounded up to whole minutes; no timestamp or age is displayed when no spans were retained. The count is unweighted and covers the lookback, not the dashboard's selected range. An idle or sampled-out workload can appear stale; an absence is not zero failures or proof of a healthy agent. A prompt-agent run may report model usage without a separate child model span. This is a diagnostic panel, not an alert; the separate opt-in heartbeat alert requires expected traffic.

**Threshold colours.** The committed dashboard JSON files use defaults that mirror the default alert thresholds. When deployed through Bicep (`scripts/provision_grafana.ps1` reading `dashboardConfiguration.alertThresholds`) or Terraform (`terraform/grafana`'s `alert_thresholds`, wired from `terraform/azure`'s `alert_thresholds` output), the summary tiles and dashed chart lines automatically follow your configured `ptu_utilization_threshold` / `ptuUtilizationThreshold`, `agent_failure_rate_threshold_percent` / `agentFailureRateThresholdPercent`, and `agent_p95_latency_threshold_ms` / `agentP95LatencyThresholdMs` values while keeping neutral **No data** mappings intact. With default thresholds, provisioned dashboards match the committed JSON files identically. If you import the JSON files manually without running Bicep or Terraform provisioning, the checked-in defaults apply unless you edit them yourself. See [alerting](alerts.md).

| Signal | Default orange | Default red | Derivation rule |
| --- | --- | --- | --- |
| PTU utilization | 85% | 100% | Orange at `ptu_utilization_threshold` / `ptuUtilizationThreshold`, red at 100% (collapses to a single red step at 100% if threshold is 100) |
| Agent failure rate | 5% | 10% | Red at `agent_failure_rate_threshold_percent` / `agentFailureRateThresholdPercent`, orange at exact half |
| Agent p95 latency | 2500 ms | 5000 ms | Red at `agent_p95_latency_threshold_ms` / `agentP95LatencyThresholdMs`, orange at exact half |
| Throttled requests (429) | 1 | none | Fixed; the default alert fires on any 429 |

**Agent filter.** Empty or `*` shows every agent; any other value is a case-insensitive exact match on `gen_ai.agent.name`. On the Foundry agents dashboard the control is labelled **Agent (run panels only; \* for all)** and narrows the agent summary, run-volume, latency and failure-rate panels plus recent failed runs in troubleshooting. The seven workspace-wide panels — tool performance, model token usage, failed operations, observed instrumentation, evaluation results, dependency performance and telemetry freshness — are labelled **`(all agents)`** in their titles (and state this in their descriptions) because child spans and custom events do not reliably carry `gen_ai.agent.name` across SDKs (see [agent telemetry](telemetry.md)). The filter is defence in depth, not a privilege boundary: anyone who can view a dashboard can already run their own queries through the data source.

The filtered queries read the value as `url_decode("${agent:percentencode}")` instead of putting it inside a string literal. Grafana's macro engine runs over the whole interpolated query text, even inside quotes, so a value such as `$__timeFilter(` would otherwise rewrite the query. Keep that form if you edit these queries or fill the control from a query variable.

**Agent-to-model troubleshooting.** The full-width panel directly below the summary on **Foundry - Agent operations** shows the latest 50 retained failed agent invocation spans by default. Select **Focus this trace in the dashboard** on a Trace ID to inspect all matching agent invocations in that trace (successful, failed, or unknown), or paste an `OperationId` from Azure Logs into **Trace ID**. The trace ID overrides the agent filter and must be in the selected time range; reset it to `*` to return to recent failures. For a trace crossing a time boundary, widen the dashboard range; the KQL and Azure Logs links are bounded to that range. Trace links support letters, numbers, hyphens and underscores, up to 128 characters.

The table shows run status, result code and duration, plus model and explicit deployment names, tools, and external dependency hosts observed in the **same trace**. It is not a causal or per-agent attribution guarantee: a shared trace can include sibling agents, and spans without the same `OperationId` cannot be joined. Model calls are distinct child `chat` / `text_completion` spans; a prompt-agent run can report its model on `invoke_agent` without any child model call. The `failures / calls` columns count known failures and retained spans, not a rate or sampling-weighted total: **not observed** means no matching spans, and **(?)** means one or more spans had an unknown outcome. Lists show up to 8 distinct values per field. **Open this operation in Azure Logs** opens the full trace in the selected dashboard time range for parent/child investigation; widen it there if you need more history. The dashboard does not infer a model deployment name from a model name or query another account's metrics automatically; use the PTU dashboard separately if you know the account and deployment.

## Connect Foundry agents

For service-managed agents, use the supported Foundry project Application Insights/tracing configuration for your agent type. For hosted/custom applications, configure an OpenTelemetry exporter in the application process. Creating Application Insights alone does not enable traces.

Inspect real retained attributes before relying on the included KQL. Provider/SDK versions can use different attribute names; adapt the documented contract or queries. Keep one model span per actual inference call so usage is not double-counted. See [telemetry](telemetry.md).

## Metric discovery

Before enabling PTU alerts, confirm metric names, dimensions, and observed values for each target:

```powershell
az monitor metrics list-definitions --resource "<AI-account-ARM-ID>" --query "[].{name:name.value,dimensions:dimensions[].value}" --output json
az monitor metrics list --resource "<AI-account-ARM-ID>" --metric AzureOpenAIProvisionedManagedUtilizationV2 --aggregation Average --interval PT1M --filter "ModelDeploymentName eq '<deployment-name>'"
az monitor metrics list --resource "<AI-account-ARM-ID>" --metric AzureOpenAIRequests --aggregation Total --interval PT1M --filter "ModelDeploymentName eq '<deployment-name>' and StatusCode eq '*'" --output json
```

Verify the actual StatusCode dimension values on your own deployments. The bundled 429 dashboard and alert assume numeric HTTP status strings, which is what a live Lab run returned (`200`, `400` and `429` as strings). Availability varies by model and SKU. Alerts do not bypass metric validation. Set `enablePtuAlerts = false` if you need to deploy read access first, then enable after discovery. Do not suppress missing metric errors as successful monitoring.

A read-only check of metric *definitions* on three real Foundry (AIServices) accounts in an isolated lab found that all nine metrics used by the PTU, Foundry overview, and business dashboards are exposed (`AzureOpenAIRequests`, `AzureOpenAIProvisionedManagedUtilizationV2`, `AzureOpenAIContextTokensCacheMatchRate`, `AzureOpenAINormalizedTBTInMS`, `AzureOpenAITimeToResponse`, `AzureOpenAITTLTInMS`, `GeneratedTokens`, `ProcessedPromptTokens`, and `TokenTransaction`). None of those accounts had a PTU deployment, so a later Lab run created a short-lived Foundry account with a `GlobalProvisionedManaged` deployment and drove load through it until it throttled. With that deployment:

- Every PTU panel on the PTU dashboard returned data, as did the PTU panels on the business overview. This was verified on the Bicep stack's Grafana; the Terraform stack's Grafana returned data for all the metric panels, and the capacity panel was replaced afterwards (see below). Utilization exceeded 100% under overload, and the 429 count, cache-match rate and token panels all showed values. Metrics carry `ModelDeploymentName` (lower-cased as `modeldeploymentname` in Grafana), `StatusCode` and `Region` dimensions.
- Both PTU alert rules (utilization and throttling) deployed in both stacks and fired. The throttling rule fired during the burst; the utilization rule is a five-minute average, so it fired only after the load was sustained. [Alerting](alerts.md#included-azure-monitor-metric-alerts) has the timings from a later run, including auto-resolve.
- `AzureOpenAIProvisionedManagedUtilizationV2` reports a percentage per deployment, but **nothing in Azure Monitor or Resource Graph reports allocated PTUs**. Resource Graph does not index `Microsoft.CognitiveServices/accounts/deployments`, and a `ProvisionedManaged` SKU filter would miss the global and data-zone variants anyway. The dashboard therefore lists the deployments that report utilization (last, max and mean) and does not display allocated capacity.
- `FoundryModelEstimatedCost` has `ProjectId`, `ModelDeploymentName`, `ModelName`, `ModelVersion` and `Region` dimensions, so it can attribute estimated cost to a deployment. In the test its total was far below an hourly provisioned charge. A comparison against billing on an existing pay-as-you-go account found it well below billed cost, so do not treat it as spend or as the PTU invoice. The Foundry overview instead estimates pay-as-you-go cost from token counts × list price; see [Native estimate from Azure Monitor metrics](costs.md#native-estimate-from-azure-monitor-metrics-no-secret).

A later, short Lab run re-checked the PTU dashboard and alerts on a Terraform-deployed Grafana, using a small `GlobalProvisionedManaged` deployment that was deleted afterwards. It covered what had changed since the first run:

- Every queried panel on the PTU dashboard returned data over a window that covered the whole run. On the business overview every panel did too, except the three agent panels, which were empty because the test account sent no agent telemetry.
- **Time to response** stayed empty across about 500 successful non-streaming requests and filled in after 12 streaming ones. Azure documents the metric as the responsiveness measure for streaming requests, so an empty panel on non-streaming traffic is expected.
- The summary tiles, rendered by Managed Grafana's own renderer, matched the colours in [Reading the dashboards](#reading-the-dashboards): peak utilization was red during overload and green on a quiet slice, and the throttled-requests tile was orange during the burst and a green **0**, not "No data", on a slice with live traffic and no 429s.
- The deployment table's first column was clipped on live data, which hid the deployment name. The panel now names each series after its deployment. The default deployment and `*` both showed the deployment under its own name, and a name that matched nothing showed "No data".
- Alert timings and auto-resolve are in [Alerting](alerts.md#included-azure-monitor-metric-alerts).

Not covered: the Bicep stack was not redeployed for this run; listing several deployments in the table was not exercised, because the account had only one; and alert email delivery was not tested (the action group used a placeholder address). On live data the time-series legends show the whole label set after the metric name (for example `modeldeploymentname` and `resourceName`), which is verbose but still includes the deployment name.

Agent-trace queries were checked against a real workspace that received Azure AI Projects SDK telemetry; see [what Foundry did and did not emit](telemetry.md#what-foundry-did-and-did-not-emit). That run was limited to one SDK version, one region, and no server-side Foundry telemetry, so confirm the panels on your own traces.

## Acceptance checklist

- The three core dashboards and, when enabled, the business overview query using Grafana's managed identity. The opt-in Infinity dashboard uses its own service principal.
- Resource inventory contains expected authorized accounts/projects; missing rows trigger an RBAC check.
- A known agent execution produces correlated run, tool, and model spans with an OperationId.
- Telemetry freshness shows the known agent, model child and tool spans as recent when traffic is active; a separate quiet or uninstrumented workspace shows stale or no data instead of a false healthy state.
- In the troubleshooting table, a failed run shows its trace ID and only related spans in that trace; focus the trace to show successful and failed runs, and test an ID with no matching spans. Verify that unavailable model calls are not shown as zero.
- Model usage totals match known calls and do not count parent agent summaries twice.
- PTU utilization appears under the correct deployment; the legacy utilization metric is not used.
- A known request appears in request/token panels. No traffic is distinguished from missing permissions or unsupported metrics.
- A controlled failure appears in the trace table and the business overview failure-rate panel. Test alerts/action-group delivery in a nonproduction environment; do not overload a production PTU deployment to induce 429s.
- If using the optional secure webhook, test authenticated delivery and a real alert firing/resolution through the existing receiver. The endpoint and Entra role setup are external; see [secure webhook delivery](alerts.md#optional-secure-webhook-delivery).
- Evaluation panels are connected to actual evaluator events or clearly left unused.
- If you enabled the opt-in Infinity cost route, the dashboard shows the expected account and currency data and agrees with Cost Management in the portal. Billing data can lag.
- Retention, ingestion cap, access controls, and privacy settings meet your requirements.

The repository's offline CI checks KQL syntax and semantics with a representative schema, but cannot verify live data, KQL execution, model/SKU support, or notification delivery without your Azure environment.

For a future pairing with the [Foundry Agent Accelerator](https://github.com/michael-rechani/foundry-agent-accelerator), use its instrumented telemetry workspace as the target, then exercise a successful run, a failed run and an unknown-outcome run. Confirm the failure-rate alert below and above the known-outcome minimum, freshness with a shortened threshold, and trace lookup across `AppRequests` and `AppDependencies`. Run in a nonproduction environment; the accelerator does not replace the monitoring deployment.

## Private networking

Grafana and the new telemetry resources use public endpoints with Entra authorization by default. Both the Terraform and Bicep paths now include opt-in support for reusing an existing private Log Analytics workspace, adding an outbound Managed Private Endpoint from Grafana to an Azure Monitor Private Link Scope (AMPLS), deploying an inbound Grafana Private Endpoint with Private DNS options, and disabling Grafana public network access. See [private networking and workspace reuse](private-networking.md) for the configuration reference, AMPLS approval and refresh steps, and VNet-connected dashboard provisioning (not yet verified live). Existing Foundry inference network settings are untouched.

## Troubleshooting

| Symptom | Investigate |
| --- | --- |
| Grafana sign-in works but queries are forbidden | Managed identity data-source configuration, exact target RBAC scopes, role propagation |
| No PTU utilization | Correct account/deployment, provisioned SKU, metric definitions, region, time range, real traffic |
| Generic application traces but no agent charts | `gen_ai.operation.name` / agent attributes, actual SDK conventions, contract mapping |
| No traces at all | Exporter setup, publishing role, Entra authentication, ingestion network access, daily cap |
| KQL table/column errors | Querying the Log Analytics workspace tables, not an Application Insights classic table schema |
| Inaccurate percentiles/token totals | Sampling, missing usage fields, duplicate instrumentation, mixed workspaces |
| Alerts exist but no email | Action-group receiver, notification delivery, metric dimension matching, rule activation |
