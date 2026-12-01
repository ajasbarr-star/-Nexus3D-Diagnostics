import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { corsHeaders, jsonResponse, sha256Hex, readJsonObject } from "../_shared/http.ts";

function constantTimeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let difference = 0;
  for (let index = 0; index < a.length; index++) {
    difference |= a.charCodeAt(index) ^ b.charCodeAt(index);
  }
  return difference === 0;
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
  const { data: userData, error: userError } = await userClient.auth.getUser();
  const user = userData.user;
  if (userError || !user || !user.email) return jsonResponse({ error: "unauthorized" }, 401);

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const { data: account, error: lookupError } = await admin
    .from("nexus3d_admin_accounts")
    .select("id,email,role,status,created_at")
    .eq("auth_user_id", user.id)
    .maybeSingle();

  if (lookupError) {
    console.error("owner_admin_status_lookup_failed", lookupError);
    return jsonResponse({ error: "admin_status_unavailable" }, 500);
  }

  const parsedBody = await readJsonObject(req, 16_384);
  if (!parsedBody.ok) return jsonResponse({ error: parsedBody.error }, parsedBody.status);
  const body = parsedBody.value;

  const ownerEmail = (Deno.env.get("NEXUS3D_OWNER_ADMIN_EMAIL") ?? "").trim().toLowerCase();
  const confirmed = Boolean(user.email_confirmed_at);
  const eligible = Boolean(ownerEmail) && confirmed &&
    user.email.trim().toLowerCase() === ownerEmail;
  const consentVersion = "2026-11-27-v1";

  const { data: consent, error: consentLookupError } = await admin
    .from("nexus3d_admin_consents")
    .select("consent_version,accepted_at")
    .eq("auth_user_id", user.id)
    .maybeSingle();

  if (consentLookupError) {
    console.error("owner_admin_consent_lookup_failed", consentLookupError);
    return jsonResponse({ error: "admin_consent_status_unavailable" }, 500);
  }
  const consentAccepted = Boolean(consent?.accepted_at) &&
    consent?.consent_version === consentVersion;

  const action = body.action === "bootstrap" || body.action === "consent"
    ? body.action
    : "status";

  if (action === "status") {
    return jsonResponse({
      registered: Boolean(account),
      adminId: account?.id ?? null,
      role: account?.role ?? null,
      status: account?.status ?? null,
      eligible,
      emailVerified: confirmed,
      consentAccepted,
    });
  }

  if (action === "consent") {
    if (!confirmed) return jsonResponse({ error: "email_not_verified" }, 403);
    if (!eligible) return jsonResponse({ error: "owner_email_not_authorized" }, 403);
    if (body.accepted !== true) return jsonResponse({ error: "consent_not_accepted" }, 400);

    const { error: consentError } = await admin
      .from("nexus3d_admin_consents")
      .upsert({
        auth_user_id: user.id,
        email: user.email,
        consent_version: consentVersion,
        accepted_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
      }, { onConflict: "auth_user_id" });

    if (consentError) {
      console.error("owner_admin_consent_write_failed", consentError);
      return jsonResponse({ error: "admin_consent_save_failed" }, 500);
    }

    return jsonResponse({
      registered: Boolean(account),
      adminId: account?.id ?? null,
      role: account?.role ?? null,
      status: account?.status ?? null,
      eligible,
      emailVerified: confirmed,
      consentAccepted: true,
    });
  }

  if (account) {
    return jsonResponse({
      registered: true,
      adminId: account.id,
      role: account.role,
      status: account.status,
    });
  }

  const setupCodeHash = (Deno.env.get("NEXUS3D_ADMIN_SETUP_CODE_SHA256") ?? "").trim().toLowerCase();
  if (!ownerEmail || !/^[a-f0-9]{64}$/.test(setupCodeHash)) {
    return jsonResponse({ error: "admin_registration_not_configured" }, 503);
  }

  if (!user.email_confirmed_at) return jsonResponse({ error: "email_not_verified" }, 403);
  if (!consentAccepted) return jsonResponse({ error: "admin_consent_required" }, 403);
  if (user.email.trim().toLowerCase() !== ownerEmail) {
    return jsonResponse({ error: "owner_email_not_authorized" }, 403);
  }

  const setupCode = typeof body.setupCode === "string" ? body.setupCode.trim() : "";
  if (!setupCode) {
    return jsonResponse({ error: "setup_code_required" }, 400);
  }

  // Rate-limit every non-empty setup-code submission, including malformed
  // lengths, after identity, email, and consent checks. The bucket is keyed
  // by the verified Supabase Auth user.
  const { data: setupAttemptAllowed, error: setupAttemptError } = await admin.rpc(
    "consume_nexus3d_owner_admin_setup_attempt",
    {
      p_auth_user_id: user.id,
      p_max_attempts: 5,
      p_window_seconds: 900,
    },
  );
  if (setupAttemptError) {
    console.error("owner_admin_setup_rate_limit_failed", setupAttemptError);
    return jsonResponse({ error: "admin_registration_temporarily_unavailable" }, 503);
  }
  if (setupAttemptAllowed !== true) {
    return jsonResponse({ error: "setup_rate_limited" }, 429);
  }

  if (setupCode.length < 20 || setupCode.length > 256) {
    const { error: malformedAuditError } = await admin.rpc("record_nexus3d_owner_admin_security_event", {
      p_auth_user_id: user.id,
      p_event_type: "owner_admin_setup_code_rejected",
    });
    if (malformedAuditError) {
      console.error("owner_admin_setup_malformed_audit_failed", malformedAuditError);
      return jsonResponse({ error: "security_audit_unavailable" }, 503);
    }
    return jsonResponse({ error: "invalid_setup_code" }, 403);
  }

  const submittedHash = await sha256Hex(setupCode);
  if (!constantTimeEqual(submittedHash, setupCodeHash)) {
    const { error: auditError } = await admin.rpc("record_nexus3d_owner_admin_security_event", {
      p_auth_user_id: user.id,
      p_event_type: "owner_admin_setup_code_rejected",
    });
    if (auditError) {
      console.error("owner_admin_setup_rejection_audit_failed", auditError);
      return jsonResponse({ error: "security_audit_unavailable" }, 503);
    }
    return jsonResponse({ error: "invalid_setup_code" }, 403);
  }

  const { error: acceptedAuditError } = await admin.rpc("record_nexus3d_owner_admin_security_event", {
    p_auth_user_id: user.id,
    p_event_type: "owner_admin_setup_code_accepted",
  });
  if (acceptedAuditError) {
    console.error("owner_admin_setup_acceptance_audit_failed", acceptedAuditError);
    return jsonResponse({ error: "security_audit_unavailable" }, 503);
  }

  const { data: claimed, error: claimError } = await admin.rpc("claim_nexus3d_owner_admin", {
    p_auth_user_id: user.id,
    p_email: user.email,
  });

  if (claimError) {
    const code = claimError.message?.includes("owner_admin_already_claimed")
      ? "owner_admin_already_claimed"
      : claimError.message?.includes("owner_admin_email_not_verified")
        ? "email_not_verified"
        : "owner_admin_registration_failed";
    if (code === "owner_admin_already_claimed") {
      const { error: conflictAuditError } = await admin.rpc("record_nexus3d_owner_admin_security_event", {
        p_auth_user_id: user.id,
        p_event_type: "owner_admin_setup_claim_conflict",
      });
      if (conflictAuditError) console.error("owner_admin_claim_conflict_audit_failed", conflictAuditError);
    }
    return jsonResponse({ error: code }, code === "owner_admin_already_claimed" ? 409 : 403);
  }

  const result = Array.isArray(claimed) ? claimed[0] : claimed;
  if (!result?.admin_id) return jsonResponse({ error: "owner_admin_registration_failed" }, 500);

  return jsonResponse({
    registered: true,
    adminId: result.admin_id,
    role: "owner_admin",
    status: result.admin_status,
  });
});
