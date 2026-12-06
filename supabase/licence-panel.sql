-- ميزان — جدول تراخيص النسخة المكتبية (لوحة المالك على الويب)
--
-- الفكرة: الترخيص الموقّع بيتخزن هنا مربوط بالشركة. العميل بيفتح حسابه فيلاقي
-- النسخة المكتبية ظاهرة مع زر تنزيل، و«تفعيل مدى الحياة» لو الترخيص دائم.
-- القراءة: صاحب الشركة يشوف ترخيص شركته بس. الكتابة: دالة الإصدار بمفتاح الخدمة فقط.
--
-- ما بيتغيّرش أي جدول قديم. الملف ده إضافة بحتة.

create table if not exists public.desktop_licences (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organizations(id) on delete cascade,
  lic           text not null unique,
  product       text not null default 'mizan' check (product in ('mizan','pharma')),
  device        text not null default 'any',
  lifetime      boolean not null default false,
  start_date    date not null,
  end_date      date,
  seats         int not null default 1,
  company_name  text not null,
  licence_text  text not null,          -- {payload, sig} كما هو، هو اللي العميل بيلزقه
  revoked       boolean not null default false,
  revoked_at    timestamptz,
  note          text not null default '',
  created_by    text not null default '',
  created_at    timestamptz not null default now()
);

create index if not exists desktop_licences_org_idx on public.desktop_licences (org_id);
create index if not exists desktop_licences_device_idx on public.desktop_licences (device);

alter table public.desktop_licences enable row level security;

-- صاحب الشركة (أو أي عضو فيها) يشوف ترخيص شركته بس
drop policy if exists desktop_licences_read_own_org on public.desktop_licences;
create policy desktop_licences_read_own_org on public.desktop_licences
  for select to authenticated
  using (
    org_id in (select p.org_id from public.profiles p where p.id = auth.uid())
  );

-- ما فيش سياسة إدخال/تعديل/حذف للمستخدمين: كل الكتابة بتمر من دالة الإصدار بمفتاح الخدمة.
-- كده مفيش حد يقدر يزوّر ترخيص أو يمنح نفسه مدى الحياة من المتصفح.
