-- 2026-12-11: CAPI-д хэрэглэгчийн IP хадгалах; нууц QPay 2-ыг унтраах, админд бүх төлбөр харагдана
alter table public.payments add column if not exists client_ip text;
create or replace function public.admin_payments(p_limit integer default 100)
returns table(id uuid, created_at timestamptz, paid_at timestamptz, status text, amount integer, plan_code text, movie_title text, user_label text)
language sql stable security definer set search_path to 'public','auth' as $$
  select p.id, p.created_at, p.paid_at, p.status, p.amount, p.plan_code, m.title, coalesce(u.email, u.phone, left(p.user_id::text, 8))
  from public.payments p left join movies m on m.id = p.movie_id left join auth.users u on u.id = p.user_id
  where public.is_admin() order by p.created_at desc limit least(greatest(p_limit, 1), 500); $$;
create or replace function public.next_qpay_account() returns integer language sql stable as $$ select 1 $$;

-- Админ: өдөр тутмын орлого (Улаанбаатарын цагаар)
create or replace function public.admin_revenue_daily()
returns table(day date, total bigint, cnt integer, sub_total bigint, rent_total bigint)
language sql stable security definer set search_path to 'public' as $$
  select (p.paid_at at time zone 'Asia/Ulaanbaatar')::date, sum(p.amount)::bigint, count(*)::int,
         coalesce(sum(p.amount) filter (where p.movie_id is null),0)::bigint,
         coalesce(sum(p.amount) filter (where p.movie_id is not null),0)::bigint
  from public.payments p where public.is_admin() and p.status = 'paid' and p.paid_at is not null
  group by 1 order by 1 desc; $$;
revoke all on function public.admin_revenue_daily() from public, anon;
grant execute on function public.admin_revenue_daily() to authenticated;
