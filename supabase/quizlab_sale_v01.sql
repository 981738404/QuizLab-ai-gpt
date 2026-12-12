begin;
create table if not exists public.ql_sale_admin(id integer primary key check(id=1),key_hash text not null);
create table if not exists public.ql_sale_cards(code_hash text primary key,amount integer not null check(amount in (1,5,10,20,50)),created_at timestamptz not null default now(),frozen boolean not null default false,slug text references public.ql_catalog(slug),browser_hash text,run_hash text unique,redeemed_at timestamptz,result jsonb);
alter table public.ql_sale_admin enable row level security;
alter table public.ql_sale_cards enable row level security;
revoke all on public.ql_sale_admin,public.ql_sale_cards from public,anon,authenticated;
grant select,insert,update on public.ql_sale_admin,public.ql_sale_cards to service_role;
create or replace function public.ql_sale(p_action text,p_body jsonb) returns jsonb language plpgsql security invoker set search_path='' as $$
declare c public.ql_sale_cards%rowtype; q public.ql_catalog%rowtype; s text:=p_body->>'slug'; b text:=p_body->>'browser'; r text:=p_body->>'run'; raw text:=upper(trim(p_body->>'code')); h text; v text; a integer; n integer; i integer; k integer; best integer:=1; scores int[]:=array[0,0,0,0]; ans jsonb:=p_body->'answers'; outcodes jsonb:='[]'::jsonb; res jsonb; slugs text[]:=array['ai-career','ai-future','palace','ancient-hero','world-city','fruit','ice-age','dinosaur'];
begin
if p_action='catalog' then return jsonb_build_object('ok',true,'quizzes',(select jsonb_agg(meta||jsonb_build_object('price',1) order by array_position(slugs,slug)) from public.ql_catalog where slug=any(slugs))); end if;
if p_action='issue' then
 if not exists(select 1 from public.ql_sale_admin where id=1 and key_hash=encode(extensions.digest(coalesce(p_body->>'admin',''),'sha256'),'hex')) then return jsonb_build_object('error','管理员凭证无效'); end if;
 if coalesce(p_body->>'amount','') !~ '^(1|5|10|20|50)$' or coalesce(p_body->>'count','') !~ '^([1-9]|[1-9][0-9]|100)$' then return jsonb_build_object('error','面额或数量无效'); end if;
 a:=(p_body->>'amount')::int; n:=(p_body->>'count')::int;
 for i in 1..n loop v:='QL-'||upper(encode(extensions.gen_random_bytes(16),'hex')); insert into public.ql_sale_cards(code_hash,amount) values(encode(extensions.digest(v,'sha256'),'hex'),a); outcodes:=outcodes||jsonb_build_array(v); end loop;
 return jsonb_build_object('ok',true,'codes',outcodes,'amount',a);
end if;
if p_action='check' or p_action='redeem' then
 if coalesce(raw,'') !~ '^QL-[A-F0-9]{32}$' then return jsonb_build_object('error','卡密无效'); end if;
 h:=encode(extensions.digest(raw,'sha256'),'hex');
 select * into c from public.ql_sale_cards where code_hash=h for update;
 if not found or c.frozen then return jsonb_build_object('error','卡密无效或冻结'); end if;
 if p_action='check' then if c.redeemed_at is not null then return jsonb_build_object('error','卡密已使用'); end if; return jsonb_build_object('ok',true,'amount',c.amount); end if;
end if;
if not coalesce(s=any(slugs),false) then return jsonb_build_object('error','测试不存在'); end if;
if p_action='preview' then return jsonb_build_object('ok',true,'questions',public.ql_questions(s,2)); end if;
if coalesce(b,'') !~ '^[a-f0-9]{64}$' or coalesce(r,'') !~ '^[a-f0-9]{64}$' then return jsonb_build_object('error','会话无效'); end if;
b:=encode(extensions.digest('browser:'||b,'sha256'),'hex'); r:=encode(extensions.digest('run:'||r,'sha256'),'hex');
if p_action='redeem' then
 if c.redeemed_at is not null then if c.run_hash=r and c.browser_hash=b and c.slug=s then return jsonb_build_object('ok',true,'questions',public.ql_questions(s,10),'result',c.result); end if; return jsonb_build_object('error','卡密已使用'); end if;
 if c.amount>1 and (p_body->'confirm') is distinct from 'true'::jsonb then return jsonb_build_object('error','请确认消耗全部面额','amount',c.amount); end if;
 update public.ql_sale_cards set slug=s,browser_hash=b,run_hash=r,redeemed_at=now() where code_hash=h;
 return jsonb_build_object('ok',true,'questions',public.ql_questions(s,10));
end if;
select * into c from public.ql_sale_cards where run_hash=r and browser_hash=b and slug=s and not frozen for update;
if not found then return jsonb_build_object('error','未找到答题记录'); end if;
if p_action='resume' then return jsonb_build_object('ok',true,'questions',public.ql_questions(s,10),'result',c.result); end if;
if p_action<>'finish' then return jsonb_build_object('error','无效操作'); end if;
if c.result is not null then return jsonb_build_object('ok',true,'result',c.result); end if;
select * into q from public.ql_catalog where slug=s; n:=jsonb_array_length(q.questions);
if jsonb_typeof(ans) is distinct from 'array' then return jsonb_build_object('error','答案无效'); end if;
if jsonb_array_length(ans)<>n then return jsonb_build_object('error','请完成全部题目'); end if;
for i in 0..n-1 loop
 if jsonb_typeof(ans->i) is distinct from 'number' or coalesce(ans->>i,'') !~ '^[0-3]$' then return jsonb_build_object('error','答案无效'); end if;
 k:=(q.questions->i->'options'->((ans->>i)::int)->>'score')::int+1; scores[k]:=scores[k]+1;
end loop;
for i in reverse n-1..0 loop k:=(q.questions->i->'options'->((ans->>i)::int)->>'score')::int+1; if scores[k]=(select max(x) from unnest(scores) x) then best:=k; exit; end if; end loop;
res:=q.profiles->(best-1)||jsonb_build_object('count',n);
update public.ql_sale_cards set result=res where run_hash=r;
return jsonb_build_object('ok',true,'result',res);
end $$;
revoke all on function public.ql_sale(text,jsonb) from public,anon,authenticated;
grant execute on function public.ql_sale(text,jsonb) to service_role;
commit;