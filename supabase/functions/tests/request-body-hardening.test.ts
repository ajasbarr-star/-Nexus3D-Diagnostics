import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { readJsonObject } from "../_shared/http.ts";

Deno.test("readJsonObject accepts a bounded JSON object", async () => {
  const request = new Request("https://example.invalid/test", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ installationId: "abc", action: "archive" }),
  });
  const result = await readJsonObject(request, 1024);
  assertEquals(result.ok, true);
  if (result.ok) assertEquals(result.value.action, "archive");
});

Deno.test("readJsonObject rejects JSON arrays", async () => {
  const request = new Request("https://example.invalid/test", {
    method: "POST",
    body: JSON.stringify([{ action: "archive" }]),
  });
  assertEquals(await readJsonObject(request, 1024), {
    ok: false,
    status: 400,
    error: "json_object_required",
  });
});

Deno.test("readJsonObject rejects malformed JSON", async () => {
  const request = new Request("https://example.invalid/test", {
    method: "POST",
    body: "{broken",
  });
  assertEquals(await readJsonObject(request, 1024), {
    ok: false,
    status: 400,
    error: "invalid_json",
  });
});

Deno.test("readJsonObject rejects a declared oversized payload before parsing", async () => {
  const request = new Request("https://example.invalid/test", {
    method: "POST",
    headers: { "content-length": "16385" },
    body: "{}",
  });
  assertEquals(await readJsonObject(request, 16_384), {
    ok: false,
    status: 413,
    error: "payload_too_large",
  });
});

Deno.test("readJsonObject enforces the streaming byte limit without content-length", async () => {
  const bytes = new TextEncoder().encode(JSON.stringify({ data: "x".repeat(128) }));
  const body = new ReadableStream<Uint8Array>({
    start(controller) {
      controller.enqueue(bytes);
      controller.close();
    },
  });
  const request = new Request("https://example.invalid/test", {
    method: "POST",
    body,
  });
  const result = await readJsonObject(request, 32);
  assertEquals(result.ok, false);
  if (!result.ok) {
    assertEquals(result.status, 413);
    assertEquals(result.error, "payload_too_large");
  }
});
