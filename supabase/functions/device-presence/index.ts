import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { corsHeaders, jsonResponse, sha256Hex, isUuid, readJsonObject, enforceDeviceRateLimit } from "../_shared/http.ts";

const clean = (value: unknown, max = 128) =>
  typeof value === "string" ? value.trim().slice(0, max) : "";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return jsonResponse({ error: "presence_service_not_configured" }, 503);

  const parsedBody = await readJsonObject(req, 16_384);
  if (!parsedBody.ok) return jsonResponse({ error: parsedBody.error }, parsedBody.status);
  const body = parsedBody.value;

  const installationId = body.installationId;
  const deviceCode = clean(body.deviceCode);
  const state = clean(body.state, 16).toLowerCase();
  if (!isUuid(installationId) || !/^[a-f0-9]{64}$/i.test(deviceCode)) {
    return jsonResponse({ error: "invalid_device_identity" }, 400);
  }
  if (state !== "online" && state !== "offline") {
    return jsonResponse({ error: "invalid_presence_state" }, 400);
  }

  const info = body.deviceInfo && typeof body.deviceInfo === "object" && !Array.isArray(body.deviceInfo)
    ? body.deviceInfo as Record<string, unknown>
    : {};
  const positiveSafeInteger = (value: unknown) =>
    Number.isSafeInteger(value) && Number(value) > 0 ? Number(value) : null;
  const nonNegativeSafeInteger = (value: unknown) =>
    Number.isSafeInteger(value) && Number(value) >= 0 ? Number(value) : null;

  const normalizedInfo = {
    manufacturer: clean(info.manufacturer, 80),
    model: clean(info.model, 100),
    androidVersion: clean(info.androidVersion, 40),
    cpu: clean(info.cpu, 180),
    gpu: clean(info.gpu, 180),
    ramBytes: positiveSafeInteger(info.ramBytes),
    romBytes: positiveSafeInteger(info.romBytes),
  };
  const appVersion = clean(body.appVersion, 40);
  const buildNumber = nonNegativeSafeInteger(body.buildNumber);
  const versionCode = nonNegativeSafeInteger(body.versionCode);

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const deviceCodeHash = await sha256Hex(deviceCode);
  const { data: registeredDevice, error: deviceLookupError } = await admin
    .from("devices")
    .select("id,status,device_tokens!inner(token_hash,revoked_at)")
    .eq("installation_id", installationId)
    .maybeSingle();
  if (deviceLookupError) {
    console.error("device_presence_identity_lookup_failed", deviceLookupError);
    return jsonResponse({ error: "presence_temporarily_unavailable" }, 503);
  }
  const linkedToken = Array.isArray(registeredDevice?.device_tokens)
    ? registeredDevice.device_tokens[0]
    : registeredDevice?.device_tokens;
  if (!registeredDevice || registeredDevice.status !== "active" ||
      linkedToken?.revoked_at !== null || linkedToken?.token_hash !== deviceCodeHash) {
    return jsonResponse({ error: "device_credential_invalid" }, 401);
  }

  let withinLimit: boolean;
  try {
    withinLimit = await enforceDeviceRateLimit(admin, installationId, "presence", 120, 60);
  } catch (rateError) {
    console.error("device_presence_rate_limit_check_failed", rateError);
    return jsonResponse({ error: "presence_temporarily_unavailable" }, 503);
  }
  if (!withinLimit) return jsonResponse({ error: "rate_limited", retryAfterSeconds: 60 }, 429);

  const { data: versionHistoryUpdated, error } = await admin.rpc(
    "update_nexus3d_device_presence_atomically",
    {
      p_installation_id: installationId,
      p_device_code_hash: deviceCodeHash,
      p_state: state,
      p_device_info: normalizedInfo,
      p_app_version: appVersion || null,
      p_build_number: buildNumber,
      p_version_code: versionCode,
    },
  );

  if (error) {
    if (error.message?.includes("device_not_registered")) {
      return jsonResponse({ error: "device_not_registered" }, 404);
    }
    if (error.message?.includes("device_credential_invalid")) {
      return jsonResponse({ error: "device_credential_invalid" }, 401);
    }
    console.error("atomic_device_presence_update_failed", error);
    return jsonResponse({ error: "presence_update_failed" }, 500);
  }

  const now = new Date().toISOString();
  return jsonResponse({
    presenceState: state,
    lastActiveAt: state === "online" ? now : undefined,
    metadataUpdated: true,
    versionHistoryUpdated: versionHistoryUpdated === true,
  });
});
