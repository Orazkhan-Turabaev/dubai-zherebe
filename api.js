"use strict";
const $=id=>document.getElementById(id);
const show=(id,v)=>$(id).classList.toggle("hide",!v);
const fmt=n=>String(n).padStart(2,"0");
const phases={setup:"Тіркеуді дайындау",open:"Тіркеу ашық",closed:"Тіркеу жабық",drawing:"Жеребе жүріп жатыр",finished:"Жеребе аяқталды"};
const K=new URLSearchParams(location.search).get("k")||"";
const isAdmin=location.pathname.endsWith("/admin.html");
const conf=window.DUBAI_CONFIG||{};
const PROJECT=String(conf.url||"").replace(/\/$/,"");
const KEY=String(conf.key||"");
const configured=/^https:\/\/[a-z0-9-]+\.supabase\.co$/i.test(PROJECT)&&!PROJECT.includes("YOUR-PROJECT")&&(KEY.startsWith("sb_publishable_")||KEY.startsWith("eyJ"));
function msg(id,t,error=false){$(id).textContent=t;$(id).classList.toggle("error",error)}
function getSession(){try{return JSON.parse(sessionStorage.getItem("dubai_supabase_session")||"null")}catch{return null}}
function setSession(s){if(s)sessionStorage.setItem("dubai_supabase_session",JSON.stringify(s));else sessionStorage.removeItem("dubai_supabase_session")}
function missingConfig(){return Error("Supabase әлі қосылмаған. config.js файлындағы Project URL және Publishable key мәндерін енгізіңіз.")}
async function request(path,body,token){
 if(!configured)throw missingConfig();
 const headers={apikey:KEY,"Content-Type":"application/json"};
 if(token)headers.Authorization="Bearer "+token;else if(KEY.startsWith("eyJ"))headers.Authorization="Bearer "+KEY;
 let response=await fetch(PROJECT+path,{method:"POST",headers,body:JSON.stringify(body||{})});
 let data;try{data=await response.json()}catch{data={}}
 if(!response.ok){let e=Error(data.message||data.msg||data.error_description||data.error||"Supabase байланыс қатесі");e.status=response.status;throw e}return data
}
function keepSession(data){if(!data.access_token||!data.refresh_token)throw Error("Жарамды сессия алынбады.");let s={access_token:data.access_token,refresh_token:data.refresh_token,expires_at:data.expires_at||Math.floor(Date.now()/1000)+(data.expires_in||3600)};setSession(s);return s}
let refreshPromise=null;
async function accessToken(){
 let s=getSession();if(!s)throw Error("Админ ретінде кіріңіз.");
 if(s.expires_at>Math.floor(Date.now()/1000)+60)return s.access_token;
 if(!refreshPromise)refreshPromise=request("/auth/v1/token?grant_type=refresh_token",{refresh_token:s.refresh_token}).then(keepSession).finally(()=>{refreshPromise=null});
 try{return(await refreshPromise).access_token}catch(e){setSession(null);throw Error("Сессия аяқталды. Қайта кіріңіз.")}
}
async function signIn(email,password){return keepSession(await request("/auth/v1/token?grant_type=password",{email,password}))}
async function signOut(){let s=getSession();setSession(null);try{if(s)await request("/auth/v1/logout?scope=local",{},s.access_token)}catch{}}
async function api(path,body={}){
 let route,args,token;
 if(path.startsWith("admin/")){
  token=await accessToken();
  if(path==="admin/state"){route="dubai_admin_state";args={}}
  else{route="dubai_admin_action";args={p_action:path.slice(6),p_limit:body.limit??null,p_num:body.num??null}}
 }else if(path==="participant/state"){route="dubai_participant_state";args={p_event:K}}
 else if(path==="participant/join"){route="dubai_join";args={p_event:K,p_first:body.first,p_second:body.second}}
 else if(path==="participant/ticket"){route="dubai_ticket";args={p_event:K,p_token:body.token}}
 else throw Error("Белгісіз сұраныс.");
 return request("/rest/v1/rpc/"+route,args,token)
}
