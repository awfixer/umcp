#!/usr/bin/env bun

const MCP_URL = process.env.MCP_URL ?? "https://ex.umcp.app/mcp";
const ORIGIN_URL = process.env.ORIGIN_URL ?? "https://api.ex.umcp.app/mcp";
const FLY_URL = process.env.FLY_URL ?? "https://umcp-ex.fly.dev/mcp";
const METADATA_URL =
  process.env.METADATA_URL ?? "https://ex.umcp.app/.well-known/oauth-protected-resource/mcp";
const ACCESS_TOKEN = process.env.MCP_ACCESS_TOKEN ?? "";

async function request(url, init = {}) {
  const response = await fetch(url, init);
  const text = await response.text();
  let json;
  try {
    json = JSON.parse(text);
  } catch {
    json = undefined;
  }
  return { response, text, json };
}

async function mcpPost(url, payload, headers = {}) {
  return request(url, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      accept: "application/json, text/event-stream",
      ...headers,
    },
    body: JSON.stringify(payload),
  });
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
    clientInfo: { name: "ex-live-smoke", version: "0.1.0" },
  },
};

// Unauthenticated requests must be challenged with RFC 9728 metadata.
const unauthenticated = await mcpPost(MCP_URL, initialize);
assert(
  unauthenticated.response.status === 401,
  `unauthenticated initialize returned HTTP ${unauthenticated.response.status}: ${unauthenticated.text}`,
);
const challenge = unauthenticated.response.headers.get("www-authenticate") ?? "";
assert(challenge.includes("Bearer"), `missing Bearer challenge: ${challenge}`);
assert(
  challenge.includes("resource_metadata="),
  `challenge is missing resource_metadata: ${challenge}`,
);

const metadata = await request(METADATA_URL);
assert(
  metadata.response.status === 200,
  `protected resource metadata returned HTTP ${metadata.response.status}: ${metadata.text}`,
);
assert(metadata.json?.resource === "https://ex.umcp.app/mcp", `unexpected resource: ${metadata.text}`);
assert(
  Array.isArray(metadata.json?.authorization_servers) &&
    metadata.json.authorization_servers.length > 0,
  `missing authorization_servers: ${metadata.text}`,
);

// The origin must reject direct non-Cloudflare requests.
for (const blockedUrl of [ORIGIN_URL, FLY_URL]) {
  const blocked = await mcpPost(blockedUrl, initialize);
  assert(
    blocked.response.status === 403,
    `${blockedUrl} should reject non-Cloudflare clients with 403, got ${blocked.response.status}`,
  );
}

if (!ACCESS_TOKEN) {
  console.log(
    "live smoke passed: 401 challenge, protected resource metadata, and origin lockdown verified (set MCP_ACCESS_TOKEN for authenticated checks)",
  );
  process.exit(0);
}

const authHeaders = { authorization: `Bearer ${ACCESS_TOKEN}` };
const init = await mcpPost(MCP_URL, initialize, authHeaders);
assert(
  init.response.status === 200,
  `initialize returned HTTP ${init.response.status}: ${init.text}`,
);
assert(init.response.headers.get("cache-control") === "no-store", "worker response is missing cache-control: no-store");
assert(init.json?.result?.serverInfo?.name === "ex", `unexpected serverInfo: ${init.text}`);
const protocolVersion = init.json?.result?.protocolVersion ?? "2025-11-25";
const rpcHeaders = { ...authHeaders, "mcp-protocol-version": protocolVersion };

const listed = await mcpPost(
  MCP_URL,
  { jsonrpc: "2.0", id: 2, method: "tools/list", params: {} },
  rpcHeaders,
);
assert(listed.response.status === 200, `tools/list returned HTTP ${listed.response.status}: ${listed.text}`);
const toolNames = new Set((listed.json?.result?.tools ?? []).map((tool) => tool.name));
for (const tool of ["get_package_info", "get_package_readme", "get_package_documentation", "get_package_docs"]) {
  assert(toolNames.has(tool), `tools/list is missing ${tool}`);
}

const info = await mcpPost(
  MCP_URL,
  {
    jsonrpc: "2.0",
    id: 3,
    method: "tools/call",
    params: { name: "get_package_info", arguments: { name: "jason" } },
  },
  rpcHeaders,
);
assert(info.response.status === 200, `get_package_info returned HTTP ${info.response.status}: ${info.text}`);
const infoStructured = info.json?.result?.structuredContent;
assert(infoStructured?.name === "jason", `unexpected get_package_info result: ${info.text}`);

const livePackage = await fetch("https://hex.pm/api/packages/jason", {
  headers: { "accept": "application/json", "user-agent": "ex-live-smoke/0.1.0" },
});
assert(livePackage.ok, `hex.pm returned HTTP ${livePackage.status}`);
const liveData = await livePackage.json();
const liveVersion = liveData?.latest_stable_version || liveData?.latest_version;
assert(
  infoStructured.version === liveVersion,
  `stale data: MCP returned ${infoStructured.version}, live hex.pm has ${liveVersion}`,
);

const docs = await mcpPost(
  MCP_URL,
  {
    jsonrpc: "2.0",
    id: 4,
    method: "tools/call",
    params: { name: "get_package_docs", arguments: { name: "jason", max_chars: 4000 } },
  },
  rpcHeaders,
);
assert(docs.response.status === 200, `get_package_docs returned HTTP ${docs.response.status}: ${docs.text}`);
const docsContent = docs.json?.result?.structuredContent?.content ?? "";
assert(docsContent.length > 100, `get_package_docs returned no live content: ${docs.text.slice(0, 300)}`);

console.log(
  `live smoke passed: ex.umcp.app/mcp -> jason ${infoStructured.version}, ${toolNames.size} tools, OAuth protected`,
);
