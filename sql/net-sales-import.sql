-- Challenger weekly net sales (goods received minus goods returned).
-- Run once in the Supabase SQL editor (project eobbpalodywqszcrqyzt) AFTER sql/2027-sales-plan.sql (already applied to live on 30 Dec 2026).
-- Same access model as the sales plan: tables are locked, everything goes through functions.
--   * View: any signed-in user with sell-thru access, or an admin.
--   * Import / remove a week: admin only (public.is_admin()).
-- A week is Monday to Sunday. Re-importing a week replaces it. Amounts come from the 'total Price' column of each Challenger file.

create table if not exists public.challenger_net_sales_imports (
  week_start    date primary key check (extract(isodow from week_start) = 1),
  received      numeric not null default 0,
  returned      numeric not null default 0,
  receive_lines integer not null default 0,
  return_lines  integer not null default 0,
  receive_file  text,
  return_file   text,
  imported_at   timestamptz not null default now(),
  imported_by   uuid references auth.users(id)
);

create table if not exists public.challenger_net_sales_days (
  sale_date     date not null,
  brand         text not null check (length(brand) between 1 and 40),
  received      numeric not null default 0,
  returned      numeric not null default 0,
  received_qty  integer not null default 0,
  returned_qty  integer not null default 0,
  week_start    date not null references public.challenger_net_sales_imports(week_start) on delete cascade,
  primary key (sale_date, brand)
);
create index if not exists challenger_net_sales_days_week on public.challenger_net_sales_days (week_start);

alter table public.challenger_net_sales_imports enable row level security;
alter table public.challenger_net_sales_days    enable row level security;
revoke all on public.challenger_net_sales_imports from anon, authenticated;
revoke all on public.challenger_net_sales_days    from anon, authenticated;
-- No policies on purpose: only the security-definer functions below can touch these tables.

create or replace function public.get_net_sales(p_from date, p_to date)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $$
begin
  if not (public.is_admin() or public.has_app('sellthru')) then raise exception 'Not allowed'; end if;
  return jsonb_build_object(
    'days', (select coalesce(jsonb_agg(jsonb_build_object('date', d.sale_date, 'brand', d.brand, 'received', d.received, 'returned', d.returned,
                    'received_qty', d.received_qty, 'returned_qty', d.returned_qty) order by d.sale_date, d.brand), '[]'::jsonb)
             from public.challenger_net_sales_days d where d.sale_date between p_from and p_to),
    'imports', (select coalesce(jsonb_agg(jsonb_build_object('week_start', i.week_start, 'received', i.received, 'returned', i.returned,
                    'receive_lines', i.receive_lines, 'return_lines', i.return_lines, 'receive_file', i.receive_file,
                    'return_file', i.return_file, 'imported_at', i.imported_at) order by i.week_start desc), '[]'::jsonb)
             from public.challenger_net_sales_imports i)
  );
end $$;

create or replace function public.save_net_sales_week(
  p_week_start date, p_days jsonb, p_receive_file text, p_return_file text, p_receive_lines integer, p_return_lines integer)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r jsonb;
  d date;
begin
  if not public.is_admin() then raise exception 'Only an admin can import net sales'; end if;
  if p_week_start is null or extract(isodow from p_week_start) <> 1 then raise exception 'A week must start on a Monday'; end if;
  if p_days is null or jsonb_typeof(p_days) <> 'array' then raise exception 'Expected a list of days'; end if;
  for r in select * from jsonb_array_elements(p_days) loop
    d := (r->>'date')::date;
    if d < p_week_start or d > p_week_start + 6 then raise exception 'Date % is outside the week starting %', d, p_week_start; end if;
  end loop;

  delete from public.challenger_net_sales_days where week_start = p_week_start;
  insert into public.challenger_net_sales_imports (week_start, receive_file, return_file, receive_lines, return_lines, imported_at, imported_by)
  values (p_week_start, left(p_receive_file, 200), left(p_return_file, 200), coalesce(p_receive_lines, 0), coalesce(p_return_lines, 0), now(), auth.uid())
  on conflict (week_start) do update
    set receive_file = excluded.receive_file, return_file = excluded.return_file,
        receive_lines = excluded.receive_lines, return_lines = excluded.return_lines,
        imported_at = now(), imported_by = auth.uid();

  insert into public.challenger_net_sales_days (sale_date, brand, received, returned, received_qty, returned_qty, week_start)
  select (x->>'date')::date, upper(trim(x->>'brand')),
         sum(coalesce((x->>'received')::numeric, 0)), sum(coalesce((x->>'returned')::numeric, 0)),
         sum(coalesce((x->>'received_qty')::integer, 0)), sum(coalesce((x->>'returned_qty')::integer, 0)), p_week_start
  from jsonb_array_elements(p_days) x
  group by 1, 2;

  update public.challenger_net_sales_imports i
     set received = coalesce((select sum(received) from public.challenger_net_sales_days where week_start = p_week_start), 0),
         returned = coalesce((select sum(returned) from public.challenger_net_sales_days where week_start = p_week_start), 0)
   where i.week_start = p_week_start;
end $$;

create or replace function public.delete_net_sales_week(p_week_start date)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if not public.is_admin() then raise exception 'Only an admin can remove net sales'; end if;
  delete from public.challenger_net_sales_imports where week_start = p_week_start;  -- days go with it (cascade)
end $$;

revoke all on function public.get_net_sales(date, date) from public, anon;
revoke all on function public.save_net_sales_week(date, jsonb, text, text, integer, integer) from public, anon;
revoke all on function public.delete_net_sales_week(date) from public, anon;
grant execute on function public.get_net_sales(date, date) to authenticated;
grant execute on function public.save_net_sales_week(date, jsonb, text, text, integer, integer) to authenticated;
grant execute on function public.delete_net_sales_week(date) to authenticated;
