-- ارسال عکس، گیف، فایل، آهنگ و ویدیو در پیوی و گروه
-- این فایل رو یک بار در Supabase > SQL Editor اجرا کن (بعد از supabase_all.sql)
create table if not exists private.media (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references auth.users(id) on delete cascade,
  mime text not null check (char_length(mime) between 3 and 100),
  data text not null check (char_length(data) between 4 and 700000),
  created_at timestamptz not null default now()
);
create index if not exists media_owner on private.media (owner, created_at);
alter table private.media enable row level security;

create or replace function public.media_put(p_mime text, p_data text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  if auth.uid() is null then return jsonb_build_object('status','invalid'); end if;
  perform pg_advisory_xact_lock(hashtext('media' || auth.uid()::text));
  if (select count(*) from private.media where owner = auth.uid() and created_at > now() - interval '1 minute') >= 10
     or (select count(*) from private.media where owner = auth.uid() and created_at > now() - interval '1 day') >= 60 then
    return jsonb_build_object('status','slow'); end if;
  insert into private.media (owner, mime, data) values (auth.uid(), p_mime, p_data) returning id into v;
  return jsonb_build_object('status','ok','id',v);
end $$;

-- شناسه تصادفیه و فقط کسی که پیام رو می‌بینه اون رو داره
create or replace function public.media_get(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('mime', mime, 'data', data) from private.media where id = p_id and auth.uid() is not null;
$$;

revoke all on function public.media_put(text,text), public.media_get(uuid) from public, anon;
grant execute on function public.media_put(text,text), public.media_get(uuid) to authenticated;
notify pgrst, 'reload schema';
