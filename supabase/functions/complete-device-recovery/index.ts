import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { corsHeaders, isUuid, jsonResponse, sha256Hex } from "../_shared/http.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) return jsonResponse({ error: "server_not_configured" }, 503);

  let body: Record<string, unknown>;
  try {
    const parsed = await req.json();
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return jsonResponse({ error: "invalid_json" }, 400);
    }
    body = parsed as Record<string, unknown>;
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }

  const grant = typeof body.recoveryGrant === "string" ? body.recoveryGrant.trim() : "";
  const installationId = body.installationId;
  const newDeviceCode = typeof body.newDeviceCode === "string" ? body.newDeviceCode.trim() : "";
  if (!/^[a-f0-9]{64}$/i.test(grant) || !isUuid(installationId)
      || !/^[a-f0-9]{64}$/i.test(newDeviceCode)) {
    return jsonResponse({ error: "invalid_recovery_request" }, 400);
  }

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const grantHash = await sha256Hex(grant);
  const newTokenHash = await sha256Hex(newDeviceCode);
  const { data, error } = await admin.rpc("complete_nexus3d_device_recovery", {
    p_grant_hash: grantHash,
    p_installation_id: installationId,
    p_new_token_hash: newTokenHash,
  });

  if (error || !Array.isArray(data) || !data[0]?.installation_id) {
    const reason = error?.message ?? "recovery_failed";
    const status = reason.includes("expired") ? 410
      : reason.includes("revoked") ? 403
      : reason.includes("invalid_or_used") ? 409 : 409;
    return jsonResponse({
      error: reason.includes("expired") ? "recovery_grant_expired"
        : reason.includes("revoked") ? "installation_revoked"
        : "recovery_grant_invalid_or_used",
    }, status);
  }

  if (String(data[0].installation_id).toLowerCase() !== String(installationId).toLowerCase()) {
    // The database grant is already consumed; never allow a mismatched device to reuse it.
    return jsonResponse({ error: "recovery_device_mismatch" }, 409);
  }

  if (data[0].device_status !== "active") {
    return jsonResponse({ error: "recovery_grant_expired" }, 410);
  }

  return jsonResponse({
    ok: true,
    installationId: data[0].installation_id,
    status: data[0].device_status,
    credentialRotated: true,
  });
});
