import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { corsHeaders, isUuid, jsonResponse, sha256Hex, readJsonObject } from "../_shared/http.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anonKey || !serviceKey) return jsonResponse({ error: "server_not_configured" }, 503);

  const parsedBody = await readJsonObject(req, 16_384);
  if (!parsedBody.ok) return jsonResponse({ error: parsedBody.error }, parsedBody.status);
  const body = parsedBody.value;
  const code = typeof body.code === "string" ? body.code.trim() : "";
  const installationId = body.installationId;
  const deviceName = typeof body.deviceName === "string" ? body.deviceName.trim().slice(0, 100) : "Nexus3D device";
  const appVersion = typeof body.appVersion === "string" ? body.appVersion.trim().slice(0, 40) : "unknown";
  if (code.length !== 48 || !isUuid(installationId)) {
    return jsonResponse({ error: "invalid_enrollment_request" }, 400);
  }

  // Generate the credential before the database transaction. Only its hash
  // enters PostgreSQL; the plaintext is returned once to the registering APK.
  const tokenBytes = crypto.getRandomValues(new Uint8Array(32));
  const deviceToken = Array.from(tokenBytes).map((b) => b.toString(16).padStart(2, "0")).join("");
  const [codeHash, tokenHash] = await Promise.all([
    sha256Hex(code),
    sha256Hex(deviceToken),
  ]);

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const { data, error } = await admin.rpc("register_nexus3d_device_atomically", {
    p_code_hash: codeHash,
    p_installation_id: installationId,
    p_device_name: deviceName || "Nexus3D device",
    p_app_version: appVersion || "unknown",
    p_token_hash: tokenHash,
  });

  if (error || !Array.isArray(data) || data.length !== 1) {
    if (error?.code === "23505") {
      return jsonResponse({ error: "installation_already_registered" }, 409);
    }
    if (error?.message?.includes("invalid_or_expired_enrollment_code")) {
      return jsonResponse({ error: "invalid_or_expired_enrollment_code" }, 401);
    }
    console.error("atomic_device_registration_failed", error);
    return jsonResponse({ error: "device_registration_failed" }, 500);
  }

  const device = data[0] as {
    installation_id: string;
    registered_device_name: string;
    device_status: string;
  };
  return jsonResponse({
    deviceId: device.installation_id,
    deviceName: device.registered_device_name,
    status: device.device_status,
    deviceToken,
    registeredAt: new Date().toISOString(),
  }, 201);
});
