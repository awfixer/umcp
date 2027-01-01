import { describe, expect, test } from "bun:test";

import {
  type Env,
  type FetchFn,
  LEGACY_ORIGIN_SECRET_HEADER,
  ORIGIN_SECRET_HEADER,
  handleRequest,
} from "./index";

const env: Env = {
  ORIGIN_URL: "https://api.rs.umcp.app",
  ORIGIN_SECRET: "test-secret",
};

describe("handleRequest", () => {
  test("proxies /mcp live and injects the origin secret", async () => {
    const calls: { url: string; init?: RequestInit }[] = [];
    const fakeFetch: FetchFn = async (input, init) => {
      calls.push({ url: input, init });
      return new Response('{"jsonrpc":"2.0","id":1,"result":{}}', {
        status: 200,
        headers: {
          "content-type": "application/json",
          "cache-control": "max-age=60",
        },
      });
    };
    const request = new Request("https://rs.umcp.app/mcp?trace=1", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        [ORIGIN_SECRET_HEADER]: "spoofed",
        [LEGACY_ORIGIN_SECRET_HEADER]: "spoofed-legacy",
      },
      body: '{"jsonrpc":"2.0","id":1,"method":"initialize"}',
    });

    const response = await handleRequest(request, env, fakeFetch);
    expect(response.status).toBe(200);
    expect(response.headers.get("cache-control")).toBe("no-store");
    expect(await response.text()).toBe('{"jsonrpc":"2.0","id":1,"result":{}}');
    expect(calls).toHaveLength(1);
    expect(calls[0]?.url).toBe("https://api.rs.umcp.app/mcp?trace=1");
    expect(calls[0]?.init?.method).toBe("POST");
    const forwardedHeaders = new Headers(calls[0]?.init?.headers);
    expect(forwardedHeaders.get(ORIGIN_SECRET_HEADER)).toBe("test-secret");
    expect(forwardedHeaders.get(LEGACY_ORIGIN_SECRET_HEADER)).toBeNull();
    expect(forwardedHeaders.get("content-type")).toBe("application/json");
  });

  test("forwards protected resource and authorization server metadata paths", async () => {
    const calls: string[] = [];
    const fakeFetch: FetchFn = async (input) => {
      calls.push(input);
      return new Response('{"ok":true}', {
        status: 200,
        headers: { "content-type": "application/json" },
      });
    };

    for (const path of [
      "/.well-known/oauth-protected-resource",
      "/.well-known/oauth-protected-resource/mcp",
      "/.well-known/oauth-authorization-server",
    ]) {
      const response = await handleRequest(new Request(`https://rs.umcp.app${path}`), env, fakeFetch);
      expect(response.status).toBe(200);
    }

    expect(calls).toEqual([
      "https://api.rs.umcp.app/.well-known/oauth-protected-resource",
      "https://api.rs.umcp.app/.well-known/oauth-protected-resource/mcp",
      "https://api.rs.umcp.app/.well-known/oauth-authorization-server",
    ]);
  });

  test("streams request body through to the origin", async () => {
    let receivedBody = "";
    const fakeFetch: FetchFn = async (_input, init) => {
      receivedBody = await new Response(init?.body).text();
      return new Response("ok", { status: 200 });
    };
    const request = new Request("https://rs.umcp.app/mcp", {
      method: "POST",
      body: "payload",
    });
    await handleRequest(request, env, fakeFetch);
    expect(receivedBody).toBe("payload");
  });

  test("supports GET requests without a body", async () => {
    let receivedMethod = "";
    let receivedBody: BodyInit | null | undefined;
    const fakeFetch: FetchFn = async (_input, init) => {
      receivedMethod = init?.method ?? "";
      receivedBody = init?.body;
      return new Response(null, { status: 202 });
    };
    const request = new Request("https://rs.umcp.app/mcp");
    const response = await handleRequest(request, env, fakeFetch);
    expect(response.status).toBe(202);
    expect(receivedMethod).toBe("GET");
    expect(receivedBody).toBeUndefined();
  });

  test("supports OPTIONS metadata preflight without a body", async () => {
    let receivedMethod = "";
    let receivedBody: BodyInit | null | undefined;
    const fakeFetch: FetchFn = async (_input, init) => {
      receivedMethod = init?.method ?? "";
      receivedBody = init?.body;
      return new Response(null, { status: 204 });
    };
    const response = await handleRequest(
      new Request("https://rs.umcp.app/.well-known/oauth-protected-resource/mcp", {
        method: "OPTIONS",
      }),
      env,
      fakeFetch,
    );
    expect(response.status).toBe(204);
    expect(receivedMethod).toBe("OPTIONS");
    expect(receivedBody).toBeUndefined();
  });

  test("serves health checks without touching the origin", async () => {
    const fakeFetch: FetchFn = async () => {
      throw new Error("should not be called");
    };
    const response = await handleRequest(new Request("https://rs.umcp.app/healthz"), env, fakeFetch);
    expect(response.status).toBe(200);
    expect(await response.text()).toBe("ok");
  });

  test("returns 404 for other paths", async () => {
    const fakeFetch: FetchFn = async () => new Response("nope");
    const response = await handleRequest(new Request("https://rs.umcp.app/other"), env, fakeFetch);
    expect(response.status).toBe(404);
    expect(response.headers.get("cache-control")).toBe("no-store");
  });

  test("returns 500 when the origin secret is missing", async () => {
    const fakeFetch: FetchFn = async () => new Response("nope");
    const response = await handleRequest(
      new Request("https://rs.umcp.app/mcp"),
      {
        ORIGIN_URL: env.ORIGIN_URL,
        ORIGIN_SECRET: "",
      },
      fakeFetch,
    );
    expect(response.status).toBe(500);
  });

  test("returns 502 when the origin is unreachable", async () => {
    const fakeFetch: FetchFn = async () => {
      throw new Error("connection failed");
    };
    const response = await handleRequest(new Request("https://rs.umcp.app/mcp"), env, fakeFetch);
    expect(response.status).toBe(502);
    expect(response.headers.get("cache-control")).toBe("no-store");
  });
});
