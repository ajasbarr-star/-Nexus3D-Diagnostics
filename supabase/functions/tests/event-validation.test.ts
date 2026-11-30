import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { parseDiagnosticEventTimestamp } from "../_shared/event-validation.ts";

Deno.test("accepts valid ISO timestamps", () => {
  const now = new Date("2026-12-02T12:00:00.000Z");
  assertEquals(
    parseDiagnosticEventTimestamp("2026-12-02T11:59:00.000Z", now)?.toISOString(),
    "2026-12-02T11:59:00.000Z",
  );
});

Deno.test("accepts numeric millisecond timestamps", () => {
  const now = new Date("2026-12-02T12:00:00.000Z");
  assertEquals(
    parseDiagnosticEventTimestamp(Date.parse("2026-12-02T11:59:00.000Z"), now)?.toISOString(),
    "2026-12-02T11:59:00.000Z",
  );
});

Deno.test("allows delayed offline uploads without an arbitrary age cutoff", () => {
  const now = new Date("2026-12-02T12:00:00.000Z");
  assertEquals(
    parseDiagnosticEventTimestamp("2026-11-01T12:00:00.000Z", now)?.toISOString(),
    "2026-11-01T12:00:00.000Z",
  );
});

Deno.test("allows small clock skew but rejects timestamps more than five minutes ahead", () => {
  const now = new Date("2026-12-02T12:00:00.000Z");
  assertEquals(
    parseDiagnosticEventTimestamp("2026-12-02T12:04:59.999Z", now)?.toISOString(),
    "2026-12-02T12:04:59.999Z",
  );
  assertEquals(parseDiagnosticEventTimestamp("2026-12-02T12:05:00.001Z", now), null);
});

Deno.test("rejects malformed, empty, non-finite, and unsupported timestamps", () => {
  const now = new Date("2026-12-02T12:00:00.000Z");
  assertEquals(parseDiagnosticEventTimestamp("", now), null);
  assertEquals(parseDiagnosticEventTimestamp("not-a-date", now), null);
  assertEquals(parseDiagnosticEventTimestamp(Number.NaN, now), null);
  assertEquals(parseDiagnosticEventTimestamp({}, now), null);
});
