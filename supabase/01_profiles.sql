-- Step 1: member accounts with Owner approval.
-- Run in Supabase: Dashboard > SQL Editor > New query > paste > Run.
-- Safe to run again.
--
-- How it works:
--   * Anyone can create an account on the sign-in page with their full name,
--     role, phone/WhatsApp and services. Their profile starts as 'pending'.
--   * Emails in owner_emails are approved automatically and get the Owner role.
--   * The Owner approves or rejects pending members in the tracker's Team tab.
--     Only approved members can use the tracker.

-- 1. Owner emails -----------------------------------------------------------

create table if not exists public.owner_emails (
  email text primary key check (email = lower(email))
);

alter table public.owner_emails enable row level security;
-- No policies: the browser cannot read or change this list.

insert into public.owner_emails (email) values
  ('shaffedits.dev@gmail.com'),       -- owner emails
  ('shafeeq@shaffedits.com')
on conflict do nothing;

-- 2. Profiles -----------------------------------------------------------------

create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  email text not null unique,
  full_name text not null check (length(trim(full_name)) between 1 and 80),
  role_title text not null,
  phone text not null default '' check (length(phone) <= 30),
  services text[] not null default '{}',
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  is_owner boolean not null default false,
  -- Key the app uses to match tasks: 'Owner' for the owner, otherwise the full name.
  viewer text generated always as (case when is_owner then 'Owner' else full_name end) stored,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references auth.users (id)
);

create index if not exists profiles_status_idx on public.profiles (status);

alter table public.profiles enable row level security;

-- True when the signed-in user is an approved owner. security definer avoids RLS recursion.
create or replace function public.is_owner()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce((select is_owner and status = 'approved' from public.profiles where id = auth.uid()), false);
$$;

revoke all on function public.is_owner() from public;
grant execute on function public.is_owner() to authenticated;

-- Read: your own profile; the owner reads everyone's.
drop policy if exists "profiles: read own or owner reads all" on public.profiles;
create policy "profiles: read own or owner reads all"
  on public.profiles for select
  to authenticated
  using (id = auth.uid() or public.is_owner());

-- Update: only the owner (to approve, reject or fix details). Members cannot approve themselves.
drop policy if exists "profiles: owner updates" on public.profiles;
create policy "profiles: owner updates"
  on public.profiles for update
  to authenticated
  using (public.is_owner())
  with check (public.is_owner());

-- Signed-in users may read profiles (the policy above limits which rows).
-- Newer Supabase projects do not grant this by default.
grant select on public.profiles to authenticated;

-- The owner may change only these columns from the browser.
revoke update on public.profiles from authenticated;
grant update (full_name, role_title, phone, services, status, reviewed_at, reviewed_by) on public.profiles to authenticated;

-- No insert/delete policies: profiles are created by the trigger below and
-- removed when the auth user is deleted in the dashboard.

-- 3. Create the profile from the sign-up form ---------------------------------

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  m jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  em text := lower(new.email);
  is_own boolean := exists (select 1 from public.owner_emails where email = em);
  roles text[] := array['VIDEO EDITOR', 'WEB DEVELOPER & SEARCH MARKETING SPECIALIST',
                        'CONTENT & SOCIAL MEDIA COORDINATOR', 'GRAPHIC DESIGNER',
                        'WEB DEVELOPER & PAID SOCIAL INTERN', 'CONTENT & SOCIAL MEDIA INTERN'];
  allowed_services text[] := array['Content', 'Design', 'Video', 'Website', 'Meta Ads', 'Google Ads & SEO'];
  nm text := left(trim(coalesce(m->>'full_name', '')), 80);
  rl text := coalesce(m->>'role_title', '');
  ph text := left(trim(coalesce(m->>'phone', '')), 30);
  sv text[];
begin
  if nm = '' then nm := split_part(em, '@', 1); end if;
  if is_own then rl := 'Owner';
  elsif not (rl = any (roles)) then rl := 'Team member';
  end if;
  select coalesce(array_agg(x), '{}') into sv
  from jsonb_array_elements_text(coalesce(m->'services', '[]'::jsonb)) as x
  where x = any (allowed_services);

  insert into public.profiles (id, email, full_name, role_title, phone, services, status, is_owner)
  values (new.id, em, nm, rl, ph, sv, case when is_own then 'approved' else 'pending' end, is_own)
  on conflict (id) do nothing;

  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- 4. Accounts that existed before this file was run ---------------------------

insert into public.profiles (id, email, full_name, role_title, status, is_owner)
select u.id, lower(u.email),
       coalesce(nullif(trim(u.raw_user_meta_data->>'full_name'), ''), split_part(lower(u.email), '@', 1)),
       case when o.email is not null then 'Owner' else 'Team member' end,
       case when o.email is not null then 'approved' else 'pending' end,
       o.email is not null
from auth.users u
left join public.owner_emails o on o.email = lower(u.email)
on conflict (id) do nothing;

-- Make sure listed owners are approved owners (e.g. after editing owner_emails).
update public.profiles p
set is_owner = true, status = 'approved', role_title = 'Owner'
from public.owner_emails o
where o.email = p.email and (not p.is_owner or p.status <> 'approved');

-- Check: everyone with an account and their status.
select email, full_name, role_title, status, is_owner from public.profiles order by is_owner desc, created_at;
