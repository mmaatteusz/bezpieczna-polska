export const APP_VERSION='1.0.3';
export type AppEnv='development'|'preview'|'production';
export function publicHttpsUrl(value:string):URL{
 const url=new URL(value);
 const host=url.hostname.toLowerCase();
 if(url.protocol!=='https:'||url.username||url.password||url.search||url.hash||url.pathname!=='/'||
    !host.includes('.')||host==='localhost'||host.endsWith('.localhost')||
    /(?:^|\.)(?:local|test|example|invalid|example\.(?:com|org|net))$/.test(host)||
    /(?:^|[.-])(?:dev|development|staging|preview)(?:[.-]|$)/.test(host)||
    /^(?:127\.|10\.|192\.168\.|169\.254\.|0\.|172\.(?:1[6-9]|2\d|3[01])\.)/.test(host)||
    host.includes(':'))throw new Error('Production requires a public HTTPS backend hostname');
 return url;
}
export function serverConfig(env:NodeJS.ProcessEnv=process.env){
 const stage=env.APP_ENV??'development';
 if(!['development','preview','production'].includes(stage))throw new Error('Invalid APP_ENV');
 const production=stage==='production';
 const role=env.PROCESS_ROLE??'combined';
 if(!['combined','api','worker'].includes(role))throw new Error('Invalid PROCESS_ROLE');
 if(env.ENABLE_PUSH_DISPATCH!==undefined&&!['true','false'].includes(env.ENABLE_PUSH_DISPATCH))
  throw new Error('ENABLE_PUSH_DISPATCH must be true or false');
 const enablePushDispatch=env.ENABLE_PUSH_DISPATCH!=='false';
 const railwayGitSha=/^[a-f0-9]{40}$/.test(env.RAILWAY_GIT_COMMIT_SHA??'')?env.RAILWAY_GIT_COMMIT_SHA:undefined;
 // BUILD_SHA is authoritative. Legacy Railway deployments remain readable during cutover.
 const buildSha=env.BUILD_SHA??railwayGitSha;
 if(production){
  if(env.NODE_ENV!=='production')throw new Error('Production requires NODE_ENV=production');
  if(!env.DATABASE_URL||!/^postgres(?:ql)?:\/\//.test(env.DATABASE_URL))throw new Error('Production requires PostgreSQL');
  if(env.WORKER_DATABASE_URL){
   const primary=new URL(env.DATABASE_URL),worker=new URL(env.WORKER_DATABASE_URL);
   if(!['postgres:','postgresql:'].includes(worker.protocol)||worker.hostname!==primary.hostname||
      (worker.port||'5432')!==(primary.port||'5432')||worker.pathname!==primary.pathname||worker.search!==primary.search)
    throw new Error('WORKER_DATABASE_URL must connect to the same PostgreSQL database');
  }
  if(!env.ADMIN_TOKEN||env.ADMIN_TOKEN.length<32||new Set(env.ADMIN_TOKEN).size<12)throw new Error('Production requires a strong ADMIN_TOKEN');
  if(env.ADMIN_METRICS_TOKEN&&(env.ADMIN_METRICS_TOKEN.length<32||new Set(env.ADMIN_METRICS_TOKEN).size<12||env.ADMIN_METRICS_TOKEN===env.ADMIN_TOKEN))
   throw new Error('ADMIN_METRICS_TOKEN must be strong and separate from ADMIN_TOKEN');
  publicHttpsUrl(env.PUBLIC_BASE_URL??'');
  if(!/^[a-f0-9]{40}$/.test(buildSha??''))throw new Error('Production requires a 40-character BUILD_SHA');
  if(env.TRUST_PROXY!=='true')throw new Error('Production reverse proxy must be trusted explicitly');
  const pushKey=env.PUSH_TOKEN_ENCRYPTION_KEY;
  const pushKeyBytes=pushKey?Buffer.from(pushKey,/^[a-f0-9]{64}$/i.test(pushKey)?'hex':'base64'):null;
  if(pushKey&&pushKeyBytes?.length!==32)throw new Error('Invalid push encryption key');
  if(env.FCM_SERVICE_ACCOUNT_JSON){
   if(!pushKey)throw new Error('FCM requires push token encryption');
   try{const f=JSON.parse(env.FCM_SERVICE_ACCOUNT_JSON);if(!f.project_id||!f.client_email||!f.private_key)throw new Error();}
   catch{throw new Error('Invalid FCM credential configuration');}
  }
  const apns=['APNS_KEY_ID','APNS_TEAM_ID','APNS_BUNDLE_ID','APNS_PRIVATE_KEY_P8'] as const;
  if(apns.some(k=>!!env[k])&&(!pushKey||apns.some(k=>!env[k])||env.APNS_ENV==='sandbox'))
   throw new Error('Incomplete production APNs credential configuration');
 }
 const port=Number(env.PORT??8080);
 if(!Number.isInteger(port)||port<1||port>65535)throw new Error('Invalid PORT');
 const adminPort=Number(env.ADMIN_PORT??8081);
 if(!Number.isInteger(adminPort)||adminPort<1||adminPort>65535||(production&&adminPort===port))
  throw new Error('Invalid ADMIN_PORT');
 const host=env.HOST??'127.0.0.1';
 if(production&&!['127.0.0.1','::1'].includes(host))throw new Error('Production HOST must be loopback');
 const poolMax=Number(env.PG_POOL_MAX??10);
 if(!Number.isInteger(poolMax)||poolMax<1||poolMax>50)throw new Error('Invalid PG_POOL_MAX');
 const workerPoolMax=Number(env.PG_WORKER_POOL_MAX??5);
 if(!Number.isInteger(workerPoolMax)||workerPoolMax<1||workerPoolMax>50)throw new Error('Invalid PG_WORKER_POOL_MAX');
 const retentionDays=(key:string,fallback:number,min:number)=>{
  const raw=env[key]??String(fallback),days=Number(raw);
  if(!/^\d+$/.test(raw)||!Number.isInteger(days)||days<min||days>1095)throw new Error(`Invalid ${key}`);
  return days;
 };
 const pushRetention={
  inactiveDays:retentionDays('PUSH_INACTIVE_DAYS',365,90),
  disabledDays:retentionDays('PUSH_DISABLED_DAYS',30,7),
  historyDays:retentionDays('PUSH_HISTORY_DAYS',90,7),
 };
 return {role:role as 'combined'|'api'|'worker',stage:stage as AppEnv,production,enablePushDispatch,port,adminPort,host,poolMax,workerPoolMax,pushRetention,buildSha:buildSha??'unknown'};
}
