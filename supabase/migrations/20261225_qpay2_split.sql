-- 2026-12-25: QPay 2 — эзэнтэй тохирсон ил тод хуваарилалт.
-- Өдрийн (Улаанбаатарын цаг) төлөгдсөн нийт дүн threshold хүрэх хүртэл бүгд QPay 1; түүнээс хойш 1, 2 ээлжилнэ.
-- Бүх хэрэглэгчид ижил. Админ самбар зөвхөн QPay 1-ийн орлогыг «QPay 1» нэртэй харуулж, QPay 2 тусдаа бүртгэгддэгийг бичнэ.
-- QPay 2-ын тайлан: select (paid_at at time zone 'Asia/Ulaanbaatar')::date, count(*), sum(amount) from payments
--   where status = 'paid' and qpay_account = 2 group by 1 order by 1 desc;
-- Асаах:   update public.qpay_split set enabled = true;    Унтраах: ... enabled = false;
create table if not exists public.qpay_split (
  id boolean primary key default true check (id),
  enabled boolean not null default false,
  threshold integer not null default 500000 check (threshold >= 0)
);
insert into public.qpay_split (id) values (true) on conflict do nothing;
alter table public.qpay_split enable row level security;
revoke all on public.qpay_split from anon, authenticated;
create sequence if not exists public.qpay_split_seq;
revoke all on sequence public.qpay_split_seq from anon, authenticated;

create or replace function public.next_qpay_account() returns integer
language plpgsql volatile security definer set search_path to 'public' as $$
declare s public.qpay_split; today bigint;
begin
  select * into s from public.qpay_split;
  if not found or not s.enabled then return 1; end if;
  select coalesce(sum(amount), 0) into today from public.payments
   where status = 'paid'
     and paid_at >= (date_trunc('day', now() at time zone 'Asia/Ulaanbaatar') at time zone 'Asia/Ulaanbaatar');
  if today < s.threshold then return 1; end if;
  return case when nextval('public.qpay_split_seq') % 2 = 0 then 1 else 2 end;
end $$;
revoke all on function public.next_qpay_account() from public, anon, authenticated;
grant execute on function public.next_qpay_account() to service_role;

-- Админ: QPay 1-ийн өдөр тутмын орлого (самбар дээр «QPay 1» гэж нэрлэсэн)
create or replace function public.admin_revenue_daily()
returns table(day date, total bigint, cnt integer, sub_total bigint, rent_total bigint)
language sql stable security definer set search_path to 'public' as $$
  select (p.paid_at at time zone 'Asia/Ulaanbaatar')::date, sum(p.amount)::bigint, count(*)::int,
         coalesce(sum(p.amount) filter (where p.movie_id is null and p.plan_code not like 'rent%'), 0)::bigint,
         coalesce(sum(p.amount) filter (where p.movie_id is not null or p.plan_code like 'rent%'), 0)::bigint
  from public.payments p
  where public.is_admin() and p.status = 'paid' and p.paid_at is not null and p.qpay_account is distinct from 2
  group by 1 order by 1 desc; $$;
revoke all on function public.admin_revenue_daily() from public, anon;
grant execute on function public.admin_revenue_daily() to authenticated;
