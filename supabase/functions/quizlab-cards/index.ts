const allowed=new Set(["https://quizlab-ai-gpt.vercel.app","https://quizlab-ai-gpt-zcww.vercel.app","https://981738404.github.io"]);
const url=Deno.env.get("SUPABASE_URL")!;
const key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const actions=new Set(["catalog","preview","check","redeem","resume","finish","issue"]);
Deno.serve(async(req)=>{
 const origin=req.headers.get("origin")||"";
 const headers={"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store","Vary":"Origin","Access-Control-Allow-Origin":allowed.has(origin)?origin:"https://quizlab-ai-gpt.vercel.app","Access-Control-Allow-Methods":"GET,POST,OPTIONS","Access-Control-Allow-Headers":"content-type,apikey,authorization"};
 const reply=(data:unknown,status=200)=>new Response(JSON.stringify(data),{status,headers});
 if(origin&&!allowed.has(origin))return reply({error:"访问来源未配置"},403);
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers});
 try {
 let body:any;
 if(req.method==="GET")body={action:"catalog"};else if(req.method==="POST"){const raw=await req.text();if(raw.length>4096)return reply({error:"请求过大"},413);body=JSON.parse(raw);}else return reply({error:"仅支持 GET/POST"},405);
 if(!body||typeof body!=="object"||!actions.has(body.action))return reply({error:"无效操作"},400);
 const {action,...payload}=body;
 const r=await fetch(url+"/rest/v1/rpc/ql_sale",{method:"POST",headers:{apikey:key,Authorization:"Bearer "+key,"Content-Type":"application/json"},body:JSON.stringify({p_action:action,p_body:payload})});
 if(!r.ok)return reply({error:"数据库服务异常"},503);
 const data=await r.json();return reply(data,data.ok?200:409);
 }catch{return reply({error:"服务暂时不可用"},503)}
});