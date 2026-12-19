# Azure AI Observatory

**Foundry agents · OpenAI PTUs · Cost visibility**

Monitor existing **Microsoft Foundry** and **Azure OpenAI provisioned throughput (PTUs)** with separate dashboards backed by Azure Managed Grafana, Azure Monitor, and Application Insights / Log Analytics.

Looking for **who uses your PTUs through APIM**? Start with the independent [Azure PTU and APIM Monitoring workbook](https://github.com/michael-rechani/azure-ptu-apim-monitoring). It estimates allocation by APIM subscription; this repo focuses on operational dashboards, alerts, and Foundry agent troubleshooting, and does not replace that workbook.

## Start here

New here? Follow the [step-by-step guide](docs/getting-started.md), or choose a path:

| Path | Best for | Where to start |
| --- | --- | --- |
| **Use existing Grafana** | Import dashboards | [Existing infrastructure](docs/setup.md#use-existing-monitoring-infrastructure-instead) · [Manual import](docs/setup.md#manual-data-source-and-dashboard-import) |
| **Deploy with Terraform** | Two-stage provisioning | [Deploy with Terraform](#deploy-with-terraform) · [Terraform guide](docs/terraform.md) |
| **Deploy with Bicep** | Bicep and PowerShell provisioning | [Deploy with Bicep](#deploy-with-bicep) · [Bicep guide](docs/bicep.md) |

## Dashboards

### Foundry agent operations

![Grafana dashboard: Foundry agent operations](docs/images/foundry-grafana-preview.png)

[Troubleshoot failed agent runs and their model, tool, and dependency spans](docs/setup.md#reading-the-dashboards). The screenshot is an overview; the troubleshooting panel is directly below the summary in the dashboard.

### Azure OpenAI PTU performance

![Grafana dashboard: Azure OpenAI PTU performance](docs/images/ptu-grafana-preview.png)

### Business overview

![Grafana dashboard: Azure AI business overview](docs/images/business-overview-preview.png)

## Architecture

![Dark Azure AI Observatory architecture diagram showing the monitoring, dashboard, cost, and alerting flows](docs/images/azure-observability-architecture-dark.svg)

[View full size](docs/images/azure-observability-architecture-dark.svg) · [Architecture and data flows](docs/architecture.md)

## Deploy to Azure

Choose **Terraform or Bicep** to deploy monitoring resources, access, alerts and dashboards. Neither requires Python. Use one tool per deployment; their state and ownership are separate. Existing accounts and deployments are monitored, not created or resized.

**Prerequisites:** Azure CLI, resource creation and role assignment permissions, existing account regions and PTU deployment names, Grafana admin object ID and alert email. See [getting started](docs/getting-started.md) and [costs](docs/costs.md).

### Deploy with Terraform

Install Terraform 1.7+ and [configure protected, locked remote state](docs/getting-started.md#prepare-remote-state-for-terraform) for both stages; state can contain sensitive values. See the [Terraform guide](docs/terraform.md) for permissions and configuration.

**1. Create Azure monitoring resources**

Copy `terraform/azure/example.tfvars.example` to `terraform/azure/local.tfvars` and fill in the values. Set `enable_ptu_alerts = false` until [metric discovery](docs/setup.md#metric-discovery) confirms support.

```powershell
az login
az account set --subscription "<subscription-id>"
terraform -chdir=terraform\azure init
terraform -chdir=terraform\azure plan -var-file=local.tfvars
# Review the plan and charges before applying:
terraform -chdir=terraform\azure apply -var-file=local.tfvars
terraform -chdir=terraform\azure output
```

**2. Deploy and configure Grafana dashboards**

Copy `terraform/grafana/example.tfvars.example` to `terraform/grafana/local.tfvars`. Fill in the endpoint and monitoring workspace ID from the Azure outputs, plus the subscription and account/deployment details. See [Grafana configuration](docs/terraform.md#2-configure-the-grafana-stage) for optional dashboards and existing telemetry workspaces. After the Grafana Admin role propagates, use the same signed-in identity:

```powershell
$env:GRAFANA_AUTH = az account get-access-token --resource https://dashboard.azure.com --query accessToken -o tsv
if ($LASTEXITCODE -ne 0 -or -not $env:GRAFANA_AUTH) { throw "Could not obtain a Grafana Entra token" }
terraform -chdir=terraform\grafana init
terraform -chdir=terraform\grafana plan -var-file=local.tfvars
# Review the plan:
terraform -chdir=terraform\grafana apply -var-file=local.tfvars
terraform -chdir=terraform\grafana output dashboard_urls
Remove-Item Env:\GRAFANA_AUTH
```

### Deploy with Bicep

Install Azure CLI with Bicep and PowerShell 7. Copy `infra/main.example.bicepparam` to `infra/main.local.bicepparam`, fill in the values, and set `param enablePtuAlerts = false` until metrics are verified. See the [Bicep guide](docs/bicep.md) for permissions, dashboard defaults and reruns.

```powershell
az login
az account set --subscription "<subscription-id>"
# Create the resource group if needed:
az group create --name "<monitoring-rg>" --location "<region>"
pwsh -NoProfile -File .\scripts\deploy_bicep.ps1 -SubscriptionId "<subscription-id>" -ResourceGroup "<monitoring-rg>" -ParametersFile .\infra\main.local.bicepparam -WhatIf
# Review the what-if and charges:
pwsh -NoProfile -File .\scripts\deploy_bicep.ps1 -SubscriptionId "<subscription-id>" -ResourceGroup "<monitoring-rg>" -ParametersFile .\infra\main.local.bicepparam
```

Disabling a Bicep feature does not necessarily delete previously deployed resources; see the [Bicep guide](docs/bicep.md).

## What is included

| Area | Included | Prerequisite / boundary |
| --- | --- | --- |
| Foundry estate | Accounts, projects and ML workspaces | Resource Graph visibility |
| Foundry agents | Runs, failures, latency, tools, tokens and traces; recent failed runs, trace-level model/tool/dependency diagnostics, and workspace telemetry freshness | Instrumented telemetry; agent filter covers run charts, summary and recent failures; trace focus overrides it; freshness is workspace-wide |
| Foundry model usage | Requests and tokens | OpenAI metrics, not all providers |
| Estimated token cost | Tokens × maintained list prices | Estimate only; excludes PTU, batch and negotiated pricing |
| Billed cost | Opt-in Infinity dashboard | Shared identity and secret; see security defaults |
| Evaluations | Optional scores and pass/fail dashboard | Publish events; this repo does not run evaluations |
| Azure OpenAI PTUs | Utilization, requests, throttles, tokens, latency and cache | Supported metrics; no allocated PTUs or regional quota |
| Alerting | PTU metric and opt-in agent alerts; email plus an optional [Entra-secured webhook](docs/alerts.md#optional-secure-webhook-delivery) | Matching telemetry; heartbeat requires expected traffic |
| Business overview | Opt-in agent and PTU signals, no cost | Agent telemetry workspace; missing data is not proof of health |
| Cost budget | Optional monthly notifications | Not a spending cap; billing can lag |
| Operations | Deployment, dashboard generator, queries and runbooks | Offline validation needs no Azure credentials |

Foundry features do not all emit telemetry automatically. See [architecture and coverage](docs/architecture.md), [cost interpretation](docs/costs.md), and [alerting](docs/alerts.md) for details.

## Existing alternatives

For built-in views, evaluate Microsoft's [Foundry Agent Monitoring Dashboard](https://learn.microsoft.com/azure/foundry/observability/how-to/how-to-monitor-agents-dashboard), [Azure Monitor Agents view](https://learn.microsoft.com/azure/azure-monitor/app/agents-view), or [Managed Grafana Foundry dashboard](https://learn.microsoft.com/azure/managed-grafana/azure-ai-foundry-dashboard).

## Repository layout

```text
infra/       Bicep resources and access
terraform/   Azure resources and Grafana deployment
dashboards/  Importable dashboards
docs/images/ Screenshots and architecture diagram
queries/     KQL and Resource Graph queries
scripts/     Deployment helper and dashboard generators
examples/    OpenTelemetry example
docs/        Setup, telemetry, alerts and cost guides
tests/       Dashboard and deployment checks
```

## Security and cost defaults

- Grafana uses a managed identity and scoped read roles, without model management permissions.
- Both deployment paths disable public Grafana snapshots, viewer editing, editor administration and creator administration; Terraform applies these settings through AzAPI.
- Application Insights local authentication is disabled; senders need Entra authentication and the **Monitoring Metrics Publisher** role.
- Endpoints are public with Entra authorization by default; opt-in Private Endpoint, AMPLS Managed Private Endpoint, and existing-workspace reuse support are documented in [private networking](docs/private-networking.md) (not yet verified live).
- Log retention defaults to 30 days and ingestion to 1 GB per day; the cap can cause gaps and is not a spending limit.
- Opt-in Infinity billed-cost queries use a shared service principal with a rotating secret stored in Grafana and Terraform state. Query editors inherit its cost access; Grafana Viewer is **not** a per-viewer data-isolation boundary. Prefer the narrower `resourceGroupManaged` scope; review [permissions and limitations](docs/costs.md).
- Grafana, telemetry and alerts can incur charges; PTU and reservation charges are separate. Budgets notify but do not cap spending.

For offline validation and contributing, see [CONTRIBUTING.md](CONTRIBUTING.md); for security reporting, see [SECURITY.md](SECURITY.md). Licensed under [Apache-2.0](LICENSE).

## References

- [Azure OpenAI monitoring metrics](https://learn.microsoft.com/azure/foundry/openai/monitor-openai-reference)
- [Operating provisioned deployments](https://learn.microsoft.com/azure/foundry/openai/how-to/provisioned-get-started)
- [Foundry agent tracing](https://learn.microsoft.com/azure/foundry/observability/concepts/trace-agent-concept)
- [Application Insights agent monitoring and Grafana views](https://learn.microsoft.com/azure/azure-monitor/app/agents-view)
- [Azure Managed Grafana Azure Monitor integration](https://learn.microsoft.com/azure/managed-grafana/how-to-connect-azure-monitor)
- [Azure Cost Management query API](https://learn.microsoft.com/rest/api/cost-management/query/usage)
