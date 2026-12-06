// ميزان — تفعيل النسخة المكتبية بالخدمة الذاتية.
// العميل بيسجّل دخول بحساب شركته على الويب، والدالة بترجّع ترخيص موقّع مربوط بالشركة
// (مش بالجهاز) وبينتهي في نفس تاريخ اشتراك الشركة. تاريخ فاضي = مدى الحياة.
// المفتاح الخاص سيكرت هنا بس؛ ما بيوصلش للمتصفح ولا للتطبيق المكتبي.

const PRIV_PEM = Deno.env.get("MIZAN_LICENCE_KEY") || "";
const SB_URL = Deno.env.get("SUPABASE_URL") || "";
const SVC = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: any, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });
}

function canon(o: any): string {
  if (Array.isArray(o)) return "[" + o.map(canon).join(",") + "]";
  if (o && typeof o === "object") {
    return "{" + Object.keys(o).sort().map((k) => JSON.stringify(k) + ":" + canon(o[k])).join(",") + "}";
  }
  return JSON.stringify(o === undefined ? null : o);
}

function b64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function bytesToB64(bytes: ArrayBuffer): string {
  let s = "";
  const v = new Uint8Array(bytes);
  for (let i = 0; i < v.length; i++) s += String.fromCharCode(v[i]);
  return btoa(s);
}

async function signLicence(payload: any) {
  const pemBody = PRIV_PEM.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const key = await crypto.subtle.importKey("pkcs8", b64ToBytes(pemBody), { name: "Ed25519" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("Ed25519", key, new TextEncoder().encode(canon(payload)));
  return bytesToB64(sig);
}

function today() {
  const d = new Date();
  return d.getUTCFullYear() + "-" + String(d.getUTCMonth() + 1).padStart(2, "0") + "-" + String(d.getUTCDate()).padStart(2, "0");
}

async function rest(path: string) {
  const r = await fetch(SB_URL + "/rest/v1/" + path, {
    headers: { apikey: SVC, Authorization: "Bearer " + SVC, Accept: "application/json" },
  });
  if (!r.ok) return null;
  const rows = await r.json();
  return Array.isArray(rows) ? rows[0] || null : rows;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ ok: false, error: "method" }, 405);
  if (!SB_URL || !SVC) return json({ ok: false, error: "not_configured" }, 500);

  const auth = req.headers.get("Authorization") || "";
  const jwt = auth.replace(/^Bearer\s+/i, "");
  if (!jwt) return json({ ok: false, error: "no_auth" }, 401);

  let sub = "";
  try {
    const parts = jwt.split(".");
    if (parts.length < 2) throw new Error("bad jwt");
    const claims = JSON.parse(new TextDecoder().decode(b64ToBytes(parts[1].replace(/-/g, "+").replace(/_/g, "/"))));
    sub = String(claims.sub || "");
    const exp = Number(claims.exp || 0);
    if (exp && Date.now() / 1000 > exp) return json({ ok: false, error: "expired_session" }, 401);
  } catch (_e) {
    return json({ ok: false, error: "bad_auth" }, 401);
  }
  if (!sub) return json({ ok: false, error: "bad_auth" }, 401);

  const prof = await rest("profiles?select=id,org_id,is_active,blocked,full_name,login_name&id=eq." + encodeURIComponent(sub));
  if (!prof || !prof.org_id) return json({ ok: false, error: "no_company" }, 403);
  if (prof.is_active === false || prof.blocked === true) return json({ ok: false, error: "account_inactive" }, 403);

  const org = await rest("organizations?select=id,name,plan_end,plan_status,max_members&id=eq." + encodeURIComponent(prof.org_id));
  if (!org) return json({ ok: false, error: "no_company" }, 403);
  if (org.plan_status === "expired") return json({ ok: false, error: "company_expired", company: org.name }, 403);
  const end = String(org.plan_end || "");
  if (end) {
    const t = today();
    if (end < t) return json({ ok: false, error: "company_expired", company: org.name, end: end }, 403);
  }

  const lifetime = !end;
  const payload = {
    v: 1,
    lic: "LIC-" + String(org.id).replace(/-/g, "").slice(0, 10).toUpperCase(),
    product: "mizan",
    company: String(org.name || ""),
    seats: Number(org.max_members) || 1,
    start: today(),
    end: lifetime ? "" : end,
    device: "any",
    lifetime: lifetime,
    owner: String(prof.login_name || ""),
    ownerName: String(prof.full_name || ""),
    ownerFeatures: {},
    pw: { salt: "", hash: "", iter: 0, alg: "none" },
    issuedAt: new Date().toISOString(),
    note: "self-service activation",
  };

  /* المفتاح آخر خطوة: كل اللي قبله (الهوية، الشركة، الاشتراك) بيتنفّذ ويتجرّب من غير سيكرت. */
  if (!PRIV_PEM) return json({ ok: false, error: "no_key", wouldIssue: payload }, 500);
  const sig = await signLicence(payload);
  return json({ ok: true, payload: payload, sig: sig, text: JSON.stringify({ payload: payload, sig: sig }, null, 2) });
});
