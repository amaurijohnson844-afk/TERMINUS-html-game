-- =====================================================================
-- TERMINUS online backend (Supabase / PostgreSQL)
-- Paste this whole file into Supabase -> SQL Editor -> New query -> Run.
-- It is safe to run again (it only creates things that are missing and
-- replaces the API function).
-- =====================================================================

create table if not exists public.t_accounts (
  username_lc  text primary key,
  username     text not null,
  hash         text not null,
  passcode     text not null,
  role         text not null default 'player',
  banned       boolean not null default false,
  user_id      bigint,
  tokens       text[] not null default '{}',
  created_at   timestamptz not null default now(),
  last_seen    timestamptz,
  progress     jsonb,
  progress_at  bigint not null default 0
);

create table if not exists public.t_kv (
  key         text primary key,
  value       jsonb,
  owner       text,
  updated_at  timestamptz not null default now()
);

-- Lock the tables: the browser can only reach them through t_api().
alter table public.t_accounts enable row level security;
alter table public.t_kv enable row level security;
revoke all on public.t_accounts from anon, authenticated;
revoke all on public.t_kv from anon, authenticated;

-- ---------- helpers ----------
create or replace function public.t_sha(s text) returns text
language sql immutable as $$ select encode(sha256(convert_to(s, 'UTF8')), 'hex') $$;

-- Same stretch as the game's tmStretch(): used only for the owner login.
create or replace function public.t_stretch(s text, salt text) returns text
language plpgsql immutable as $$
declare h text; i int;
begin
  h := public.t_sha('tm-' || salt || '-v1::' || s);
  for i in 1..4000 loop h := public.t_sha(h || s); end loop;
  return h;
end $$;

create or replace function public.t_public_user(a public.t_accounts, full_view boolean) returns jsonb
language sql stable as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'username', a.username,
    'role', a.role,
    'banned', a.banned,
    'userId', a.user_id,
    'createdAt', (extract(epoch from a.created_at) * 1000)::bigint,
    'passcode', case when full_view then a.passcode else null end
  ))
$$;

-- ---------- the single API entry point ----------
create or replace function public.t_api(op text, args jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  owner_name constant text := 'specter_prime';
  owner_pw   constant text := '3d625c0c15997faa02b3919cfeedfb2c864524ec971a844d1e58e5e0807e2aa7';
  owner_code constant text := 'd9290e2dcb9bfd9c1ad7a54ce409bb207a4429d8b33a8f360e5522e5b848a7e6';
  tok   text := coalesce(args->>'token', '');
  me    public.t_accounts;
  acc   public.t_accounts;
  uname text;
  ulc   text;
  k     text;
  v     jsonb;
  newtok text;
  staff boolean := false;
  res   jsonb;
begin
  -- who is calling?
  if tok <> '' then
    select * into me from t_accounts where tok = any(tokens) limit 1;
    if found then
      staff := me.role in ('owner','mod') and not me.banned;
      update t_accounts set last_seen = now() where username_lc = me.username_lc;
    end if;
  end if;

  -- ---------------- accounts ----------------
  if op = 'register' then
    uname := trim(coalesce(args->>'username',''));
    ulc := lower(uname);
    if uname !~ '^[A-Za-z0-9_\-]{3,24}$' then return jsonb_build_object('ok',false,'err','Invalid username.'); end if;
    if ulc = owner_name then return jsonb_build_object('ok',false,'err','That username is reserved.'); end if;
    if coalesce(args->>'hash','') = '' or coalesce(args->>'passcode','') = '' then
      return jsonb_build_object('ok',false,'err','Missing password.');
    end if;
    if exists(select 1 from t_accounts where username_lc = ulc) then
      return jsonb_build_object('ok',false,'err','That username is taken. Pick a unique name.');
    end if;
    newtok := encode(gen_random_uuid()::text::bytea, 'hex');
    insert into t_accounts(username_lc, username, hash, passcode, role, user_id, tokens, created_at, last_seen, progress, progress_at)
    values (ulc, uname, args->>'hash', upper(args->>'passcode'), 'player',
            nullif(args->>'userId','')::bigint, array[newtok],
            coalesce(to_timestamp(nullif(args->>'createdAt','')::double precision / 1000), now()), now(),
            args->'progress', coalesce(nullif(args->>'progressAt','')::bigint, 0))
    returning * into acc;
    return jsonb_build_object('ok',true,'token',newtok,'user',t_public_user(acc,true));

  elsif op = 'login' then
    ulc := lower(trim(coalesce(args->>'username','')));
    if ulc = owner_name then
      if t_stretch(coalesce(args->>'password',''),'pw') <> owner_pw
         or t_stretch(trim(coalesce(args->>'passcode','')),'code') <> owner_code then
        return jsonb_build_object('ok',false,'err','Wrong owner credentials.');
      end if;
      select * into acc from t_accounts where username_lc = ulc;
      if not found then
        insert into t_accounts(username_lc, username, hash, passcode, role)
        values (ulc, 'specter_prime', '-', 'OWNER', 'owner') returning * into acc;
      end if;
      -- only one owner ever
      update t_accounts set role = 'player' where role = 'owner' and username_lc <> ulc;
    else
      select * into acc from t_accounts where username_lc = ulc;
      if not found then return jsonb_build_object('ok',false,'err','No account with that username.','missing',true); end if;
      if acc.hash <> coalesce(args->>'hash','') then return jsonb_build_object('ok',false,'err','Wrong password.'); end if;
      if upper(acc.passcode) <> upper(trim(coalesce(args->>'passcode',''))) then
        return jsonb_build_object('ok',false,'err','Wrong passcode.');
      end if;
    end if;
    if acc.banned then return jsonb_build_object('ok',false,'err','This account is banned.'); end if;
    newtok := encode(gen_random_uuid()::text::bytea, 'hex');
    update t_accounts
       set tokens = (array[newtok] || tokens)[1:6],
           role = case when ulc = owner_name then 'owner' else role end,
           last_seen = now()
     where username_lc = ulc returning * into acc;
    return jsonb_build_object('ok',true,'token',newtok,'user',t_public_user(acc,true),
                              'progress',acc.progress,'progressAt',acc.progress_at);

  elsif op = 'whoami' then
    if me.username_lc is null then return jsonb_build_object('ok',false); end if;
    if me.banned then return jsonb_build_object('ok',false,'err','banned'); end if;
    return jsonb_build_object('ok',true,'user',t_public_user(me,true));

  elsif op = 'logout' then
    if me.username_lc is not null then
      update t_accounts set tokens = array_remove(tokens, tok) where username_lc = me.username_lc;
    end if;
    return jsonb_build_object('ok',true);

  elsif op = 'ping' then
    return jsonb_build_object('ok', me.username_lc is not null);

  -- ---------------- progress ----------------
  elsif op = 'progress_get' then
    if me.username_lc is null then return jsonb_build_object('ok',false); end if;
    return jsonb_build_object('ok',true,'progress',me.progress,'progressAt',me.progress_at);

  elsif op = 'progress_set' then
    ulc := lower(coalesce(nullif(args->>'username',''), me.username_lc));
    if me.username_lc is null then return jsonb_build_object('ok',false,'err','auth'); end if;
    if ulc <> me.username_lc and not staff then return jsonb_build_object('ok',false,'err','forbidden'); end if;
    if octet_length((args->'progress')::text) > 2000000 then return jsonb_build_object('ok',false,'err','too big'); end if;
    update t_accounts set progress = args->'progress',
                          progress_at = coalesce(nullif(args->>'progressAt','')::bigint, (extract(epoch from now())*1000)::bigint)
     where username_lc = ulc;
    return jsonb_build_object('ok', found);

  elsif op = 'admin_users' then
    if not staff then return jsonb_build_object('ok',false,'err','forbidden'); end if;
    select coalesce(jsonb_agg(jsonb_build_object(
             'username', a.username, 'role', a.role, 'banned', a.banned, 'userId', a.user_id,
             'createdAt', (extract(epoch from a.created_at)*1000)::bigint,
             'lastSeen', (extract(epoch from a.last_seen)*1000)::bigint,
             'coins', coalesce((a.progress->>'coins')::numeric, 0),
             'spectors', coalesce((a.progress->>'spectors')::numeric, 0),
             'clears', coalesce((select count(*) from jsonb_object_keys(coalesce(a.progress->'cleared','{}'::jsonb))), 0),
             'passcode', case when me.role = 'owner' then a.passcode else null end
           ) order by a.last_seen desc nulls last), '[]'::jsonb)
      into res from t_accounts a;
    return jsonb_build_object('ok',true,'users',res,'now',(extract(epoch from now())*1000)::bigint);

  elsif op = 'admin_progress_get' then
    if not staff then return jsonb_build_object('ok',false,'err','forbidden'); end if;
    select * into acc from t_accounts where username_lc = lower(coalesce(args->>'username',''));
    if not found then return jsonb_build_object('ok',false,'err','missing'); end if;
    return jsonb_build_object('ok',true,'progress',acc.progress,'progressAt',acc.progress_at);

  elsif op = 'admin_delete_user' then
    if me.role is distinct from 'owner' then return jsonb_build_object('ok',false,'err','forbidden'); end if;
    delete from t_accounts where username_lc = lower(coalesce(args->>'username','')) and role <> 'owner';
    return jsonb_build_object('ok', found);

  -- ---------------- shared key/value ----------------
  elsif op = 'get' then
    k := coalesce(args->>'key','');
    if k = 'users_index' then
      select coalesce(jsonb_agg(username order by created_at), '[]'::jsonb) into res from t_accounts;
      return jsonb_build_object('ok',true,'value',res);
    elsif k like 'user:%' then
      select * into acc from t_accounts where username_lc = lower(substr(k, 6));
      if not found then return jsonb_build_object('ok',true,'value',null); end if;
      return jsonb_build_object('ok',true,'value',
        t_public_user(acc, staff or acc.username_lc = me.username_lc));
    elsif k = 'levels_index' then
      select coalesce(jsonb_agg(substr(key, 7) order by updated_at), '[]'::jsonb) into res
        from t_kv where key like 'level:%';
      return jsonb_build_object('ok',true,'value',res);
    end if;
    select value into v from t_kv where key = k;
    return jsonb_build_object('ok',true,'value',v);

  elsif op = 'mget' then
    select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) into res
      from t_kv where key in (select jsonb_array_elements_text(coalesce(args->'keys','[]'::jsonb)));
    return jsonb_build_object('ok',true,'values',res);

  elsif op = 'set' then
    k := coalesce(args->>'key','');
    v := args->'value';
    if octet_length(coalesce(v::text,'')) > 3000000 then return jsonb_build_object('ok',false,'err','too big'); end if;

    if k = 'users_index' then
      return jsonb_build_object('ok',true);            -- derived from accounts

    elsif k like 'user:%' then
      ulc := lower(substr(k, 6));
      select * into acc from t_accounts where username_lc = ulc;
      if not found then
        return jsonb_build_object('ok',false,'err','use register');
      end if;
      if staff and ulc <> me.username_lc then
        if acc.role = 'owner' then return jsonb_build_object('ok',false,'err','forbidden'); end if;
        update t_accounts set
          role   = case when me.role = 'owner' and (v->>'role') in ('player','mod') then v->>'role' else role end,
          banned = coalesce((v->>'banned')::boolean, banned),
          tokens = case when coalesce((v->>'banned')::boolean,false) then '{}' else tokens end
        where username_lc = ulc;
        return jsonb_build_object('ok',true);
      elsif ulc = me.username_lc then
        update t_accounts set
          hash = case when coalesce(v->>'hash','') <> '' and ulc <> owner_name then v->>'hash' else hash end
        where username_lc = ulc;
        return jsonb_build_object('ok',true);
      end if;
      return jsonb_build_object('ok',false,'err','forbidden');

    elsif k = 'levels_index' then
      -- staff may remove levels by publishing a shorter index
      if staff then
        delete from t_kv where key like 'level:%'
          and substr(key, 7) not in (select jsonb_array_elements_text(coalesce(v,'[]'::jsonb)));
      end if;
      return jsonb_build_object('ok',true);

    elsif k like 'level:%' then
      if exists(select 1 from t_kv where key = k) then
        if not staff and (me.username_lc is null or
             (select owner from t_kv where key = k) is distinct from me.username_lc) then
          return jsonb_build_object('ok',false,'err','forbidden');
        end if;
        if v is null or v = 'null'::jsonb then delete from t_kv where key = k; return jsonb_build_object('ok',true); end if;
        update t_kv set value = v, updated_at = now() where key = k;
      else
        if me.username_lc is null then return jsonb_build_object('ok',false,'err','login required'); end if;
        insert into t_kv(key, value, owner) values (k, v, me.username_lc);
      end if;
      return jsonb_build_object('ok',true);

    elsif k like 'mainsong:%' or k like 'config:%' then
      if not staff then return jsonb_build_object('ok',false,'err','forbidden'); end if;

    elsif not (k like 'scores:%' or k like 'rating:%' or k like 'idseq:%' or k like 'pub:%') then
      return jsonb_build_object('ok',false,'err','unknown key');
    end if;

    if octet_length(coalesce(v::text,'')) > 400000 then return jsonb_build_object('ok',false,'err','too big'); end if;
    insert into t_kv(key, value, owner) values (k, v, me.username_lc)
      on conflict (key) do update set value = excluded.value, updated_at = now();
    return jsonb_build_object('ok',true);
  end if;

  return jsonb_build_object('ok',false,'err','unknown op');
end $$;

revoke all on function public.t_api(text, jsonb) from public;
grant execute on function public.t_api(text, jsonb) to anon, authenticated;
