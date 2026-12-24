-- Dubai raffle: run once in Supabase SQL Editor. No secrets or user data go in GitHub.
begin;
create schema if not exists dubai_raffle;
revoke all on schema dubai_raffle from public, anon, authenticated;

create table if not exists dubai_raffle.admins(
  user_id uuid primary key references auth.users(id) on delete cascade
);
create table if not exists dubai_raffle.event(
  id integer primary key check(id=1),
  event_key text not null unique default substring(replace(gen_random_uuid()::text,'-',''),1,20),
  capacity integer not null default 60 check(capacity between 1 and 500),
  phase text not null default 'setup' check(phase in ('setup','open','closed','drawing','finished')),
  winner jsonb,
  reveal_at timestamptz
);
insert into dubai_raffle.event(id) values(1) on conflict(id) do nothing;
create table if not exists dubai_raffle.pairs(
  num integer primary key check(num between 1 and 500),
  first_name text not null, second_name text not null,
  first_norm text not null, second_norm text not null,
  receipt uuid not null unique default gen_random_uuid(),
  created_at timestamptz not null default now()
);
alter table dubai_raffle.admins enable row level security;
alter table dubai_raffle.event enable row level security;
alter table dubai_raffle.pairs enable row level security;
revoke all on all tables in schema dubai_raffle from public, anon, authenticated;

create or replace function dubai_raffle.require_admin() returns void
language plpgsql security definer set search_path=pg_catalog as $$
begin
  if auth.uid() is null or not exists(select 1 from dubai_raffle.admins where user_id=auth.uid()) then
    raise exception 'Админ рұқсаты жоқ.' using errcode='42501';
  end if;
end $$;
revoke all on function dubai_raffle.require_admin() from public, anon, authenticated;

create or replace function public.dubai_admin_state() returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare e dubai_raffle.event%rowtype; pairs jsonb;
begin
  perform dubai_raffle.require_admin();
  select * into e from dubai_raffle.event where id=1;
  select coalesce(jsonb_agg(jsonb_build_object('num',p.num,'first',p.first_name,'second',p.second_name) order by p.num),'[]'::jsonb)
  into pairs from dubai_raffle.pairs p;
  return jsonb_build_object('limit',e.capacity,'phase',case when e.phase='drawing' and e.reveal_at<=now() then 'finished' else e.phase end,'event',e.event_key,'pairs',pairs,'winner',e.winner,'serverNow',floor(extract(epoch from clock_timestamp())*1000)::bigint);
end $$;

create or replace function public.dubai_admin_action(p_action text, p_limit integer default null, p_num integer default null) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare e dubai_raffle.event%rowtype; win dubai_raffle.pairs%rowtype; reveal timestamptz;
begin
  perform dubai_raffle.require_admin();
  select * into e from dubai_raffle.event where id=1 for update;
  if e.phase='drawing' and e.reveal_at<=now() then
    update dubai_raffle.event set phase='finished' where id=1;
    e.phase:='finished';
  end if;
  case p_action
    when 'open' then
      if e.phase<>'setup' or p_limit is null or p_limit not between 1 and 500 then raise exception '1–500 нөмір таңдап, тіркеуді ашыңыз.'; end if;
      update dubai_raffle.event set phase='open',capacity=p_limit where id=1;
    when 'close' then
      if e.phase<>'open' then raise exception 'Тіркеу ашық емес.'; end if;
      update dubai_raffle.event set phase='closed' where id=1;
    when 'reopen' then
      if e.phase<>'closed' then raise exception 'Тіркеуді қайта ашу мүмкін емес.'; end if;
      update dubai_raffle.event set phase='open' where id=1;
    when 'remove' then
      if e.phase not in ('open','closed') then raise exception 'Тізімді өзгерту мүмкін емес.'; end if;
      delete from dubai_raffle.pairs where num=p_num;
    when 'reset' then
      if e.phase='drawing' then raise exception 'Жеребе әлі жүріп жатыр.'; end if;
      delete from dubai_raffle.pairs;
      update dubai_raffle.event set phase='setup',event_key=substring(replace(gen_random_uuid()::text,'-',''),1,20),winner=null,reveal_at=null where id=1;
    when 'draw' then
      if e.phase not in ('open','closed') then raise exception 'Жеребе бұрын өткізілген немесе тіркеу ашылмаған.'; end if;
      select * into win from dubai_raffle.pairs order by random() limit 1;
      if not found then raise exception 'Кемінде бір жұп тіркелсін.'; end if;
      reveal:=clock_timestamp()+interval '18 seconds';
      update dubai_raffle.event set phase='drawing',reveal_at=reveal,winner=jsonb_build_object('num',win.num,'names',jsonb_build_array(win.first_name,win.second_name),'revealAt',floor(extract(epoch from reveal)*1000)::bigint) where id=1;
    when 'reveal' then
      if e.phase='finished' then return jsonb_build_object('ok',true); end if;
      if e.phase<>'drawing' or clock_timestamp()<e.reveal_at then raise exception 'Жеребе әлі жүріп жатыр.'; end if;
      update dubai_raffle.event set phase='finished' where id=1;
    else raise exception 'Белгісіз әрекет.';
  end case;
  return jsonb_build_object('ok',true);
end $$;

create or replace function public.dubai_participant_state(p_event text) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare e dubai_raffle.event%rowtype; finished boolean; cnt integer;
begin
  select * into e from dubai_raffle.event where id=1;
  if p_event is null or p_event<>e.event_key then raise exception 'QR коды жарамсыз немесе ескі.' using errcode='42501'; end if;
  finished:=e.phase='finished' or (e.phase='drawing' and e.reveal_at<=now());
  select count(*) into cnt from dubai_raffle.pairs;
  return jsonb_build_object('phase',case when finished then 'finished' else e.phase end,'count',cnt,'limit',e.capacity,'winner',case when finished then e.winner else null end);
end $$;

create or replace function public.dubai_join(p_event text,p_first text,p_second text) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare e dubai_raffle.event%rowtype; a text; b text; an text; bn text; chosen integer; receipt_id uuid;
begin
  select * into e from dubai_raffle.event where id=1 for update;
  if p_event is null or p_event<>e.event_key then raise exception 'QR коды жарамсыз.' using errcode='42501'; end if;
  if e.phase<>'open' then raise exception 'Тіркеу жабық.'; end if;
  a:=regexp_replace(btrim(coalesce(p_first,'')),'\s+',' ','g');
  b:=regexp_replace(btrim(coalesce(p_second,'')),'\s+',' ','g');
  an:=lower(a); bn:=lower(b);
  if char_length(a) not between 2 and 120 or char_length(b) not between 2 and 120 or an=bn then raise exception 'Екі түрлі адамның аты-жөнін дұрыс енгізіңіз.'; end if;
  if exists(select 1 from dubai_raffle.pairs where first_norm in (an,bn) or second_norm in (an,bn)) then raise exception 'Бұл аты-жөн тіркелген. Аттас адам болса, айырым белгісін қосыңыз.'; end if;
  select n into chosen from generate_series(1,e.capacity) as candidates(n) where not exists(select 1 from dubai_raffle.pairs p where p.num=n) order by random() limit 1;
  if chosen is null then raise exception 'Бос нөмір қалмады.'; end if;
  insert into dubai_raffle.pairs(num,first_name,second_name,first_norm,second_norm) values(chosen,a,b,an,bn) returning receipt into receipt_id;
  return jsonb_build_object('num',chosen,'names',jsonb_build_array(a,b),'token',receipt_id);
end $$;

create or replace function public.dubai_ticket(p_event text,p_token uuid) returns jsonb
language plpgsql security definer set search_path=pg_catalog as $$
declare e dubai_raffle.event%rowtype; p dubai_raffle.pairs%rowtype;
begin
  select * into e from dubai_raffle.event where id=1;
  if p_event is null or p_event<>e.event_key then raise exception 'QR коды жарамсыз.' using errcode='42501'; end if;
  select * into p from dubai_raffle.pairs where receipt=p_token;
  if not found then raise exception 'Нөмір табылмады.'; end if;
  return jsonb_build_object('num',p.num,'names',jsonb_build_array(p.first_name,p.second_name),'token',p.receipt);
end $$;

revoke all on function public.dubai_admin_state() from public, anon, authenticated;
revoke all on function public.dubai_admin_action(text,integer,integer) from public, anon, authenticated;
revoke all on function public.dubai_participant_state(text) from public, anon, authenticated;
revoke all on function public.dubai_join(text,text,text) from public, anon, authenticated;
revoke all on function public.dubai_ticket(text,uuid) from public, anon, authenticated;
grant execute on function public.dubai_admin_state() to authenticated;
grant execute on function public.dubai_admin_action(text,integer,integer) to authenticated;
grant execute on function public.dubai_participant_state(text) to anon,authenticated;
grant execute on function public.dubai_join(text,text,text) to anon,authenticated;
grant execute on function public.dubai_ticket(text,uuid) to anon,authenticated;
commit;
notify pgrst, 'reload schema';
