import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { corsHeaders, isUuid, jsonResponse, sha256Hex } from "../_shared/http.ts";

function randomHex(bytes = 32): string {
  const value = crypto.getRandomValues(new Uint8Array(bytes));
  return Array.from(value).map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);

  const authHeader = req.headers.get("Authorization");
  if (!authHeader?.startsWith("Bearer ")) return jsonResponse({ error: "unauthorized" }, 401);

  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anonKey || !serviceKey) return jsonResponse({ error: "server_not_configured" }, 503);

  const userClient = createClient(url, anonKey, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false },
  });
  const { data: auth, error: authError } = await userClient.auth.getUser();
  const user = auth.user;
  if (authError || !user || !user.email_confirmed_at) {
    return jsonResponse({ error: "verified_account_required" }, 401);
  }
  const configuredOwnerEmail = (Deno.env.get("NEXUS3D_OWNER_ADMIN_EMAIL") ?? "").trim().toLowerCase();
  if (!configuredOwnerEmail || (user.email ?? "").trim().toLowerCase() !== configuredOwnerEmail) {
    return jsonResponse({ error: "configured_owner_admin_required" }, 403);
  }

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

  const installationId = body.installationId;
  if (!isUuid(installationId)) return jsonResponse({ error: "invalid_device_id" }, 400);

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const { data: owner, error: ownerError } = await admin
    .from("nexus3d_admin_accounts")
    .select("id,role,status")
    .eq("auth_user_id", user.id)
    .maybeSingle();
  if (ownerError) {
    console.error("recovery_owner_lookup_failed", ownerError);
    return jsonResponse({ error: "recovery_authorization_unavailable" }, 500);
  }
  if (!owner || owner.role !== "owner_admin" || owner.status !== "active") {
    return jsonResponse({ error: "active_owner_admin_required" }, 403);
  }

  const { data: consent, error: consentError } = await admin
    .from("nexus3d_admin_consents")
    .select("consent_version,accepted_at")
    .eq("auth_user_id", user.id)
    .maybeSingle();
  if (consentError) {
    console.error("recovery_consent_lookup_failed", consentError);
    return jsonResponse({ error: "recovery_authorization_unavailable" }, 500);
  }
  if (!consent?.accepted_at || consent.consent_version !== "2026-11-27-v1") {
    return jsonResponse({ error: "owner_admin_consent_required" }, 403);
  }

  const grant = randomHex();
  const grantHash = await sha256Hex(grant);
  const { data, error } = await admin.rpc("issue_nexus3d_device_recovery", {
    p_installation_id: installationId,
    p_issued_by: user.id,
    p_grant_hash: grantHash,
  });
  if (error || !Array.isArray(data) || !data[0]?.challenge_id) {
    const reason = error?.message ?? "recovery_grant_issue_failed";
    const status = reason.includes("device_not_found") ? 404
      : reason.includes("revoked") ? 403 : 409;
    return jsonResponse({ error: reason.includes("device_archived_requires_owner_admin_restore")
      ? "device_archived_requires_owner_admin_restore"
      : status === 404 ? "device_not_found"
      : reason.includes("device_credential_revoked") ? "device_credential_revoked"
      : status === 403 ? "installation_revoked" : "recovery_grant_issue_failed" }, status);
  }

  // The plaintext grant is returned once. Only its SHA-256 hash is stored server-side.
  return jsonResponse({
    installationId,
    recoveryGrant: grant,
    expiresAt: data[0].expires_at,
    expiresInSeconds: 300,
  }, 201);
});
