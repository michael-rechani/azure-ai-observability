const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const packageRoot = path.dirname(require.resolve("@kusto/language-service-next/package.json"));
const context = vm.createContext({ console, setTimeout, clearTimeout });
for (const file of [
  "bridge.js", "bridge.console.js", "bridge.meta.js",
  "Kusto.Language.Bridge.js", "Kusto.Language.Bridge.meta.js",
]) {
  vm.runInContext(fs.readFileSync(path.join(packageRoot, file), "utf8"), context, { filename: file });
}

const kusto = context.Kusto.Language;
const symbols = kusto.Symbols;
const column = (name, type) => new symbols.ColumnSymbol(name, symbols.ScalarTypes[type]);
const common = [
  column("TimeGenerated", "DateTime"), column("OperationId", "String"), column("ParentId", "String"),
  column("Name", "String"), column("ResultCode", "String"), column("Success", "Bool"),
  column("DurationMs", "Real"), column("Properties", "Dynamic"), column("ItemCount", "Int"),
  column("Type", "String"),
];
const table = (name, columns) => new symbols.TableSymbol.$ctor6(name, columns, null);
const database = new symbols.DatabaseSymbol("monitoring", [
  table("AppRequests", common),
  table("AppDependencies", [...common, column("Target", "String"), column("DependencyType", "String")]),
  table("AppEvents", common),
  table("Resources", ["name", "type", "kind", "subscriptionId", "resourceGroup", "location", "id"]
    .map(name => column(name, "String"))),
]);
const globals = kusto.GlobalState.Default.WithDatabase(database);
const repo = path.resolve(__dirname, "../..");

const substitutions = {
  "$__timeFilter(TimeGenerated)": "TimeGenerated between (ago(6h) .. now())",
  "$__interval": "5m",
  "${agent:percentencode}": "*",
  "${traceId:percentencode}": "*",
  "${telemetryFreshnessMinutes:percentencode}": "60",
  "${minimum_agent_runs}": "10",
};
function interpolate(query, overrides = {}) {
  return query.replace(/\$\{[^}]+\}|\$__timeFilter\(TimeGenerated\)|\$__interval/g, match => {
    if (!(match in substitutions)) throw new Error(`Unhandled KQL macro: ${match}`);
    return match in overrides ? overrides[match] : substitutions[match];
  });
}

function diagnosticsFor(query) {
  const diagnostics = kusto.KustoCode.ParseAndAnalyze(query, globals).GetDiagnostics();
  if (diagnostics && typeof diagnostics.getItem === "function") {
    return Array.from({ length: diagnostics.Count }, (_, index) => diagnostics.getItem(index));
  }
  return Array.from(diagnostics || []);
}

const selfTests = {
  "MissingTable | project MissingColumn": "KS204",
  "AppRequests | project MissingColumn": "KS142",
  "AppRequests | where (": "KS006",
};
for (const [query, code] of Object.entries(selfTests)) {
  if (!diagnosticsFor(query).some(diagnostic => diagnostic.Code === code)) {
    throw new Error(`Kusto diagnostics are unavailable; expected ${code} for ${query}.`);
  }
}

function addQueries(directory, prefix = "") {
  const result = [];
  for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
    const relative = path.join(prefix, entry.name);
    if (entry.isDirectory()) result.push(...addQueries(path.join(directory, entry.name), relative));
    else if (entry.name.endsWith(".kql")) {
      const source = fs.readFileSync(path.join(directory, entry.name), "utf8");
      result.push({ name: relative, query: interpolate(source) });
    }
  }
  return result;
}

const checks = addQueries(path.join(repo, "queries"));
for (const [file, label, overrides] of [
  ["agent-troubleshooting.kql", "focused trace", { "${traceId:percentencode}": "Trace-Id_42" }],
  ["telemetry-freshness.kql", "15-minute threshold", { "${telemetryFreshnessMinutes:percentencode}": "15" }],
]) {
  const source = fs.readFileSync(path.join(repo, "queries", file), "utf8");
  checks.push({ name: `${file} (${label})`, query: interpolate(source, overrides) });
}
const dashboard = JSON.parse(fs.readFileSync(path.join(repo, "dashboards/foundry-agents.json"), "utf8"));
const links = dashboard.panels.flatMap(panel => panel.fieldConfig.overrides
  .flatMap(field => field.properties.filter(property => property.id === "links")
    .flatMap(property => property.value)));
const portal = links.find(link => link.url.startsWith("https://portal.azure.com/"));
if (!portal) throw new Error("Azure Logs portal query not found in the generated dashboard");
const encoded = portal.url.split("/q/")[1].split("/isQueryBase64Compressed/")[0];
const query = decodeURIComponent(encoded).replaceAll("${__value.raw}", "Trace-Id_42")
  .replaceAll("${__from}", "1766080800000").replaceAll("${__to}", "1766102400000");
checks.push({ name: "Grafana Azure Logs deep link", query });

let failed = false;
for (const check of checks) {
  const diagnostics = diagnosticsFor(check.query);
  if (diagnostics.length) {
    failed = true;
    console.error(`${check.name}: ${diagnostics.map(d => `${d.Code}: ${d.Message}`).join("\n")}`);
  } else {
    console.log(`${check.name}: OK`);
  }
}
if (failed) process.exitCode = 1;
else console.log(`Validated ${checks.length} KQL queries with zero syntax or semantic diagnostics.`);
