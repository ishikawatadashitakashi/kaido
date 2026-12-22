// Kaidō Fleet push: sends an alert or an emergency job to the company's managers via APNs.
// Called by the database (alerts / jobs insert trigger) with {alert_id} or {job_id},
// or by a signed-in user with {test: true} to send a test to their own phone.
// It looks everything up itself, so a caller can't make it send arbitrary text.
import { createClient } from "npm:@supabase/supabase-js@2";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const TOPIC = "com.taiki.kaido.fleet";
let cached = { jwt: "", at: 0 };

const b64url = (b: ArrayBuffer | Uint8Array | string) => {
  const bytes = typeof b === "string" ? new TextEncoder().encode(b) : new Uint8Array(b as ArrayBuffer);
  let s = ""; bytes.forEach((x) => (s += String.fromCharCode(x)));
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};

async function apnsJwt() {
  if (cached.jwt && Date.now() - cached.at < 40 * 60e3) return cached.jwt;
  const pem = Deno.env.get("APNS_KEY")!.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const head = b64url(JSON.stringify({ alg: "ES256", kid: Deno.env.get("APNS_KEY_ID") }));
  const claims = b64url(JSON.stringify({ iss: Deno.env.get("APNS_TEAM_ID"), iat: Math.floor(Date.now() / 1000) }));
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(`${head}.${claims}`));
  cached = { jwt: `${head}.${claims}.${b64url(sig)}`, at: Date.now() };
  return cached.jwt;
}

async function send(tokens: { token: string; env: string }[], title: string, body: string, data: Record<string, unknown>) {
  const jwt = await apnsJwt();
  const out: { token: string; status: number; reason?: string }[] = [];
  for (const t of tokens) {
    const host = t.env === "sandbox" ? "api.sandbox.push.apple.com" : "api.push.apple.com";
    const r = await fetch(`https://${host}/3/device/${t.token}`, {
      method: "POST",
      headers: { authorization: `bearer ${jwt}`, "apns-topic": TOPIC, "apns-push-type": "alert", "apns-priority": "10" },
      body: JSON.stringify({ aps: { alert: { title, body }, sound: "default" }, ...data }),
    });
    const reason = r.status === 200 ? undefined : (await r.json().catch(() => ({})))?.reason;
    out.push({ token: t.token.slice(0, 8), status: r.status, reason });
    if (r.status === 410 || reason === "BadDeviceToken" || reason === "Unregistered") await sb.from("push_tokens").delete().eq("token", t.token);
  }
  return out;
}

async function userTokens(ids: string[]) {
  if (!ids.length) return [];
  const { data } = await sb.from("push_tokens").select("token, env").in("user_id", ids);
  return data || [];
}

async function managerTokens(company: string) {
  const { data: ms } = await sb.from("members").select("user_id, role, active").eq("company_id", company).in("role", ["admin", "manager"]);
  const ids = (ms || []).filter((m) => m.active !== false).map((m) => m.user_id);
  if (!ids.length) return [];
  const { data } = await sb.from("push_tokens").select("token, env").in("user_id", ids);
  return data || [];
}

const fresh = (iso: string) => Date.now() - new Date(iso).getTime() < 10 * 60e3;
const json = (x: unknown, status = 200) => new Response(JSON.stringify(x), { status, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  const p = await req.json().catch(() => ({}));
  if (p.test) {
    const auth = req.headers.get("Authorization")?.replace(/^Bearer /, "");
    const { data: u } = auth ? await sb.auth.getUser(auth) : { data: null };
    if (!u?.user) return json({ error: "sign in" }, 401);
    const { data } = await sb.from("push_tokens").select("token, env").eq("user_id", u.user.id);
    if (!data?.length) return json({ error: "no phone registered" }, 404);
    return json({ sent: await send(data, "Kaidō Fleet", "通知のテストです。届いていれば設定は完了です。", { kind: "test" }) });
  }
  if (p.alert_id) {
    // Claim the alert first, so it is never sent twice.
    const { data: a } = await sb.from("alerts").update({ pushed_at: new Date().toISOString() }).eq("id", p.alert_id).is("pushed_at", null)
      .select("id, company_id, kind, title, body, created_at, driver_id").maybeSingle();
    if (!a || !fresh(a.created_at)) return json({ skipped: true });
    // Alcohol: the managers and the driver themself, never other workers.
    const extra = a.kind === "alcohol" && a.driver_id ? await userTokens([a.driver_id]) : [];
    const toks = [...await managerTokens(a.company_id), ...extra].filter((t, i, all) => all.findIndex((x) => x.token === t.token) === i);
    return json({ sent: await send(toks, a.title, a.body || "", { kind: a.kind, alert_id: a.id }) });
  }
  if (p.job_id) {
    const { data: j } = await sb.from("jobs").select("id, company_id, kind, title, created_at, location_id").eq("id", p.job_id).maybeSingle();
    if (!j || j.kind !== "emergency" || !fresh(j.created_at)) return json({ skipped: true });
    const { data: l } = await sb.from("locations").select("name").eq("id", j.location_id).maybeSingle();
    return json({ sent: await send(await managerTokens(j.company_id), `緊急修理：${l?.name ?? "現場"}`, `${j.title}・手配してください`, { kind: "emergency", job_id: j.id }) });
  }
  if (p.remind_id) {
    // Late check: only the driver gets this one; the managers hear later through an alert.
    const { data: r } = await sb.from("check_reminders").select("id, driver_id, kind, step, created_at").eq("id", p.remind_id).maybeSingle();
    if (!r || r.step !== "driver" || !fresh(r.created_at)) return json({ skipped: true });
    const body = r.kind === "pre" ? "運転前のアルコールチェックがまだです。今すぐ記録してください。" : "運転後のアルコールチェックがまだです。今すぐ記録してください。";
    return json({ sent: await send(await userTokens([r.driver_id]), "点呼のお知らせ", body, { kind: "remind", check: r.kind }) });
  }
  if (p.instruction_id) {
    const { data: i } = await sb.from("instructions").select("id, company_id, body, targets, created_by, created_name, created_at").eq("id", p.instruction_id).maybeSingle();
    if (!i || !fresh(i.created_at)) return json({ skipped: true });
    const { data: ms } = await sb.from("members").select("user_id, active").eq("company_id", i.company_id);
    const ids = (ms || []).filter((m) => m.active !== false && m.user_id !== i.created_by && (!i.targets || i.targets.includes(m.user_id))).map((m) => m.user_id);
    return json({ sent: await send(await userTokens(ids), `一斉指示（${i.created_name ?? "管理者"}）`, i.body, { kind: "instruction", instruction_id: i.id }) });
  }
  return json({ error: "nothing to send" }, 400);
});
