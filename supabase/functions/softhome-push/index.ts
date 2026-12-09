import { createClient } from "npm:@supabase/supabase-js@2.119.0";
import { configuredHttpsOrigins, isAllowedOrigin } from "../_shared/cors.ts";

const url = Deno.env.get("SUPABASE_URL")!;
const publishableKeys = JSON.parse(Deno.env.get("SUPABASE_PUBLISHABLE_KEYS") || "{}");
const publicKey = Deno.env.get("SUPABASE_ANON_KEY") ||
  (Object.values(publishableKeys).find(
    (value) => typeof value === "string" && value.startsWith("sb_publishable_"),
  ) as string) || "";
const secrets = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") || "{}");
const secretKey =
  (Object.values(secrets).find(
    (value) => typeof value === "string" && value.startsWith("sb_secret_"),
  ) as string) || Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const admin = createClient(url, secretKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});
const serviceAccountJson = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON") || "";
let cachedAccessToken = "";
let cachedAccessTokenExpiresAt = 0;
const configuredOrigins = configuredHttpsOrigins(Deno.env.get("ALLOWED_ORIGINS") || "");

function base64url(bytes: Uint8Array) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

function pemBytes(pem: string) {
  const body = pem.replace(/-----[^-]+-----/g, "").replace(/\s/g, "");
  return Uint8Array.from(atob(body), (character) => character.charCodeAt(0));
}

async function googleAccessToken(account: {
  client_email: string;
  private_key: string;
}) {
  if (cachedAccessToken && Date.now() < cachedAccessTokenExpiresAt - 60_000)
    return cachedAccessToken;
  const now = Math.floor(Date.now() / 1000);
  const header = base64url(new TextEncoder().encode(JSON.stringify({ alg: "RS256", typ: "JWT" })));
  const claims = base64url(new TextEncoder().encode(JSON.stringify({
    iss: account.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  })));
  const unsigned = `${header}.${claims}`;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemBytes(account.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = new Uint8Array(await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned),
  ));
  const assertion = `${unsigned}.${base64url(signature)}`;
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  const result = await response.json();
  if (!response.ok || !result.access_token)
    throw new Error("Firebase authorization failed");
  cachedAccessToken = result.access_token;
  cachedAccessTokenExpiresAt = Date.now() + Number(result.expires_in || 3600) * 1000;
  return cachedAccessToken;
}

Deno.serve(async (request: Request) => {
  const origin = request.headers.get("Origin") || "";
  const allowed = isAllowedOrigin(origin, configuredOrigins, true);
  const headers: Record<string, string> = {
    "Cache-Control": "no-store",
    "Content-Type": "application/json",
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    Vary: "Origin",
  };
  if (origin && allowed) headers["Access-Control-Allow-Origin"] = origin;
  const json = (payload: unknown, status = 200) =>
    new Response(JSON.stringify(payload), { status, headers });
  if (request.method === "OPTIONS")
    return new Response(null, { status: allowed ? 204 : 403, headers });
  if (origin && !allowed)
    return json({ message: "Bu kaynaktan erişim desteklenmiyor." }, 403);
  if (request.method !== "POST") return json({ message: "İşlem desteklenmiyor." }, 405);

  try {
    if (!serviceAccountJson) throw Object.assign(new Error("Push is not configured"), { status: 503 });
    const authorization = request.headers.get("Authorization") || "";
    if (!authorization.startsWith("Bearer ")) throw Object.assign(new Error("Giriş yapman gerekiyor."), { status: 401 });
    const user = createClient(url, publicKey, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const authResult = await user.auth.getUser(authorization.slice(7));
    if (authResult.error || !authResult.data.user?.email_confirmed_at)
      throw Object.assign(new Error("Oturum doğrulanamadı."), { status: 401 });
    const { expenseId } = await request.json();
    if (!Number.isSafeInteger(expenseId) || expenseId <= 0)
      throw Object.assign(new Error("Harcama bilgisi geçersiz."), { status: 400 });

    const { data: workspace, error: workspaceError } = await user.rpc("softhome_workspace");
    if (workspaceError) throw Object.assign(new Error("Ev bilgileri okunamadı."), { status: 403 });
    const actorId = workspace?.me?.id;
    const expense = (workspace?.expenses || []).find((item: { id: number; createdBy?: number }) =>
      item.id === expenseId && item.createdBy === actorId,
    );
    if (!expense) throw Object.assign(new Error("Bu harcama için bildirim gönderilemiyor."), { status: 403 });

    const memberIds = (workspace?.members || [])
      .map((member: { id: number }) => member.id)
      .filter((id: number) => id !== actorId);
    if (!memberIds.length) return json({ sent: 0 });
    const { data: members, error: membersError } = await admin
      .from("Users")
      .select("AuthUserId")
      .in("Id", memberIds)
      .not("AuthUserId", "is", null);
    if (membersError) throw new Error("Household members could not be loaded");
    const authIds = (members || []).map((member) => member.AuthUserId).filter(Boolean);
    if (!authIds.length) return json({ sent: 0 });
    const { data: devices, error: tokenError } = await admin.rpc(
      "softhome_push_tokens", { user_ids: authIds },
    );
    if (tokenError) throw new Error("Push registrations could not be loaded");
    if (!devices?.length) return json({ sent: 0 });

    const claim = await user.rpc("softhome_claim_expense_push", {
      expense_id: expenseId,
    });
    if (claim.error) throw new Error("Push delivery could not be claimed");
    if (claim.data === "duplicate") return json({ sent: 0, duplicate: true });
    if (claim.data === "rate_limited")
      return new Response(JSON.stringify({ message: "Çok sık bildirim isteği gönderildi. Bir dakika sonra tekrar dene." }), {
        status: 429,
        headers: { ...headers, "Retry-After": "60" },
      });
    if (claim.data !== "claimed") throw new Error("Push delivery claim was invalid");

    const account = JSON.parse(serviceAccountJson);
    const accessToken = await googleAccessToken(account);
    const body = `${workspace.me.name} yeni ortak harcama ekledi: ${expense.name} · ${new Intl.NumberFormat("tr-TR", {
      style: "currency", currency: "TRY", maximumFractionDigits: 2,
    }).format(expense.cents / 100)}`;
    let sent = 0;
    const invalidTokens: string[] = [];
    for (const device of devices) {
      const response = await fetch(
        `https://fcm.googleapis.com/v1/projects/${encodeURIComponent(account.project_id)}/messages:send`,
        {
          method: "POST",
          headers: { Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json" },
          body: JSON.stringify({ message: {
            token: device.token,
            notification: { title: "HomeLedger · Yeni harcama", body },
            data: { type: "expense", expenseId: String(expenseId) },
            android: { priority: "HIGH", notification: { channel_id: "household_expenses", sound: "default" } },
          } }),
        },
      );
      if (response.ok) sent++;
      else {
        const details = await response.text();
        if (/UNREGISTERED|registration-token-not-registered/.test(details)) invalidTokens.push(device.token);
        else console.error("FCM delivery failed", { status: response.status });
      }
    }
    if (invalidTokens.length)
      await admin.rpc("softhome_delete_push_tokens", { device_tokens: invalidTokens });
    const completion = await admin.rpc("softhome_finish_expense_push", {
      expense_id: expenseId,
      delivered: sent > 0,
    });
    if (completion.error) console.error("Push delivery state could not be saved");
    return json({ sent });
  } catch (error) {
    const status = (error as { status?: number }).status || 500;
    if (status >= 500) console.error("Expense push failed", { status });
    return json({ message: status === 503
      ? "Bildirim servisi henüz yapılandırılmadı."
      : status === 401 ? "Oturumun sona ermiş. Tekrar giriş yap."
      : status === 403 ? "Bildirim yetkisi doğrulanamadı."
      : "Bildirim şu anda gönderilemedi." }, status);
  }
});
