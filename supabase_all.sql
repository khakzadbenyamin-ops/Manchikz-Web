-- منچیکز: نصب کامل. کل فایل رو یک‌جا در Supabase > SQL Editor اجرا کن.
-- این فایل رو روی GitHub عمومی آپلود نکن (بخش کد هدیه داخلشه).

-- حذف تابع‌های قبلی (داده‌ای پاک نمی‌شه) تا نسخه‌ی اصلی جاشون بشینه
do $$ declare f record; begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname in ('mk_card','mk_uid','mk_blocked','mk_post','set_username','my_profile','search_users','profile_get','contact_set','user_block','friend_request','friend_respond','friend_requests_list','friends_list','contacts_list','dm_fetch','dm_send','dm_list','dm_report','chat_fetch','chat_send','chat_members','chat_report','chat_block','chat_unblock_all','room_hello','room_people')
  loop execute format('drop function %s', f.sig); end loop;
end $$;


-- ===== global_chat =====
-- MANCHIKZ global chat. Run once in Supabase > SQL Editor.
create schema if not exists private;

create table if not exists private.chat_messages (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  name text not null,
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now()
);
create index if not exists chat_messages_user_time on private.chat_messages (user_id, created_at);
create table if not exists private.chat_blocks (
  blocker uuid not null references auth.users(id) on delete cascade,
  blocked uuid not null references auth.users(id) on delete cascade,
  primary key (blocker, blocked)
);
create table if not exists private.chat_reports (
  message_id bigint not null references private.chat_messages(id) on delete cascade,
  reporter uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (message_id, reporter)
);
alter table private.chat_messages enable row level security;
alter table private.chat_blocks enable row level security;
alter table private.chat_reports enable row level security;

-- last 50 messages, without blocked users and messages reported by 3+ people
create or replace function public.chat_fetch()
returns table (id bigint, name text, body text, created_at timestamptz, mine boolean)
language sql security definer set search_path = ''
as $$
  select t.id, t.name, t.body, t.created_at, t.mine from (
    select m.id, m.name, m.body, m.created_at, m.user_id = auth.uid() as mine
    from private.chat_messages m
    where auth.uid() is not null
      and not exists (select 1 from private.chat_blocks b
                      where b.blocker = auth.uid() and b.blocked = m.user_id)
      and (select count(*) from private.chat_reports r where r.message_id = m.id) < 3
    order by m.id desc limit 50
  ) t order by t.id;
$$;

-- one message per 2 seconds, 20 per minute
create or replace function public.chat_send(p_body text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_body text := btrim(p_body);
  v_name text;
begin
  if v_uid is null or v_body is null or char_length(v_body) not between 1 and 500 then
    return jsonb_build_object('status','invalid');
  end if;
  perform pg_advisory_xact_lock(hashtext('chat' || v_uid::text));
  if exists (select 1 from private.chat_messages m
             where m.user_id = v_uid and m.created_at > now() - interval '2 seconds')
     or (select count(*) from private.chat_messages m
         where m.user_id = v_uid and m.created_at > now() - interval '1 minute') >= 20 then
    return jsonb_build_object('status','slow');
  end if;
  select left(coalesce(nullif(btrim(u.raw_user_meta_data->>'nickname'), ''),
                       nullif(btrim(u.raw_user_meta_data->>'full_name'), ''),
                       'بازیکن'), 30)
    into v_name from auth.users u where u.id = v_uid;
  insert into private.chat_messages (user_id, name, body) values (v_uid, v_name, v_body);
  return jsonb_build_object('status','ok');
end $$;

create or replace function public.chat_report(p_id bigint)
returns void language sql security definer set search_path = ''
as $$
  insert into private.chat_reports (message_id, reporter)
  select m.id, auth.uid() from private.chat_messages m
  where m.id = p_id and auth.uid() is not null and m.user_id <> auth.uid()
  on conflict do nothing;
$$;

create or replace function public.chat_block(p_id bigint)
returns void language sql security definer set search_path = ''
as $$
  insert into private.chat_blocks (blocker, blocked)
  select auth.uid(), m.user_id from private.chat_messages m
  where m.id = p_id and auth.uid() is not null and m.user_id <> auth.uid()
  on conflict do nothing;
$$;

create or replace function public.chat_unblock_all()
returns void language sql security definer set search_path = ''
as $$
  delete from private.chat_blocks b where b.blocker = auth.uid();
$$;

revoke all on function public.chat_fetch(), public.chat_send(text), public.chat_report(bigint),
  public.chat_block(bigint), public.chat_unblock_all() from public, anon;
grant execute on function public.chat_fetch(), public.chat_send(text), public.chat_report(bigint),
  public.chat_block(bigint), public.chat_unblock_all() to authenticated;


-- ===== chat_update =====
-- MANCHIKZ: sender photos and member count. Run once, AFTER global_chat.sql.
drop function if exists public.chat_fetch();

create function public.chat_fetch()
returns table (id bigint, name text, body text, created_at timestamptz, mine boolean, avatar text)
language sql security definer set search_path = ''
as $$
  select t.id, t.name, t.body, t.created_at, t.mine, t.avatar from (
    select m.id, m.name, m.body, m.created_at, m.user_id = auth.uid() as mine,
           -- only Google photo links are passed to other players
           case when u.raw_user_meta_data->>'avatar_url' like 'https://lh3.googleusercontent.com/%'
                then u.raw_user_meta_data->>'avatar_url' end as avatar
    from private.chat_messages m
    join auth.users u on u.id = m.user_id
    where auth.uid() is not null
      and not exists (select 1 from private.chat_blocks b
                      where b.blocker = auth.uid() and b.blocked = m.user_id)
      and (select count(*) from private.chat_reports r where r.message_id = m.id) < 3
    order by m.id desc limit 50
  ) t order by t.id;
$$;

create or replace function public.chat_members()
returns bigint language sql security definer set search_path = ''
as $$
  select count(*) from auth.users where auth.uid() is not null;
$$;

revoke all on function public.chat_fetch(), public.chat_members() from public, anon;
grant execute on function public.chat_fetch(), public.chat_members() to authenticated;


-- ===== social =====
-- MANCHIKZ social features. Run once, AFTER global_chat.sql.
create schema if not exists private;

create table if not exists private.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique check (username ~ '^[a-z0-9_]{3,20}$')
);
create table if not exists private.friend_requests (
  from_id uuid not null references auth.users(id) on delete cascade,
  to_id uuid not null references auth.users(id) on delete cascade,
  accepted boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (from_id, to_id), check (from_id <> to_id)
);
create table if not exists private.contacts (
  owner_id uuid not null references auth.users(id) on delete cascade,
  contact_id uuid not null references auth.users(id) on delete cascade,
  primary key (owner_id, contact_id)
);
create table if not exists private.dms (
  id bigint generated always as identity primary key,
  sender uuid not null references auth.users(id) on delete cascade,
  recipient uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now()
);
create index if not exists dms_pair on private.dms (sender, recipient, id);
create table if not exists private.dm_reports (
  message_id bigint not null references private.dms(id) on delete cascade,
  reporter uuid not null references auth.users(id) on delete cascade,
  primary key (message_id, reporter)
);
create table if not exists private.room_seats (
  room text not null, seat int not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  seen timestamptz not null default now(),
  primary key (room, seat)
);
alter table private.profiles enable row level security;
alter table private.friend_requests enable row level security;
alter table private.contacts enable row level security;
alter table private.dms enable row level security;
alter table private.dm_reports enable row level security;
alter table private.room_seats enable row level security;

-- helpers (private schema: not callable from the game)
create or replace function private.dname(p uuid) returns text
language sql stable set search_path = '' as $$
  select left(coalesce(nullif(btrim(u.raw_user_meta_data->>'nickname'), ''),
                       nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), 'بازیکن'), 30)
  from auth.users u where u.id = p;
$$;
create or replace function private.pic(p uuid) returns text
language sql stable set search_path = '' as $$
  select case when u.raw_user_meta_data->>'avatar_url' like 'https://lh3.googleusercontent.com/%'
              then u.raw_user_meta_data->>'avatar_url' end
  from auth.users u where u.id = p;
$$;
create or replace function private.uid_of(p text) returns uuid
language sql stable set search_path = '' as $$
  select user_id from private.profiles where username = lower(p);
$$;
create or replace function private.is_blocked(a uuid, b uuid) returns boolean
language sql stable set search_path = '' as $$
  select exists (select 1 from private.chat_blocks
                 where (blocker = a and blocked = b) or (blocker = b and blocked = a));
$$;

create or replace function public.my_profile() returns jsonb
language sql security definer set search_path = '' as $$
  select jsonb_build_object('username',
    (select username from private.profiles where user_id = auth.uid()));
$$;

create or replace function public.set_username(p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid();
begin
  if me is null or p_name is null or p_name !~ '^[a-z0-9_]{3,20}$' then
    return jsonb_build_object('status','invalid'); end if;
  insert into private.profiles (user_id, username) values (me, p_name)
    on conflict (user_id) do update set username = excluded.username;
  return jsonb_build_object('status','ok');
exception when unique_violation then
  return jsonb_build_object('status','taken');
end $$;

create or replace function public.search_users(p_q text)
returns table (username text, name text, avatar text)
language sql security definer set search_path = '' as $$
  select p.username, private.dname(p.user_id), private.pic(p.user_id)
  from private.profiles p
  where auth.uid() is not null and p.user_id <> auth.uid()
    and char_length(p_q) >= 3 and starts_with(p.username, lower(p_q))
    and not private.is_blocked(auth.uid(), p.user_id)
  order by p.username limit 10;
$$;

create or replace function public.profile_get(p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); v uuid := private.uid_of(p_name); st text := 'none';
begin
  if me is null or v is null or exists (select 1 from private.chat_blocks where blocker = v and blocked = me) then
    return jsonb_build_object('status','none'); end if;
  if exists (select 1 from private.friend_requests where accepted
             and ((from_id = me and to_id = v) or (from_id = v and to_id = me))) then st := 'friends';
  elsif exists (select 1 from private.friend_requests where from_id = me and to_id = v) then st := 'sent';
  elsif exists (select 1 from private.friend_requests where from_id = v and to_id = me) then st := 'incoming';
  end if;
  return jsonb_build_object('username', lower(p_name), 'name', private.dname(v), 'avatar', private.pic(v),
    'bio', (select left(u.raw_user_meta_data->>'bio', 70) from auth.users u where u.id = v),
    'state', st,
    'contact', exists (select 1 from private.contacts where owner_id = me and contact_id = v),
    'blocked', exists (select 1 from private.chat_blocks where blocker = me and blocked = v));
end $$;

create or replace function public.friend_request(p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); v uuid := private.uid_of(p_name);
begin
  if me is null or v is null or v = me then return jsonb_build_object('status','none'); end if;
  if private.is_blocked(me, v) then return jsonb_build_object('status','blocked'); end if;
  if not exists (select 1 from private.profiles where user_id = me) then
    return jsonb_build_object('status','nouser'); end if;
  -- they already asked me: accept
  update private.friend_requests set accepted = true where from_id = v and to_id = me;
  if found then
    insert into private.contacts values (me, v), (v, me) on conflict do nothing;
    return jsonb_build_object('status','friends');
  end if;
  if (select count(*) from private.friend_requests
      where from_id = me and created_at > now() - interval '1 day') >= 30 then
    return jsonb_build_object('status','limit'); end if;
  insert into private.friend_requests (from_id, to_id) values (me, v) on conflict do nothing;
  if not found then return jsonb_build_object('status','already'); end if;
  return jsonb_build_object('status','sent');
end $$;

create or replace function public.friend_respond(p_name text, p_accept boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); v uuid := private.uid_of(p_name);
begin
  if p_accept then
    update private.friend_requests set accepted = true where from_id = v and to_id = me;
    if found then insert into private.contacts values (me, v), (v, me) on conflict do nothing; end if;
  else
    delete from private.friend_requests where from_id = v and to_id = me and not accepted;
  end if;
  return jsonb_build_object('status','ok');
end $$;

create or replace function public.friend_requests_list()
returns table (username text, name text, avatar text)
language sql security definer set search_path = '' as $$
  select p.username, private.dname(p.user_id), private.pic(p.user_id)
  from private.friend_requests r join private.profiles p on p.user_id = r.from_id
  where r.to_id = auth.uid() and not r.accepted and not private.is_blocked(auth.uid(), r.from_id)
  order by r.created_at desc limit 50;
$$;

create or replace function public.friends_list()
returns table (username text, name text, avatar text)
language sql security definer set search_path = '' as $$
  select p.username, private.dname(p.user_id), private.pic(p.user_id)
  from private.friend_requests r
  join private.profiles p on p.user_id = case when r.from_id = auth.uid() then r.to_id else r.from_id end
  where r.accepted and auth.uid() in (r.from_id, r.to_id) and not private.is_blocked(auth.uid(), p.user_id)
  order by p.username;
$$;

create or replace function public.contacts_list()
returns table (username text, name text, avatar text)
language sql security definer set search_path = '' as $$
  select p.username, private.dname(p.user_id), private.pic(p.user_id)
  from private.contacts c join private.profiles p on p.user_id = c.contact_id
  where c.owner_id = auth.uid() and not private.is_blocked(auth.uid(), c.contact_id)
  order by p.username;
$$;

create or replace function public.contact_set(p_name text, p_on boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); v uuid := private.uid_of(p_name);
begin
  if me is null or v is null or v = me then return jsonb_build_object('status','none'); end if;
  if p_on then insert into private.contacts values (me, v) on conflict do nothing;
  else delete from private.contacts where owner_id = me and contact_id = v; end if;
  return jsonb_build_object('status','ok');
end $$;

create or replace function public.user_block(p_name text, p_on boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); v uuid := private.uid_of(p_name);
begin
  if me is null or v is null or v = me then return jsonb_build_object('status','none'); end if;
  if p_on then insert into private.chat_blocks values (me, v) on conflict do nothing;
  else delete from private.chat_blocks where blocker = me and blocked = v; end if;
  return jsonb_build_object('status','ok');
end $$;

create or replace function public.dm_send(p_name text, p_body text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); v uuid := private.uid_of(p_name); b text := btrim(p_body);
begin
  if me is null or v is null or v = me or b is null or char_length(b) not between 1 and 500 then
    return jsonb_build_object('status','none'); end if;
  if private.is_blocked(me, v) then return jsonb_build_object('status','blocked'); end if;
  perform pg_advisory_xact_lock(hashtext('dm' || me::text));
  if (select count(*) from private.dms where sender = me and created_at > now() - interval '1 minute') >= 20 then
    return jsonb_build_object('status','slow'); end if;
  -- at most 10 different new people per day
  if not exists (select 1 from private.dms where sender = me and recipient = v)
     and (select count(distinct recipient) from private.dms
          where sender = me and created_at > now() - interval '1 day') >= 10 then
    return jsonb_build_object('status','slow'); end if;
  insert into private.dms (sender, recipient, body) values (me, v, b);
  return jsonb_build_object('status','ok');
end $$;

create or replace function public.dm_fetch(p_name text)
returns table (id bigint, name text, body text, created_at timestamptz, mine boolean)
language sql security definer set search_path = '' as $$
  select t.id, t.name, t.body, t.created_at, t.mine from (
    select d.id, private.dname(d.sender) as name, d.body, d.created_at, d.sender = auth.uid() as mine
    from private.dms d
    where (d.sender = auth.uid() and d.recipient = private.uid_of(p_name))
       or (d.recipient = auth.uid() and d.sender = private.uid_of(p_name))
    order by d.id desc limit 50
  ) t order by t.id;
$$;

create or replace function public.dm_list()
returns table (username text, name text, avatar text, body text)
language sql security definer set search_path = '' as $$
  select p.username, private.dname(x.other), private.pic(x.other), x.body from (
    select distinct on (o.other) o.other, o.body, o.id from (
      select case when d.sender = auth.uid() then d.recipient else d.sender end as other, d.body, d.id
      from private.dms d where auth.uid() in (d.sender, d.recipient)
    ) o order by o.other, o.id desc
  ) x join private.profiles p on p.user_id = x.other
  where not private.is_blocked(auth.uid(), x.other)
  order by x.id desc limit 30;
$$;

create or replace function public.dm_report(p_id bigint) returns void
language sql security definer set search_path = '' as $$
  insert into private.dm_reports
  select d.id, auth.uid() from private.dms d where d.id = p_id and d.recipient = auth.uid()
  on conflict do nothing;
$$;

create or replace function public.room_hello(p_room text, p_seat int) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or char_length(p_room) > 40 or p_seat not between 0 and 7 then return; end if;
  delete from private.room_seats where seen < now() - interval '3 hours' or (room = p_room and user_id = auth.uid());
  insert into private.room_seats (room, seat, user_id) values (p_room, p_seat, auth.uid())
    on conflict (room, seat) do update set user_id = excluded.user_id, seen = now();
end $$;

-- only someone who is in the room can list it
create or replace function public.room_people(p_room text)
returns table (seat int, username text)
language sql security definer set search_path = '' as $$
  select r.seat, p.username from private.room_seats r join private.profiles p on p.user_id = r.user_id
  where r.room = p_room and r.seen > now() - interval '3 hours'
    and exists (select 1 from private.room_seats m where m.room = p_room and m.user_id = auth.uid());
$$;

drop function if exists public.chat_fetch();
create function public.chat_fetch()
returns table (id bigint, name text, body text, created_at timestamptz, mine boolean, avatar text, username text)
language sql security definer set search_path = '' as $$
  select t.id, t.name, t.body, t.created_at, t.mine, t.avatar, t.username from (
    select m.id, m.name, m.body, m.created_at, m.user_id = auth.uid() as mine,
           private.pic(m.user_id) as avatar, p.username
    from private.chat_messages m left join private.profiles p on p.user_id = m.user_id
    where auth.uid() is not null
      and not exists (select 1 from private.chat_blocks b where b.blocker = auth.uid() and b.blocked = m.user_id)
      and (select count(*) from private.chat_reports r where r.message_id = m.id) < 3
    order by m.id desc limit 50
  ) t order by t.id;
$$;

create or replace function public.chat_members() returns bigint
language sql security definer set search_path = '' as $$
  select count(*) from auth.users where auth.uid() is not null;
$$;

-- only signed-in players may call these
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname in ('my_profile','set_username','search_users','profile_get',
      'friend_request','friend_respond','friend_requests_list','friends_list','contacts_list','contact_set',
      'user_block','dm_send','dm_fetch','dm_list','dm_report','room_hello','room_people','chat_fetch','chat_members')
  loop
    execute format('revoke all on function %s from public, anon', f.sig);
    execute format('grant execute on function %s to authenticated', f.sig);
  end loop;
end $$;


-- ===== gift_codes =====
-- MANCHIKZ gift codes. Run once in Supabase > SQL Editor.
-- Do NOT upload this file to the public GitHub repo.
create schema if not exists private;

create table if not exists private.gift_codes (
  code_hash text primary key,
  pts bigint not null,
  coins bigint not null default 0
);
create table if not exists private.gift_redemptions (
  user_id uuid not null references auth.users(id) on delete cascade,
  code_hash text not null references private.gift_codes(code_hash) on delete cascade,
  redeemed_at timestamptz not null default now(),
  primary key (user_id, code_hash)
);
create table if not exists private.gift_attempts (
  user_id uuid not null references auth.users(id) on delete cascade,
  tried_at timestamptz not null default now()
);
alter table private.gift_codes enable row level security;
alter table private.gift_redemptions enable row level security;
alter table private.gift_attempts enable row level security;

insert into private.gift_codes (code_hash, pts, coins) values
  ('bbeb2ed9f63311f30354fc26209cc9e863aeae7302d53cf54dacd4ab8e0653c0', 100000000, 150000),
  ('080e762eedc31ee724d0b9d6910a11a7b01ced2df9c2166a774420f28bff81cc', 10000, 0),
  ('821e9de44aef3c16afff3232b636679ff3596f1c265b2431b6dd66c19c084276', 30000, 300)
on conflict (code_hash) do update set pts = excluded.pts, coins = excluded.coins;

create or replace function public.redeem_gift(p_code text)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_gift private.gift_codes%rowtype;
begin
  if v_uid is null then return jsonb_build_object('status','login'); end if;
  perform pg_advisory_xact_lock(hashtext(v_uid::text));
  if (select count(*) from private.gift_attempts
      where user_id = v_uid and tried_at > now() - interval '1 hour') >= 10 then
    return jsonb_build_object('status','limit');
  end if;
  insert into private.gift_attempts (user_id) values (v_uid);
  select * into v_gift from private.gift_codes
    where code_hash = encode(sha256(convert_to(lower(trim(p_code)), 'UTF8')), 'hex');
  if not found then return jsonb_build_object('status','invalid'); end if;
  insert into private.gift_redemptions (user_id, code_hash)
    values (v_uid, v_gift.code_hash) on conflict do nothing;
  if not found then return jsonb_build_object('status','used'); end if;
  return jsonb_build_object('status','ok','pts',v_gift.pts,'coins',v_gift.coins);
end $$;

revoke all on function public.redeem_gift(text) from public, anon;
grant execute on function public.redeem_gift(text) to authenticated;


-- ===== supabase_groups =====
-- گروه و کانال منچیکز: کل این فایل رو یک بار در Supabase > SQL Editor اجرا کن
create table if not exists public.mk_rooms(
  id bigint generated always as identity primary key,
  kind text not null check (kind in ('group','channel')),
  name text not null check (char_length(name) between 2 and 32),
  owner uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now());
create table if not exists public.mk_members(
  room_id bigint references public.mk_rooms(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  primary key (room_id,user_id));
create table if not exists public.mk_msgs(
  id bigint generated always as identity primary key,
  room_id bigint not null references public.mk_rooms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now());
create index if not exists mk_msgs_room on public.mk_msgs(room_id,id desc);

-- دسترسی مستقیم بسته است؛ فقط از طریق تابع‌ها
alter table public.mk_rooms enable row level security;
alter table public.mk_members enable row level security;
alter table public.mk_msgs enable row level security;

create or replace function public.mk_room_json(p_id bigint) returns jsonb
language sql stable security definer set search_path='' as $$
  select jsonb_build_object('id',r.id,'kind',r.kind,'name',r.name,
    'members',(select count(*) from public.mk_members m where m.room_id=r.id),
    'can_send', r.kind='group' or r.owner=auth.uid())
  from public.mk_rooms r where r.id=p_id $$;

create or replace function public.mk_room_create(p_kind text,p_name text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare v bigint;
begin
  if auth.uid() is null then return '{"status":"blocked"}'; end if;
  if (select count(*) from public.mk_rooms where owner=auth.uid())>=20 then return '{"status":"limit"}'; end if;
  insert into public.mk_rooms(kind,name,owner) values(p_kind,btrim(p_name),auth.uid()) returning id into v;
  insert into public.mk_members values(v,auth.uid());
  return jsonb_build_object('status','ok','room',public.mk_room_json(v));
end $$;

create or replace function public.mk_room_join(p_id bigint) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
  if auth.uid() is null or not exists(select 1 from public.mk_rooms where id=p_id) then return '{"status":"none"}'; end if;
  insert into public.mk_members values(p_id,auth.uid()) on conflict do nothing;
  return jsonb_build_object('status','ok','room',public.mk_room_json(p_id));
end $$;

create or replace function public.mk_room_search(p_q text) returns jsonb
language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(public.mk_room_json(t.id)),'[]'::jsonb) from (
    select id from public.mk_rooms
    where auth.uid() is not null and char_length(btrim(p_q))>=2 and position(lower(btrim(p_q)) in lower(name))>0
    order by name limit 20) t $$;

create or replace function public.mk_my_rooms() returns jsonb
language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(public.mk_room_json(room_id) order by room_id desc),'[]'::jsonb)
  from public.mk_members where user_id=auth.uid() $$;

create or replace function public.mk_room_fetch(p_id bigint) returns jsonb
language sql stable security definer set search_path='' as $$
  select coalesce(jsonb_agg(to_jsonb(t) order by t.id),'[]'::jsonb) from (
    select m.id,m.body,m.created_at, m.user_id=auth.uid() as mine,
      left(coalesce(u.raw_user_meta_data->>'nickname',u.raw_user_meta_data->>'full_name','بازیکن'),14) as name
    from public.mk_msgs m join auth.users u on u.id=m.user_id
    where m.room_id=p_id and exists(select 1 from public.mk_members x where x.room_id=p_id and x.user_id=auth.uid())
    order by m.id desc limit 100) t $$;

create or replace function public.mk_room_send(p_id bigint,p_body text) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
  if not exists(select 1 from public.mk_members m join public.mk_rooms r on r.id=m.room_id
     where m.room_id=p_id and m.user_id=auth.uid() and (r.kind='group' or r.owner=auth.uid()))
  then return '{"status":"blocked"}'; end if;
  if exists(select 1 from public.mk_msgs where user_id=auth.uid() and created_at>now()-interval '1 second')
  then return '{"status":"slow"}'; end if;
  insert into public.mk_msgs(room_id,user_id,body) values(p_id,auth.uid(),btrim(p_body));
  return '{"status":"ok"}';
end $$;

revoke execute on function public.mk_room_json(bigint),public.mk_room_create(text,text),public.mk_room_join(bigint),
  public.mk_room_search(text),public.mk_my_rooms(),public.mk_room_fetch(bigint),public.mk_room_send(bigint,text) from public,anon;
grant execute on function public.mk_room_create(text,text),public.mk_room_join(bigint),public.mk_room_search(text),
  public.mk_my_rooms(),public.mk_room_fetch(bigint),public.mk_room_send(bigint,text) to authenticated;


-- ===== ویس و تماس صوتی =====
create table if not exists private.voices (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references auth.users(id) on delete cascade,
  mime text not null check (mime ~ '^audio/(webm|mp4|ogg)'),
  data text not null check (char_length(data) between 100 and 700000),
  created_at timestamptz not null default now()
);
create index if not exists voices_owner on private.voices (owner, created_at);
create table if not exists private.calls (
  callee uuid primary key references auth.users(id) on delete cascade,
  caller uuid not null references auth.users(id) on delete cascade,
  peer text not null,
  at timestamptz not null default now()
);
alter table private.voices enable row level security;
alter table private.calls enable row level security;

create or replace function public.voice_put(p_mime text, p_data text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  if auth.uid() is null then return jsonb_build_object('status','invalid'); end if;
  perform pg_advisory_xact_lock(hashtext('voice' || auth.uid()::text));
  if (select count(*) from private.voices where owner = auth.uid() and created_at > now() - interval '1 minute') >= 6
     or (select count(*) from private.voices where owner = auth.uid() and created_at > now() - interval '1 day') >= 100 then
    return jsonb_build_object('status','slow'); end if;
  insert into private.voices (owner, mime, data) values (auth.uid(), p_mime, p_data) returning id into v;
  return jsonb_build_object('status','ok','id',v);
end $$;

-- شناسه‌ی ویس تصادفیه و فقط کسی که پیام رو می‌بینه اون رو داره
create or replace function public.voice_get(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('mime', mime, 'data', data) from private.voices where id = p_id and auth.uid() is not null;
$$;

-- تماس فقط بین دوست‌ها
create or replace function public.call_invite(p_name text, p_peer text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := auth.uid(); v uuid := private.uid_of(p_name);
begin
  if me is null or v is null or v = me or char_length(p_peer) > 80 then return jsonb_build_object('status','none'); end if;
  if private.is_blocked(me, v) or not exists (select 1 from private.friend_requests where accepted
      and ((from_id = me and to_id = v) or (from_id = v and to_id = me))) then
    return jsonb_build_object('status','notfriend'); end if;
  insert into private.calls (callee, caller, peer) values (v, me, p_peer)
    on conflict (callee) do update set caller = excluded.caller, peer = excluded.peer, at = now()
    where private.calls.at < now() - interval '45 seconds' or private.calls.caller = excluded.caller;
  if not found then return jsonb_build_object('status','busy'); end if;
  return jsonb_build_object('status','ok');
end $$;

create or replace function public.call_check() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce((select jsonb_build_object('username', p.username, 'name', private.dname(c.caller), 'peer', c.peer)
    from private.calls c join private.profiles p on p.user_id = c.caller
    where c.callee = auth.uid() and c.at > now() - interval '45 seconds'
      and not private.is_blocked(c.callee, c.caller)), '{}'::jsonb);
$$;

create or replace function public.call_end(p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  delete from private.calls where (caller = auth.uid() and callee = private.uid_of(p_name))
    or (callee = auth.uid() and caller = private.uid_of(p_name));
  return jsonb_build_object('status','ok');
end $$;

revoke all on function public.voice_put(text,text), public.voice_get(uuid), public.call_invite(text,text),
  public.call_check(), public.call_end(text) from public, anon;
grant execute on function public.voice_put(text,text), public.voice_get(uuid), public.call_invite(text,text),
  public.call_check(), public.call_end(text) to authenticated;

notify pgrst, 'reload schema';
