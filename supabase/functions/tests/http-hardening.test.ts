import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { readJsonObject, enforceDeviceRateLimit } from "../_shared/http.ts";

Deno.test("bounded JSON reader accepts a valid object", async () => {
  const request = new Request("https://example.invalid", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ installationId: "abc", value: 1 }),
  });
  const result = await readJsonObject(request, 128);
  assertEquals(result.ok, true);
  if (result.ok) assertEquals(result.value.value, 1);
});

Deno.test("bounded JSON reader rejects oversized declared and streamed bodies", async () => {
  const declared = new Request("https://example.invalid", {
    method: "POST",
    headers: { "content-length": "1000" },
    body: "{}",
  });
  assertEquals(await readJsonObject(declared, 16), {
    ok: false,
    status: 413,
    error: "payload_too_large",
  });

  const streamed = new Request("https://example.invalid", {
    method: "POST",
    body: "x".repeat(64),
  });
  assertEquals(await readJsonObject(streamed, 16), {
    ok: false,
    status: 413,
    error: "payload_too_large",
  });
});

Deno.test("bounded JSON reader rejects malformed and non-object JSON", async () => {
  for (const body of ["{", "null", "[]", '"text"', "42"]) {
    const request = new Request("https://example.invalid", { method: "POST", body });
    const result = await readJsonObject(request, 128);
    assertEquals(result.ok, false);
  }
});

Deno.test("device rate-limit helper sends the scoped atomic RPC arguments", async () => {
  let observed: Record<string, unknown> | undefined;
  const admin = {
    async rpc(name: string, args: Record<string, unknown>) {
      assertEquals(name, "consume_nexus3d_device_api_rate_limit");
      observed = args;
      return { data: true, error: null };
    },
  };
  const allowed = await enforceDeviceRateLimit(
    admin,
    "12121212-1212-4121-8121-121212121212",
    "presence",
    120,
    60,
  );
  assertEquals(allowed, true);
  assertEquals(observed, {
    p_installation_id: "12121212-1212-4121-8121-121212121212",
    p_endpoint: "presence",
    p_max_requests: 120,
    p_window_seconds: 60,
  });
});

Deno.test("device rate-limit helper fails closed when the RPC errors", async () => {
  const admin = {
    async rpc() {
      return { data: null, error: { message: "database unavailable" } };
    },
  };
  let failed = false;
  try {
    await enforceDeviceRateLimit(
      admin,
      "12121212-1212-4121-8121-121212121212",
      "presence",
      120,
      60,
    );
  } catch {
    failed = true;
  }
  assertEquals(failed, true);
});
