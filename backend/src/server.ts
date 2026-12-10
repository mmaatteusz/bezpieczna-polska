import {workerStarted,workerFinished} from './operations.js';
import {openDb,Store} from './store.js';import {buildApp} from './app.js';import {ingest,ingestNeptunLive,ingestUkraineLive} from './adapters.js';import {createPushServiceFromEnv} from './push.js';
import {serverConfig} from './config.js';import {assertSchema,migrate} from './migrate.js';import {tryAcquireWorkerLease,releaseWorkerLease} from './worker-lease.js';import {randomUUID} from 'node:crypto';
import {createFlightradar24} from './flightradar24.js';
const config=serverConfig();
const db=openDb(process.env.DATABASE_URL,process.env.SQLITE_PATH,config.poolMax);
const workerDb=process.env.DATABASE_URL&&config.role!=='api'
 ?openDb(process.env.WORKER_DATABASE_URL||process.env.DATABASE_URL,undefined,config.workerPoolMax)
 :db;
const closeDatabases=async()=>{
 if(workerDb!==db)await workerDb.close();
 await db.close();
};
let app:Awaited<ReturnType<typeof buildApp>>|undefined,admin:Awaited<ReturnType<typeof buildApp>>|undefined;
let timer:NodeJS.Timeout|undefined,neptunTimer:NodeJS.Timeout|undefined,ukraineTimer:NodeJS.Timeout|undefined,pushTimer:NodeJS.Timeout|undefined;
try{
 const publicStore=new Store(db),store=workerDb===db?publicStore:new Store(workerDb);
 if(config.production)await assertSchema(db);else await migrate(db);
 if(workerDb!==db)await assertSchema(workerDb);
 const publicPush=createPushServiceFromEnv(db),push=workerDb===db?publicPush:createPushServiceFromEnv(workerDb);
 const metrics=new Map();
 app=await buildApp(publicStore,process.env.ADMIN_TOKEN,publicPush??undefined,{stage:config.stage,buildSha:config.buildSha,trustProxy:config.production,metrics,liveFlights:createFlightradar24(process.env.FLIGHTRADAR24_API_TOKEN)});
 if(config.production&&config.role!=='worker'){
  admin=await buildApp(store,process.env.ADMIN_TOKEN,undefined,{stage:config.stage,adminOnly:true,metricsToken:process.env.ADMIN_METRICS_TOKEN,metrics});
 }
 const workerOwner=`${process.pid}:${randomUUID()}`;
 const ingestLeaseTtlMs=180000,ingestLeaseRenewMs=60000;
 let running=false,neptunRunning=false,ukraineRunning=false;
 async function sync(){if(running)return;running=true;const started=Date.now();let ok=false,leased=false,leaseHeartbeat:NodeJS.Timeout|undefined,renewing=false;try{
  leased=await tryAcquireWorkerLease(workerDb,'ingest',workerOwner,ingestLeaseTtlMs);
  if(!leased){
   app?.log.info({component:'ingestion',workerOwner,leaseTtlMs:ingestLeaseTtlMs},'Ingestion lease busy; retrying on next tick');
   return;
  }
  await workerStarted(workerDb,'ingest',new Date(started));
  leaseHeartbeat=setInterval(()=>{
   if(renewing)return;
   renewing=true;
   void tryAcquireWorkerLease(workerDb,'ingest',workerOwner,ingestLeaseTtlMs)
    .then(ok=>{if(!ok)app?.log.error({component:'ingestion',errorCode:'INGEST_LEASE_LOST'},'Ingestion lease renewal lost ownership');})
    .catch(()=>app?.log.error({component:'ingestion',errorCode:'INGEST_LEASE_RENEW_FAILED'},'Ingestion lease renewal failed'))
    .finally(()=>{renewing=false;});
  },ingestLeaseRenewMs);
  leaseHeartbeat.unref();
  await ingest(store);ok=true;
  for(const source of await store.health()){
   if(source.lastAttempt&&Date.parse(source.lastAttempt)>=started)
    app?.log.info({component:'source-adapter',source:source.id,state:source.state,errorCode:source.errorCode??null,durationMs:source.responseTime},'source refresh');
  }
 }catch{app?.log.error({component:'ingestion',errorCode:'INGEST_FAILED'},'Ingestion failed; existing data retained');}
 finally{if(leaseHeartbeat)clearInterval(leaseHeartbeat);if(leased){await workerFinished(workerDb,'ingest',started,ok).catch(()=>{});await releaseWorkerLease(workerDb,'ingest',workerOwner).catch(()=>{});}running=false;}}
 if(config.role!=='api'&&process.env.ENABLE_INGESTION!=='false'){
  timer=setInterval(()=>void sync(),60000);
  void sync();
  if(process.env.UKRAINE_ALARM_API_KEY?.trim()){
   async function syncUkraine(){if(ukraineRunning)return;ukraineRunning=true;const started=Date.now();let ok=false,leased=false;try{
    leased=await tryAcquireWorkerLease(workerDb,'ukraine-alarm',workerOwner,180000);
    if(!leased)return;
    await workerStarted(workerDb,'ukraine-alarm',new Date(started));
    await ingestUkraineLive(store);ok=true;
    const source=(await store.health()).find(s=>s.id==='UA');
    app?.log.info({component:'ukraine-alarm',source:'UA',state:source?.state??'MISSING',errorCode:source?.errorCode??null,geometryStatus:source?.uaMetadata?.geometryStatus??null,geometryErrorCode:source?.uaMetadata?.geometryErrorCode??null,durationMs:source?.responseTime??null},'UkraineAlarm refresh');
   }catch{app?.log.error({component:'ukraine-alarm',errorCode:'UA_INGEST_FAILED'},'UkraineAlarm live refresh failed; existing data retained');}
   finally{if(leased){await workerFinished(workerDb,'ukraine-alarm',started,ok).catch(()=>{});await releaseWorkerLease(workerDb,'ukraine-alarm',workerOwner).catch(()=>{});}ukraineRunning=false;}}
   ukraineTimer=setInterval(()=>void syncUkraine(),90000);
   void syncUkraine();
  }
  async function syncNeptun(){if(neptunRunning)return;neptunRunning=true;const started=Date.now();let ok=false,leased=false;try{
   leased=await tryAcquireWorkerLease(workerDb,'neptun-live',workerOwner,15000);
   if(!leased)return;
   await workerStarted(workerDb,'neptun-live',new Date(started));
    await ingestNeptunLive(store);ok=true;
  }catch{app?.log.error({component:'neptun-live',errorCode:'NEPTUN_INGEST_FAILED'},'NEPTUN live refresh failed; existing data retained');}
  finally{if(leased){await workerFinished(workerDb,'neptun-live',started,ok).catch(()=>{});await releaseWorkerLease(workerDb,'neptun-live',workerOwner).catch(()=>{});}neptunRunning=false;}}
  neptunTimer=setInterval(()=>void syncNeptun(),5000);
  void syncNeptun();
 }
 let pushRunning=false;
 let nextPushPrune=0;
 async function dispatchPush(){if(!push||pushRunning)return;pushRunning=true;const started=Date.now();let ok=false,leased=false;try{
  leased=await tryAcquireWorkerLease(workerDb,'push',workerOwner,60000);
  if(!leased)return;
  await workerStarted(workerDb,'push',new Date(started));
  if(config.enablePushDispatch)await push.dispatchDue();
  ok=true;
  if(started>=nextPushPrune){
   nextPushPrune=started+3600000;
   await push.prune(config.pushRetention).catch(()=>app?.log.error({component:'push',errorCode:'PRUNE_FAILED'},'Push retention failed'));
  }
 }catch{app?.log.error({component:'push',errorCode:'DISPATCH_FAILED'},'Push dispatch failed');}
 finally{if(leased){await workerFinished(workerDb,'push',started,ok).catch(()=>{});await releaseWorkerLease(workerDb,'push',workerOwner).catch(()=>{});}pushRunning=false;}}
 if(config.role!=='api'&&push){
  pushTimer=setInterval(()=>void dispatchPush(),config.enablePushDispatch?15000:3600000);
  void dispatchPush();
 }
 if(push&&!config.enablePushDispatch)app.log.info({component:'push'},'Automatic send disabled; registration, manual tests and retention remain available');
 if(config.role!=='worker')await app.listen({port:config.port,host:config.host});
 else app.log.info({component:'worker',role:config.role},'Worker process started without HTTP listener');
 if(admin)await admin.listen({port:config.adminPort,host:'127.0.0.1'});
 let closing=false;
 async function shutdown(){if(closing)return;closing=true;if(timer)clearInterval(timer);if(neptunTimer)clearInterval(neptunTimer);if(ukraineTimer)clearInterval(ukraineTimer);if(pushTimer)clearInterval(pushTimer);
  const deadline=setTimeout(()=>process.exit(1),20000);deadline.unref();
  try{await Promise.all([app?.close(),admin?.close()]);while(running||pushRunning||neptunRunning||ukraineRunning)await new Promise(resolve=>setTimeout(resolve,50));await closeDatabases();clearTimeout(deadline);}catch{process.exitCode=1;}
 }
 for(const signal of ['SIGINT','SIGTERM'])process.once(signal,()=>void shutdown());
}catch(e){if(timer)clearInterval(timer);if(neptunTimer)clearInterval(neptunTimer);if(ukraineTimer)clearInterval(ukraineTimer);if(pushTimer)clearInterval(pushTimer);await Promise.all([app?.close(),admin?.close()]);await closeDatabases();throw e;}
