-- Challenger 2027 sales plan.
-- Run once in the Supabase SQL editor (project eobbpalodywqszcrqyzt). Not run automatically.
-- Access model (same as sell-thru): tables are locked; all reads/writes go through functions.
--   * View: any signed-in user with sell-thru access (app_access.app = 'sellthru') or an admin.
--   * Edit: admin only (public.is_admin()).
--   * Concession fees are returned to admins only.

create table if not exists public.sales_plan_settings (
  year        integer primary key check (year between 2000 and 2100),
  week1_start date    not null,
  weeks       integer not null default 52 check (weeks between 1 and 53),
  updated_at  timestamptz not null default now(),
  updated_by  uuid references auth.users(id)
);

create table if not exists public.sales_plan_months (
  year       integer not null references public.sales_plan_settings(year) on delete cascade,
  month      integer not null check (month between 1 and 12),
  target     numeric not null default 0 check (target >= 0),
  actual     numeric check (actual is null or actual >= 0),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id),
  primary key (year, month)
);

alter table public.sales_plan_settings enable row level security;
alter table public.sales_plan_months   enable row level security;
revoke all on public.sales_plan_settings from anon, authenticated;
revoke all on public.sales_plan_months   from anon, authenticated;
-- No policies on purpose: only the security-definer functions below can touch these tables.

create or replace function public.get_sales_plan(p_year integer)
returns jsonb
language plpgsql
stable security definer
set search_path to 'public'
as $$
declare
  s record;
  admin boolean := public.is_admin();
begin
  if not (admin or public.has_app('sellthru')) then
    raise exception 'Not allowed';
  end if;
  select * into s from public.sales_plan_settings where year = p_year;
  if not found then return null; end if;
  return jsonb_build_object(
    'year', s.year,
    'week1_start', s.week1_start,
    'weeks', s.weeks,
    'can_edit', admin,
    'months', (select coalesce(jsonb_agg(jsonb_build_object('month', m.month, 'target', m.target, 'actual', m.actual) order by m.month), '[]'::jsonb)
               from public.sales_plan_months m where m.year = s.year),
    'concessions', case when admin then
        (select coalesce(jsonb_agg(jsonb_build_object('brand', c.brand, 'outlet', c.outlet, 'fee', c.monthly_fee, 'end_date', c.end_date) order by c.brand, c.id), '[]'::jsonb)
         from public.concessions c)
      else null end
  );
end $$;

create or replace function public.save_sales_plan(p_year integer, p_week1_start date, p_weeks integer, p_months jsonb)
returns void
language plpgsql
security definer
set search_path to 'public'
as $$
declare
  r jsonb;
  mth integer;
begin
  if not public.is_admin() then raise exception 'Only an admin can edit the sales plan'; end if;
  if p_months is null or jsonb_typeof(p_months) <> 'array' or jsonb_array_length(p_months) <> 12 then
    raise exception 'Expected 12 months';
  end if;
  insert into public.sales_plan_settings (year, week1_start, weeks, updated_at, updated_by)
  values (p_year, p_week1_start, p_weeks, now(), auth.uid())
  on conflict (year) do update
    set week1_start = excluded.week1_start, weeks = excluded.weeks, updated_at = now(), updated_by = auth.uid();
  for r in select * from jsonb_array_elements(p_months) loop
    mth := (r->>'month')::integer;
    insert into public.sales_plan_months (year, month, target, actual, updated_at, updated_by)
    values (p_year, mth, coalesce((r->>'target')::numeric, 0), nullif(r->>'actual','')::numeric, now(), auth.uid())
    on conflict (year, month) do update
      set target = excluded.target, actual = excluded.actual, updated_at = now(), updated_by = auth.uid();
  end loop;
end $$;

revoke all on function public.get_sales_plan(integer) from public, anon;
revoke all on function public.save_sales_plan(integer, date, integer, jsonb) from public, anon;
grant execute on function public.get_sales_plan(integer) to authenticated;
grant execute on function public.save_sales_plan(integer, date, integer, jsonb) to authenticated;

-- Seed 2027. PLACEHOLDER: monthly targets are copied from the 2026 targets. Replace in the app.
-- Week 1 = Monday 4 Jan 2027 (ISO), 52 weeks.
insert into public.sales_plan_settings (year, week1_start, weeks) values (2027, date '2027-01-04', 52)
  on conflict (year) do nothing;
insert into public.sales_plan_months (year, month, target)
select 2027, g.m, (array[170000,170000,170000,170000,170000,160000,160000,170000,170000,160000,160000,170000])[g.m]
from generate_series(1,12) as g(m)
on conflict (year, month) do nothing;
