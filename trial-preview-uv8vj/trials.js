/* الحسابات التجريبية — شاشة مستقلة لمالك البرنامج فقط.
   كل البيانات من دوال السحابة اللي بترفض أي حد غير السوبر أدمن. */
(function () {
  "use strict";
  var CFG = window.MIZAN_CONFIG || {};
  var sb = window.supabase.createClient(CFG.url, CFG.anon);
  function $(id) { return document.getElementById(id); }
  function esc(v) { return String(v == null ? "" : v).replace(/[&<>"']/g, function (c) { return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]; }); }
  function note(t, ok) { var n = $("note"); if (n) { n.style.color = ok ? "#0b6b3a" : "#b3261e"; n.textContent = t || ""; } }
  function deny(t) { $("panel").hidden = true; var m = $("msg"); m.hidden = false; m.textContent = t; }
  function rpc(name, args) { return sb.rpc(name, args || {}); }
  function linkFor(tok) {
    var base = location.origin + location.pathname.replace(/[^/]*$/, "");
    return base + "register.html" + (tok ? "?t=" + encodeURIComponent(tok) : "");
  }
  function fill(s) {
    if (!s) return;
    $("trialEnabled").checked = !!s.enabled;
    $("trialDays").value = s.days || 7;
    $("trialCap").value = s.cap || 20;
    $("trialLink").value = linkFor(s.token);
  }
  function loadSettings() {
    return rpc("mizan_trial_settings_get").then(function (r) {
      if (r.error) throw r.error;
      fill(r.data);
    });
  }
  function save(rotate) {
    note("بنحفظ...", true);
    return rpc("mizan_trial_settings_save", {
      p_enabled: $("trialEnabled").checked,
      p_days: parseInt($("trialDays").value, 10) || 0,
      p_cap: parseInt($("trialCap").value, 10) || 0,
      p_rotate: !!rotate
    }).then(function (r) {
      if (r.error) throw r.error;
      fill(r.data);
      note(rotate ? "تم توليد لينك جديد، والقديم بقى مش شغال." : "تم الحفظ.", true);
      loadList();
    }).catch(function (e) { note("ماحصلش حفظ: " + (e.message || e), false); });
  }
  function loadList() {
    var box = $("list");
    box.innerHTML = "بنحمّل...";
    rpc("mizan_trial_signups").then(function (r) {
      if (r.error) throw r.error;
      var rows = r.data || [];
      if (!rows.length) { box.innerHTML = '<p style="color:#667">مفيش حسابات تجربة لحد الآن.</p>'; return; }
      var h = '<table><thead><tr><th>المحل</th><th>المالك</th><th>التليفون</th><th>المستخدم</th><th>من</th><th>إلى</th><th>فواتير / سقف</th><th>أول فاتورة</th><th>مستخدمين</th><th>الحالة</th><th>إجراءات</th></tr></thead><tbody>';
      rows.forEach(function (x) {
        h += '<tr><td>' + esc(x.shop) + '</td><td>' + esc(x.owner_name) + '</td><td>' + esc(x.phone) + '</td><td>' + esc(x.username) +
             '</td><td>' + esc(x.plan_start) + '</td><td>' +
             '<input class="mini" type="date" data-f="end" data-id="' + esc(x.org_id) + '" value="' + esc(x.plan_end || '') + '">' +
             '</td><td>' + esc(x.invoices) + ' / ' +
             '<input class="mini" type="number" min="0" step="1" style="width:64px" data-f="cap" data-id="' + esc(x.org_id) + '" value="' + esc(x.invoice_cap == null ? '' : x.invoice_cap) + '">' +
             '</td><td>' +
             (x.first_invoice_hours == null ? 'لسه مفيش فاتورة' : 'بعد ' + esc(x.first_invoice_hours) + ' ساعة') + '</td><td>' +
             '<input class="mini" type="number" min="1" max="50" step="1" style="width:56px" data-f="members" data-id="' + esc(x.org_id) + '" value="' + esc(x.max_members == null ? '' : x.max_members) + '">' +
             '</td><td>' + esc(x.status) + '</td><td>' +
             '<button class="small" data-a="save" data-id="' + esc(x.org_id) + '" data-n="' + esc(x.shop) + '">💾 حفظ التعديل</button> ' +
             '<button class="small" data-a="extend" data-id="' + esc(x.org_id) + '" data-n="' + esc(x.shop) + '">➕ تمديد</button> ' +
             '<button class="small orange" data-a="close" data-id="' + esc(x.org_id) + '" data-n="' + esc(x.shop) + '">🔒 إغلاق</button> ' +
             '<button class="small green" data-a="paid" data-id="' + esc(x.org_id) + '" data-n="' + esc(x.shop) + '">💰 مدفوع</button> ' +
             '<button class="small red" data-a="del" data-id="' + esc(x.org_id) + '" data-n="' + esc(x.shop) + '">🗑 حذف</button></td></tr>';
      });
      box.innerHTML = h + '</tbody></table>';
      box.querySelectorAll("button[data-a]").forEach(function (b) {
        b.addEventListener("click", function () { act(b.getAttribute("data-a"), b.getAttribute("data-id"), b.getAttribute("data-n")); });
      });
    }).catch(function (e) { box.innerHTML = '<p style="color:#b3261e">' + esc(e.message || e) + "</p>"; });
  }
  function rowVal(orgId, f) {
    var el = document.querySelector('input[data-f="' + f + '"][data-id="' + orgId + '"]');
    return el ? String(el.value || "").trim() : "";
  }
  function saveRow(orgId, name) {
    var end = rowVal(orgId, "end");
    var cap = rowVal(orgId, "cap");
    var mem = rowVal(orgId, "members");
    var args = { p_org: orgId };
    if (end) args.p_plan_end = end;
    if (cap !== "") args.p_invoice_cap = parseInt(cap, 10);
    if (mem !== "") args.p_max_members = parseInt(mem, 10);
    note("بنحفظ تعديل «" + name + "»...", true);
    rpc("mizan_trial_update", args).then(function (r) {
      if (r.error) throw r.error;
      var d = r.data || {};
      note("تم: نهاية " + (d.plan_end || "-") + " · سقف " + (d.invoice_cap == null ? "بدون" : d.invoice_cap) +
           " · مستخدمين " + (d.max_members == null ? "-" : d.max_members), true);
      loadList();
    }).catch(function (e) { note("ماحصلش حفظ: " + (e.message || e), false); });
  }
  function act(kind, orgId, name) {
    if (kind === "save") { saveRow(orgId, name); return; }
    if (kind === "extend") {
      var d = prompt("تمديد تجربة «" + name + "» بكام يوم؟", "7");
      if (d === null) return;
      rpc("mizan_trial_extend", { p_org: orgId, p_days: parseInt(d, 10) || 0 })
        .then(function (r) { if (r.error) throw r.error; note("تم التمديد إلى " + r.data.plan_end, true); loadList(); })
        .catch(function (e) { note("ماحصلش تمديد: " + (e.message || e), false); });
      return;
    }
    if (kind === "close") {
      if (!confirm("إغلاق «" + name + "»؟ الحساب يبقى للقراءة فقط والبيانات محفوظة.")) return;
      rpc("mizan_trial_close", { p_org: orgId, p_close: true })
        .then(function (r) { if (r.error) throw r.error; note("تم الإغلاق.", true); loadList(); })
        .catch(function (e) { note("ماحصلش إغلاق: " + (e.message || e), false); });
      return;
    }
    if (kind === "paid") {
      var s1 = prompt("بداية الاشتراك (YYYY-MM-DD)", new Date().toISOString().slice(0, 10));
      if (s1 === null) return;
      var s2 = prompt("نهاية الاشتراك (YYYY-MM-DD)", "");
      if (s2 === null) return;
      var pr = prompt("سعر الاشتراك", "0");
      if (pr === null) return;
      sb.rpc("mizan_admin_set_sub", { p_org_id: orgId, p_plan_start: s1, p_plan_end: s2 || null, p_plan: "مدفوع", p_price: Number(pr) || 0, p_unlock: true })
        .then(function (r) { if (r.error) throw r.error; note("تم تحويله لاشتراك مدفوع، وبقى في قائمة العملاء.", true); loadList(); })
        .catch(function (e) { note("ماحصلش تحويل: " + (e.message || e), false); });
      return;
    }
    if (kind === "del") {
      if (!confirm("حذف «" + name + "» نهائيًا بكل بياناته؟ لا رجوع.")) return;
      sb.rpc("mizan_admin_delete_org", { p_org_id: orgId, p_mode: "full" })
        .then(function (r) { if (r.error) throw r.error; note("تم الحذف.", true); loadList(); })
        .catch(function (e) { note("ماحصلش حذف: " + (e.message || e), false); });
    }
  }
  async function boot() {
    var s = await sb.auth.getSession();
    var sess = s && s.data ? s.data.session : null;
    if (!sess) return deny("لازم تسجّل دخول الأول من صفحة البرنامج، وبعدها افتح الشاشة دي.");
    try {
      await loadSettings();
    } catch (e) {
      return deny("الشاشة دي لمالك البرنامج فقط.");
    }
    $("msg").hidden = true; $("panel").hidden = false;
    loadList();
    $("trialSave").addEventListener("click", function () { save(false); });
    $("trialRotate").addEventListener("click", function () { save(true); });
    $("trialCopy").addEventListener("click", function () {
      var el = $("trialLink"); el.select();
      try { document.execCommand("copy"); note("تم نسخ اللينك.", true); } catch (e) { note("انسخ اللينك يدويًا.", false); }
    });
  }
  document.addEventListener("DOMContentLoaded", boot);
})();
