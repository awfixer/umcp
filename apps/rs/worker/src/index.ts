export interface Env {
  ORIGIN_URL: string;
  ORIGIN_SECRET: string;
}

export type FetchFn = (input: string, init?: RequestInit) => Promise<Response>;

export const ORIGIN_SECRET_HEADER = "x-rs-origin-secret";
export const LEGACY_ORIGIN_SECRET_HEADER = "x-mcprs-origin-secret";

const NO_STORE = "no-store";
const JSON_CONTENT_TYPE = "application/json; charset=utf-8";

const PROXIED_PATHS = new Set([
  "/mcp",
  "/.well-known/oauth-protected-resource",
  "/.well-known/oauth-protected-resource/mcp",
  "/.well-known/oauth-authorization-server",
]);

function jsonResponse(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "content-type": JSON_CONTENT_TYPE,
      "cache-control": NO_STORE,
    },
  });
}

function upstreamUrl(base: string, incoming: URL): string {
  const url = new URL(base);
  const normalized =
    incoming.pathname.length > 1 ? incoming.pathname.replace(/\/+$/, "") : incoming.pathname;
  url.pathname = normalized;
  url.search = incoming.search;
  return url.toString();
}

export async function handleRequest(
  request: Request,
  env: Env,
  fetchFn: FetchFn = fetch,
): Promise<Response> {
  const url = new URL(request.url);

  if (url.pathname === "/healthz") {
    return new Response("ok", {
      status: 200,
      headers: { "content-type": "text/plain; charset=utf-8", "cache-control": NO_STORE },
    });
  }

  const pathname = url.pathname.length > 1 ? url.pathname.replace(/\/+$/, "") : url.pathname;
  if (!PROXIED_PATHS.has(pathname)) {
    return jsonResponse({ error: "not found", endpoint: "/mcp" }, 404);
  }

  if (typeof env.ORIGIN_SECRET !== "string" || env.ORIGIN_SECRET.length === 0) {
    return jsonResponse({ error: "origin secret is not configured" }, 500);
  }

  const headers = new Headers(request.headers);
  headers.delete("host");
  headers.delete(ORIGIN_SECRET_HEADER);
  headers.delete(LEGACY_ORIGIN_SECRET_HEADER);
  headers.set(ORIGIN_SECRET_HEADER, env.ORIGIN_SECRET);

  const hasBody = request.method !== "GET" && request.method !== "HEAD" && request.method !== "OPTIONS";
  let upstream: Response;
  try {
    upstream = await fetchFn(upstreamUrl(env.ORIGIN_URL, url), {
      method: request.method,
      headers,
      body: hasBody ? request.body : undefined,
      redirect: "manual",
    });
  } catch (error) {
    console.error("rs origin request failed", error);
    return jsonResponse({ error: "upstream unavailable" }, 502);
  }

  const responseHeaders = new Headers(upstream.headers);
  responseHeaders.set("cache-control", NO_STORE);
  return new Response(upstream.body, {
    status: upstream.status,
    statusText: upstream.statusText,
    headers: responseHeaders,
  });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    return handleRequest(request, env);
  },
} satisfies ExportedHandler<Env>;
