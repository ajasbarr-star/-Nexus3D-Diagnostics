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
  if (!isUuid(installationId) || !/^[a-f0-9]{64}$/i.test(deviceCode) || !["launched","downloaded","installed","verified","failed"].includes(eventType)) return jsonResponse({ error: "invalid_installation_report" }, 400);

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const tokenHash = await sha256Hex(deviceCode);
  const { data: device } = await admin.from("devices").select("id, workspace_id, status, app_version, app_build_number, app_version_code").eq("installation_id", installationId).maybeSingle();
  if (!device || device.status !== "active") return jsonResponse({ error: "device_not_active" }, 401);
  const { data: credential } = await admin.from("device_tokens").select("token_hash, revoked_at").eq("device_id", device.id).maybeSingle();
  if (!credential || credential.revoked_at || credential.token_hash !== tokenHash) return jsonResponse({ error: "invalid_device_credential" }, 401);

  let withinLimit: boolean;
  try {
    withinLimit = await enforceDeviceRateLimit(admin, installationId, "report-installation", 30, 60);
  } catch (rateError) {
    console.error("installation_report_rate_limit_check_failed", rateError);
    return jsonResponse({ error: "report_temporarily_unavailable" }, 503);
  }
  if (!withinLimit) return jsonResponse({ error: "rate_limited", retryAfterSeconds: 60 }, 429);

  const reportedVersion = clean(body.appVersion, 40);
  const version = reportedVersion || device.app_version || "unknown";
  const reportedBuildNumber = Number.isSafeInteger(body.buildNumber) && Number(body.buildNumber) >= 0
    ? Number(body.buildNumber)
    : null;
  const buildNumber = reportedBuildNumber ?? device.app_build_number;
  const reportedVersionCode = Number.isSafeInteger(body.versionCode) && Number(body.versionCode) >= 0
    ? Number(body.versionCode)
    : null;
  const versionCode = reportedVersionCode ?? device.app_version_code;
  const releaseId = isUuid(body.releaseId) ? body.releaseId : null;
  const info = body.deviceInfo && typeof body.deviceInfo === "object" && !Array.isArray(body.deviceInfo)
    ? body.deviceInfo as Record<string, unknown>
    : {};
  const manufacturer = clean(info.manufacturer, 80);
  const model = clean(info.model, 100);
  const androidVersion = clean(info.androidVersion, 40);
  const now = new Date().toISOString();

  // Sparse reports must never erase hardware/version data already collected
  // from this installation. Only update fields actually supplied and valid.
  const devicePatch: Record<string, unknown> = { last_seen_at: now };
  if (reportedVersion) devicePatch.app_version = reportedVersion;
  if (reportedBuildNumber !== null) devicePatch.app_build_number = reportedBuildNumber;
  if (reportedVersionCode !== null) devicePatch.app_version_code = reportedVersionCode;
  if (manufacturer) devicePatch.manufacturer = manufacturer;
  if (model) devicePatch.model = model;
  if (androidVersion) devicePatch.android_version = androidVersion;

  const { error: updateError } = await admin.from("devices").update(devicePatch).eq("id", device.id);
  if (updateError) return jsonResponse({ error: "device_update_failed" }, 500);

  if (releaseId) {
    const status = eventType === "failed" ? "failed" : eventType === "verified" ? "verified" : eventType === "installed" ? "installed" : eventType === "downloaded" ? "downloaded" : "assigned";
    await admin.from("release_assignments").upsert({
      workspace_id: device.workspace_id, release_id: releaseId, device_id: device.id,
      download_status: status, installed_version: version, installed_version_code: versionCode,
      installed_build_number: buildNumber, last_reported_at: now,
      failure_reason: eventType === "failed" ? clean(body.failureReason, 500) : null
    }, { onConflict: "release_id,device_id" });
  }

  const { error: eventError } = await admin.from("installation_events").insert({
    workspace_id: device.workspace_id, device_id: device.id, release_id: releaseId,
    event_type: eventType, app_version: version, version_code: versionCode,
    build_number: buildNumber, details: clean(body.details, 1000), occurred_at: now
  });
  if (eventError) return jsonResponse({ error: "installation_event_write_failed" }, 500);
  return jsonResponse({ accepted: true, eventType, verified: eventType === "verified", receivedAt: now });
});
