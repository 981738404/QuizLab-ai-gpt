begin;
create table public.ql_catalog(slug text primary key, meta jsonb not null, questions jsonb not null, profiles jsonb not null);
create table public.ql_claims(code_hash text primary key check(length(code_hash)=64), slug text not null references public.ql_catalog, browser_hash text not null, issued_day date not null default (now() at time zone 'utc')::date, expires_at timestamptz not null default now()+interval '24 hours', redeemed_at timestamptz, unique(slug,browser_hash,issued_day));
create table public.ql_daily(day date primary key, issued integer not null check(issued between 0 and 300));
create table public.ql_runs(run_hash text primary key, code_hash text not null unique references public.ql_claims, slug text not null references public.ql_catalog, browser_hash text not null, created_at timestamptz not null default now(), result jsonb);
alter table public.ql_catalog enable row level security; alter table public.ql_claims enable row level security; alter table public.ql_daily enable row level security; alter table public.ql_runs enable row level security;
revoke all on public.ql_catalog,public.ql_claims,public.ql_daily,public.ql_runs from public,anon,authenticated;
grant select,insert,update on public.ql_catalog,public.ql_claims,public.ql_daily,public.ql_runs to service_role;
create function public.ql_questions(p_slug text,p_limit integer) returns jsonb language sql security invoker set search_path='' as $$
select coalesce(jsonb_agg(jsonb_build_object('text',q->>'text','options',(select jsonb_agg(o->>'text' order by oi) from jsonb_array_elements(q->'options') with ordinality opt(o,oi))) order by qi),'[]'::jsonb) from public.ql_catalog c cross join lateral jsonb_array_elements(c.questions) with ordinality qq(q,qi) where c.slug=p_slug and qi<=p_limit $$;
create function public.ql_issue(p_slug text,p_browser text,p_code text) returns jsonb language plpgsql security invoker set search_path='' as $$
declare d date:=(now() at time zone 'utc')::date; c public.ql_claims%rowtype; n integer;
begin
 if not exists(select 1 from public.ql_catalog where slug=p_slug) then return jsonb_build_object('error','测试不存在'); end if;
 perform pg_advisory_xact_lock(7342931);
 select * into c from public.ql_claims where slug=p_slug and browser_hash=p_browser and issued_day=d;
 if found then
 if c.redeemed_at is not null then return jsonb_build_object('error','今日体验码已使用，请继续原答题记录'); end if;
 if c.code_hash<>p_code or c.expires_at<=now() then return jsonb_build_object('error','体验码已失效'); end if;
 return jsonb_build_object('ok',true,'expires_at',c.expires_at); end if;
 insert into public.ql_daily values(d,1) on conflict(day) do update set issued=public.ql_daily.issued+1 where public.ql_daily.issued<300 returning issued into n;
 if not found then return jsonb_build_object('error','今日体验名额已用完'); end if;
 insert into public.ql_claims(code_hash,slug,browser_hash,issued_day) values(p_code,p_slug,p_browser,d);
 return jsonb_build_object('ok',true,'expires_at',now()+interval '24 hours'); end $$;
create function public.ql_start(p_slug text,p_code text,p_browser text,p_run text) returns jsonb language plpgsql security invoker set search_path='' as $$
declare c public.ql_claims%rowtype; r public.ql_runs%rowtype;
begin
 select * into c from public.ql_claims where code_hash=p_code for update;
 if not found or c.slug<>p_slug or c.browser_hash<>p_browser then return jsonb_build_object('error','兑换码无效'); end if;
 if c.redeemed_at is not null then
 select * into r from public.ql_runs where code_hash=p_code;
 if not found or r.run_hash<>p_run then return jsonb_build_object('error','兑换码已使用'); end if;
 return jsonb_build_object('ok',true,'questions',public.ql_questions(p_slug,10),'result',r.result);
 end if;
 if c.expires_at<=now() then return jsonb_build_object('error','兑换码已过期'); end if;
 insert into public.ql_runs(run_hash,code_hash,slug,browser_hash) values(p_run,p_code,p_slug,p_browser);
 update public.ql_claims set redeemed_at=now() where code_hash=p_code;
 return jsonb_build_object('ok',true,'questions',public.ql_questions(p_slug,10)); end $$;
create function public.ql_resume(p_slug text,p_run text,p_browser text) returns jsonb language plpgsql security invoker set search_path='' as $$
declare r public.ql_runs%rowtype;
begin select * into r from public.ql_runs where run_hash=p_run and slug=p_slug and browser_hash=p_browser;
if not found then return jsonb_build_object('error','找不到本次答题'); end if;
return jsonb_build_object('ok',true,'questions',public.ql_questions(p_slug,10),'result',r.result); end $$;
create function public.ql_finish(p_slug text,p_run text,p_browser text,p_answers jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare r public.ql_runs%rowtype; c public.ql_catalog%rowtype; n integer; i integer; k integer; scores int[]:=array[0,0,0,0]; best integer:=1; res jsonb;
begin select * into r from public.ql_runs where run_hash=p_run and slug=p_slug and browser_hash=p_browser for update;
if not found then return jsonb_build_object('error','请先兑换'); end if;
if r.result is not null then return jsonb_build_object('ok',true,'result',r.result); end if;
select * into c from public.ql_catalog where slug=p_slug; n:=jsonb_array_length(c.questions);
if jsonb_typeof(p_answers) is distinct from 'array' then return jsonb_build_object('error','答案格式错误'); end if;
if jsonb_array_length(p_answers)<>n then return jsonb_build_object('error','请完成全部题目'); end if;
for i in 0..n-1 loop
if jsonb_typeof(p_answers->i) is distinct from 'number' or (p_answers->>i)!~'^[0-3]$' then return jsonb_build_object('error','答案无效'); end if;
k:=(c.questions->i->'options'->((p_answers->>i)::int)->>'score')::int+1; scores[k]:=scores[k]+1;
end loop;
-- Equal scores use the last answer among tied types.
for i in reverse n-1..0 loop
k:=(c.questions->i->'options'->((p_answers->>i)::int)->>'score')::int+1;
if scores[k]=(select max(s) from unnest(scores) s) then best:=k; exit; end if;
end loop;
res:=c.profiles->(best-1)||jsonb_build_object('count',n);
update public.ql_runs set result=res where run_hash=p_run;
return jsonb_build_object('ok',true,'result',res); end $$;
revoke execute on function public.ql_questions(text,integer),public.ql_issue(text,text,text),public.ql_start(text,text,text,text),public.ql_resume(text,text,text),public.ql_finish(text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.ql_questions(text,integer),public.ql_issue(text,text,text),public.ql_start(text,text,text,text),public.ql_resume(text,text,text),public.ql_finish(text,text,text,jsonb) to service_role;
commit;