#!/usr/bin/env node

const MCP_URL = process.env.MCP_URL ?? "https://rs.umcp.app/mcp";
const ORIGIN_URL = process.env.ORIGIN_URL ?? "https://api.rs.umcp.app/mcp";
const FLY_URL = process.env.FLY_URL ?? "https://mcprs.fly.dev/mcp";

async function mcpPost(url, payload, headers = {}) {
  const response = await fetch(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      accept: "application/json, text/event-stream",
      ...headers,
    },
    body: JSON.stringify(payload),
  });
  const text = await response.text();
  let json;
  try {
    json = JSON.parse(text);
  } catch {
    json = undefined;
  }
  return { response, text, json };
}

function assert(condition, message) {
  if (!condition) {
    throw new Error(message);
  }
}

const initialize = {
  jsonrpc: "2.0",
  id: 1,
  method: "initialize",
  params: {
    protocolVersion: "2026-07-28",
    capabilities: {},
    clientInfo: { name: "mcprs-live-smoke", version: "0.1.0" },
  },
};

const init = await mcpPost(MCP_URL, initialize);
assert(init.response.status === 200, `initialize returned HTTP ${init.response.status}: ${init.text}`);
assert(init.response.headers.get("cache-control") === "no-store", "worker response is missing cache-control: no-store");
assert(init.json?.result?.serverInfo?.name === "mcprs", `unexpected serverInfo: ${init.text}`);
const protocolVersion = init.json?.result?.protocolVersion ?? "2026-07-28";
const rpcHeaders = { "mcp-protocol-version": protocolVersion };

const listed = await mcpPost(MCP_URL, { jsonrpc: "2.0", id: 2, method: "tools/list", params: {} }, rpcHeaders);
assert(listed.response.status === 200, `tools/list returned HTTP ${listed.response.status}: ${listed.text}`);
const toolNames = new Set((listed.json?.result?.tools ?? []).map((tool) => tool.name));
for (const tool of ["get_crate_info", "get_crate_readme", "get_crate_documentation", "get_crate_docs"]) {
  assert(toolNames.has(tool), `tools/list is missing ${tool}`);
}

const info = await mcpPost(
  MCP_URL,
  {
    jsonrpc: "2.0",
    id: 3,
    method: "tools/call",
    params: { name: "get_crate_info", arguments: { name: "serde" } },
  },
  rpcHeaders,
);
assert(info.response.status === 200, `get_crate_info returned HTTP ${info.response.status}: ${info.text}`);
const infoStructured = info.json?.result?.structuredContent;
assert(infoStructured?.name === "serde", `unexpected get_crate_info result: ${info.text}`);

const liveCrate = await fetch("https://crates.io/api/v1/crates/serde", {
  headers: { "user-agent": "mcprs-live-smoke/0.1.0" },
});
assert(liveCrate.ok, `crates.io returned HTTP ${liveCrate.status}`);
const liveData = await liveCrate.json();
const liveVersion = liveData?.crate?.max_stable_version || liveData?.crate?.max_version;
assert(
  infoStructured.version === liveVersion,
  `stale data: MCP returned ${infoStructured.version}, live crates.io has ${liveVersion}`,
);

const docs = await mcpPost(
  MCP_URL,
  {
    jsonrpc: "2.0",
    id: 4,
    method: "tools/call",
    params: { name: "get_crate_docs", arguments: { name: "serde", max_chars: 4000 } },
  },
  rpcHeaders,
);
assert(docs.response.status === 200, `get_crate_docs returned HTTP ${docs.response.status}: ${docs.text}`);
const docsContent = docs.json?.result?.structuredContent?.content ?? "";
assert(docsContent.length > 100, `get_crate_docs returned no live content: ${docs.text.slice(0, 300)}`);

for (const blockedUrl of [ORIGIN_URL, FLY_URL]) {
  const blocked = await mcpPost(blockedUrl, initialize);
  assert(
    blocked.response.status === 403,
    `${blockedUrl} should reject non-Cloudflare clients with 403, got ${blocked.response.status}`,
  );
}

console.log(`live smoke passed: rs.umcp.app/mcp -> serde ${infoStructured.version}, ${toolNames.size} tools, origin locked down`);
