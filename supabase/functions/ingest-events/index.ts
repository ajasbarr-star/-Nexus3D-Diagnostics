import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { corsHeaders, isUuid, jsonResponse, sha256Hex, readJsonObject, enforceDeviceRateLimit } from "../_shared/http.ts";
import { parseDiagnosticEventTimestamp } from "../_shared/event-validation.ts";

const allowedSources = new Set(["RDS_LOGCAT", "RIT_TRACE", "RUNTIME", "WEBGL_SHADER", "SHADOW_MAPS", "MATERIALS_TEXTURES", "DFI_CORE", "MESH_DFI", "ROOT_CAUSE", "SOURCE_AUDIT", "REPORTS"]);
const allowedSeverities = new Set(["VERBOSE", "DEBUG", "INFO", "WARN", "ERROR", "FATAL"]);

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);

  const authorization = req.headers.get("Authorization") ?? "";
  const token = authorization.startsWith("Bearer ") ? authorization.slice(7).trim() : "";
  if (token.length !== 64) return jsonResponse({ error: "unauthorized" }, 401);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return jsonResponse({ error: "server_not_configured" }, 503);
  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });

  const tokenHash = await sha256Hex(token);
  const { data: credential, error: credentialError } = await admin.from("device_tokens")
    .select("device_id, devices!inner(installation_id,status)")
    .eq("token_hash", tokenHash)
    .is("revoked_at", null)
    .maybeSingle();
  const linkedDevice = Array.isArray(credential?.devices)
    ? credential.devices[0]
    : credential?.devices;
  if (credentialError || !credential || !linkedDevice || linkedDevice.status !== "active") {
    return jsonResponse({ error: "invalid_or_revoked_device_token" }, 401);
  }

  const parsedBody = await readJsonObject(req, 256_000);
  if (!parsedBody.ok) return jsonResponse({ error: parsedBody.error }, parsedBody.status);
  const body = parsedBody.value;
  if (!Array.isArray(body.events) || body.events.length < 1 || body.events.length > 50) {
    return jsonResponse({ error: "batch_must_contain_1_to_50_events" }, 400);
  }

  let withinLimit: boolean;
  try {
    withinLimit = await enforceDeviceRateLimit(admin, linkedDevice.installation_id, "ingest-events", 60, 60);
  } catch (rateError) {
    console.error("diagnostic_ingest_rate_limit_check_failed", rateError);
    return jsonResponse({ error: "report_ingest_temporarily_unavailable" }, 503);
  }
  if (!withinLimit) return jsonResponse({ error: "rate_limited", retryAfterSeconds: 60 }, 429);

  const deviceId = linkedDevice.installation_id;
  const rows = [];
  for (const raw of body.events) {
    if (!raw || typeof raw !== "object") return jsonResponse({ error: "invalid_event" }, 400);
    const event = raw as Record<string, unknown>;
    if (!isUuid(event.eventId)) return jsonResponse({ error: "invalid_event_id" }, 400);
    if (typeof event.sessionId !== "string" || event.sessionId.trim().length < 1 || event.sessionId.length > 128) {
      return jsonResponse({ error: "invalid_session_id" }, 400);
    }
    if (!Number.isSafeInteger(event.sequence) || Number(event.sequence) < 0) return jsonResponse({ error: "invalid_sequence" }, 400);
    if (event.schemaVersion !== 1) return jsonResponse({ error: "unsupported_schema_version" }, 400);
    if (typeof event.source !== "string" || !allowedSources.has(event.source)) return jsonResponse({ error: "invalid_source" }, 400);
    if (typeof event.severity !== "string" || !allowedSeverities.has(event.severity.toUpperCase())) return jsonResponse({ error: "invalid_severity" }, 400);
    if (typeof event.title !== "string" || event.title.trim().length < 1 || event.title.length > 240) return jsonResponse({ error: "invalid_title" }, 400);
    if (typeof event.details !== "string" || event.details.length > 24_000) return jsonResponse({ error: "invalid_details" }, 400);
    const occurredAt = parseDiagnosticEventTimestamp(event.timestamp);
    if (!occurredAt) return jsonResponse({ error: "invalid_timestamp" }, 400);

    rows.push({
      device_id: credential.device_id,
      event_id: event.eventId,
      session_id: event.sessionId,
      sequence: Number(event.sequence),
      schema_version: 1,
      source: event.source,
      severity: String(event.severity).toUpperCase(),
      title: event.title.trim(),
      details: event.details,
      occurred_at: occurredAt.toISOString(),
    });
  }

  const { data: newlyStored, error: ingestError } = await admin.rpc(
    "ingest_nexus3d_diagnostic_events",
    {
      p_device_id: credential.device_id,
      p_events: rows,
    },
  );
  if (ingestError || typeof newlyStored !== "number") {
    console.error("atomic_diagnostic_ingest_failed", ingestError);
    return jsonResponse({ error: "report_storage_failed" }, 500);
  }

  return jsonResponse({
    ok: true,
    deviceId,
    received: rows.length,
    newlyStored,
    acknowledgedEventIds: rows.map((row) => row.event_id),
    duplicateSafe: true,
  });
});
