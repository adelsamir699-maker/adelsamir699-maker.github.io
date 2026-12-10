// ميزان — إصدار تراخيص النسخة المكتبية من الويب.
//
// القاعدة الأمنية: المفتاح الخاص للتوقيع **ما بيوصلش للمتصفح أبدًا**. بيبقى سيكرت على
// Supabase (اسمه MIZAN_LICENCE_KEY)، والتوقيع بيحصل هنا جوّه الدالة بس.
//
// اللي بيتبعت من المتصفح: الشركة، المنتج، عدد الأجهزة، البداية، النهاية (فاضية = مدى الحياة)،
// رمز الجهاز، اسم المالك، الباسورد اللي هيتحط للترخيص. اللي بيرجع: نص الترخيص {payload, sig}.
//
// التوقيع لازم يطابق اللي برنامج سطح المكتب بيتحقق منه (license-core.js):
//   canon(payload) = JSON بمفاتيح مرتبة، ثم Ed25519، ثم base64.
// أي اختلاف في الترتيب أو الترميز = «bad_signature» عند العميل.

/* المالك ثابت بالـuid — مفيش سيكرت تاني غير مفتاح التوقيع. */
const OWNER_UID = "153f6644-6703-4e3d-b3bf-9790cf07fa24";
const PRIV_PEM = Deno.env.get("MIZAN_LICENCE_KEY") || "";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json" },
  });
}

/* نفس دالة canon في license-core.js بالحرف — أي تغيير هنا يكسر التحقق عند العميل. */
function canon(o: unknown): string {
  if (Array.isArray(o)) return "[" + o.map(canon).join(",") + "]";
  if (o && typeof o === "object") {
    const obj = o as Record<string, unknown>;
    return "{" + Object.keys(obj).sort().map((k) => JSON.stringify(k) + ":" + canon(obj[k])).join(",") + "}";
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
  const view = new Uint8Array(bytes);
  for (let i = 0; i < view.length; i++) s += String.fromCharCode(view[i]);
  return btoa(s);
}

/* نفس PBKDF2 اللي في panel-main.js: 150000 دورة SHA-256، 32 بايت. */
async function pbkdf(password: string) {
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const base = await crypto.subtle.importKey("raw", new TextEncoder().encode(String(password)), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits({ name: "PBKDF2", salt, iterations: 150000, hash: "SHA-256" }, base, 256);
  return { salt: bytesToB64(salt.buffer), hash: bytesToB64(bits), iter: 150000, alg: "PBKDF2-SHA256" };
}

async function signLicence(payload: Record<string, unknown>) {
  const pemBody = PRIV_PEM.replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  const key = await crypto.subtle.importKey("pkcs8", b64ToBytes(pemBody), { name: "Ed25519" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("Ed25519", key, new TextEncoder().encode(canon(payload)));
  return bytesToB64(sig);
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ ok: false, error: "method" }, 405);
  if (!PRIV_PEM) return json({ ok: false, error: "no_key" }, 500);

  /* 1) مين اللي بيسأل؟ لازم يكون حساب المالك نفسه — مش صاحب شركة ولا حساب تجربة. */
  const auth = req.headers.get("Authorization") || "";
  const jwt = auth.replace(/^Bearer\s+/i, "");
  if (!jwt) return json({ ok: false, error: "no_auth" }, 401);
  let sub = "";
  try {
    const parts = jwt.split(".");
    if (parts.length < 2) throw new Error("bad jwt");
    const claims = JSON.parse(new TextDecoder().decode(b64ToBytes(parts[1].replace(/-/g, "+").replace(/_/g, "/"))));
    sub = String(claims.sub || "").trim().toLowerCase();
    const exp = Number(claims.exp || 0);
    if (exp && Date.now() / 1000 > exp) return json({ ok: false, error: "expired" }, 401);
  } catch (_e) {
    return json({ ok: false, error: "bad_auth" }, 401);
  }
  if (!sub || sub !== OWNER_UID) return json({ ok: false, error: "not_owner" }, 403);

  /* 2) المدخلات */
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch (_e) { return json({ ok: false, error: "bad_body" }, 400); }
  const company = String(body.company || "").trim();
  const device = String(body.device || "").trim();
  const lifetime = !!body.lifetime;
  const start = String(body.start || "").trim();
  const end = lifetime ? "" : String(body.end || "").trim();
  const product = body.product === "pharma" ? "pharma" : "mizan";
  const password = String(body.password || "");
  if (!company) return json({ ok: false, error: "no_company" }, 400);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(start)) return json({ ok: false, error: "bad_start" }, 400);
  if (!lifetime && !/^\d{4}-\d{2}-\d{2}$/.test(end)) return json({ ok: false, error: "bad_end" }, 400);
  if (password.length < 6) return json({ ok: false, error: "weak_password" }, 400);
  /* الترخيص الدائم لازم رمز جهاز حقيقي — نفس شرط panel-main.js بالحرف. */
  if (lifetime && (!device || device === "any")) return json({ ok: false, error: "device_required_for_lifetime" }, 400);
  if (device && device !== "any" && !/^DEV-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}$/i.test(device)) {
    return json({ ok: false, error: "bad_device" }, 400);
  }

  /* 3) بناء الحمولة بنفس ترتيب/أسماء panel-main.js issue() */
  const lic = "LIC-" + start.replace(/-/g, "") + "-" + crypto.getRandomValues(new Uint8Array(1))[0].toString(16).padStart(2, "0").toUpperCase();
  const payload = {
    v: 1,
    lic,
    product,
    company,
    seats: Number(body.seats) || 1,
    start,
    end,
    device: device && device !== "any" ? device : "any",
    lifetime,
    owner: String(body.owner || "owner"),
    ownerName: String(body.ownerName || body.owner || "owner"),
    ownerFeatures: {},
    pw: await pbkdf(password),
    issuedAt: new Date().toISOString(),
    note: String(body.note || ""),
  };
  const sig = await signLicence(payload);
  return json({ ok: true, payload, sig, text: JSON.stringify({ payload, sig }, null, 2) });
});
