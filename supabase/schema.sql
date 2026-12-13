-- IbraCheck database setup. Paste this whole file into Supabase > SQL Editor > New query > Run.
-- Safe to run more than once.

create extension if not exists pgcrypto;

-- ---------- helpers ----------
-- Turns 0544823484, +233544823484, 233 54 482 3484 into 233544823484
create or replace function public.norm_phone(p text) returns text
language sql immutable as $$
  select case
    when d ~ '^0[0-9]{9}$' then '233' || substr(d, 2)
    when d ~ '^233[0-9]{9}$' then d
    when d ~ '^[0-9]{9}$' then '233' || d
    else d end
  from (select regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g') as d) t;
$$;

-- ---------- tables ----------
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  whatsapp text not null,
  phone text not null,
  login_email text not null,
  consent boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists profiles_whatsapp_uq on public.profiles (whatsapp);
create index if not exists profiles_name_idx on public.profiles (lower(full_name));

create table if not exists public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);

create table if not exists public.questions (
  id bigserial primary key,
  module_key text not null,          -- see Admin > Questions, every module shows its key
  q text not null,
  opt_a text not null,
  opt_b text not null,
  opt_c text not null,
  opt_d text not null,
  correct char(1) not null check (correct in ('A','B','C','D')),
  created_at timestamptz not null default now()
);
create index if not exists questions_module_idx on public.questions (module_key);

create table if not exists public.messages (
  id bigserial primary key,
  user_id uuid default auth.uid() references auth.users(id) on delete set null,
  name text not null,
  whatsapp text not null,
  phone text,
  subject text,
  message text not null,
  source text not null default 'contact',   -- contact form or chatbot
  status text not null default 'new' check (status in ('new','replied')),
  created_at timestamptz not null default now()
);
create index if not exists messages_created_idx on public.messages (created_at desc);

-- ---------- new account => profile row ----------
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, full_name, whatsapp, phone, login_email, consent)
  values (
    new.id,
    trim(regexp_replace(coalesce(new.raw_user_meta_data->>'full_name', ''), '\s+', ' ', 'g')),
    public.norm_phone(new.raw_user_meta_data->>'whatsapp'),
    public.norm_phone(new.raw_user_meta_data->>'phone'),
    new.email,
    coalesce((new.raw_user_meta_data->>'consent')::boolean, false)
  );
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------- login by full name (or WhatsApp number) ----------
-- Returns the hidden login email for the account. If two students share a full name,
-- matches = 2 and email is null: the app then asks them to log in with their WhatsApp number.
create or replace function public.login_lookup(identifier text)
returns table (email text, matches int)
language plpgsql security definer set search_path = public as $$
declare
  ident text := trim(coalesce(identifier, ''));
  digits text := regexp_replace(ident, '[^0-9]', '', 'g');
  n int; e text;
begin
  if length(digits) >= 9 and ident !~ '[A-Za-z]' then
    select count(*), min(p.login_email) into n, e from profiles p
      where p.whatsapp = public.norm_phone(ident) or p.phone = public.norm_phone(ident);
  else
    select count(*), min(p.login_email) into n, e from profiles p
      where lower(regexp_replace(p.full_name, '\s+', ' ', 'g')) = lower(regexp_replace(ident, '\s+', ' ', 'g'));
  end if;
  return query select case when n = 1 then e else null end, n;
end $$;

-- ---------- admin check ----------
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where user_id = auth.uid());
$$;

-- ---------- question counts (what the module cards show) ----------
create or replace view public.question_counts as
  select module_key, count(*)::int as n from public.questions group by module_key;

-- ---------- security ----------
alter table public.profiles  enable row level security;
alter table public.admins    enable row level security;
alter table public.questions enable row level security;
alter table public.messages  enable row level security;

drop policy if exists profiles_self_read on public.profiles;
create policy profiles_self_read on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_admin());

drop policy if exists admins_self_read on public.admins;
create policy admins_self_read on public.admins for select to authenticated
  using (user_id = auth.uid());

drop policy if exists questions_read on public.questions;
create policy questions_read on public.questions for select to authenticated using (true);

drop policy if exists questions_admin_write on public.questions;
create policy questions_admin_write on public.questions for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- anyone (even not logged in) may SEND a message; only admins can read, mark or delete them
drop policy if exists messages_send on public.messages;
create policy messages_send on public.messages for insert to anon, authenticated
  with check (char_length(trim(message)) between 1 and 2000 and char_length(trim(name)) between 1 and 120
              and char_length(whatsapp) between 9 and 15 and status = 'new');
drop policy if exists messages_admin_read on public.messages;
create policy messages_admin_read on public.messages for select to authenticated using (public.is_admin());
drop policy if exists messages_admin_update on public.messages;
create policy messages_admin_update on public.messages for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists messages_admin_delete on public.messages;
create policy messages_admin_delete on public.messages for delete to authenticated using (public.is_admin());

revoke all on public.profiles, public.admins, public.questions, public.messages from anon;
grant insert on public.messages to anon, authenticated;
grant select, update, delete on public.messages to authenticated;
grant usage on sequence public.messages_id_seq to anon, authenticated;
grant select on public.profiles, public.admins, public.questions to authenticated;
grant insert, update, delete on public.questions to authenticated;
grant usage, select on sequence public.questions_id_seq to authenticated;
grant select on public.question_counts to authenticated;
grant execute on function public.login_lookup(text) to anon, authenticated;
grant execute on function public.is_admin() to authenticated;

-- ---------- make yourself the admin (run AFTER you have signed up on the site) ----------
-- insert into public.admins (user_id) select id from public.profiles where whatsapp = '233544823484' on conflict do nothing;
