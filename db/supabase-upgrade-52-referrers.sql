-- ============================================================
-- ترحيل ٥٢: برنامج عمولة المحاسبين (referrers)
-- ============================================================
-- قرار عادل (11/12): عمولة 20% على المبلغ المدفوع فعلًا.
--   • اشتراك الويب/السحابة: 20% كل شهر على مدار مدة الاشتراك (استحقاق شهري).
--   • النسخة المكتبية: 20% مرة واحدة على المبلغ المدفوع (سنوي أو مدى الحياة).
--   • أي إرجاع في أول 14 يوم يلغي الاستحقاق (قرار يدوي من المالك).
--   • مفيش أي دفع تلقائي: المالك بيسجل الدفعة بإيده، والأرقام بس هي اللي بتتحسب.
-- الأسعار ما اتلمستش: العمولة بتقرأ السعر المسجّل على الشركة (organizations.sub_price)
-- وسعر بيع المكتبي اللي بيتسجل في desktop_sales.
--
-- ما ينفّذش غير بأمر عادل الصريح.
-- ============================================================

create table if not exists public.referrers (
  code text primary key,
  name text,
  phone text,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

alter table public.organizations add column if not exists ref_code text;
alter table public.organizations add column if not exists ref_void boolean not null default false;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'organizations_ref_code_fkey') then
    alter table public.organizations
      add constraint organizations_ref_code_fkey foreign key (ref_code)
      references public.referrers(code) on update cascade on delete set null;
  end if;
end $$;

-- بيع النسخة المكتبية: المبلغ المدفوع فعلًا (سنوي أو مدى الحياة)
create table if not exists public.desktop_sales (
  id uuid primary key default gen_random_uuid(),
  org_id uuid references public.organizations(id) on delete set null,
  ref_code text references public.referrers(code) on update cascade on delete set null,
  kind text not null default 'annual',
  amount numeric not null default 0,
  sold_on date not null default current_date,
  note text,
  created_at timestamptz not null default now()
);

-- الدفعات اللي عادل بيسجلها بإيده
create table if not exists public.referrer_payments (
  id uuid primary key default gen_random_uuid(),
  ref_code text not null references public.referrers(code) on update cascade on delete cascade,
  amount numeric not null default 0,
  paid_on date not null default current_date,
  note text,
  created_at timestamptz not null default now()
);

-- 🔒 حماية: الجداول دي للمالك بس — RLS مقفول تمامًا وسحب المنح، والوصول بيتم
--    من الدوال (security definer) وحدها.
alter table public.referrers enable row level security;
alter table public.desktop_sales enable row level security;
alter table public.referrer_payments enable row level security;
revoke all on public.referrers, public.desktop_sales, public.referrer_payments from anon, authenticated;

-- 🔒 العمودين اللي على الشركة (ref_code / ref_void) ما يتغيّروش من حساب الشركة نفسها —
--    ده يمنع أي عميل يربط كود محاسب لنفسه ويطالب بعمولة.
create or replace function public.protect_org_ref_fields()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (new.ref_code is distinct from old.ref_code or new.ref_void is distinct from old.ref_void)
     and auth.uid() is not null
     and not exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_superadmin is true)
  then
    raise exception 'كود المحاسب بيتحدد من إدارة البرنامج بس';
  end if;
  return new;
end $$;

drop trigger if exists trg_protect_org_ref on public.organizations;
create trigger trg_protect_org_ref
  before update on public.organizations
  for each row execute function public.protect_org_ref_fields();

-- حارس: كل الدوال دي للمالك (superadmin) بس
create or replace function public.mizan_ref_guard()
returns void language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from public.profiles where id = auth.uid() and is_superadmin is true) then
    raise exception 'غير مصرح';
  end if;
end $$;

-- استحقاق الويب لكل شركة: 20% موزعة على شهور الاشتراك، بمقدار الشهور اللي عدّت
create or replace view public.v_ref_web_accrual as
with base as (
  select o.id, o.name, o.ref_code, o.plan, coalesce(o.sub_price, 0) as sub_price,
         o.plan_start, o.plan_end, o.plan_status, o.ref_void,
         greatest(1, case o.plan when 'y' then 12 when 'h' then 6 else 1 end) as total_months
  from public.organizations o
  where o.ref_code is not null
), calc as (
  select b.*,
    case when b.plan_start is null then 0
      else least(b.total_months,
        (select count(*) from generate_series(
            date_trunc('month', b.plan_start),
            date_trunc('month', least(coalesce(b.plan_end, current_date), current_date)),
            interval '1 month')))
    end as months_done
  from base b
)
select id, name, ref_code, plan, sub_price, plan_start, plan_end, plan_status, ref_void,
       total_months, months_done,
       case when sub_price <= 0 or ref_void then 0
            else round(sub_price * 0.20 / total_months * months_done, 2) end as commission
from calc;

-- تقرير مجمّع لكل كود
create or replace function public.mizan_ref_report()
returns table (code text, name text, phone text, active boolean,
               web_companies bigint, web_commission numeric,
               desktop_sales numeric, desktop_commission numeric,
               total_due numeric, paid numeric, remaining numeric)
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.mizan_ref_guard();
  return query
  with w as (select ref_code, count(*) n, coalesce(sum(commission),0) c
               from public.v_ref_web_accrual group by ref_code),
       d as (select ref_code, coalesce(sum(amount),0) s, coalesce(sum(round(amount*0.20,2)),0) c
               from public.desktop_sales group by ref_code),
       p as (select ref_code, coalesce(sum(amount),0) a
               from public.referrer_payments group by ref_code)
  select r.code, r.name, r.phone, r.active,
         coalesce(w.n,0)::bigint,
         coalesce(w.c,0),
         coalesce(d.s,0),
         coalesce(d.c,0),
         coalesce(w.c,0) + coalesce(d.c,0),
         coalesce(p.a,0),
         coalesce(w.c,0) + coalesce(d.c,0) - coalesce(p.a,0)
  from public.referrers r
  left join w on w.ref_code = r.code
  left join d on d.ref_code = r.code
  left join p on p.ref_code = r.code
  order by r.code;
end $$;

-- تفصيل الشركات اللي عليها كود (للعرض في الشاشة)
create or replace function public.mizan_ref_orgs()
returns table (org_id uuid, org_name text, ref_code text, plan text, sub_price numeric,
               months_done int, total_months int, commission numeric, voided boolean, plan_end date)
language plpgsql stable security definer set search_path = public as $$
begin
  perform public.mizan_ref_guard();
  return query
  select v.id, v.name, v.ref_code, v.plan, v.sub_price,
         v.months_done::int, v.total_months::int, v.commission, v.ref_void, v.plan_end
  from public.v_ref_web_accrual v
  order by v.ref_code, v.name;
end $$;

-- إضافة/تعديل كود محاسب
create or replace function public.mizan_ref_save(p_code text, p_name text, p_phone text, p_active boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.mizan_ref_guard();
  if coalesce(btrim(p_code), '') = '' then raise exception 'اكتب كود المحاسب'; end if;
  insert into public.referrers(code, name, phone, active)
  values (upper(btrim(p_code)), nullif(btrim(p_name), ''), nullif(btrim(p_phone), ''), coalesce(p_active, true))
  on conflict (code) do update set name = excluded.name, phone = excluded.phone, active = excluded.active;
end $$;

-- ربط كود بشركة (أو فكّه بـ null)
create or replace function public.mizan_ref_set_org(p_org uuid, p_code text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.mizan_ref_guard();
  update public.organizations
     set ref_code = nullif(upper(btrim(coalesce(p_code, ''))), '')
   where id = p_org;
  if not found then raise exception 'الشركة غير موجودة'; end if;
end $$;

-- إلغاء/إرجاع استحقاق شركة (مثلاً مرتجع في أول 14 يوم)
create or replace function public.mizan_ref_void_org(p_org uuid, p_void boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.mizan_ref_guard();
  update public.organizations set ref_void = coalesce(p_void, false) where id = p_org;
  if not found then raise exception 'الشركة غير موجودة'; end if;
end $$;

-- تسجيل بيع نسخة مكتبية (المبلغ المدفوع فعلًا)
create or replace function public.mizan_ref_desktop_sale(p_org uuid, p_code text, p_kind text,
                                                         p_amount numeric, p_sold_on date, p_note text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  perform public.mizan_ref_guard();
  if coalesce(p_amount, 0) <= 0 then raise exception 'اكتب المبلغ المدفوع'; end if;
  insert into public.desktop_sales(org_id, ref_code, kind, amount, sold_on, note)
  values (p_org, nullif(upper(btrim(coalesce(p_code, ''))), ''),
          case when p_kind in ('annual','lifetime') then p_kind else 'annual' end,
          p_amount, coalesce(p_sold_on, current_date), nullif(btrim(p_note), ''))
  returning id into v_id;
  return v_id;
end $$;

-- تسجيل دفعة للمحاسب (يدوي بالكامل)
create or replace function public.mizan_ref_pay(p_code text, p_amount numeric, p_paid_on date, p_note text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  perform public.mizan_ref_guard();
  if coalesce(p_amount, 0) <= 0 then raise exception 'اكتب مبلغ الدفعة'; end if;
  insert into public.referrer_payments(ref_code, amount, paid_on, note)
  values (upper(btrim(p_code)), p_amount, coalesce(p_paid_on, current_date), nullif(btrim(p_note), ''))
  returning id into v_id;
  return v_id;
end $$;

revoke all on public.v_ref_web_accrual from public, anon, authenticated;
revoke all on function public.mizan_ref_guard() from public, anon, authenticated;
revoke all on function public.mizan_ref_report() from public, anon;
revoke all on function public.mizan_ref_orgs() from public, anon;
revoke all on function public.mizan_ref_save(text, text, text, boolean) from public, anon;
revoke all on function public.mizan_ref_set_org(uuid, text) from public, anon;
revoke all on function public.mizan_ref_void_org(uuid, boolean) from public, anon;
revoke all on function public.mizan_ref_desktop_sale(uuid, text, text, numeric, date, text) from public, anon;
revoke all on function public.mizan_ref_pay(text, numeric, date, text) from public, anon;
grant execute on function public.mizan_ref_report() to authenticated;
grant execute on function public.mizan_ref_orgs() to authenticated;
grant execute on function public.mizan_ref_save(text, text, text, boolean) to authenticated;
grant execute on function public.mizan_ref_set_org(uuid, text) to authenticated;
grant execute on function public.mizan_ref_void_org(uuid, boolean) to authenticated;
grant execute on function public.mizan_ref_desktop_sale(uuid, text, text, numeric, date, text) to authenticated;
grant execute on function public.mizan_ref_pay(text, numeric, date, text) to authenticated;

-- فحص بعد التنفيذ (قراءة فقط):
--   select * from public.v_ref_web_accrual;   -- لازم يرجّع صفر صفوف لحد ما كود يتربط بشركة
