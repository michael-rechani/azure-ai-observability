import copy
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PWSH = shutil.which("pwsh")
AZ = shutil.which("az")
SUBSCRIPTION = "11111111-1111-1111-1111-111111111111"
OTHER_SUBSCRIPTION = "33333333-3333-3333-3333-333333333333"
INFINITY_SECRET = "test-secret-value"
MINTED_SECRET = "minted-secret-value"
INFINITY_CLIENT_ID = "66666666-6666-6666-6666-666666666666"
SECURE_WEBHOOK = {
    "serviceUri": "https://receiver.example.com/alerts",
    "objectId": "11111111-1111-1111-1111-111111111111",
    "tenantId": "22222222-2222-2222-2222-222222222222",
    "identifierUri": "api://33333333-3333-3333-3333-333333333333",
}
ACCOUNT = {
    "subscriptionId": SUBSCRIPTION,
    "resourceGroup": "foundry-rg",
    "name": "foundry-account",
    "ptuDeployments": ["ptu-one"],
}


def parameters():
    return {
        "grafanaAdminObjectId": {"value": "22222222-2222-2222-2222-222222222222"},
        "notificationEmail": {"value": "alerts@customer.example"},
        "monitoredAccounts": {"value": [copy.deepcopy(ACCOUNT)]},
        "existingTelemetryWorkspaces": {"value": []},
        "monthlyAiCostBudgetAmount": {"value": 0},
    }


@unittest.skipUnless(PWSH, "PowerShell 7 is required to exercise Bicep deployment")
class BicepDeploymentTests(unittest.TestCase):
    def run_harness(self, action, values=None, mode="new", endpoint=None, what_if=False, business_overview=True,
                    cost_infinity=False,
                    infinity_secret=None, plugin_missing=False, infinity_scope=None, infinity_alert=True,
                    alert_interval=None, alert_pending=None, mint_fails=False, alert_thresholds=None,
                    skip_grafana=False, ampls_mpe=False):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            parameter_data = parameters() if values is None else values
            parameter_file = directory / "parameters.json"
            parameter_file.write_text(json.dumps(parameter_data), encoding="utf-8")
            bicepparam = directory / "local.bicepparam"
            bicepparam.touch()
            bundle = directory / "bundle.json"
            bundle.write_text(json.dumps({
                "parametersJson": json.dumps({"parameters": parameter_data}),
                "templateJson": "{}",
            }), encoding="utf-8")
            log = directory / "calls.json"
            environment = os.environ.copy()
            environment.update({
                "TEST_ACTION": action,
                "TEST_MODE": mode,
                "TEST_ENDPOINT": endpoint or "https://test.eastus.grafana.azure.com",
                "TEST_PARAMETERS": str(parameter_file),
                "TEST_PARAMETER_FILE": str(bicepparam),
                "TEST_BUNDLE": str(bundle),
                "TEST_LOG": str(log),
                "TEST_WHAT_IF": str(what_if).lower(),
                "TEST_SKIP_GRAFANA": str(skip_grafana).lower(),
                "TEST_AMPLS_MPE": str(ampls_mpe).lower(),
                "TEST_BUSINESS_OVERVIEW": str(business_overview).lower(),
                "TEST_COST_INFINITY": str(cost_infinity).lower(),
                "TEST_PLUGIN_MISSING": str(plugin_missing).lower(),
                "TEST_INFINITY_SCOPE": infinity_scope or "",
                "TEST_INFINITY_ALERT": str(infinity_alert).lower(),
                "TEST_ALERT_INTERVAL": str(alert_interval or ""),
                "TEST_ALERT_PENDING": str(alert_pending if alert_pending is not None else ""),
                "TEST_ALERT_THRESHOLDS": json.dumps(alert_thresholds) if alert_thresholds is not None else "",
                "TEST_INFINITY_SECRET_PARAMETER": str(infinity_secret == "parameter").lower(),
                "TEST_MINT_FAILS": str(mint_fails).lower(),
            })
            environment.pop("AI_OBSERVABILITY_COST_CLIENT_SECRET", None)
            if infinity_secret == "env":
                environment["AI_OBSERVABILITY_COST_CLIENT_SECRET"] = INFINITY_SECRET
            result = subprocess.run(
                [PWSH, "-NoLogo", "-NoProfile", "-NonInteractive", "-File", str(ROOT / "tests" / "bicep_harness.ps1")],
                env=environment, capture_output=True, text=True,
            )
            # PowerShell's error view wraps long messages at the terminal width, which differs by platform.
            result.stderr = re.sub(r"\s*\n(?:\s*\|)?\s*", " ", re.sub(r"\x1b\[[0-9;]*m", "", result.stderr))
            calls = json.loads(log.read_text(encoding="utf-8-sig"))
            return result, calls

    def test_budget_requires_accounts_in_the_monitoring_subscription(self):
        cross = parameters()
        cross["monitoredAccounts"]["value"][0]["subscriptionId"] = OTHER_SUBSCRIPTION
        result, _ = self.run_harness("validate", cross)
        self.assertEqual(result.returncode, 0, result.stderr)

        cross["monthlyAiCostBudgetAmount"]["value"] = 100
        cross["costBudgetStartDate"] = {"value": "2026-11-01T00:00:00Z"}
        cross["costBudgetEndDate"] = {"value": "2027-11-01T00:00:00Z"}
        result, _ = self.run_harness("validate", cross)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("monitoring subscription", result.stderr)

    def test_invalid_budget_workspace_duplicates_and_placeholders_fail(self):
        cases = []
        invalid_budget = parameters()
        invalid_budget["monthlyAiCostBudgetAmount"] = {"value": 100}
        invalid_budget["costBudgetStartDate"] = {"value": "2026-11-02T00:00:00Z"}
        invalid_budget["costBudgetEndDate"] = {"value": "2027-01-01T00:00:00Z"}
        cases.append((invalid_budget, "starting on the first"))
        workspace = parameters()
        workspace["dashboardTelemetryWorkspaceResourceId"] = {"value": "/subscriptions/missing"}
        cases.append((workspace, "existingTelemetryWorkspaces"))
        duplicate = parameters()
        duplicate["monitoredAccounts"]["value"].append(copy.deepcopy(ACCOUNT))
        cases.append((duplicate, "listed more than once"))
        placeholder = parameters()
        placeholder["grafanaAdminObjectId"] = {"value": "00000000-0000-0000-0000-000000000000"}
        cases.append((placeholder, "nonzero GUID"))
        invalid_prefix = parameters()
        invalid_prefix["namePrefix"] = {"value": "Invalid-Prefix"}
        cases.append((invalid_prefix, "namePrefix must"))
        for values, expected in cases:
            with self.subTest(expected=expected):
                result, _ = self.run_harness("validate", values)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected, result.stderr)

    def test_account_resource_group_names_cannot_contain_path_traversal(self):
        for group in (".", "..", "foundry%2fother", "foundry?other", "foundry#other", "foundry\\other", "foundry/other", "foundry\x01other"):
            with self.subTest(group=group):
                scoped = parameters()
                scoped["monitoredAccounts"]["value"][0]["resourceGroup"] = group
                result, _ = self.run_harness("validate", scoped)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("resource group", result.stderr)

    def test_optional_secure_webhook_validates_url_and_entra_fields(self):
        values = parameters()
        values["notificationSecureWebhook"] = {"value": SECURE_WEBHOOK}
        result, _ = self.run_harness("validate", values)
        self.assertEqual(result.returncode, 0, result.stderr)
        for field, value, message in (
            ("serviceUri", "http://receiver.example.com/alerts", "HTTPS"),
            ("serviceUri", "https://user:password@receiver.example.com/alerts", "credentials"),
            ("serviceUri", "https://receiver.example.com/alerts?token=value", "query"),
            ("serviceUri", "https://receiver.example.com/alerts#", "fragment"),
            ("serviceUri", "https://receiver.example.com/alerts with space", "whitespace"),
            ("serviceUri", "https://receiver.example.com\\alerts", "whitespace"),
            ("objectId", "00000000-0000-0000-0000-000000000000", "nonzero GUID"),
            ("tenantId", "invalid", "nonzero GUID"),
            ("identifierUri", "", "identifierUri"),
        ):
            with self.subTest(field=field, value=value):
                values = parameters()
                values["notificationSecureWebhook"] = {"value": {**SECURE_WEBHOOK, field: value}}
                result, _ = self.run_harness("validate", values)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_workspace_reuse_and_private_networking_validation(self):
        valid_workspace_id = (
            f"/subscriptions/{SUBSCRIPTION}/resourceGroups/platform-rg/"
            "providers/Microsoft.OperationalInsights/workspaces/platform-logs"
        )
        valid_subnet_id = (
            f"/subscriptions/{SUBSCRIPTION}/resourceGroups/network-rg/"
            "providers/Microsoft.Network/virtualNetworks/app-vnet/subnets/pe-subnet"
        )
        valid_vnet_id = (
            f"/subscriptions/{SUBSCRIPTION}/resourceGroups/hub-rg/"
            "providers/Microsoft.Network/virtualNetworks/hub-vnet"
        )
        valid_dns_id = (
            f"/subscriptions/{OTHER_SUBSCRIPTION}/resourceGroups/dns-rg/"
            "providers/Microsoft.Network/privateDnsZones/privatelink.grafana.azure.com"
        )
        valid_ampls_id = (
            f"/subscriptions/{OTHER_SUBSCRIPTION}/resourceGroups/platform-rg/"
            "providers/Microsoft.Insights/privateLinkScopes/platform-ampls"
        )

        valid_managed_dns = parameters()
        valid_managed_dns["createMonitoringWorkspace"] = {"value": False}
        valid_managed_dns["existingTelemetryWorkspaces"] = {"value": [{
            "subscriptionId": SUBSCRIPTION,
            "resourceGroup": "platform-rg",
            "name": "platform-logs",
        }]}
        valid_managed_dns["dashboardTelemetryWorkspaceResourceId"] = {"value": valid_workspace_id}
        valid_managed_dns["grafanaPublicNetworkAccess"] = {"value": "Disabled"}
        valid_managed_dns["grafanaPrivateEndpointSubnetId"] = {"value": valid_subnet_id}
        valid_managed_dns["grafanaPrivateEndpointLocation"] = {"value": "eastus2"}
        valid_managed_dns["createGrafanaPrivateDnsZone"] = {"value": True}
        valid_managed_dns["grafanaPrivateDnsZoneVnetIds"] = {"value": [valid_vnet_id]}
        valid_managed_dns["monitorPrivateLinkScopeId"] = {"value": valid_ampls_id}
        result, _ = self.run_harness("validate", valid_managed_dns)
        self.assertEqual(result.returncode, 0, result.stderr)

        valid_existing_dns = copy.deepcopy(valid_managed_dns)
        valid_existing_dns["createGrafanaPrivateDnsZone"] = {"value": False}
        valid_existing_dns["grafanaPrivateDnsZoneVnetIds"] = {"value": []}
        valid_existing_dns["grafanaPrivateDnsZoneId"] = {"value": valid_dns_id}
        result, _ = self.run_harness("validate", valid_existing_dns)
        self.assertEqual(result.returncode, 0, result.stderr)

        cases = []
        missing_ws = parameters()
        missing_ws["createMonitoringWorkspace"] = {"value": False}
        cases.append((missing_ws, "dashboardTelemetryWorkspaceResourceId is required"))

        publishers_on_reuse = copy.deepcopy(valid_managed_dns)
        publishers_on_reuse["telemetryPublisherPrincipals"] = {"value": [{
            "principalId": "44444444-4444-4444-4444-444444444444",
            "principalType": "ServicePrincipal",
        }]}
        cases.append((publishers_on_reuse, "telemetryPublisherPrincipals requires createMonitoringWorkspace"))

        bad_public_flag = parameters()
        bad_public_flag["grafanaPublicNetworkAccess"] = {"value": "Private"}
        cases.append((bad_public_flag, "Enabled or Disabled"))

        disabled_no_subnet = parameters()
        disabled_no_subnet["grafanaPublicNetworkAccess"] = {"value": "Disabled"}
        cases.append((disabled_no_subnet, "grafanaPrivateEndpointSubnetId is required"))

        wrong_sub_subnet = parameters()
        wrong_sub_subnet["grafanaPrivateEndpointSubnetId"] = {"value": valid_subnet_id.replace(SUBSCRIPTION, OTHER_SUBSCRIPTION)}
        cases.append((wrong_sub_subnet, "monitoring subscription"))

        traversal_subnet = parameters()
        traversal_subnet["grafanaPrivateEndpointSubnetId"] = {"value": valid_subnet_id.replace("network-rg", "..")}
        cases.append((traversal_subnet, "path traversal"))

        location_no_subnet = parameters()
        location_no_subnet["grafanaPrivateEndpointLocation"] = {"value": "eastus2"}
        cases.append((location_no_subnet, "grafanaPrivateEndpointLocation requires"))

        both_dns = copy.deepcopy(valid_managed_dns)
        both_dns["grafanaPrivateDnsZoneId"] = {"value": valid_dns_id}
        cases.append((both_dns, "not both"))

        wrong_dns_zone = copy.deepcopy(valid_existing_dns)
        wrong_dns_zone["grafanaPrivateDnsZoneId"] = {"value": valid_dns_id.replace("privatelink.grafana.azure.com", "privatelink.monitor.azure.com")}
        cases.append((wrong_dns_zone, "privatelink.grafana.azure.com"))

        vnets_no_managed = copy.deepcopy(valid_existing_dns)
        vnets_no_managed["grafanaPrivateDnsZoneVnetIds"] = {"value": [valid_vnet_id]}
        cases.append((vnets_no_managed, "grafanaPrivateDnsZoneVnetIds requires"))

        dup_vnets = copy.deepcopy(valid_managed_dns)
        dup_vnets["grafanaPrivateDnsZoneVnetIds"] = {"value": [valid_vnet_id, valid_vnet_id.upper()]}
        cases.append((dup_vnets, "listed more than once"))

        bad_ampls = parameters()
        bad_ampls["monitorPrivateLinkScopeId"] = {"value": valid_workspace_id}
        cases.append((bad_ampls, "privateLinkScopes"))

        for values, expected in cases:
            with self.subTest(expected=expected):
                result, _ = self.run_harness("validate", values)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected, result.stderr)

    def test_deploy_skip_grafana_provisioning_skips_http_calls_and_prints_next_steps(self):
        result, calls = self.run_harness("deploy", skip_grafana=True, ampls_mpe=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls["http"], [])
        self.assertFalse(Path(calls["parameterTemp"]).exists())
        self.assertIn("Grafana provisioning skipped", result.stdout)
        self.assertIn("az grafana mpe refresh", result.stdout)
        self.assertIn("scripts/provision_grafana.ps1", result.stdout)

    def test_grafana_creates_dashboards_with_separate_workspace_defaults(self):
        result, calls = self.run_harness("grafana")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(all(call["maximumRedirection"] == 0 for call in calls["http"]))
        posts = [call for call in calls["http"] if call["method"] == "Post"]
        self.assertEqual(len(posts), 5)
        source = posts[0]["body"]
        self.assertEqual(source["jsonData"]["azureAuthType"], "msi")
        self.assertEqual(source["jsonData"]["subscriptionId"], SUBSCRIPTION)
        dashboards = {call["body"]["dashboard"]["uid"]: call["body"] for call in posts[1:]}
        self.assertEqual(
            set(dashboards),
            {"foundry-overview", "foundry-agent-operations", "azure-openai-ptu", "azure-ai-business-overview"},
        )
        available_uids = set(dashboards)
        for body in dashboards.values():
            for link in body["dashboard"].get("links", []):
                self.assertIn(link["url"].split("/")[2], available_uids)
        for body in dashboards.values():
            self.assertFalse(body["overwrite"])
            self.assertIn("managed-by-azure-ai-observability-bicep", body["dashboard"]["tags"])
            self.assertNotIn("${DS_AZURE_MONITOR}", json.dumps(body))
        agent_vars = dashboards["foundry-agent-operations"]["dashboard"]["templating"]["list"]
        business_vars = dashboards["azure-ai-business-overview"]["dashboard"]["templating"]["list"]
        self.assertIn("/resourceGroups/agents/", agent_vars[0]["current"]["value"])
        business_defaults = {item["name"]: item["current"]["value"] for item in business_vars}
        self.assertNotIn("monitoringWorkspaceResourceId", business_defaults)
        self.assertEqual(business_defaults["ptuAccount"], "foundry-account")
        self.assertEqual(business_defaults["ptuDeployment"], "ptu-one")

    def test_grafana_omits_the_business_overview_unless_enabled(self):
        result, calls = self.run_harness("grafana", business_overview=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        posts = [call for call in calls["http"] if call["method"] == "Post"]
        dashboards = {call["body"]["dashboard"]["uid"]: call["body"]["dashboard"] for call in posts[1:]}
        self.assertEqual(
            set(dashboards),
            {"foundry-overview", "foundry-agent-operations", "azure-openai-ptu"},
        )
        available_uids = set(dashboards)
        for dashboard in dashboards.values():
            for link in dashboard.get("links", []):
                self.assertIn(link["url"].split("/")[2], available_uids)

    def dashboard_posts(self, calls):
        return {
            call["body"]["dashboard"]["uid"]: call["body"]["dashboard"]
            for call in calls["http"]
            if call["method"] == "Post" and call["path"] == "/api/dashboards/db"
        }

    def panel_by_title(self, dashboard, title):
        return next(panel for panel in dashboard["panels"] if panel.get("title") == title)

    def override_thresholds(self, panel, regexp):
        override = next(
            item for item in panel["fieldConfig"]["overrides"]
            if item["matcher"] == {"id": "byRegexp", "options": regexp}
        )
        return next(prop["value"]["steps"] for prop in override["properties"] if prop["id"] == "thresholds")

    def test_grafana_default_thresholds_match_committed_dashboards(self):
        for configured in (
            None,
            {
                "ptuUtilizationThreshold": 85,
                "agentFailureRateThresholdPercent": 10,
                "agentP95LatencyThresholdMs": 5000,
            },
        ):
            with self.subTest(configured=configured):
                result, calls = self.run_harness("grafana", alert_thresholds=configured)
                self.assertEqual(result.returncode, 0, result.stderr)
                dashboards = self.dashboard_posts(calls)
                for uid, filename in (
                    ("azure-openai-ptu", "openai-ptu.json"),
                    ("foundry-agent-operations", "foundry-agents.json"),
                    ("azure-ai-business-overview", "business-overview.json"),
                ):
                    committed = json.loads(
                        (ROOT / "dashboards" / filename)
                        .read_text(encoding="utf-8")
                        .replace("${DS_AZURE_MONITOR}", "ai-observability-azure-monitor")
                    )
                    self.assertEqual(dashboards[uid]["panels"], committed["panels"])

    def test_grafana_rewrites_thresholds_for_overrides_ptu_100_and_odd_values(self):
        result, calls = self.run_harness(
            "grafana",
            alert_thresholds={
                "ptuUtilizationThreshold": 90,
                "agentFailureRateThresholdPercent": 12,
                "agentP95LatencyThresholdMs": 4000,
            },
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        dashboards = self.dashboard_posts(calls)
        expected_ptu = [
            {"color": "green", "value": None},
            {"color": "orange", "value": 90},
            {"color": "red", "value": 100},
        ]
        expected_failure = [
            {"color": "green", "value": None},
            {"color": "orange", "value": 6},
            {"color": "red", "value": 12},
        ]
        expected_latency = [
            {"color": "green", "value": None},
            {"color": "orange", "value": 2000},
            {"color": "red", "value": 4000},
        ]
        for title in ("PTU utilization - average", "PTU utilization - maximum", "Peak PTU utilization"):
            panel = self.panel_by_title(dashboards["azure-openai-ptu"], title)
            self.assertEqual(panel["fieldConfig"]["defaults"]["thresholds"]["steps"], expected_ptu)
        throttled_ptu = self.panel_by_title(dashboards["azure-openai-ptu"], "Throttled (429) - period total")
        self.assertEqual(
            throttled_ptu["fieldConfig"]["defaults"]["thresholds"]["steps"],
            [{"color": "green", "value": None}, {"color": "orange", "value": 1}],
        )
        self.assertEqual(
            self.panel_by_title(dashboards["foundry-agent-operations"], "Agent run latency")["fieldConfig"]["defaults"]["thresholds"]["steps"],
            expected_latency,
        )
        agent_summary = self.panel_by_title(dashboards["foundry-agent-operations"], "Agent summary - selected period")
        self.assertEqual(self.override_thresholds(agent_summary, "/^FailureRatePercent$/"), expected_failure)
        self.assertEqual(self.override_thresholds(agent_summary, "/^P95_ms$/"), expected_latency)
        biz = dashboards["azure-ai-business-overview"]
        self.assertEqual(self.panel_by_title(biz, "PTU utilization - average")["fieldConfig"]["defaults"]["thresholds"]["steps"], expected_ptu)
        self.assertEqual(self.panel_by_title(biz, "Peak PTU utilization")["fieldConfig"]["defaults"]["thresholds"]["steps"], expected_ptu)
        self.assertEqual(self.panel_by_title(biz, "Agent run latency")["fieldConfig"]["defaults"]["thresholds"]["steps"], expected_latency)
        self.assertEqual(self.panel_by_title(biz, "Agent run failure rate")["fieldConfig"]["defaults"]["thresholds"]["steps"], expected_failure)
        biz_summary = self.panel_by_title(biz, "Agent summary - selected period")
        self.assertEqual(self.override_thresholds(biz_summary, "/^FailureRatePercent$/"), expected_failure)
        self.assertEqual(self.override_thresholds(biz_summary, "/^P95_ms$/"), expected_latency)
        for uid, titles in (
            ("azure-openai-ptu", ("Peak PTU utilization", "Throttled (429) - period total")),
            ("foundry-agent-operations", ("Agent summary - selected period",)),
            ("azure-ai-business-overview", ("Agent summary - selected period", "Peak PTU utilization", "Throttled (429) - period total")),
        ):
            for title in titles:
                mappings = self.panel_by_title(dashboards[uid], title)["fieldConfig"]["defaults"]["mappings"]
                self.assertEqual(mappings[0]["options"]["match"], "null+nan")
                self.assertEqual(mappings[0]["options"]["result"]["text"], "No data")
                self.assertEqual(mappings[0]["options"]["result"]["color"], "text")

        result, calls = self.run_harness(
            "grafana",
            alert_thresholds={
                "ptuUtilizationThreshold": 100,
                "agentFailureRateThresholdPercent": 15,
                "agentP95LatencyThresholdMs": 2501,
            },
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        dashboards = self.dashboard_posts(calls)
        collapsed_ptu = [{"color": "green", "value": None}, {"color": "red", "value": 100}]
        self.assertEqual(
            self.panel_by_title(dashboards["azure-openai-ptu"], "Peak PTU utilization")["fieldConfig"]["defaults"]["thresholds"]["steps"],
            collapsed_ptu,
        )
        self.assertEqual(
            self.panel_by_title(dashboards["azure-ai-business-overview"], "PTU utilization - average")["fieldConfig"]["defaults"]["thresholds"]["steps"],
            collapsed_ptu,
        )
        self.assertEqual(
            self.override_thresholds(
                self.panel_by_title(dashboards["foundry-agent-operations"], "Agent summary - selected period"),
                "/^FailureRatePercent$/",
            ),
            [{"color": "green", "value": None}, {"color": "orange", "value": 7.5}, {"color": "red", "value": 15}],
        )
        self.assertEqual(
            self.panel_by_title(dashboards["foundry-agent-operations"], "Agent run latency")["fieldConfig"]["defaults"]["thresholds"]["steps"],
            [{"color": "green", "value": None}, {"color": "orange", "value": 1250.5}, {"color": "red", "value": 2501}],
        )

    def test_grafana_rejects_invalid_alert_thresholds_before_changing_anything(self):
        for bad in (
            {"ptuUtilizationThreshold": 0},
            {"ptuUtilizationThreshold": 101},
            {"agentFailureRateThresholdPercent": 0},
            {"agentFailureRateThresholdPercent": 105},
            {"agentP95LatencyThresholdMs": 0},
            {"agentP95LatencyThresholdMs": "fast"},
        ):
            with self.subTest(bad=bad):
                result, calls = self.run_harness("grafana", alert_thresholds=bad)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("alertThresholds", result.stderr)
                self.assertEqual(calls["http"], [])

    def infinity_parameters(self, scope="subscription"):
        values = parameters()
        values["enableCostInfinity"] = {"value": True}
        values["costInfinityScope"] = {"value": scope}
        return values

    def test_infinity_needs_a_valid_scope_and_no_principal_parameters(self):
        result, _ = self.run_harness("validate", self.infinity_parameters())
        self.assertEqual(result.returncode, 0, result.stderr)

        bad_scope = self.infinity_parameters("resourceGroup")
        result, _ = self.run_harness("validate", bad_scope)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("costInfinityScope", result.stderr)

        disabled = parameters()
        result, _ = self.run_harness("validate", disabled)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_infinity_resource_group_scope_needs_monitored_accounts_in_this_subscription(self):
        ok = self.infinity_parameters("resourceGroupManaged")
        result, _ = self.run_harness("validate", ok)
        self.assertEqual(result.returncode, 0, result.stderr)

        none = self.infinity_parameters("resourceGroupManaged")
        none["monitoredAccounts"]["value"] = []
        result, _ = self.run_harness("validate", none)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("monitored account", result.stderr)

        cross = self.infinity_parameters("resourceGroupManaged")
        cross["monitoredAccounts"]["value"][0]["subscriptionId"] = OTHER_SUBSCRIPTION
        result, _ = self.run_harness("validate", cross)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("monitoring subscription", result.stderr)

    def test_grafana_provisions_infinity_source_with_the_secret_only_in_secure_data(self):
        for how, secret in (("env", INFINITY_SECRET), ("parameter", INFINITY_SECRET), (None, MINTED_SECRET)):
            with self.subTest(secret=how):
                result, calls = self.run_harness("grafana", cost_infinity=True, infinity_secret=how)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn(secret, result.stdout + result.stderr)
                posts = [call for call in calls["http"] if call["method"] == "Post"]
                sources = [call["body"] for call in posts if call["path"] == "/api/datasources"]
                infinity = next(body for body in sources if body["type"] == "yesoreyeram-infinity-datasource")
                self.assertEqual(infinity["uid"], "ai-observability-cost-infinity")
                self.assertEqual(infinity["jsonData"]["auth_method"], "oauth2")
                self.assertFalse(infinity["jsonData"]["oauthPassThru"])
                self.assertEqual(infinity["jsonData"]["allowedHosts"], ["https://management.azure.com"])
                self.assertEqual(infinity["jsonData"]["oauth2"]["oauth2_type"], "client_credentials")
                self.assertEqual(infinity["jsonData"]["oauth2"]["client_id"], INFINITY_CLIENT_ID)
                self.assertEqual(
                    infinity["jsonData"]["oauth2"]["token_url"],
                    "https://login.microsoftonline.com/55555555-5555-5555-5555-555555555555/oauth2/token",
                )
                self.assertEqual(infinity["secureJsonData"]["oauth2ClientSecret"], secret)
                self.assertNotIn(secret, json.dumps(infinity["jsonData"]))
                for call in calls["http"]:
                    if call["body"] is not None and call["path"] != "/api/datasources":
                        self.assertNotIn(secret, json.dumps(call["body"]))
                minted = [command for command in calls["cli"] if command[:4] == ["ad", "app", "credential", "reset"]]
                self.assertEqual(len(minted), 1 if how is None else 0)
                if minted:
                    command = minted[0]
                    self.assertIn("--append", command)
                    self.assertEqual(command[command.index("--id") + 1], INFINITY_CLIENT_ID)
                    self.assertEqual(command[command.index("--display-name") + 1], "grafana-infinity")
                    self.assertNotIn(MINTED_SECRET, json.dumps(command))
                dashboards = {
                    call["body"]["dashboard"]["uid"]: call["body"]["dashboard"]
                    for call in posts if call["path"] == "/api/dashboards/db"
                }
                self.assertEqual(len(dashboards), 5)
                dashboard = dashboards["azure-ai-costs-infinity"]
                self.assertNotIn("${DS_COST_INFINITY}", json.dumps(dashboard))
                self.assertIn("ai-observability-cost-infinity", json.dumps(dashboard))
                scope = next(item for item in dashboard["templating"]["list"] if item["name"] == "costScope")
                self.assertEqual(scope["current"]["value"], f"/subscriptions/{SUBSCRIPTION}")

    def test_grafana_retires_earlier_minted_secrets_only_after_the_source_is_saved(self):
        result, calls = self.run_harness("grafana", cost_infinity=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        deletes = [command for command in calls["cli"] if command[:4] == ["ad", "app", "credential", "delete"]]
        self.assertEqual(
            [command[command.index("--key-id") + 1] for command in deletes],
            ["old-key-one", "old-key-two"],
        )
        cli_order = [command for command in calls["cli"] if command[0] == "ad"]
        self.assertEqual([command[3] for command in cli_order], ["list", "reset", "delete", "delete"])

        result, calls = self.run_harness("grafana", cost_infinity=True, infinity_secret="env")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any(command[0] == "ad" for command in calls["cli"]))

    def test_grafana_scopes_the_infinity_dashboard_to_the_configured_resource_group(self):
        scope = f"/subscriptions/{SUBSCRIPTION}/resourceGroups/foundry-rg"
        result, calls = self.run_harness(
            "grafana", cost_infinity=True, infinity_secret="env", infinity_scope=scope,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        dashboard = next(
            call["body"]["dashboard"] for call in calls["http"]
            if call["path"] == "/api/dashboards/db" and call["body"]["dashboard"]["uid"] == "azure-ai-costs-infinity"
        )
        variable = next(item for item in dashboard["templating"]["list"] if item["name"] == "costScope")
        self.assertEqual(variable["current"]["value"], scope)

    def test_grafana_rejects_an_untrusted_infinity_scope(self):
        for scope in (
            "/subscriptions/not-a-guid",
            f"/subscriptions/{SUBSCRIPTION}/providers/Microsoft.Authorization",
            f"/subscriptions/{SUBSCRIPTION}/resourceGroups/a/../b",
        ):
            with self.subTest(scope=scope):
                result, calls = self.run_harness(
                    "grafana", cost_infinity=True, infinity_secret="env", infinity_scope=scope,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("costInfinityScope", result.stderr)
                self.assertEqual(calls["http"], [])

    def test_grafana_stops_before_changing_anything_when_the_secret_cannot_be_minted_or_the_plugin_is_missing(self):
        result, calls = self.run_harness("grafana", cost_infinity=True, mint_fails=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("client secret", result.stderr)
        self.assertFalse(any(call["method"] in ("Post", "Put") for call in calls["http"]))
        self.assertFalse(any(command[3] == "delete" for command in calls["cli"] if command[0] == "ad"))

        result, calls = self.run_harness("grafana", cost_infinity=True, infinity_secret="env", plugin_missing=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not installed", result.stderr)
        self.assertNotIn(INFINITY_SECRET, result.stdout + result.stderr)
        self.assertFalse(any(call["method"] in ("Post", "Put") for call in calls["http"]))

    def test_grafana_rotates_an_owned_infinity_source_and_rejects_an_unowned_one(self):
        result, calls = self.run_harness("grafana", mode="existing", cost_infinity=True, infinity_secret="env")
        self.assertEqual(result.returncode, 0, result.stderr)
        update = next(
            call for call in calls["http"]
            if call["method"] == "Put" and call["path"].endswith("ai-observability-cost-infinity")
        )
        self.assertEqual(update["body"]["version"], 2)
        self.assertEqual(update["body"]["secureJsonData"]["oauth2ClientSecret"], INFINITY_SECRET)

        result, calls = self.run_harness(
            "grafana", mode="unmanaged-infinity-source", cost_infinity=True, infinity_secret="env",
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not managed", result.stderr)
        self.assertFalse(any(call["method"] in ("Post", "Put") for call in calls["http"]))

    def alert_group_calls(self, calls):
        return [
            call for call in calls["http"]
            if call["method"] == "Put" and "/rule-groups/" in call["path"]
        ]

    def test_grafana_creates_the_infinity_alert_from_the_dashboards_query(self):
        scope = f"/subscriptions/{SUBSCRIPTION}/resourceGroups/foundry-rg"
        result, calls = self.run_harness(
            "grafana", cost_infinity=True, infinity_secret="env", infinity_scope=scope,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(INFINITY_SECRET, result.stdout + result.stderr)
        folders = [call for call in calls["http"] if call["method"] == "Post" and call["path"] == "/api/folders"]
        self.assertEqual([call["body"]["uid"] for call in folders], ["ai-observability-alerts"])
        puts = self.alert_group_calls(calls)
        self.assertEqual(len(puts), 1)
        self.assertEqual(
            puts[0]["path"],
            "/api/v1/provisioning/folder/ai-observability-alerts/rule-groups/Infinity%20cost%20data%20source",
        )
        group = puts[0]["body"]
        self.assertEqual(group["interval"], 3600)
        self.assertEqual(group["folderUid"], "ai-observability-alerts")
        rule = group["rules"][0]
        self.assertEqual(len(group["rules"]), 1)
        self.assertEqual(rule["condition"], "C")
        self.assertEqual(rule["execErrState"], "Alerting")
        self.assertEqual(rule["noDataState"], "OK")
        self.assertEqual(rule["for"], "60m")
        self.assertEqual(rule["labels"]["component"], "cost-infinity")
        self.assertEqual(rule["labels"]["managed_by"], "azure-ai-observability-bicep-v1")
        self.assertEqual([item["refId"] for item in rule["data"]], ["A", "B", "C"])
        query = rule["data"][0]
        self.assertEqual(query["datasourceUid"], "ai-observability-cost-infinity")
        self.assertEqual(query["model"]["parser"], "jq-backend")
        self.assertEqual(
            query["model"]["url"],
            f"https://management.azure.com{scope}/providers/Microsoft.CostManagement/query?api-version=2023-11-01",
        )
        self.assertEqual(query["model"]["url_options"]["method"], "POST")
        self.assertIn("microsoft.cognitiveservices/accounts", query["model"]["url_options"]["data"])
        self.assertNotIn("costScope", json.dumps(query["model"]))
        threshold = rule["data"][2]["model"]["conditions"][0]["evaluator"]
        self.assertEqual(threshold["type"], "gt")
        self.assertGreaterEqual(threshold["params"][0], 1_000_000_000)
        self.assertNotIn(INFINITY_SECRET, json.dumps(group))
        order = [(call["method"], call["path"]) for call in calls["http"] if call["method"] in ("Post", "Put")]
        datasource = order.index(("Post", "/api/datasources"))
        self.assertLess(datasource, order.index(("Post", "/api/folders")))
        self.assertLess(
            max(index for index, item in enumerate(order) if item[1] == "/api/dashboards/db"),
            order.index(("Post", "/api/folders")),
        )

    def test_grafana_updates_an_owned_alert_group_in_place_and_rejects_an_unowned_one(self):
        result, calls = self.run_harness("grafana", mode="existing", cost_infinity=True, infinity_secret="env")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any(call["method"] == "Post" and call["path"] == "/api/folders" for call in calls["http"]))
        puts = self.alert_group_calls(calls)
        self.assertEqual(len(puts), 1)
        self.assertEqual(puts[0]["body"]["rules"][0]["uid"], "ai-observability-infinity-cost")

        result, calls = self.run_harness(
            "grafana", mode="unmanaged-alert-group", cost_infinity=True, infinity_secret="env",
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not managed", result.stderr)
        self.assertIn("alert rule group", result.stderr)
        self.assertFalse(any(call["method"] in ("Post", "Put") for call in calls["http"]))

    def test_grafana_alert_can_be_disabled_and_follows_the_configured_timing(self):
        result, calls = self.run_harness("grafana", cost_infinity=True, infinity_secret="env", infinity_alert=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.alert_group_calls(calls), [])
        self.assertFalse(any(call["path"] == "/api/folders" or call["path"].startswith("/api/v1/provisioning") for call in calls["http"]))
        self.assertTrue(any(call["path"] == "/api/datasources" for call in calls["http"]))

        result, calls = self.run_harness(
            "grafana", cost_infinity=True, infinity_secret="env", alert_interval=120, alert_pending=0,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        group = self.alert_group_calls(calls)[0]["body"]
        self.assertEqual(group["interval"], 7200)
        self.assertEqual(group["rules"][0]["for"], "0m")

    def test_grafana_rejects_unreasonable_alert_timing_before_changing_anything(self):
        for name, interval, pending in (("interval", 1, None), ("interval", 2000, None), ("pending", None, -1), ("pending", None, "soon")):
            with self.subTest(setting=name, interval=interval, pending=pending):
                result, calls = self.run_harness(
                    "grafana", cost_infinity=True, infinity_secret="env",
                    alert_interval=interval, alert_pending=pending,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("costInfinityAlert", result.stderr)
                self.assertEqual(calls["http"], [])

    def test_grafana_omits_infinity_by_default(self):
        result, calls = self.run_harness("grafana", infinity_secret="env")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.alert_group_calls(calls), [])
        self.assertFalse(any(call["path"] == "/api/folders" for call in calls["http"]))
        self.assertFalse(any(
            call["body"] and call["body"].get("type") == "yesoreyeram-infinity-datasource"
            for call in calls["http"] if call["path"] == "/api/datasources"
        ))
        self.assertFalse(any(call["path"].startswith("/api/plugins/") for call in calls["http"]))
        self.assertFalse(any(
            call["body"]["dashboard"]["uid"] == "azure-ai-costs-infinity"
            for call in calls["http"] if call["path"] == "/api/dashboards/db"
        ))

    def test_deploy_mints_the_infinity_secret_during_provisioning_when_none_is_supplied(self):
        result, calls = self.run_harness("deploy", self.infinity_parameters(), cost_infinity=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(MINTED_SECRET, result.stdout + result.stderr)
        self.assertTrue(any(command[:4] == ["ad", "app", "credential", "reset"] for command in calls["cli"]))
        infinity = next(
            call["body"] for call in calls["http"]
            if call["path"] == "/api/datasources" and call["body"]["type"] == "yesoreyeram-infinity-datasource"
        )
        self.assertEqual(infinity["secureJsonData"]["oauth2ClientSecret"], MINTED_SECRET)

    def test_deploy_passes_the_infinity_secret_to_grafana_provisioning(self):
        values = self.infinity_parameters()
        result, calls = self.run_harness(
            "deploy", values, cost_infinity=True, infinity_secret="parameter",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(INFINITY_SECRET, result.stdout + result.stderr)
        self.assertFalse(INFINITY_SECRET in json.dumps(calls["cli"]))
        infinity = next(
            call["body"] for call in calls["http"]
            if call["path"] == "/api/datasources" and call["body"]["type"] == "yesoreyeram-infinity-datasource"
        )
        self.assertEqual(infinity["secureJsonData"]["oauth2ClientSecret"], INFINITY_SECRET)
        self.assertFalse(Path(calls["parameterTemp"]).exists())

    def test_what_if_does_not_need_the_infinity_secret(self):
        result, calls = self.run_harness("deploy", self.infinity_parameters(), what_if=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls["http"], [])

    def test_grafana_updates_owned_resources_with_versions(self):
        result, calls = self.run_harness("grafana", mode="existing")
        self.assertEqual(result.returncode, 0, result.stderr)
        update = next(call for call in calls["http"] if call["method"] == "Put")
        self.assertEqual(update["body"]["version"], 7)
        dashboards = [call["body"] for call in calls["http"] if call["path"] == "/api/dashboards/db"]
        self.assertEqual(len(dashboards), 4)
        for body in dashboards:
            self.assertEqual(body["dashboard"]["version"], 12)
            self.assertEqual(body["dashboard"]["id"], 10)
            self.assertEqual(body["folderUid"], "my-folder")
            self.assertFalse(body["overwrite"])

    def test_grafana_rejects_unmanaged_resources_auth_errors_and_redirects(self):
        for mode, expected in [
            ("unmanaged-source", "not managed"),
            ("unmanaged-dashboard", "not managed"),
            ("missing-dashboard-tags", "not managed"),
            ("denied", "Grafana Admin"),
            ("redirect", "redirects"),
        ]:
            with self.subTest(mode=mode):
                result, calls = self.run_harness("grafana", mode=mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected, result.stderr)
                self.assertFalse(any(call["method"] in ("Post", "Put") for call in calls["http"]))
                self.assertNotIn("fake-grafana-token", result.stderr + result.stdout)
        result, _ = self.run_harness("grafana", mode="version-conflict")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("version conflicted", result.stderr)

    def test_grafana_rejects_untrusted_endpoint_before_token_acquisition(self):
        for endpoint in [
            "http://test.eastus.grafana.azure.com",
            "https://test.grafana.azure.com.attacker.example",
            "https://user@test.grafana.azure.com",
            "https://test.grafana.azure.com:444",
            "https://test.grafana.azure.com/some/path",
        ]:
            with self.subTest(endpoint=endpoint):
                result, calls = self.run_harness("grafana", endpoint=endpoint)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Grafana endpoint must", result.stderr)
                self.assertEqual(calls["cli"], [])
                self.assertEqual(calls["http"], [])

    def test_deploy_provisions_grafana_and_cleans_temporary_files(self):
        result, calls = self.run_harness("deploy")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls["cli"][1][:3], ["deployment", "group", "create"])
        self.assertFalse(any(command[0] == "functionapp" for command in calls["cli"]))
        self.assertEqual(len([c for c in calls["http"] if c["path"] == "/api/dashboards/db"]), 4)
        self.assertFalse(Path(calls["parameterTemp"]).exists())

    def test_what_if_performs_no_grafana_changes(self):
        result, calls = self.run_harness("deploy", what_if=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls["cli"][1][:3], ["deployment", "group", "what-if"])
        self.assertEqual(len(calls["cli"]), 2)
        self.assertEqual(calls["http"], [])
        self.assertFalse(Path(calls["parameterTemp"]).exists())


@unittest.skipUnless(AZ, "Azure CLI with Bicep is required to inspect compiled templates")
class BicepTemplateTests(unittest.TestCase):
    def test_compiled_template_contains_cost_and_access_resources(self):
        def resources_of(template):
            resources = template["resources"]
            return list(resources.values()) if isinstance(resources, dict) else resources

        result = subprocess.run(
            [AZ, "bicep", "build", "--file", str(ROOT / "infra" / "main.bicep"), "--stdout"],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        template = json.loads(result.stdout)
        self.assertEqual(template["parameters"]["grafanaMajorVersion"]["defaultValue"], "12")
        grafana = next(r for r in resources_of(template) if r["type"].lower() == "microsoft.dashboard/grafana")
        self.assertEqual(grafana["properties"]["creatorCanAdmin"], "Disabled")
        self.assertEqual(grafana["properties"]["grafanaConfigurations"], {
            "snapshots": {"externalEnabled": False},
            "users": {"viewersCanEdit": False, "editorsCanAdmin": False},
        })
        self.assertEqual(template["parameters"]["notificationSecureWebhook"]["$ref"], "#/definitions/SecureWebhook")
        self.assertEqual(template["definitions"]["SecureWebhook"]["type"], "object")
        self.assertEqual(set(template["definitions"]["SecureWebhook"]["properties"]),
                         {"serviceUri", "objectId", "tenantId", "identifierUri"})
        self.assertTrue(template["parameters"]["notificationSecureWebhook"]["nullable"])
        self.assertNotIn("defaultValue", template["parameters"]["notificationSecureWebhook"])
        action_group = next(r for r in resources_of(template) if r["type"].lower() == "microsoft.insights/actiongroups")
        self.assertEqual(action_group["properties"]["emailReceivers"][0]["useCommonAlertSchema"], True)
        webhook = action_group["properties"]["webhookReceivers"]
        for field in ("serviceUri", "objectId", "tenantId", "identifierUri"):
            self.assertIn(f"parameters('notificationSecureWebhook').{field}", webhook)
        for field in ("useAadAuth", "useCommonAlertSchema"):
            self.assertIn(f"'{field}', true()", webhook)
        self.assertIn("notificationSecureWebhookConfigured", webhook)
        self.assertEqual(template["parameters"]["notificationSecureWebhookConfigured"]["allowedValues"], [True])
        self.assertTrue(template["parameters"]["notificationSecureWebhookConfigured"]["defaultValue"].startswith(
            "[if(equals(parameters('notificationSecureWebhook'), null()), true()"
        ))
        for removed in ("costQueryScope", "costLookbackDays", "enableCostPipeline",
                        "costCollectorMode", "costGithubOidcSubject", "enableCostExport"):
            self.assertNotIn(removed, template["parameters"])
        for removed in ("costIdentityPrincipalId", "costFunctionName", "costCollectorConfiguration"):
            self.assertNotIn(removed, template["outputs"])
        self.assertIn("enableBusinessOverview", template["parameters"])
        self.assertIs(template["parameters"]["enableBusinessOverview"]["defaultValue"], False)
        resources = resources_of(template)
        agent_alert_rules = [r for r in resources if r["type"].lower() == "microsoft.insights/scheduledqueryrules"]
        self.assertTrue(agent_alert_rules)
        for rule in agent_alert_rules:
            self.assertEqual(rule["properties"]["scopes"], ["[variables('telemetryWorkspaceResourceId')]"])
        self.assertIn("dashboardTelemetryWorkspaceResourceId", template["variables"]["telemetryWorkspaceResourceId"])
        self.assertEqual(
            template["outputs"]["dashboardConfiguration"]["value"]["alertThresholds"],
            {
                "ptuUtilizationThreshold": "[parameters('ptuUtilizationThreshold')]",
                "agentFailureRateThresholdPercent": "[parameters('agentFailureRateThresholdPercent')]",
                "agentP95LatencyThresholdMs": "[parameters('agentP95LatencyThresholdMs')]",
            },
        )
        self.assertFalse(any(r["type"].lower().startswith("microsoft.web/") for r in resources))
        nested = [r["properties"]["template"] for r in resources
                  if r["type"].lower() == "microsoft.resources/deployments"]
        for template_resources in (resources_of(t) for t in nested):
            self.assertFalse(any(r["type"].lower().startswith("microsoft.web/") for r in template_resources))
        cost_subscription = next(r for r in resources
                                 if r["type"].lower() == "microsoft.resources/deployments"
                                 and "-cost-infinity-subscription" in r["name"])
        self.assertIn("enableCostInfinity", cost_subscription["condition"])
        self.assertIn("'subscription'", cost_subscription["condition"])
        self.assertEqual(cost_subscription["subscriptionId"], "[subscription().subscriptionId]")
        principal_object_id = "[reference('costInfinityPrincipal').outputs.servicePrincipalObjectId.value]"
        self.assertEqual(cost_subscription["properties"]["parameters"]["principalId"]["value"], principal_object_id)
        subscription_resources = resources_of(cost_subscription["properties"]["template"])
        subscription_role = next(r for r in subscription_resources
                                 if r["type"].lower() == "microsoft.authorization/roledefinitions")
        self.assertEqual(subscription_role["properties"]["permissions"], [{
            "actions": ["Microsoft.CostManagement/query/read"],
            "notActions": [],
            "dataActions": [],
            "notDataActions": [],
        }])
        subscription_assignment = next(r for r in subscription_resources
                                       if r["type"].lower() == "microsoft.authorization/roleassignments")
        self.assertEqual(subscription_assignment["properties"]["principalType"], "ServicePrincipal")
        cost_group_reader = next(r for r in resources
                                 if r["type"].lower() == "microsoft.resources/deployments"
                                 and "-cost-infinity-rg-" in r["name"])
        self.assertEqual(cost_group_reader["copy"]["count"], "[length(variables('costAccountGroups'))]")
        self.assertEqual(
            template["variables"]["costAccountGroups"],
            "[union(variables('costAccountGroupTargets'), createArray())]",
        )
        self.assertIn("resourceGroupManaged", cost_group_reader["condition"])
        subscription_guard = cost_group_reader["properties"]["parameters"]["subscriptionMatches"]["value"]
        self.assertIn("subscriptionId", subscription_guard)
        self.assertEqual(
            cost_group_reader["properties"]["parameters"]["principalId"]["value"],
            principal_object_id,
        )
        group_template = cost_group_reader["properties"]["template"]
        self.assertEqual(group_template["parameters"]["scopeIsValid"]["allowedValues"], [True])
        scope_guard = group_template["parameters"]["scopeIsValid"]["defaultValue"]
        self.assertIn("createArray('.', '..')", scope_guard)
        self.assertIn("'%'", scope_guard)
        self.assertIn("'?'", scope_guard)
        self.assertIn("'#'", scope_guard)
        self.assertIn("uriComponent", scope_guard)
        self.assertIn("'%0'", scope_guard)
        self.assertIn("'%1'", scope_guard)
        self.assertIn("'%7F'", scope_guard)
        group_resources = resources_of(group_template)
        group_role = next(r for r in group_resources
                          if r["type"].lower() == "microsoft.authorization/roledefinitions")
        self.assertEqual(group_role["properties"]["assignableScopes"], ["[variables('groupScope')]"])
        self.assertEqual(group_role["properties"]["permissions"], [{
            "actions": ["Microsoft.CostManagement/query/read"],
            "notActions": [],
            "dataActions": [],
            "notDataActions": [],
        }])
        group_assignment_deployment = next(r for r in group_resources
                                           if r["type"].lower() == "microsoft.resources/deployments")
        self.assertEqual(group_assignment_deployment["resourceGroup"], "[parameters('resourceGroupName')]")
        group_assignment = resources_of(group_assignment_deployment["properties"]["template"])[0]
        self.assertEqual(group_assignment["type"].lower(), "microsoft.authorization/roleassignments")
        self.assertEqual(group_assignment["properties"]["principalId"], "[parameters('principalId')]")
        self.assertEqual(group_assignment["properties"]["principalType"], "ServicePrincipal")
        self.assertEqual(group_assignment["properties"]["roleDefinitionId"], "[parameters('roleDefinitionId')]")
        budget_template = next(t for t in nested if any(
            r["type"].lower() == "microsoft.consumption/budgets" for r in resources_of(t)
        ))
        budget = next(r for r in resources_of(budget_template) if r["type"].lower() == "microsoft.consumption/budgets")
        self.assertEqual(budget["properties"]["filter"]["dimensions"]["name"], "ResourceId")

    def test_infinity_is_opt_in_installs_the_plugin_and_grants_only_cost_query(self):
        result = subprocess.run(
            [AZ, "bicep", "build", "--file", str(ROOT / "infra" / "main.bicep"), "--stdout"],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        template = json.loads(result.stdout)
        parameters_ = template["parameters"]
        self.assertFalse(parameters_["enableCostInfinity"]["defaultValue"])
        self.assertEqual(parameters_["costInfinityScope"]["allowedValues"], ["subscription", "resourceGroupManaged"])
        self.assertFalse(any("secret" in name.lower() for name in parameters_), "the client secret must never be a template parameter")
        self.assertEqual(parameters_["costInfinityConfigured"]["allowedValues"], [True])
        resources = template["resources"]
        resources = list(resources.values()) if isinstance(resources, dict) else resources
        grafana = next(r for r in resources if r["type"].lower() == "microsoft.dashboard/grafana")
        self.assertEqual(
            grafana["properties"]["grafanaPlugins"],
            "[if(parameters('enableCostInfinity'), createObject('yesoreyeram-infinity-datasource', createObject()), null())]",
        )
        deployments = [r for r in resources if r["type"].lower() == "microsoft.resources/deployments"]
        for removed in ("costInfinityClientId", "costInfinityServicePrincipalObjectId"):
            self.assertNotIn(removed, parameters_)
        principal = next(r for r in deployments if "-cost-infinity-principal" in r["name"])
        self.assertEqual(
            principal["condition"],
            "[and(parameters('enableCostInfinity'), parameters('costInfinityConfigured'))]",
        )
        self.assertEqual(principal["properties"]["parameters"]["ownerObjectId"]["value"], "[deployer().objectId]")
        graph_resources = list(principal["properties"]["template"]["resources"].values())
        self.assertEqual(
            {r["type"] for r in graph_resources},
            {"Microsoft.Graph/applications@v1.0", "Microsoft.Graph/servicePrincipals@v1.0"},
        )
        graph_application = next(r for r in graph_resources if r["type"].startswith("Microsoft.Graph/applications"))
        self.assertEqual(graph_application["properties"]["signInAudience"], "AzureADMyOrg")
        self.assertNotIn("passwordCredentials", graph_application["properties"])
        self.assertNotIn("keyCredentials", graph_application["properties"])
        reader = next(r for r in deployments if "-cost-infinity-subscription" in r["name"])
        self.assertEqual(
            reader["condition"],
            "[and(parameters('enableCostInfinity'), equals(parameters('costInfinityScope'), 'subscription'))]",
        )
        self.assertEqual(
            reader["properties"]["parameters"]["principalId"]["value"],
            "[reference('costInfinityPrincipal').outputs.servicePrincipalObjectId.value]",
        )
        group = next(r for r in deployments if "-cost-infinity-rg-" in r["name"])
        self.assertEqual(group["properties"]["parameters"]["roleLabel"]["value"], "infinity-cost")
        self.assertIn("resourceGroupManaged", group["condition"])
        for output in ("enableCostInfinityDashboard", "costInfinityTenantId", "costInfinityClientId", "costInfinityScope"):
            self.assertIn(output, template["outputs"]["dashboardConfiguration"]["value"])
        self.assertTrue(parameters_["enableCostInfinityAlert"]["defaultValue"])
        self.assertEqual(parameters_["costInfinityAlertIntervalMinutes"]["defaultValue"], 60)
        self.assertEqual(parameters_["costInfinityAlertIntervalMinutes"]["minValue"], 5)
        self.assertEqual(parameters_["costInfinityAlertPendingMinutes"]["defaultValue"], 60)
        configuration = template["outputs"]["dashboardConfiguration"]["value"]
        self.assertEqual(
            configuration["enableCostInfinityAlert"],
            "[and(parameters('enableCostInfinity'), parameters('enableCostInfinityAlert'))]",
        )
        self.assertEqual(configuration["costInfinityAlertIntervalMinutes"], "[parameters('costInfinityAlertIntervalMinutes')]")
        self.assertEqual(configuration["costInfinityAlertPendingMinutes"], "[parameters('costInfinityAlertPendingMinutes')]")
        self.assertNotIn("secret", json.dumps(template["outputs"]).lower())

    def test_default_group_cost_role_names_are_unchanged_by_the_role_label(self):
        result = subprocess.run(
            [AZ, "bicep", "build", "--file", str(ROOT / "infra" / "modules" / "cost-group-reader.bicep"), "--stdout"],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        template = json.loads(result.stdout)
        self.assertEqual(template["parameters"]["roleLabel"]["defaultValue"], "cost-query")
        role = next(
            r for r in (template["resources"].values() if isinstance(template["resources"], dict) else template["resources"])
            if r["type"].lower() == "microsoft.authorization/roledefinitions"
        )
        self.assertIn("variables('roleKey')", role["properties"]["roleName"])
        self.assertIn("parameters('roleLabel')", role["name"])
        self.assertIn("uniqueString(subscription().id, variables('groupScope'), parameters('stackResourceGroupId'), parameters('namePrefix'))", template["variables"]["roleKey"])

    def test_private_networking_and_workspace_reuse_are_opt_in_in_compiled_template(self):
        result = subprocess.run(
            [AZ, "bicep", "build", "--file", str(ROOT / "infra" / "main.bicep"), "--stdout"],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        template = json.loads(result.stdout)
        parameters_ = template["parameters"]
        self.assertIs(parameters_["createMonitoringWorkspace"]["defaultValue"], True)
        self.assertEqual(parameters_["monitoringWorkspaceConfigured"]["allowedValues"], [True])
        self.assertEqual(parameters_["grafanaPublicNetworkAccess"]["defaultValue"], "Enabled")
        self.assertEqual(parameters_["grafanaPublicNetworkAccess"]["allowedValues"], ["Enabled", "Disabled"])
        self.assertEqual(parameters_["grafanaPrivateEndpointSubnetId"]["defaultValue"], "")
        self.assertEqual(parameters_["grafanaPrivateEndpointLocation"]["defaultValue"], "")
        self.assertEqual(parameters_["grafanaPrivateDnsZoneId"]["defaultValue"], "")
        self.assertIs(parameters_["createGrafanaPrivateDnsZone"]["defaultValue"], False)
        self.assertEqual(parameters_["grafanaPrivateDnsZoneVnetIds"]["defaultValue"], [])
        self.assertEqual(parameters_["monitorPrivateLinkScopeId"]["defaultValue"], "")
        self.assertEqual(parameters_["privateNetworkingConfigured"]["allowedValues"], [True])

        resources = template["resources"]
        resources = list(resources.values()) if isinstance(resources, dict) else resources
        by_type = lambda t: [r for r in resources if r["type"].lower() == t.lower()]

        workspace = by_type("Microsoft.OperationalInsights/workspaces")[0]
        self.assertIn("createMonitoringWorkspace", workspace["condition"])
        insights = by_type("Microsoft.Insights/components")[0]
        self.assertIn("createMonitoringWorkspace", insights["condition"])

        grafana = by_type("Microsoft.Dashboard/grafana")[0]
        self.assertEqual(grafana["properties"]["publicNetworkAccess"], "[parameters('grafanaPublicNetworkAccess')]")

        pe = by_type("Microsoft.Network/privateEndpoints")[0]
        self.assertIn("grafanaPrivateEndpointEnabled", pe["condition"])
        self.assertEqual(pe["location"], "[variables('effectiveGrafanaPrivateEndpointLocation')]")
        self.assertEqual(pe["properties"]["privateLinkServiceConnections"][0]["properties"]["groupIds"], ["grafana"])

        dns_group = by_type("Microsoft.Network/privateEndpoints/privateDnsZoneGroups")[0]
        self.assertIn("createGrafanaPrivateDnsZone", dns_group["condition"])
        self.assertIn("grafanaPrivateDnsZoneId", dns_group["condition"])

        dns_zone = by_type("Microsoft.Network/privateDnsZones")[0]
        self.assertEqual(dns_zone["name"], "privatelink.grafana.azure.com")
        self.assertIn("createGrafanaPrivateDnsZone", dns_zone["condition"])

        vnet_link = by_type("Microsoft.Network/privateDnsZones/virtualNetworkLinks")[0]
        self.assertEqual(
            template["variables"]["grafanaDnsVnetLinks"],
            "[union(variables('grafanaDnsVnetCandidates'), createArray())]",
        )
        self.assertEqual(vnet_link["properties"]["registrationEnabled"], False)

        ampls_mpe = by_type("Microsoft.Dashboard/grafana/managedPrivateEndpoints")[0]
        self.assertIn("ampls-mpe", ampls_mpe["name"])
        self.assertIn("monitorPrivateLinkScopeId", ampls_mpe["condition"])
        self.assertEqual(ampls_mpe["properties"]["groupIds"], ["azuremonitor"])
        self.assertEqual(ampls_mpe["properties"]["privateLinkResourceId"], "[parameters('monitorPrivateLinkScopeId')]")

        alert = by_type("Microsoft.Insights/scheduledQueryRules")[0]
        self.assertEqual(alert["properties"]["scopes"], ["[variables('telemetryWorkspaceResourceId')]"])
        self.assertIn("effectiveWorkspaceResourceId", template["variables"]["telemetryWorkspaceResourceId"])
        self.assertIn("createMonitoringWorkspace", template["variables"]["effectiveWorkspaceResourceId"])

        for output_name in (
            "grafanaPrivateEndpointId",
            "grafanaPrivateDnsZoneId",
            "grafanaAmplsManagedPrivateEndpointId",
        ):
            self.assertIn(output_name, template["outputs"])


if __name__ == "__main__":
    unittest.main()
