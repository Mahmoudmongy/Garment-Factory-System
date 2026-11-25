// admin-create-user — creates a Supabase Auth user AND its profile in one flow.
// The service-role key exists only in the Edge Function environment (injected by Supabase). Never in the browser.
// Login identity: username -> "<username>@factory.internal" (no real mailbox needed; signups must be disabled).
//
// أكواد الأخطاء هنا هي نفس المفاتيح اللي الواجهة بتحولها لرسائل عربية.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

// المتصفح بيبعت apikey وauthorization؛ لازم نسمح بالاتنين عشان طلب الفحص المسبق ما يفشلش.
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
};
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "E_METHOD_NOT_ALLOWED" }, 405);

  const url = Deno.env.get("SUPABASE_URL")!;
  const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const authHeader = req.headers.get("Authorization");
  if (!authHeader) return json({ error: "E_NO_SESSION" }, 401);

  // 1) caller identity + permission, evaluated by the DATABASE with the caller's JWT
  const asCaller = createClient(url, anon, { global: { headers: { Authorization: authHeader } } });
  const { data: perms, error: pe } = await asCaller.rpc("rpc_my_permissions");
  if (pe || !Array.isArray(perms) || !perms.includes("system.user.manage")) return json({ error: "E_PERM" }, 403);

  const { username, password, display_name, employee_id, roles, action, user_id, reason } = await req.json();

  /* حذف حساب دخول بعد فحص الصلاحية وتسجيل العملية في قاعدة البيانات. */
  if (action === "delete-user") {
    if (typeof reason !== "string" || !reason.trim()) return json({ error: "E_REASON_REQUIRED" }, 400);

    const admin = createClient(url, service, { auth: { persistSession: false } });
    let targetId = typeof user_id === "string" ? user_id : "";
    if (!targetId && typeof username === "string" && username.trim()) {
      // Root-only hidden-account deletion: resolve the identifier server-side;
      // never return the hidden profile to the browser.
      const { data: target, error: lookupError } = await admin
        .from("profiles").select("id").eq("username", username.trim().toLowerCase()).maybeSingle();
      if (lookupError || !target) return json({ error: "E_NOT_FOUND" }, 404);
      targetId = target.id;
    }
    if (!targetId) return json({ error: "E_USER_REQUIRED" }, 400);

    const { data: prepared, error: prepareError } = await asCaller.rpc("rpc_prepare_user_deletion", {
      p_profile: targetId, p_reason: reason.trim(),
    });
    if (prepareError || !prepared) {
      const details = String(prepareError?.details ?? "");
      const message = String(prepareError?.message ?? "");
      const code = details.match(/E_[A-Z_]+/)?.[0] ?? message.match(/E_[A-Z_]+/)?.[0] ?? "E_FORBIDDEN";
      return json({ error: code }, 403);
    }

    const { error: deleteError } = await admin.auth.admin.deleteUser(targetId);
    if (deleteError) {
      console.error("admin-create-user delete-user failed", deleteError.message);
      const message = String(deleteError.message ?? "");
      const code = /foreign key|still referenced|constraint/i.test(message)
        ? "E_USER_DELETE_REFERENCED"
        : /not found|does not exist/i.test(message)
          ? "E_NOT_FOUND"
          : "E_USER_DELETE_FAILED";
      return json({ error: code }, 400);
    }
    return json({ id: targetId, deleted: true });
  }

  /* تغيير كلمة سر مستخدم موجود. نفس صلاحية الإدارة، ونفس الدالة، عشان مايبقاش
     فيه دالة تانية محتاجة نشر ونقطة فشل زيادة. */
  if (action === "set-password") {
    if (typeof user_id !== "string" || !user_id) return json({ error: "E_USER_REQUIRED" }, 400);
    if (typeof password !== "string" || password.length < 8) return json({ error: "E_PASSWORD_SHORT" }, 400);

    // Resolve the target through the caller's RLS-scoped profile view. Managers
    // cannot see Super Admin profiles, so they cannot reset a root password by
    // guessing or supplying its Auth UUID. Super Admin can still administer
    // ordinary accounts, but the UI keeps the root identity read-only.
    const { data: targetProfile, error: targetError } = await asCaller
      .from("profiles")
      .select("id")
      .eq("id", user_id)
      .maybeSingle();
    if (targetError || !targetProfile) return json({ error: "E_USER_NOT_FOUND_OR_FORBIDDEN" }, 403);

    const admin = createClient(url, service, { auth: { persistSession: false } });
    const { error: ue } = await admin.auth.admin.updateUserById(user_id, { password });
    if (ue) return json({ error: "E_PASSWORD_UPDATE_FAILED" }, 400);
    return json({ id: user_id, updated: true });
  }

  if (typeof username !== "string" || !/^[a-z]{3,30}$/.test(username)) {
    return json({ error: "E_USERNAME_INVALID" }, 400);
  }
  if (typeof password !== "string" || password.length < 8) {
    return json({ error: "E_PASSWORD_SHORT" }, 400);
  }

  // 2) create the auth user with the service role
  const admin = createClient(url, service, { auth: { persistSession: false } });
  const { data: created, error: ce } = await admin.auth.admin.createUser({
    email: `${username}@factory.internal`, password, email_confirm: true,
  });
  if (ce || !created.user) {
    /* Supabase بيرجع تكرار البريد في رسالة نصية، فبنحدد الكود من نص الرسالة. */
    const msg = String(ce?.message ?? "");
    const code = /already|exists|registered/i.test(msg) ? "E_USERNAME_TAKEN" : "E_USER_CREATE_FAILED";
    return json({ error: code }, 400);
  }

  // 3) create the profile with the CALLER's JWT (permission + audit happen in the DB)
  const { error: re } = await asCaller.rpc("rpc_create_profile", {
    p_user: created.user.id, p_username: username, p_display: display_name ?? username,
    p_employee: employee_id ?? null, p_roles: roles ?? [],
  });
  if (re) {                                   // compensate: do not leave an orphan auth user
    await admin.auth.admin.deleteUser(created.user.id);
    /* لو الـ RPC ما رجّعش كود E_* معروف، بنعرض رسالة عامة بدل تفاصيل داخلية. */
    const code = /^E_[A-Z_]+/.test(String(re.message)) ? String(re.message).split(/[\s|]/)[0] : "E_USER_CREATE_FAILED";
    return json({ error: code }, 400);
  }
  return json({ id: created.user.id, username });
});
