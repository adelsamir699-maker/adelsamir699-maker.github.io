/* ============================================================================
   تسجيل حساب تجريبي — صفحة عامة (فرع feature/trial-registration)
   - تقرأ التوكن من ?t= وتتأكد إن التسجيل مفتوح عبر mizan_trial_public.
   - تنشئ حساب الدخول (auth) ثم تنادي mizan_trial_register اللي بتبني الشركة
     بشجرة حسابات بصفر أرصدة وبتسجّل بيانات العميل جوه الشركة.
   - مفيش أي رقم عن مدة التجربة في الصفحة (قاعدة التسويق).
   - حد محاولات لكل جهاز لمنع السبام، مع تفرد الرقم على السيرفر.
   ========================================================================== */
(function () {
  "use strict";
  var CFG = window.MIZAN_CONFIG || {};
  var sb;
  var verified = false;
  var RL_KEY = "mizan_trial_rl_v1";
  var MAX_TRIES = 5, WINDOW_MS = 6 * 3600 * 1000;

  function $(id) { return document.getElementById(id); }
  function token() {
    try { return new URLSearchParams(location.search).get("t") || ""; } catch (e) { return ""; }
  }
  function show(kind, text) {
    var m = $("regMsg");
    if (!m) return;
    m.className = "msg " + kind;
    m.textContent = text;
  }
  function rateState() {
    var s = null;
    try { s = JSON.parse(localStorage.getItem(RL_KEY) || "null"); } catch (e) { s = null; }
    if (!s || typeof s.n !== "number" || Date.now() - (s.t || 0) > WINDOW_MS) s = { n: 0, t: Date.now() };
    return s;
  }
  function rateBump() {
    var s = rateState(); s.n++; s.t = Date.now();
    try { localStorage.setItem(RL_KEY, JSON.stringify(s)); } catch (e) {}
  }
  function normPhone(v) {
    var d = String(v || "").replace(/[^0-9]/g, "");
    if (d.length === 12 && d.slice(0, 2) === "20") d = "0" + d.slice(2);
    if (d.length === 13 && d.slice(0, 3) === "002") d = "0" + d.slice(3);
    return d;
  }
  function arabicErr(msg) {
    var t = String(msg || "");
    if (t === "PHONE_TAKEN") return "الرقم ده مستخدم بالفعل. كل رقم بياخد تجربة واحدة.";
    if (t === "USER_TAKEN") return "اسم المستخدم ده محجوز. جرّب اسم تاني.";
    if (t === "TRIAL_CLOSED") return "التسجيل التجريبي مقفول حالياً.";
    if (t === "TRIAL_TOKEN") return "الرابط ده مش صالح. اطلب رابط التسجيل الجديد.";
    if (/already registered|already exists|User already/i.test(t)) return "اسم المستخدم محجوز. جرّب اسم تاني.";
    if (/Password should be|password/i.test(t)) return "كلمة المرور قصيرة أو ضعيفة. اختار ٦ حروف/أرقام على الأقل.";
    if (/rate limit|too many/i.test(t)) return "محاولات كتير. استنى شوية وجرّب تاني.";
    return t || "حصل خطأ غير متوقع. جرّب تاني.";
  }

  async function boot() {
    try {
      sb = window.supabase.createClient(CFG.url, CFG.anon, { auth: { persistSession: false, autoRefreshToken: false } });
      var r = await sb.rpc("mizan_trial_public", { p_token: token() || null });
      if (!r || r.error || !r.data || typeof r.data.ok !== "boolean") throw new Error();
      if (r.data.ok !== true) {
        if (r.data.reason === "token") {
          $("verifyMsg").textContent = "رابط التسجيل ده مش صالح. اطلب الرابط الجديد من إدارة ميزان.";
          $("verifyRetry").hidden = true;
          $("verifyWrap").dataset.settled = "yes";
          return;
        }
        if (r.data.reason !== "closed") throw new Error();
        $("closedWrap").hidden = false;
        $("verifyWrap").hidden = true;
        return;
      }
      verified = true;
      $("formWrap").hidden = false;
      $("verifyWrap").hidden = true;
    } catch (e) {
      $("verifyMsg").textContent = "ماقدرناش نتحقق من رابط التسجيل دلوقتي. تأكد من الإنترنت وجرّب تاني.";
      $("verifyRetry").hidden = false;
      return;
    }
    var s = rateState();
    if (s.n >= MAX_TRIES) {
      $("btnReg").disabled = true;
      show("err", "محاولات كتير من الجهاز ده. استنى شوية وجرّب تاني.");
    }
  }

  async function submit(ev) {
    ev.preventDefault();
    if (!verified) return;
    var shop = ($("rShop").value || "").trim();
    var name = ($("rName").value || "").trim();
    var phone = normPhone($("rPhone").value);
    var user = ($("rUser").value || "").trim().toLowerCase();
    var p1 = $("rPass").value || "", p2 = $("rPass2").value || "";

    if (shop.length < 2) return show("err", "اكتب اسم المحل أو الشركة.");
    if (name.length < 2) return show("err", "اكتب اسمك.");
    if (!/^01[0125][0-9]{8}$/.test(phone)) return show("err", "رقم الموبايل لازم يكون 11 رقم ويبدأ بـ 010 أو 011 أو 012 أو 015 — مثال: 01012345678");
    if (!/^[a-z0-9_]{3,20}$/.test(user)) return show("err", "اسم المستخدم لازم ٣-٢٠ حرف إنجليزي صغير أو رقم أو _.");
    if (p1.length < 6) return show("err", "كلمة المرور ٦ حروف/أرقام على الأقل.");
    if (p1 !== p2) return show("err", "كلمتا المرور مش متطابقتين.");

    var s = rateState();
    if (s.n >= MAX_TRIES) return show("err", "محاولات كتير من الجهاز ده. استنى شوية وجرّب تاني.");

    $("btnReg").disabled = true;
    show("ok", "بنجهّز حسابك...");
    rateBump();
    try {
      /* فحص مسبق على السيرفر قبل إنشاء حساب الدخول: الرقم المستخدم واسم المستخدم
         الموجود بيترفضوا هنا، فمفيش حساب يتيم ولا اسم محجوز من غير شركة. */
      var pre = await sb.rpc("mizan_trial_precheck", { p_phone: phone, p_username: user, p_token: token() || null });
      if (pre.error) throw pre.error;
      if (pre.data && pre.data.ok === false) {
        var pr = String(pre.data.reason || "");
        if (pr === "phone_taken") throw new Error("PHONE_TAKEN");
        if (pr === "user_taken") throw new Error("USER_TAKEN");
        if (pr === "closed") throw new Error("TRIAL_CLOSED");
        if (pr === "token") throw new Error("TRIAL_TOKEN");
      }
      var up = await sb.auth.signUp({ email: user + "@mizan.app", password: p1 });
      if (up.error) throw up.error;
      if (!up.data || !up.data.session) {
        var li = await sb.auth.signInWithPassword({ email: user + "@mizan.app", password: p1 });
        if (li.error) throw li.error;
      }
      var res = await sb.rpc("mizan_trial_register", {
        p_shop: shop, p_name: name, p_phone: phone, p_username: user, p_token: token() || null
      });
      if (res.error) throw res.error;
      if (!res.data || res.data.ok !== true) throw new Error((res.data && res.data.reason) || "التسجيل لم يكتمل.");
      /* تسليم الجلسة للبرنامج: نفس مفتاح data.js (mizan_session_v1:<ref>) علشان يفتح داخل
         وهو داخل، لأن عميل البرنامج نفسه persistSession=false. */
      try {
        var ss = await sb.auth.getSession();
        var sess = ss && ss.data ? ss.data.session : null;
        if (sess && sess.access_token && sess.refresh_token) {
          var ref = String(CFG.url || "").split("//")[1].split(".")[0] || "default";
          localStorage.setItem("mizan_session_v1:" + ref, JSON.stringify({ a: sess.access_token, r: sess.refresh_token }));
        }
      } catch (e0) { }
      show("ok", "تم إنشاء حسابك. بنفتح البرنامج...");
      location.replace("index.html");
    } catch (e) {
      var why = e && (e.message || e.error_description || e.msg) || "unknown";
      try {
        await sb.rpc("mizan_trial_log_refusal", { p_phone: phone, p_username: user, p_shop: shop, p_reason: why });
      } catch (e2) { }
      show("err", arabicErr(why));
      $("btnReg").disabled = false;
    }
  }

  document.addEventListener("DOMContentLoaded", function () {
    var f = $("regForm");
    if (f) f.addEventListener("submit", submit);
    boot();
  });
})();
