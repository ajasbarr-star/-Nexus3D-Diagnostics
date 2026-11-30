import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { corsHeaders, jsonResponse, sha256Hex, isUuid, readJsonObject, enforceDeviceRateLimit } from "../_shared/http.ts";
const clean = (v: unknown, max = 120) => typeof v === "string" ? v.trim().slice(0, max) : "";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);
  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return jsonResponse({ error: "server_not_configured" }, 503);
  const parsedBody = await readJsonObject(req, 16_384);
  if (!parsedBody.ok) return jsonResponse({ error: parsedBody.error }, parsedBody.status);
  const body = parsedBody.value;

  const installationId = body.installationId;
  const deviceCode = clean(body.deviceCode, 128);
  const eventType = clean(body.eventType, 20);
  if (!isUuid(installationId) || !/^[a-f0-9]{64}$/i.test(deviceCode) || !["launched","downloaded","installed","verified","failed"].includes(eventType)) {
    return jsonResponse({ error: "invalid_installation_report" }, 400);
  }
  if (body.releaseId !== undefined && body.releaseId !== null && body.releaseId !== "" && !isUuid(body.releaseId)) {
    return jsonResponse({ error: "invalid_release_id" }, 400);
  }

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const tokenHash = await sha256Hex(deviceCode);
  const { data: device, error: deviceLookupError } = await admin.from("devices")
    .select("id, status").eq("installation_id", installationId).maybeSingle();
  if (deviceLookupError) {
    console.error("installation_report_device_lookup_failed", deviceLookupError);
    return jsonResponse({ error: "report_temporarily_unavailable" }, 503);
  }
  if (!device || device.status !== "active") return jsonResponse({ error: "device_not_active" }, 401);
  const { data: credential, error: credentialLookupError } = await admin.from("device_tokens")
    .select("token_hash, revoked_at").eq("device_id", device.id).maybeSingle();
  if (credentialLookupError) {
    console.error("installation_report_credential_lookup_failed", credentialLookupError);
    return jsonResponse({ error: "report_temporarily_unavailable" }, 503);
  }
  if (!credential || credential.revoked_at || credential.token_hash !== tokenHash) return jsonResponse({ error: "invalid_device_credential" }, 401);

  let withinLimit: boolean;
  try {
    withinLimit = await enforceDeviceRateLimit(admin, installationId, "report-installation", 30, 60);
  } catch (rateError) {
    console.error("installation_report_rate_limit_check_failed", rateError);
    return jsonResponse({ error: "report_temporarily_unavailable" }, 503);
  }
  if (!withinLimit) return jsonResponse({ error: "rate_limited", retryAfterSeconds: 60 }, 429);

  const reportedBuildNumber = Number.isSafeInteger(body.buildNumber) && Number(body.buildNumber) >= 0
    ? Number(body.buildNumber)
    : null;
  const reportedVersionCode = Number.isSafeInteger(body.versionCode) && Number(body.versionCode) >= 0
    ? Number(body.versionCode)
    : null;
  const releaseId = isUuid(body.releaseId) ? body.releaseId : null;
  const info = body.deviceInfo && typeof body.deviceInfo === "object" && !Array.isArray(body.deviceInfo)
    ? body.deviceInfo as Record<string, unknown>
    : {};

  // The RPC locks and revalidates the installation/credential, then writes
  // device metadata, release assignment, and history in one transaction.
  const { data: accepted, error: reportError } = await admin.rpc(
    "record_nexus3d_installation_report_atomically",
    {
      p_installation_id: installationId,
      p_device_code_hash: tokenHash,
      p_event_type: eventType,
      p_app_version: clean(body.appVersion, 40),
      p_version_code: reportedVersionCode,
      p_build_number: reportedBuildNumber,
      p_release_id: releaseId,
      p_details: clean(body.details, 1000),
      p_failure_reason: clean(body.failureReason, 500),
      p_device_info: {
        manufacturer: clean(info.manufacturer, 80),
        model: clean(info.model, 100),
        androidVersion: clean(info.androidVersion, 40),
      },
    },
  );
  if (reportError || accepted !== true) {
    console.error("atomic_installation_report_failed", reportError);
    if (reportError?.message?.includes("release_workspace_mismatch")) {
      return jsonResponse({ error: "release_workspace_mismatch" }, 400);
    }
    if (reportError?.message?.includes("release_not_found")) {
      return jsonResponse({ error: "release_not_found" }, 404);
    }
    if (reportError?.message?.includes("invalid_device_credential")) {
      return jsonResponse({ error: "invalid_device_credential" }, 401);
    }
    if (reportError?.message?.includes("device_not_active")) {
      return jsonResponse({ error: "device_not_active" }, 401);
    }
    return jsonResponse({ error: "installation_report_storage_failed" }, 500);
  }

  return jsonResponse({
    accepted: true,
    eventType,
    verified: eventType === "verified",
    receivedAt: new Date().toISOString(),
  });
});
