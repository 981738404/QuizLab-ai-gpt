const origins=new Set(["https://quizlab-ai-gpt.vercel.app","https://quizlab-ai-gpt-zcww.vercel.app"]);
const url=Deno.env.get("SUPABASE_URL")!;
const key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const hex=(b:ArrayBuffer|Uint8Array)=>Array.from(new Uint8Array(b as ArrayBuffer)).map(x=>x.toString(16).padStart(2,"0")).join("");
const enc=new TextEncoder();
const hash=async(s:string)=>hex(await crypto.subtle.digest("SHA-256",enc.encode(s)));
const secret=async(s:string)=>{const k=await crypto.subtle.importKey("raw",enc.encode(key),{name:"HMAC",hash:"SHA-256"},false,["sign"]);return hex(await crypto.subtle.sign("HMAC",k,enc.encode(s)))};
const valid=(s:unknown)=>typeof s==="string"&&/^[a-f0-9]{64}$/.test(s);
async function db(path:string,body?:object){
 const r=await fetch(url+"/rest/v1/"+path,{method:body?"POST":"GET",headers:{apikey:key,Authorization:"Bearer "+key,"Content-Type":"application/json"},body:body?JSON.stringify(body):undefined});
 if(!r.ok)throw new Error("Database operation failed "+r.status);
 return await r.json();
}
Deno.serve(async(req)=>{
 const origin=req.headers.get("origin")||"";
 const headers={"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store","Vary":"Origin","Access-Control-Allow-Origin":origins.has(origin)?origin:"https://quizlab-ai-gpt.vercel.app","Access-Control-Allow-Headers":"content-type,apikey,authorization,x-client-info","Access-Control-Allow-Methods":"POST,OPTIONS"};
 const reply=(data:unknown,status=200)=>new Response(JSON.stringify(data),{status,headers});
 if(origin&&!origins.has(origin))return reply({error:"不支持的来源"},403);
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers});
 if(req.method!=="POST")return reply({error:"仅支持 POST"},405);
 try{
 const bytes=await req.text();if(bytes.length>4096)return reply({error:"请求过大"},413);
 const b=JSON.parse(bytes);
 if(b.action==="catalog"){const rows=await db("ql_catalog?select=meta&order=slug.asc");return reply({ok:true,quizzes:rows.map((r:{meta:unknown})=>r.meta)})}
 const slug=b.slug;
 if(typeof slug!=="string"||!/^[a-z0-9-]{1,50}$/.test(slug))return reply({error:"测试编号无效"},400);
 if(b.action==="preview"){const questions=await db("rpc/ql_questions",{p_slug:slug,p_limit:2});return reply({ok:true,questions})}
 if(!valid(b.browser))return reply({error:"浏览器凭证无效"},400);
 const browser=await hash("browser:"+b.browser);
 if(b.action==="issue"){
 const day=new Date().toISOString().slice(0,10);
 const code=await secret("ql-v02:"+day+":"+slug+":"+b.browser);
 const result=await db("rpc/ql_issue",{p_slug:slug,p_browser:browser,p_code:await hash("code:"+code)});
 return reply(result.ok?{...result,code}:result,result.ok?200:409);
 }
 if(!valid(b.run))return reply({error:"答题凭证无效"},400);
 const run=await hash("run:"+b.run);
 let result;
 if(b.action==="start"&&valid(b.code))result=await db("rpc/ql_start",{p_slug:slug,p_code:await hash("code:"+b.code),p_browser:browser,p_run:run});
 else if(b.action==="resume")result=await db("rpc/ql_resume",{p_slug:slug,p_run:run,p_browser:browser});
 else if(b.action==="finish"&&Array.isArray(b.answers)&&b.answers.length<=10&&b.answers.every((x:unknown)=>Number.isInteger(x)&&Number(x)>=0&&Number(x)<=3))result=await db("rpc/ql_finish",{p_slug:slug,p_run:run,p_browser:browser,p_answers:b.answers});
 else return reply({error:"请求格式错误"},400);
 return reply(result,result.ok?200:409);
 }catch{return reply({error:"服务暂时不可用，请稍后重试"},500)}
});