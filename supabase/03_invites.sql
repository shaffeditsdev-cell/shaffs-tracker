-- Step 3: member work emails added by the owner.
-- Run after 01_profiles.sql. Dashboard > SQL Editor > New query > paste > Run.
-- Safe to run again.
--
-- The owner adds a member's work email, name and role in the Team tab. When that
-- person creates an account on the login page with that email, they are approved
-- straight away and get the details the owner entered. They choose their own password.
-- If they had already signed up and were waiting, adding their email approves them.

create table if not exists public.member_invites (
  email text primary key check (email = lower(trim(email)) and email like '%_@_%.__%' and length(email) <= 254),
  full_name text not null check (length(trim(full_name)) between 1 and 80),
  role_title text not null
    check (role_title in ('VIDEO EDITOR', 'WEB DEVELOPER & SEARCH MARKETING SPECIALIST',
                          'CONTENT & SOCIAL MEDIA COORDINATOR', 'GRAPHIC DESIGNER',
                          'WEB DEVELOPER & PAID SOCIAL INTERN', 'CONTENT & SOCIAL MEDIA INTERN')),
  phone text not null default '' check (length(phone) <= 30),
  services text[] not null default '{}'
    check (services <@ array['Content', 'Design', 'Video', 'Website', 'Meta Ads', 'Google Ads & SEO']),
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now()
);

alter table public.member_invites enable row level security;

-- Only the owner sees or changes this list.
drop policy if exists "invites: owner only" on public.member_invites;
create policy "invites: owner only" on public.member_invites for all to authenticated
  using (public.is_owner())
  with check (public.is_owner());

grant select, insert, delete on public.member_invites to authenticated;
revoke update on public.member_invites from authenticated;
grant update (full_name, role_title, phone, services) on public.member_invites to authenticated;

-- Sign-up: use the owner's details and approve when the email was added by the owner.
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
  inv public.member_invites%rowtype;
  roles text[] := array['VIDEO EDITOR', 'WEB DEVELOPER & SEARCH MARKETING SPECIALIST',
                        'CONTENT & SOCIAL MEDIA COORDINATOR', 'GRAPHIC DESIGNER',
                        'WEB DEVELOPER & PAID SOCIAL INTERN', 'CONTENT & SOCIAL MEDIA INTERN'];
  allowed_services text[] := array['Content', 'Design', 'Video', 'Website', 'Meta Ads', 'Google Ads & SEO'];
  nm text := left(trim(coalesce(m->>'full_name', '')), 80);
  rl text := coalesce(m->>'role_title', '');
  ph text := left(trim(coalesce(m->>'phone', '')), 30);
  sv text[];
  st text := 'pending';
begin
  select * into inv from public.member_invites where email = em;

  if nm = '' then nm := split_part(em, '@', 1); end if;
  if not (rl = any (roles)) then rl := 'Team member'; end if;
  select coalesce(array_agg(x), '{}') into sv
  from jsonb_array_elements_text(coalesce(m->'services', '[]'::jsonb)) as x
  where x = any (allowed_services);

  if is_own then
    rl := 'Owner';
    st := 'approved';
  elsif inv.email is not null then
    nm := inv.full_name;
    rl := inv.role_title;
    if inv.phone <> '' then ph := inv.phone; end if;
    if cardinality(inv.services) > 0 then sv := inv.services; end if;
    st := 'approved';
  end if;

  insert into public.profiles (id, email, full_name, role_title, phone, services, status, is_owner, reviewed_at)
  values (new.id, em, nm, rl, ph, sv, st, is_own, case when st = 'approved' then now() end)
  on conflict (id) do nothing;

  return new;
end;
$$;

-- Adding (or editing) an email for someone who already signed up approves them
-- and applies the owner's details.
create or replace function public.apply_invite()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.profiles p
  set full_name = new.full_name,
      role_title = new.role_title,
      phone = case when new.phone <> '' then new.phone else p.phone end,
      services = case when cardinality(new.services) > 0 then new.services else p.services end,
      status = 'approved',
      reviewed_at = now(),
      reviewed_by = auth.uid()
  where p.email = new.email and not p.is_owner;
  return new;
end;
$$;

drop trigger if exists member_invites_apply on public.member_invites;
create trigger member_invites_apply after insert or update on public.member_invites
  for each row execute function public.apply_invite();

-- Check: the table exists with row level security on.
select relname as table_name, relrowsecurity as rls_on
from pg_class
where relnamespace = 'public'::regnamespace and relname = 'member_invites';
