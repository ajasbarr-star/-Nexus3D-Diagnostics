import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { corsHeaders, jsonResponse, sha256Hex, isUuid, readJsonObject } from "../_shared/http.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return jsonResponse({ error: "method_not_allowed" }, 405);

  const authHeader = req.headers.get("Authorization");
  if (!authHeader?.startsWith("Bearer ")) return jsonResponse({ error: "unauthorized" }, 401);

  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const workspaceId = Deno.env.get("NEXUS3D_AUTO_ENROLL_WORKSPACE_ID");
  if (!url || !anonKey || !serviceKey || !workspaceId || !isUuid(workspaceId)) {
    return jsonResponse({ error: "server_not_configured" }, 503);
  }

  const parsedBody = await readJsonObject(req, 16_384);
  if (!parsedBody.ok) return jsonResponse({ error: parsedBody.error }, parsedBody.status);
  const body = parsedBody.value;

  const installationId = body.installationId;
  if (!isUuid(installationId)) return jsonResponse({ error: "invalid_installation_id" }, 400);

  const userClient = createClient(url, anonKey, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false },
  });
  const { data: userData, error: userError } = await userClient.auth.getUser();
  if (userError || !userData.user) return jsonResponse({ error: "unauthorized" }, 401);

  const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
  const { data: ownerAdmin, error: ownerAdminError } = await admin
    .from("nexus3d_admin_accounts")
    .select("id,role,status")
    .eq("auth_user_id", userData.user.id)
    .maybeSingle();

  if (ownerAdminError) {
    console.error("enrollment_challenge_admin_lookup_failed", ownerAdminError);
    return jsonResponse({ error: "admin_authorization_unavailable" }, 500);
  }
  if (!ownerAdmin || ownerAdmin.role !== "owner_admin" || ownerAdmin.status !== "active") {
    return jsonResponse({ error: "owner_admin_required" }, 403);
  }

  const challengeBytes = crypto.getRandomValues(new Uint8Array(24));
  const challenge = Array.from(challengeBytes)
    .map((value) => value.toString(16).padStart(2, "0"))
    .join("");
  const challengeHash = await sha256Hex(challenge);

  const { data: expiresAt, error: issueError } = await admin.rpc(
    "issue_nexus3d_auto_enrollment_challenge_atomically",
    {
      p_workspace_id: workspaceId,
      p_installation_id: installationId,
      p_created_by_admin_id: ownerAdmin.id,
      p_code_hash: challengeHash,
    },
  );

  if (issueError || typeof expiresAt !== "string") {
    const message = issueError?.message ?? "";
    if (message.includes("rate_limited")) {
      return jsonResponse({ error: "enrollment_challenge_rate_limited" }, 429);
    }
    if (message.includes("owner_admin_required")) {
      return jsonResponse({ error: "owner_admin_required" }, 403);
    }
    if (message.includes("enrollment_workspace_not_found")) {
      return jsonResponse({ error: "enrollment_workspace_not_found" }, 503);
    }
    console.error("enrollment_challenge_issue_failed", issueError);
    return jsonResponse({ error: "enrollment_challenge_issue_failed" }, 500);
  }

  return jsonResponse({
    installationId,
    challenge,
    expiresAt,
    expiresInSeconds: 600,
    singleUse: true,
  }, 201);
});
