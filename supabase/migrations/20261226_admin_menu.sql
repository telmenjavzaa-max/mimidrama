-- 2026-12-26: Админы шинэ цэс. Сайтын нэр, бичвэр, цэс, нүүр хуудасны дарааллыг админ өөрөө солино.
-- Одоо байгаа хүснэгт, төлбөр, эрхийн функц өөрчлөгдөхгүй: зөвхөн шинэ хүснэгт, шинэ функцүүд нэмэгдэнэ.
-- Анхаар: Supabase API нь WHERE-гүй UPDATE/DELETE-ийг хориглодог (safeupdate), тиймээс бүгд WHERE-тэй.

create table if not exists public.site_settings (
  id smallint primary key default 1 check (id = 1),
  texts jsonb not null default '{}'::jsonb,
  menu jsonb,
  layout jsonb,
  updated_at timestamptz not null default now(),
  updated_by uuid
);
insert into public.site_settings (id) values (1) on conflict (id) do nothing;
alter table public.site_settings enable row level security;
drop policy if exists "site settings public" on public.site_settings;
create policy "site settings public" on public.site_settings for select to anon, authenticated using (true);
revoke all on public.site_settings from anon, authenticated;
grant select (id, texts, menu, layout) on public.site_settings to anon, authenticated;

-- Нэр, бичвэр, цэс, нүүр хуудсыг хадгална. texts: зөвхөн ирсэн түлхүүрүүдийг солино, хоосон утга = анхны үг рүү буцаана.
create or replace function public.admin_site(p jsonb)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v_texts jsonb; r record; x jsonb;
begin
  if not public.is_admin() then raise exception 'not admin'; end if;
  if p ? 'texts' then
    if jsonb_typeof(p->'texts') <> 'object' then raise exception 'Буруу өгөгдөл'; end if;
    select s.texts into v_texts from site_settings s where s.id = 1 for update;
    for r in select e.key, e.value from jsonb_each(p->'texts') e loop
      if r.key !~ '^[a-z0-9_.]{1,40}$' then raise exception 'Буруу түлхүүр: %', r.key; end if;
      if nullif(btrim(coalesce(r.value #>> '{}', '')), '') is null then v_texts := v_texts - r.key;
      elsif jsonb_typeof(r.value) <> 'string' then raise exception 'Буруу өгөгдөл';
      elsif length(r.value #>> '{}') > 600 then raise exception 'Хэт урт бичвэр (600 тэмдэгт хүртэл)';
      else v_texts := v_texts || jsonb_build_object(r.key, btrim(r.value #>> '{}')); end if;
    end loop;
    if (select count(*) from jsonb_object_keys(v_texts)) > 300 then raise exception 'Хэт олон бичвэр'; end if;
    update site_settings set texts = v_texts, updated_at = now(), updated_by = auth.uid() where id = 1;
  end if;
  if p ? 'menu' then
    if jsonb_typeof(p->'menu') = 'array' then
      if jsonb_array_length(p->'menu') > 20 then raise exception 'Цэсэнд 20 хүртэл мөр багтана'; end if;
      for x in select value from jsonb_array_elements(p->'menu') loop
        if coalesce(x->>'k', '') !~ '^[a-z0-9]{1,24}$' or coalesce(btrim(x->>'n'), '') = '' or length(x->>'n') > 40 then raise exception 'Цэсний нэрийг бөглөнө үү (40 тэмдэгт хүртэл)'; end if;
        if x ? 'url' and (length(coalesce(x->>'url', '')) > 300 or coalesce(x->>'url', '') !~ '^(https://|/)[^\s"<>]*$') then raise exception 'Холбоос https:// эсвэл / -ээр эхэлнэ: %', left(coalesce(x->>'n', ''), 40); end if;
      end loop;
    elsif jsonb_typeof(p->'menu') <> 'null' then raise exception 'Буруу өгөгдөл'; end if;
    update site_settings set menu = nullif(p->'menu', 'null'::jsonb), updated_at = now(), updated_by = auth.uid() where id = 1;
  end if;
  if p ? 'layout' then
    if jsonb_typeof(p->'layout') = 'array' then
      if jsonb_array_length(p->'layout') > 30 or exists (select 1 from jsonb_array_elements(p->'layout') e where coalesce(e->>'k', '') !~ '^[a-z0-9]{1,24}$') then raise exception 'Буруу өгөгдөл'; end if;
    elsif jsonb_typeof(p->'layout') <> 'null' then raise exception 'Буруу өгөгдөл'; end if;
    update site_settings set layout = nullif(p->'layout', 'null'::jsonb), updated_at = now(), updated_by = auth.uid() where id = 1;
  end if;
end $$;

-- Хэрэглэгчийн нэр: Gmail эсвэл утас
create or replace function public.user_label(p_user uuid)
returns text language sql stable security definer set search_path to 'public', 'auth' as $$
  select coalesce((select coalesce(u.email, case when u.phone is not null then '+' || u.phone end) from auth.users u where u.id = p_user), left(p_user::text, 8)); $$;

-- Тойм
create or replace function public.admin_overview()
returns jsonb language plpgsql stable security definer set search_path to 'public', 'auth' as $$
declare t0 timestamptz := date_trunc('day', now() at time zone 'Asia/Ulaanbaatar') at time zone 'Asia/Ulaanbaatar';
begin
  if not public.is_admin() then raise exception 'not admin'; end if;
  return jsonb_build_object(
    'users', (select count(*) from auth.users),
    'users_today', (select count(*) from auth.users where created_at >= t0),
    'films', (select count(*) from movies where published),
    'hidden', (select count(*) from movies where not published),
    'no_video', (select count(*) from movies where published and not has_video),
    'subs', (select count(distinct user_id) from entitlements where movie_id is null and expires_at > now()),
    'unpaid_today', (select count(*) from payments where status = 'pending' and created_at >= t0));
end $$;

-- Захиалга: хайлт, төлөв, төрлөөр
create or replace function public.admin_orders(p_q text default null, p_status text default null, p_type text default null, p_off integer default 0)
returns table(id uuid, created_at timestamptz, paid_at timestamptz, status text, amount integer, plan_title text, plan_scope text, movie_title text, user_id uuid, user_label text, expires_at timestamptz)
language plpgsql stable security definer set search_path to 'public', 'auth' as $$
declare v_q text := nullif(btrim(coalesce(p_q, '')), ''); v_d text;
begin
  if not public.is_admin() then raise exception 'not admin'; end if;
  v_d := nullif(regexp_replace(coalesce(v_q, ''), '\D', '', 'g'), '');
  return query
    select p.id, p.created_at, p.paid_at, p.status, p.amount, pl.title, pl.scope, m.title, p.user_id,
           coalesce(u.email::text, case when u.phone is not null then '+' || u.phone end, left(p.user_id::text, 8)),
           (select max(e.expires_at) from entitlements e where e.payment_id = p.id)
    from payments p left join plans pl on pl.code = p.plan_code left join movies m on m.id = p.movie_id left join auth.users u on u.id = p.user_id
    where (p_status is null or p.status = p_status)
      and (p_type is null or (p_type = 'rent' and p.movie_id is not null) or (p_type = 'sub' and p.movie_id is null))
      and (v_q is null or u.email ilike '%' || v_q || '%' or m.title ilike '%' || v_q || '%' or pl.title ilike '%' || v_q || '%' or (length(v_d) >= 4 and u.phone like '%' || v_d || '%'))
    order by coalesce(p.paid_at, p.created_at) desc, p.id limit 50 offset greatest(coalesce(p_off, 0), 0);
end $$;

-- Орлого юунаас орсон бэ
create or replace function public.admin_money_items(p_from date, p_to date)
returns table(title text, is_plan boolean, cnt integer, total bigint)
language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not public.is_admin() then raise exception 'not admin'; end if;
  return query
    select case when p.movie_id is null and pl.kind <> 'rent' then pl.title else coalesce(m.title, 'Устгасан кино') end, p.movie_id is null and pl.kind <> 'rent', count(*)::int, sum(p.amount)::bigint
    from payments p join plans pl on pl.code = p.plan_code left join movies m on m.id = p.movie_id
    where p.status = 'paid' and p.paid_at >= (p_from::timestamp at time zone 'Asia/Ulaanbaatar') and p.paid_at < ((p_to + 1)::timestamp at time zone 'Asia/Ulaanbaatar')
    group by 1, 2 order by 4 desc limit 40;
end $$;

-- Гараар олгосон эрх
create or replace function public.admin_grants()
returns table(id bigint, created_at timestamptz, user_id uuid, user_label text, item text, expires_at timestamptz, note text, by_label text)
language plpgsql stable security definer set search_path to 'public', 'auth' as $$
begin
  if not public.is_admin() then raise exception 'not admin'; end if;
  return query
    select e.id, e.created_at, e.user_id, public.user_label(e.user_id),
           case when e.movie_id is not null then m.title when e.scope = 'adult' then '18+ багц' else 'Бүх кино (багц)' end, e.expires_at, e.note, public.user_label(e.granted_by)
    from entitlements e left join movies m on m.id = e.movie_id
    where e.granted_by is not null order by e.created_at desc limit 300;
end $$;

-- Хэн юу үзэж байна, хамгийн их үзэлттэй
create or replace function public.admin_views()
returns jsonb language plpgsql stable security definer set search_path to 'public', 'auth' as $$
begin
  if not public.is_admin() then raise exception 'not admin'; end if;
  return jsonb_build_object(
    'logs', coalesce((select jsonb_agg(to_jsonb(q) order by q.at desc) from (
      select w.updated_at at, w.user_id, public.user_label(w.user_id) label, m.title, e.season, e.number, w.position_sec pos, w.duration_sec dur
      from watch_progress w join movies m on m.id = w.movie_id left join episodes e on e.id = w.episode_id order by w.updated_at desc limit 60) q), '[]'::jsonb),
    'top', coalesce((select jsonb_agg(to_jsonb(q) order by q.n desc, q.title) from (
      select m.title, count(distinct x.user_id)::int n from (
        select v.user_id, v.movie_id from movie_views v where v.day >= (now() - interval '7 days')::date
        union all select w.user_id, w.movie_id from watch_progress w where w.updated_at >= now() - interval '7 days') x
      join movies m on m.id = x.movie_id group by m.id, m.title order by 2 desc, 1 limit 15) q), '[]'::jsonb));
end $$;

revoke all on function public.admin_site(jsonb), public.user_label(uuid), public.admin_overview(), public.admin_orders(text, text, text, integer), public.admin_money_items(date, date), public.admin_grants(), public.admin_views() from public, anon, authenticated;
grant execute on function public.admin_site(jsonb), public.admin_overview(), public.admin_orders(text, text, text, integer), public.admin_money_items(date, date), public.admin_grants(), public.admin_views() to authenticated;
