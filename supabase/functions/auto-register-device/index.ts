import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { corsHeaders, jsonResponse, sha256Hex, isUuid, readJsonObject, enforceDeviceRateLimit } from "../_shared/http.ts";

const clean = (value: unknown, max = 120) =>
  typeof value === "string" ? value.trim().slice(0, max) : "";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const workspaceId = Deno.env.get("NEXUS3D_AUTO_ENROLL_WORKSPACE_ID");
  if (!url || !serviceKey || !workspaceId || !isUuid(workspaceId)) {
    return jsonResponse({ error: "automatic_registration_not_configured" }, 503);
  }

  const parsedBody = await readJsonObject(req, 16_384);
  if (!parsedBody.ok) return jsonResponse({ error: parsedBody.error }, parsedBody.status);
  const body = parsedBody.value;

  const installationId = body.installationId;
  const deviceCode = clean(body.deviceCode, 128);
  const enrollmentChallenge = clean(body.enrollmentChallenge, 128);
  if (!isUuid(installationId) || !/^[a-f0-9]{64}$/i.test(deviceCode)
      || (enrollmentChallenge !== "" && !/^[a-f0-9]{48}$/i.test(enrollmentChallenge))) {
    return jsonResponse({ error: "invalid_device_identity" }, 400);
  }

  const info = body.deviceInfo && typeof body.deviceInfo === "object"
    ? body.deviceInfo as Record<string, unknown>
    : {};
  const positiveSafeInteger = (value: unknown) =>
    Number.isSafeInteger(value) && Number(value) > 0 ? Number(value) : null;
  const safeInteger = (value: unknown) =>
    Number.isSafeInteger(value) ? Number(value) : null;

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const tokenHash = await sha256Hex(deviceCode);
  const challengeHash = enrollmentChallenge ? await sha256Hex(enrollmentChallenge) : null;

  // Only create a rate-limit row after proving an existing installation
  // credential or a valid, unconsumed Owner Admin challenge. This prevents
  // arbitrary unauthenticated Installation IDs from filling the limiter table.
  const { data: existingDevice, error: existingDeviceError } = await admin
    .from("devices")
    .select("id,status,workspace_id,device_tokens!inner(token_hash,revoked_at)")
    .eq("installation_id", installationId)
    .maybeSingle();
  if (existingDeviceError) {
    console.error("automatic_registration_identity_lookup_failed", existingDeviceError);
    return jsonResponse({ error: "registration_temporarily_unavailable" }, 503);
  }
  let identityProofValid = false;
  if (existingDevice) {
    const linkedToken = Array.isArray(existingDevice.device_tokens)
      ? existingDevice.device_tokens[0]
      : existingDevice.device_tokens;
    identityProofValid = existingDevice.status === "active"
      && linkedToken?.revoked_at === null
      && linkedToken?.token_hash === tokenHash;
  } else if (challengeHash) {
    const { data: challenge, error: challengeError } = await admin
      .from("nexus3d_auto_enrollment_challenges")
      .select("id")
      .eq("workspace_id", workspaceId)
      .eq("installation_id", installationId)
      .eq("code_hash", challengeHash)
      .is("consumed_at", null)
      .gt("expires_at", new Date().toISOString())
      .maybeSingle();
    if (challengeError) {
      console.error("automatic_registration_challenge_lookup_failed", challengeError);
      return jsonResponse({ error: "registration_temporarily_unavailable" }, 503);
    }
    identityProofValid = !!challenge;
  }
  if (!identityProofValid) {
    return jsonResponse({ error: "invalid_device_identity_or_enrollment_challenge" }, 403);
  }

  let withinLimit: boolean;
  try {
    withinLimit = await enforceDeviceRateLimit(admin, installationId, "auto-register", 20, 60);
  } catch (rateError) {
    console.error("automatic_registration_rate_limit_check_failed", rateError);
    return jsonResponse({ error: "registration_temporarily_unavailable" }, 503);
  }
  if (!withinLimit) return jsonResponse({ error: "rate_limited", retryAfterSeconds: 60 }, 429);
  const { data, error } = await admin.rpc("auto_register_nexus3d_device_atomically", {
    p_workspace_id: workspaceId,
    p_installation_id: installationId,
    p_token_hash: tokenHash,
    p_enrollment_challenge_hash: challengeHash,
    p_manufacturer: clean(info.manufacturer, 80),
    p_model: clean(info.model, 100),
    p_android_version: clean(info.androidVersion, 40),
    p_cpu_info: clean(info.cpu, 180),
    p_gpu_info: clean(info.gpu, 180),
    p_ram_bytes: positiveSafeInteger(info.ramBytes),
    p_rom_bytes: positiveSafeInteger(info.romBytes),
    p_app_version: clean(body.appVersion, 40) || "unknown",
    p_build_number: safeInteger(body.buildNumber),
    p_version_code: safeInteger(body.versionCode),
  });

  if (error || !Array.isArray(data) || data.length !== 1) {
    const message = error?.message ?? "";
    if (message.includes("installation_revoked")) {
      return jsonResponse({ error: "installation_revoked" }, 403);
    }
    if (message.includes("archived_requires_owner_admin_restore")) {
      return jsonResponse({ error: "device_archived_requires_owner_admin_restore" }, 409);
    }
    if (message.includes("enrollment_challenge_required_or_invalid")) {
      return jsonResponse({ error: "owner_admin_enrollment_challenge_required_or_invalid" }, 403);
    }
    if (message.includes("identity_conflict")) {
      return jsonResponse({ error: "installation_identity_conflict" }, 409);
    }
    if (message.includes("automatic_registration_workspace_not_found")) {
      return jsonResponse({ error: "automatic_registration_not_configured" }, 503);
    }
    if (error?.code === "23505") {
      return jsonResponse({ error: "device_state_changed_retry" }, 409);
    }
    console.error("atomic_automatic_device_registration_failed", error);
    return jsonResponse({ error: "device_registration_failed" }, 500);
  }

  const device = data[0] as {
    device_record_id: string;
    installation_id: string;
    device_name: string;
    device_status: string;
    was_created: boolean;
  };

  // Preserve the response contract expected by existing Nexus3D Editor APKs.
  return jsonResponse({
    deviceId: device.installation_id,
    deviceRecordId: device.device_record_id,
    deviceName: device.device_name,
    status: device.device_status,
    registered: true,
  }, device.was_created ? 201 : 200);
});
