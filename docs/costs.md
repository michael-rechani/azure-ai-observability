# Azure AI billed cost options

Billed cost is not collected by default. Foundry, PTU, agent-trace and capacity panels are read directly by Azure Managed Grafana's managed identity, but no Grafana data source tested here can query Cost Management with that identity (see [Direct Grafana queries](#direct-grafana-queries-and-per-viewer-access)). The baseline is the Azure portal and a budget; one opt-in route puts billed cost into Grafana.

For the live Lab test runs, checked alternatives, and per-viewer access investigation behind this guidance, see [cost validation and investigation history](cost-validation.md).

| | Portal and budget (baseline) | [Direct query with Infinity](#direct-cost-management-queries-with-infinity-opt-in) |
| --- | --- | --- |
| Switch | Always available in the portal. `monthlyAiCostBudgetAmount` (Bicep) or `monthly_ai_cost_budget_amount` (Terraform) adds a budget | `enableCostInfinity` (Bicep), `enable_cost_infinity` (Terraform) |
| Moving parts | Azure Cost Management in the portal; the budget notifies the existing action group | The Infinity plugin on Grafana, one service principal and its role |
| Secrets | None | **A rotating client secret** stored in Grafana (and in Terraform state) |
| Standing cost | None | None beyond Grafana itself |
| History and limits | Whatever Cost Management shows in the portal. The budget is a threshold notification, not a spending cap | Live Cost Management Query API: throttled (HTTP 429), daily data capped at 31 days per query, no stored history |
| Cost basis | Portal views and Cost Management exports are your choice | Actual cost only (not amortized) |
| Visibility | Each person's own Azure RBAC in the portal | Anyone who can edit queries on the Infinity data source inherits the principal's cost access |
| Dashboard | None in Grafana | `azure-ai-costs-infinity` |

The Business overview dashboard (`enableBusinessOverview` in Bicep, `enable_business_overview` in Terraform) has no cost panels; it shows agent and PTU signals only. The Foundry overview also carries a per-model estimate from token counts and list prices (see [Native estimate from Azure Monitor metrics](#native-estimate-from-azure-monitor-metrics-no-secret)), which is an estimate and not billed cost.

These are shared workload identities, not per-viewer Azure authorization. A successful workload-identity test does not establish that each viewer can see only costs permitted by that viewer's own Azure roles.

## Migrating from the removed cost collector

The optional Azure Function cost collector, its `AICostSnapshot_CL` table and the original cost dashboard have been removed. For billed cost in Grafana, use the [Infinity route](#direct-cost-management-queries-with-infinity-opt-in). Rename `enable_cost_dashboard` to `enable_business_overview` (Terraform) and `dashboardConfiguration.enableCostDashboard` to `enableBusinessOverview` (Bicep); it now gates only the Business overview dashboard. The `enableCostPipeline` / `costQueryScope` / `costLookbackDays` parameters (Bicep) and `enable_cost_pipeline` / `cost_query_scope` / `cost_lookback_days` variables (Terraform) no longer exist, so remove them from your parameter and variable files. Existing deployments should remove the pipeline resources. With Terraform, `terraform apply` removes them. Bicep deployments are incremental, so delete the Function app and its plan, the data collection rule and endpoint, the custom table, the storage account, the user-assigned managed identity and its role assignments (and any per-group custom roles) yourself, after confirming nothing else uses them. Existing `AICostSnapshot_CL` data is no longer read by any dashboard.

## Direct Cost Management queries with Infinity (opt-in)

This is the only billed-cost path in Grafana, and it is **not secretless**. Grafana's Infinity plugin calls the Cost Management Query API directly, so there is no cluster, storage account or export. The cost is one rotating secret and the access caveats below.

**Why it needs a secret.** Infinity 4.x (the version available to Azure Managed Grafana) cannot sign in with Grafana's managed identity or a federated credential. It supports OAuth2 client credentials, so a service principal signs in with a client secret that Grafana stores encrypted. The built-in Azure Monitor data source's managed-identity proxy rejects Cost Management requests. Nothing in this repository can remove the secret while that remains true; [issue #4](https://github.com/michael-rechani/azure-ai-observability/issues/4) tracks it and [alternatives checked](cost-validation.md#alternatives-checked) summarizes the options evaluated.

**What you get.** The `azure-ai-costs-infinity` dashboard shows month-to-date actual cost by currency, daily actual cost, cost by account and cost by meter for `microsoft.cognitiveservices/accounts` (Foundry, Azure OpenAI and Azure AI Services). Its `costScope` textbox holds the Cost Management scope being queried. Amounts are actual (not amortized) pretax costs in billing currency.

### Set it up

1. **Deploy.** There is nothing to create by hand. Bicep: set `enableCostInfinity` and `costInfinityScope` ([Bicep](bicep.md#optional-direct-cost-queries-with-infinity)). Terraform: set `enable_cost_infinity` and `cost_infinity_scope` in the Azure stage and `enable_cost_infinity_dashboard` in the Grafana stage ([Terraform](terraform.md#optional-direct-cost-queries-with-infinity)). Either path creates, in code:
   - a single-tenant **app registration and service principal** named `<name_prefix>-cost-query`;
   - a **custom role whose only action is `Microsoft.CostManagement/query/read`**, assigned to that principal at the chosen scope (the built-in Cost Management Reader role is no longer used);
   - the client secret ([who creates it](#who-creates-the-secret));
   - the Infinity plugin on the workspace, the data source and the dashboard.

2. **Choose the scope.** Both scopes use the same single-action role, so access is read-only in either case.
   - `subscription` (default) assigns it on the whole subscription. The dashboard then shows every AI account in the subscription, not only the monitored ones.
   - `resourceGroupManaged` assigns it on each monitored resource group, which needs monitored accounts. The dashboard defaults to one monitored group; change `costScope` to `/subscriptions/<id>/resourceGroups/<name>` to see another.

   The role name starts with `AI Observatory Cost Query infinity-cost` and ends with a hash, so you can find it in **Access control (IAM)**.

3. **Check what the deployer needs.** Creating the principal and the role takes two kinds of rights, and a deployment without them fails:
   - **Microsoft Entra:** permission to create app registrations (for example Application Developer, Application Administrator or Global Administrator, or the Graph permission `Application.ReadWrite.All`).
   - **Azure:** permission to create role definitions and assignments at the scope (Owner or User Access Administrator).

#### Who creates the secret

Infinity needs a client secret, and the two paths differ because of what each tool can do:

- **Terraform** creates it (`azuread_application_password`) and rotates it on a schedule, as described under [rotate or remove](#rotate-or-remove-the-secret). Both stages' state hold it, so protect the state as a credential.
- **Bicep** cannot create it. The Microsoft Graph Bicep extension's credential type has no field that returns the secret text, so the resource would be created without a usable value. The provisioning helper `scripts\provision_grafana.ps1` mints one instead, as the deployer who owns the app registration (`az ad app credential reset --append`, 180-day life), sends it only to Grafana and never writes it to a parameter, output or deployment record. You can still supply your own with `-CostInfinityClientSecret` or `AI_OBSERVABILITY_COST_CLIENT_SECRET`, for example when an Entra administrator creates it for you.

### Rotate or remove the secret

**Terraform rotates it for you.** The secret is replaced when it is older than `cost_infinity_secret_rotation_days` (default 90, 7 to 300), and the old one stays valid for 30 more days. When the period passes, apply the Azure stage, then reapply the Grafana stage so the data source gets the new secret. Confirm the dashboard still returns data (look at the panels, not the data source's **Save & test**). Nothing applies on its own, so schedule the applies and keep a reminder.

**Bicep: rerun the helper.** `scripts\deploy_bicep.ps1` (or `scripts\provision_grafana.ps1` alone) mints a new 180-day secret, updates the data source and, only after the data source is saved, deletes the earlier secrets named `grafana-infinity` on that app. It never touches secrets with other names. The first query after the update may still fail once with `AADSTS7000215`; reload after a few seconds. A rerun took about 72 seconds in testing, when the secret was supplied.

**Bring your own secret.** For either path you can create a secret yourself with `az ad app credential reset --append` and supply it (`TF_VAR_cost_infinity_client_secret` for the Terraform Grafana stage, `AI_OBSERVABILITY_COST_CLIENT_SECRET` or `-CostInfinityClientSecret` for the Bicep helper), then delete the old key with `az ad app credential delete --id <appId> --key-id <old-key-id>`.

**Remove the feature.** Set the switch to false and redeploy.

- **Terraform** destroys the app registration, service principal, secret, custom role and assignment with the next apply. Review the plan first.
- **Bicep** is incremental, and Microsoft Graph resources are not deleted with the resource group, so clean up explicitly:

  ```powershell
  az role assignment delete --assignee <sp-object-id>       # then delete the AI Observatory Cost Query infinity-cost roles
  az ad app delete --id <app-id>                            # also removes the service principal and its secrets
  ```

  The app is named `<name_prefix>-cost-query`; `az ad app list --display-name <name_prefix>-cost-query` finds it.

Delete the Infinity data source and dashboard in Grafana if you no longer want them. Delete the **Infinity cost data source** alert rule group (folder **AI observability alerts**, under **Alerting**) first or at the same time: once the data source or the service principal is gone the rule's query fails, and the rule fires on every evaluation until it is removed. With Terraform the rule group is destroyed together with the data source.

### Moving from the earlier manual setup

Earlier versions asked you to create the app registration and secret with `az ad` commands and pass their IDs in. Those inputs are gone.

1. Delete `costInfinityClientId` and `costInfinityServicePrincipalObjectId` (Bicep), or `cost_infinity_client_id` and `cost_infinity_service_principal_object_id` (Terraform), from your parameter and variable files. They are no longer accepted: Bicep rejects an undeclared parameter, and Terraform only warns about an undeclared variable in a `.tfvars` file, so remove them rather than leave them.
2. Redeploy. A **new** app registration, service principal and secret are created, and the Grafana data source is updated to use them. The `subscription` scope switches from the built-in Cost Management Reader to the single-action custom role; Terraform removes the old Reader assignment, while Bicep leaves it in place.
3. After the dashboard works, delete the old hand-made app (`az ad app delete --id <old-app-id>`) and, for Bicep, its leftover Cost Management Reader assignment.

### Things to know before you enable it

- **It is a shared identity, not per-viewer access.** Every viewer of the dashboard sees what the principal can read. Anyone who can edit queries on the Infinity data source (Grafana Editor and Admin) can run any Cost Management query the principal's role allows. The role allows only `Microsoft.CostManagement/query/read`, but that can expose all cost data at the scope, so use `resourceGroupManaged` where you can and restrict those roles.
- **The secret lives in Grafana, and in Terraform state.** Grafana never returns it through its API, but Terraform records it in the state of both stages. Supply the Grafana stage's copy as `TF_VAR_cost_infinity_client_secret`, never in a `.tfvars` file, and protect the state like a credential. The Bicep path keeps it out of the parameters, outputs and deployment history: the helper mints it, or reads `AI_OBSERVABILITY_COST_CLIENT_SECRET` or `-CostInfinityClientSecret`, and sends it only to Grafana.
- **Creating the principal needs Entra rights.** See [what the deployer needs](#set-it-up). If you cannot get them, create the secret out of band and use the Bicep override, or leave the feature off.
- **Bicep cannot preview the principal.** What-if and deployment stacks are not supported for Microsoft Graph resources, so the app registration is not shown in a preview. Microsoft Graph replication can also delay the first deployment; rerun if it fails once.
- **Expiry silently breaks the panels, and the health check will not tell you.** The panels fail with an authentication error (`AADSTS7000222` expired, `AADSTS7000215` wrong or revoked), but the data source's **Save & test** keeps reporting "Health check successful" with a wrong, revoked or expired secret, so it cannot be used to check the secret. The repo therefore ships a Grafana alert rule that fires when the Cost Management query fails (see [Get alerted when the secret fails](#get-alerted-when-the-secret-fails)). It detects a failure; it cannot warn before expiry, because Grafana cannot see the credential's end date, so still set a calendar reminder for the end date.
- **A cached token can hide a bad secret for up to an hour.** Grafana keeps using the access token it already has after the secret is revoked or expires. The failure appears when the token expires (about an hour) or when the data source is updated, so a rotation can look fine until later. Always confirm after you update the data source.
- **The Query API is throttled.** It returns HTTP 429 often. Infinity does not retry, so a panel can fail intermittently on refresh. Reload after a short wait. The daily panel is capped at 31 days per query (the API's limit for daily granularity), so the dashboard's time range should stay within a month.
- **It is live, not historical storage.** Nothing is kept outside Cost Management. If you need long history, set up a Cost Management export in the portal.
- **A continuation link fails the query** instead of silently showing a partial total.
- **Plugin installation by ARM is a preview feature** (`grafanaPlugins` on the Grafana workspace). If it is unavailable in your tenant, install **Infinity** from the Grafana plugin catalog and rerun; the helper stops with that instruction when the plugin is missing.

### Get alerted when the secret fails

The Infinity dashboard deployment also creates one Grafana-managed alert rule, **Infinity cost data source cannot query Cost Management**, in the folder **AI observability alerts** (rule group **Infinity cost data source**). It runs the dashboard's own month-to-date cost query, reduced to a single row count, so it checks the same scope, URL and credential the panels use. A failed query (expired, revoked or wrong secret, a removed Cost Management role, a network error) puts the rule in the `Alerting` state. An empty result counts as healthy, and the threshold on the count can never be reached, so the size of your bill never triggers it.

| Setting | Terraform variable | Bicep parameter | Default |
|---|---|---|---|
| Create the rule | `enable_cost_infinity_alert` | `enableCostInfinityAlert` | `true` |
| Evaluation interval (minutes, 5-1440) | `cost_infinity_alert_interval_minutes` | `costInfinityAlertIntervalMinutes` | `60` |
| Failure must last this long before it fires (minutes, 0-1440) | `cost_infinity_alert_pending_minutes` | `costInfinityAlertPendingMinutes` | `60` |

The defaults evaluate hourly and fire when two evaluations in a row fail. That is deliberate: the Cost Management Query API throttles with HTTP 429 and Infinity does not retry, so a single failure should not page anyone. Lowering the interval makes the rule hit that API more often. The minimum is 5 minutes so you can test the rule without waiting an hour. Setting the pending period to `0` fires on the first failed evaluation.

**You must add a contact point.** The repo creates the rule, not a way to notify anyone. In Azure Managed Grafana the default notification policy sends to a contact point named `empty` that has no integration, so a firing rule is visible in **Alerting** but nothing is delivered until you act. SMTP is also off by default, so an email contact point needs SMTP configured first; a webhook, Teams, Slack or similar contact point works without it. Create the contact point, then add a notification policy that routes the rule's labels to it:

- `component = cost-infinity` (the rule always carries this label)
- `severity = warning`
- `managed_by` is `azure-ai-observability-terraform` or `azure-ai-observability-bicep-v1`, depending on how it was deployed

**Ownership and removal.** Terraform owns the rule group it creates and removes it on `terraform destroy` or when the switch is false. The Bicep helper owns a rule group only if every rule in it carries its `managed_by` label; it stops before changing anything if a group with the same name belongs to someone else. Because the helper never deletes Grafana resources, setting `enableCostInfinityAlert` to false stops creating the rule but does not remove one that already exists; delete the **Infinity cost data source** group in **Alerting** yourself. A rule is created only together with the Infinity dashboard.

**What it will not do.**

- It does not warn before the secret expires. It fires after something has already failed, so keep the calendar reminder.
- Grafana keeps using the access token it already has, so a secret that is revoked or expires in Entra can take up to about an hour (the token lifetime) to surface through the rule. That delay is inferred from the cached-token behavior described above; it was not measured through the rule. Updating the data source, which a rotation does, makes Grafana request a new token, and a wrong secret written that way fired the rule at the next evaluation.
- A transient 429 fails the evaluation it hits (seen once in a preview evaluation). With the default pending period that only fires if failures continue for the whole period; how often real scheduled evaluations hit a 429 was not measured.

### What has been validated

Both the Bicep and Terraform Infinity paths have been exercised in throwaway Lab deployments, covering app registration and single-action `Microsoft.CostManagement/query/read` role creation, ARM installation of Infinity 4.0.0 on Grafana 12 / 12.4, backend query execution, secret rotation and failure behavior (`AADSTS7000215` / `AADSTS7000222`), and end-to-end firing and resolution of the secret-failure alert rule via webhook.

**Key gaps still not verified live:** real billed rows for `microsoft.cognitiveservices/accounts` (the test sandbox had no billed Azure AI spend), browser rendering of the Infinity panels, minimum non-admin deployer permissions, real secret expiry (`AADSTS7000222`) through the alert rule, email/SMTP alert delivery, and live 90-day Terraform rotation.

See [cost validation and investigation history](cost-validation.md#infinity-route-live-validation) for the full summary table, chronological deployment results, and [alternatives checked](cost-validation.md#alternatives-checked).

## Direct Grafana queries and per-viewer access

Grafana's managed identity reads Azure Monitor, Log Analytics and Resource Graph natively, which is why those panels need no secret. For Cost Management, the tested Infinity plugin (4.x) has no Azure managed-identity or federated-credential authentication, and the built-in Azure Monitor data source's managed-identity proxy rejected Cost Management POST requests as an unsupported path.

Until a Grafana data source supports Cost Management without a stored secret, choose the [direct Infinity query](#direct-cost-management-queries-with-infinity-opt-in) (shared service principal with a rotating client secret) or keep billed cost in the Azure portal with optional budget alerts.

**No per-viewer cost isolation in Grafana.** The Infinity data source uses a shared workload identity, so Grafana Viewer access and dashboard filters do not enforce each viewer's own Azure Cost Management permissions. Upstream Current User authentication (`oauthPassThru`), group-based Limited Viewer boundaries, and Azure Workbooks have not been validated as a production per-viewer Cost Management boundary in Azure Managed Grafana. See [direct Grafana queries and per-viewer access investigation](cost-validation.md#direct-grafana-queries-and-per-viewer-access-investigation) and [issue #4](https://github.com/michael-rechani/azure-ai-observability/issues/4) for test details and the acceptance bar.

## Native estimate from Azure Monitor metrics (no secret)

The Foundry overview dashboard includes a secretless table, **Estimated pay-as-you-go token cost by model (list price, not billed)**, built from Azure Monitor token metrics and a maintained list-price table. It is an **estimate**, not billed cost — the Azure portal, budget alerts and opt-in Infinity dashboard remain the source of billed cost.

The panel does **not** use Azure Monitor's `FoundryModelEstimatedCost` metric (a read-only reconciliation on one pay-as-you-go account found it well below billed cost and unitless). Pricing `OutputTokens` reproduced billed output charges in that check, while `InputTokens` includes cached prompt tokens and therefore overstates input cost when prompt caching is active. See [native token-cost estimate validation](cost-validation.md#native-token-cost-estimate-validation) for the reconciliation figures and live Grafana 12.4 rendering test.

### How the panel works

- **Tokens.** `InputTokens` and `OutputTokens` (Total) split by the `ModelName` dimension for the account selected on the dashboard, read by Grafana's managed identity through the Azure Monitor datasource.
- **Prices.** A `datatable` in [`queries/model-prices.kql`](../queries/model-prices.kql): USD per 1M tokens, Global Standard, `eastus2`, from the Azure Retail Prices API. It is read through the Azure Monitor datasource's Log Analytics query against the dashboard's **Telemetry workspace ARM ID**, so that variable must hold a workspace Grafana can query. The query reads no tables.
- **Join.** Grafana transformations join tokens to prices on the model name and multiply. There is no secret or extra resource.

### Keep the price table current

Prices change and your agreement may differ. To update them, edit `queries/model-prices.kql`, run `python scripts/build_dashboards.py`, then re-import or redeploy the dashboards. A model missing from the table is not dropped: it shows `not listed` for prices and `no list price` for cost, and its tokens are still counted. The footer's cost total leaves it out. Costs are rounded to cents, so a low-volume model can show `$0.00`.

### What it does not cover

- **Prompt caching.** All input tokens are priced as uncached, so a workload with heavy caching is overstated (roughly 30–50% in the single-account check; see [cost-validation.md](cost-validation.md#read-only-billing-reconciliation-5-days-3-models)).
- Batch, Flex, Priority, data-zone and regional pricing, long-context tiers (`gpt-5.5` and later are not in the table), hosted-agent compute, negotiated or discounted rates, and tax.
- **PTU.** Tokens served by a provisioned deployment are priced as if pay-as-you-go. That is a pay-as-you-go equivalent, not the PTU hourly bill.
- The panel relies on the metric names `Input Tokens` and `Output Tokens` and the `ModelName` dimension. If Azure changes them the panel visibly breaks rather than showing wrong numbers.

## What the numbers mean

The Infinity dashboard reports **actual cost** for Cognitive Services accounts (Foundry, Azure OpenAI and Azure AI Services) as Cost Management reports it, in billing currency, with currencies kept separate. It does not show amortized cost. It is not an invoice, total subscription spend, a per-deployment or PTU price, or a reservation-coverage report; reservation purchases, shared or billing-scope charges and tax can be omitted. Compare the totals with the Azure portal before relying on them.

Billing can arrive late or be revised, so recent days can change. No rows means **no cost reported yet**, not zero cost. Validate coverage and billing behavior with your own agreement before making financial decisions.

The Infinity principal uses a custom role with the single action `Microsoft.CostManagement/query/read` at both scopes, not the built-in [Cost Management Reader role](https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles/management-and-governance#cost-management-reader), which also includes `Microsoft.Support/*` and so is not strictly read-only. Read-only here still means it can read all cost data available at its scope: Viewer access and dashboard filters do not enforce the viewer's own Azure cost permissions. Review permissions for each customer, including permissions left over from an earlier deployment (for example a Cost Management Reader assignment from the earlier manual setup). See [cost validation and investigation history](cost-validation.md#single-action-custom-role-check-on-a-managed-identity) for the live single-action role tests.

## Troubleshooting

- **Infinity panels fail with an authentication error.** `AADSTS7000222` means the client secret expired and `AADSTS7000215` means it is wrong or revoked. The data source's **Save & test** can still report healthy, so check the panels. See [Rotate or remove the secret](#rotate-or-remove-the-secret) and [Get alerted when the secret fails](#get-alerted-when-the-secret-fails).
- **An Infinity panel fails once, then works.** The Cost Management Query API returns HTTP 429 under load and Infinity does not retry. Reload after a short wait.
- **The Infinity dashboard is empty.** Cost Management can lag, and the role at the configured `costScope` must allow the query. An empty result is not zero spend.
- **Role changes just made.** Azure role propagation can delay the first successful query.

