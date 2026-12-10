import {choosePrimary} from './correlation.js';
import {operationalMetrics} from './operations.js';
import {ukraineSnapshot,isUa} from './ukraine.js';
import {neptunSnapshot,neptunTrackSchema} from './neptun.js';
import {createFlightradar24} from './flightradar24.js';
import {bearerSecret,pushDeviceIdSchema,pushPreferencesSchema,pushRegisterSchema,pushUpdateSchema,type PushService} from './push.js';
import {aroundLocation,aroundQuerySchema} from './around.js';
import {radiationStatus} from './radiation.js';
import {mapLayers,mapQuery,shelterViewport} from './map-layers.js';
import {gpsInterferenceQuery,gpsInterferenceViewport} from './gps-interference.js';
import {securityLevelStatus} from './security-level.js';
import Fastify,{type FastifyInstance,type FastifyReply,type FastifyRequest} from 'fastify';import rateLimit from '@fastify/rate-limit';import {timingSafeEqual} from 'node:crypto';import {z} from 'zod';
import {APP_VERSION,type AppEnv} from './config.js';
import {assertSchema} from './migrate.js';
import {PublicLoad,workloadLimitError} from './public-load.js';
import {computeStatus,eventSchema,isDatedRsoNotice,REGIONS,sourceHealth,publicSourceHealth} from './domain.js';import {Store} from './store.js';import {initializeSources,ingest,ingestUkraineLive,fetchPublic} from './adapters.js';import {prepareOperatorShelterSnapshot,parseShelterResource,SHELTER_RESOURCE} from './shelter-adapter.js';
type RequestMetrics=Map<string,{count:number;errors:number;totalMs:number;maxMs:number;responseBytes:number;samples:number[]}>;
export async function buildApp(store:Store,adminToken?:string,push?:PushService,config:{stage?:AppEnv;buildSha?:string;trustProxy?:boolean;liveFlights?:ReturnType<typeof createFlightradar24>;adminOnly?:boolean;metricsToken?:string;metrics?:RequestMetrics}={}){
 const production=config.stage==='production';
 const trustProxy=config.trustProxy&&!config.adminOnly?['127.0.0.1','::1']:false;
 const app=Fastify({logger:production?{redact:{paths:['req.headers.authorization','req.headers.cookie','*.token','*.secret'],censor:'[redacted]'}}:false,disableRequestLogging:true,trustProxy,requestIdHeader:false,bodyLimit:128*1024,requestTimeout:30000,connectionTimeout:10000,keepAliveTimeout:5000});
 await app.register(rateLimit,{max:600,timeWindow:'1 minute'});
 const metrics:RequestMetrics=config.metrics??new Map();
 app.addHook('onResponse',async(req,r)=>{
  const route=req.routeOptions.url??'unmatched',key=req.method+' '+route,ms=r.elapsedTime;
  const item=metrics.get(key)??{count:0,errors:0,totalMs:0,maxMs:0,responseBytes:0,samples:[]};item.count++;item.errors+=Number(r.statusCode>=500);item.totalMs+=ms;item.maxMs=Math.max(item.maxMs,ms);item.samples.push(ms);if(item.samples.length>1024)item.samples.shift();item.responseBytes+=Number(r.getHeader('content-length')??0);metrics.set(key,item);
  if(production)req.log.info({component:'api',requestId:req.id,route,status:r.statusCode,durationMs:Math.round(ms)},'request complete');
 });
 app.addHook('onSend',async(req,r,p)=>{if(typeof p==='string'||Buffer.isBuffer(p))r.header('Content-Length',Buffer.byteLength(p));r.header('Cache-Control','no-store').header('X-Content-Type-Options','nosniff').header('X-Frame-Options','DENY').header('Referrer-Policy','no-referrer').header('X-Request-ID',String(req.id));if(production)r.header('Strict-Transport-Security','max-age=31536000; includeSubDomains');return p;});
 app.setErrorHandler((e,req,r)=>{if(e instanceof z.ZodError)return r.code(400).send({error:'INVALID_REQUEST'});if(e instanceof Error&&['REVISION_CONFLICT','SHELTER_VERSION_CHANGED'].includes(e.message))return r.code(409).send({error:e.message});if(e instanceof Error&&['PUBLIC_API_BUSY','MOBILE_SNAPSHOT_TOO_LARGE','SNAPSHOT_TOO_LARGE'].includes(e.message))return r.code(503).header('Retry-After','5').send({error:e.message});const status=typeof e==='object'&&e&&'statusCode'in e?Number(e.statusCode):500;if(status>=500)req.log.error({component:'api',requestId:req.id,errorCode:'REQUEST_FAILED'},'request failed');return r.code(status>=400&&status<600?status:500).send({error:'REQUEST_FAILED'});});
 if(config.adminOnly||!production)await registerAdminRoutes(app,store,adminToken,production?config.metricsToken:config.metricsToken??adminToken,metrics);
 if(config.adminOnly)return app;
 const load=new PublicLoad(4);
 const readLimit={config:{rateLimit:{max:60,timeWindow:'1 minute'}}};
 const snapshotLimit={config:{rateLimit:{max:30,timeWindow:'1 minute'}}};
 const publicTimeline=<T extends {actor:string;reason:string}>(rows:T[])=>rows.map(row=>
  row.actor==='operator'?{...row,reason:'Aktualizacja zweryfikowana przez operatora.'}:row);
 const health=async()=>({ok:true,version:APP_VERSION,buildSha:config.buildSha??'unknown',environment:config.stage??'development'});
 app.get('/health',health);app.get('/healthz',health);
 const regionQuery=z.object({regionId:z.string().refine(v=>v==='PL'||v in REGIONS).default('PL')});
 app.get('/status',readLimit,async req=>load.run(async()=>{
  const {regionId}=regionQuery.parse(req.query),{events,health,incidents,radiationMeasurements}=await store.snapshot(),now=new Date();
  return {schemaVersion:1,evaluatedAt:now.toISOString(),radiation:radiationStatus(events,health,regionId,now,radiationMeasurements),...securityLevelStatus(events,health,regionId,now),poland:{...computeStatus(events,health,'PL',now,incidents),...securityLevelStatus(events,health,'PL',now)},region:{id:regionId,name:REGIONS[regionId]??'Cała Polska',...computeStatus(events,health,regionId,now,incidents),...securityLevelStatus(events,health,regionId,now)},sourceHealth:publicSourceHealth(health,now).filter(s=>s.enabled&&s.id!=='UA')};
 }));
 app.get('/v1/map/layers',async()=>({schemaVersion:1,layers:mapLayers}));
 app.get('/v1/map/shelters',readLimit,async(req,reply)=>{const q=mapQuery.parse(req.query);if(store.db.kind!=='postgres')return reply.code(503).send({error:'POSTGIS_REQUIRED'});return load.run(()=>shelterViewport(store,q));});
 app.get('/v1/map/gps-interference',{config:{rateLimit:{max:120,timeWindow:'1 minute'}}},async(req,reply)=>{try{return await gpsInterferenceViewport(gpsInterferenceQuery.parse(req.query));}catch(error){const code=error instanceof Error?error.message:'GPSJAM_DATA_UNAVAILABLE';if(code==='GPSJAM_DATA_UNAVAILABLE'||code.startsWith('GPSJAM_HTTP_'))return reply.code(503).send({error:code});throw error;}});
 app.get('/v1/radiation',readLimit,async req=>load.run(async()=>{const {regionId}=regionQuery.parse(req.query),s=await store.snapshot();return radiationStatus(s.events,s.health,regionId,new Date(),s.radiationMeasurements);}));
 app.get('/v1/ukraine',readLimit,async()=>load.run(()=>ukraineSnapshot(store)));
 app.get('/v1/layers/ukraine.geojson',readLimit,async()=>load.run(async()=>{const s=await ukraineSnapshot(store);return {...s.map,metadata:{coverage:s.coverage,sourceHealth:s.sourceHealth,validUntil:s.validUntil}};}));
 app.get('/v1/neptun',readLimit,async()=>load.run(()=>neptunSnapshot(store)));
 app.get('/v1/map/polish-warnings',readLimit,async req=>load.run(async()=>{
  const {mode}=z.object({mode:z.enum(['areas','overview']).default('areas')}).parse(req.query);
  const now=new Date(), ms=now.getTime();
  return store.db.transaction(async db=>{
   const reader=new Store(db);
   // RSO does not expose a verified ACTUAL flag. Dated notices can appear on
   // the Polish map while the official area overlay keeps its stricter rules.
   const active=(await reader.events({activeOnly:true})).filter(e=>
    !isUa(e)&&!e.securityLevel&&!e.isDemo&&
    (e.messageContext==='ACTUAL'||(mode==='overview'&&isDatedRsoNotice(e)))&&
    e.verification!=='REFUTED'&&(!e.validFrom||Date.parse(e.validFrom)<=ms)&&
    (!e.validTo||Date.parse(e.validTo)>ms)
   );
   const warnings=mode==='overview'?active:active.filter(e=>
    e.officialWarning&&e.verification==='CONFIRMED'&&e.severity!=='INFORMATIONAL'&&
    e.sources.some(source=>source.tier<=2)&&e.latitude===null&&
    (e.areaPrecision==='COUNTRY'||e.areaPrecision==='PROVINCE'||/^\s*TERYT\s*:/i.test(e.locationText??''))
   );
   const ids=new Set(['IMGW_METEO',...warnings.flatMap(e=>e.sources.map(s=>s.id))]);
   const sources=publicSourceHealth(await reader.health(),now).filter(s=>s.enabled&&(
    ids.has(s.id)||(mode==='overview'&&s.id!=='UA'&&(s.sourceClass==='STATUS'||s.id==='IMGW_HYDRO'))
   ));
   return {schemaVersion:1,regionId:'PL',...(mode==='overview'?{mode,includesRsoNotices:true}:{}),events:warnings,sources};
  });
 }));
 const liveFlights=config.liveFlights??createFlightradar24();
 app.get('/v1/neptun/live-flights',{config:{rateLimit:{max:15,timeWindow:'1 minute'}}},liveFlights);
 app.get('/v1/layers/neptun.geojson',readLimit,async()=>load.run(async()=>{const s=await neptunSnapshot(store);return {type:'FeatureCollection',features:[...s.live.map.features,...s.map.features],metadata:{mode:s.mode,liveState:s.live.state,coverage:s.coverage,safetyDelayHours:s.safetyDelayHours,minimumPublishedPrecisionKm:s.minimumPublishedPrecisionKm,sourceHealth:s.sourceHealth,attribution:s.live.attribution}};}));
 app.get('/v1/neptun/:id/timeline',async req=>publicTimeline(await store.neptunTimeline(z.object({id:z.string().regex(/^NEPTUN-[A-Za-z0-9._:-]{1,120}$/)}).parse(req.params).id)));
 app.get('/v1/sources',async()=>({sourceHealth:publicSourceHealth(await store.health()).filter(s=>s.enabled)}));
 const pushUnavailable=(r:any)=>r.code(503).send({error:'PUSH_NOT_CONFIGURED'});
 const pushRoute={bodyLimit:16*1024,config:{rateLimit:{max:10,timeWindow:'1 minute'}}};
 app.post('/v1/push/devices',pushRoute,async(req,r)=>{
  if(!push)return pushUnavailable(r);
  return push.register(pushRegisterSchema.parse(req.body),bearerSecret(req.headers.authorization));
 });
 app.put('/v1/push/devices/:id',pushRoute,async(req,r)=>{
  if(!push)return pushUnavailable(r);
  const {id}=z.object({id:pushDeviceIdSchema}).parse(req.params);
  return push.update(id,pushUpdateSchema.parse(req.body),bearerSecret(req.headers.authorization));
 });
 app.put('/v1/push/devices/:id/preferences',pushRoute,async(req,r)=>{
  if(!push)return pushUnavailable(r);
  const {id}=z.object({id:pushDeviceIdSchema}).parse(req.params);
  return push.preferences(id,pushPreferencesSchema.parse(req.body),bearerSecret(req.headers.authorization));
 });
 app.get('/v1/push/devices/:id',async(req,r)=>{
  if(!push)return pushUnavailable(r);
  const {id}=z.object({id:pushDeviceIdSchema}).parse(req.params);
  return push.status(id,bearerSecret(req.headers.authorization));
 });
 app.post('/v1/push/devices/:id/test',{bodyLimit:1024,config:{rateLimit:{max:3,timeWindow:'1 minute'}}},async(req,r)=>{
  if(!push)return pushUnavailable(r);
  const {id}=z.object({id:pushDeviceIdSchema}).parse(req.params);
  return push.testNotification(id,bearerSecret(req.headers.authorization));
 });
 app.delete('/v1/push/devices/:id',async(req,r)=>{
  if(!push)return pushUnavailable(r);
  const {id}=z.object({id:pushDeviceIdSchema}).parse(req.params);
  return push.unregister(id,bearerSecret(req.headers.authorization));
 });
 app.post('/v1/around',readLimit,async(req,reply)=>{
  const q=aroundQuerySchema.parse(req.body);
  if(store.db.kind!=='postgres')return reply.code(503).send({error:'POSTGIS_REQUIRED'});
  return load.run(()=>aroundLocation(store,q,new Date()));
 });
 const ready=async(_:unknown,reply:any)=>{
  try{await store.db.all('SELECT 1 AS ok');if(production&&store.db.kind!=='postgres')throw new Error('POSTGIS_REQUIRED');
   if(production)await assertSchema(store.db);
   else if(store.db.kind==='postgres'&&!(await store.db.all("SELECT extname FROM pg_extension WHERE extname='postgis'")).length)throw new Error('POSTGIS_REQUIRED');
   return reply.send({ready:true,database:store.db.kind,postgis:store.db.kind==='postgres'});
  }catch{return reply.code(503).send({ready:false,error:'DATABASE_UNAVAILABLE'});}
 };
 app.get('/ready',ready);
 // Legacy readiness contract used by existing preview checks; production probes use /ready.
 app.get('/readyz',async(_,reply)=>{
  try{
   await store.db.all('SELECT 1 AS ok');
   const sources=publicSourceHealth(await store.health()).filter(s=>s.enabled&&s.id!=='UA');
   const synchronized=sources.length>0&&sources.every(s=>s.state==='HEALTHY');
   return reply.code(synchronized?200:503).send({ready:synchronized,database:store.db.kind,sourceHealth:sources});
  }catch{return reply.code(503).send({ready:false,error:'DATABASE_UNAVAILABLE'});}
 });
 const shelterQuery=z.object({regionId:z.string().refine(v=>v==='PL'||v in REGIONS).default('PL'),q:z.string().trim().max(120).default(''),limit:z.coerce.number().int().min(1).max(500).default(50),offset:z.coerce.number().int().min(0).max(500000).default(0),version:z.string().regex(/^[a-f0-9]{64}$/).optional()});
 const sheltersResponse=async(query:z.infer<typeof shelterQuery>,bbox?:[number,number,number,number])=>{
  const result=await store.shelterPage({...query,bbox});
  return {schemaVersion:1,serverTime:new Date().toISOString(),...result,health:result.health?sourceHealth([result.health])[0]:null};
 };
 app.get('/v1/shelters',readLimit,async req=>load.run(()=>sheltersResponse(shelterQuery.parse(req.query))));
 const nearestShelterBody=z.object({latitude:z.number().min(-90).max(90),longitude:z.number().min(-180).max(180),limit:z.number().int().min(1).max(10).default(3)});
 const nearestSheltersResponse=async(q:z.infer<typeof nearestShelterBody>)=>{
  const items=await store.nearestShelters(q.latitude,q.longitude,q.limit);
  const health=(await store.health()).find(h=>h.id==='SHELTERS');
  return {schemaVersion:1,serverTime:new Date().toISOString(),query:{latitude:q.latitude,longitude:q.longitude},items,health:health?sourceHealth([health])[0]:null};
 };
 // Precise coordinates belong in the request body, not URLs/proxy access logs.
 app.post('/v1/shelters/nearest',readLimit,async req=>load.run(()=>nearestSheltersResponse(nearestShelterBody.parse(req.body))));
 app.get('/v1/layers/shelters.geojson',readLimit,async(req,reply)=>load.run(async()=>{
  const raw=z.object({bbox:z.string().optional()}).parse(req.query).bbox;
  const bbox=raw===undefined?undefined:z.tuple([z.number().min(-180).max(180),z.number().min(-90).max(90),z.number().min(-180).max(180),z.number().min(-90).max(90)]).refine(b=>b[0]<=b[2]&&b[1]<=b[3]).parse(raw.split(',').map(Number));
  if(bbox&&store.db.kind!=='postgres')return reply.code(503).send({error:'POSTGIS_REQUIRED'});
  const result=await sheltersResponse(shelterQuery.parse(req.query),bbox),{items,...metadata}=result;
  return {type:'FeatureCollection',metadata,features:items.map(s=>({type:'Feature',id:s.id,geometry:{type:'Point',coordinates:[s.longitude,s.latitude]},properties:s}))};
 }));
 app.get('/v1/snapshot',snapshotLimit,async(req,reply)=>{
  const {mode}=z.object({mode:z.enum(['full','compact','mobile']).default('full')}).parse(req.query);
  const {regionId}=regionQuery.parse(req.query);
  const body=await load.snapshot(`${mode}:${regionId}`,async()=>{
   const {events,health,incidents,radiationMeasurements}=await store.snapshot(mode==='mobile'?regionId:undefined),now=new Date();
   const sources=publicSourceHealth(health,now).filter(s=>s.enabled&&s.id!=='UA');
   const shelterPage=await sheltersResponse(shelterQuery.parse({regionId}));
   const regionalEvents=events.filter(e=>!isUa(e)&&!e.securityLevel&&
    (regionId==='PL'||!e.regions.length||e.regions.includes('PL')||e.regions.includes(regionId)));
   let selectedEvents=regionalEvents;
   if(mode==='mobile'){
    const nowMs=now.getTime();
    const isCurrent=(e:typeof events[number])=>e.lifecycle==='SCHEDULED'||
     (e.lifecycle==='ACTIVE'&&(!e.validTo||Date.parse(e.validTo)>nowMs));
    const history:typeof events=[];
    let historyBytes=0;
    for(const event of regionalEvents){
     if(isCurrent(event)||history.length>=120)continue;
     const bytes=Buffer.byteLength(JSON.stringify(event));
     if(historyBytes+bytes>1024*1024)continue;
     history.push(event);
     historyBytes+=bytes;
    }
    selectedEvents=[...regionalEvents.filter(isCurrent),...history];
   }
   const byId=new Map((mode==='mobile'?selectedEvents:events).map((event,index)=>[event.id,{event,index}]));
   const snapshotIncidents=incidents.flatMap(incident=>{
    const reports=incident.relatedEventIds.flatMap(id=>byId.get(id)??[])
     .sort((a,b)=>a.index-b.index).map(({event})=>event);
    if(mode==='mobile'){
     if(!reports.length)return [];
     return [{
      ...incident,relatedEventIds:reports.map(e=>e.id),
      primaryEventId:choosePrimary(reports,now).id,reports,
     }];
    }
    if(!reports.some(e=>regionId==='PL'||e.regions.includes(regionId)))return [];
    return [{...incident,reports}];
   });
   const result={schemaVersion:1,serverTime:now.toISOString(),releaseStage:'ALPHA',regionId,radiation:radiationStatus(events,health,regionId,now,radiationMeasurements),incidents:snapshotIncidents,status:computeStatus(events,health,regionId,now,incidents),nationalStatus:computeStatus(events,health,'PL',now,incidents),events:selectedEvents,sources,sourceHealth:sources,shelters:shelterPage.items,shelterPage,...securityLevelStatus(events,health,regionId,now),nationalSecurityLevels:securityLevelStatus(events,health,'PL',now).securityLevels,ukraineAlerts:[],capabilities:{push:!!push&&push.providerReadyAny,pushProviders:{android:push?.providerReady('ANDROID')??false,ios:push?.providerReady('IOS')??false},shelters:shelterPage.version!==null,ukraine:false,neptun:true,liveMap:store.db.kind==='postgres',rcb:true,rso:true,wczk:true,imgwMeteo:true,imgwHydro:true,correlation:true,paa:true,paaMeasurements:true,cert:true,csirtGov:false,sg:true,police:true,pspIncidents:true,around:true,watchedLocations:true}};
   if(mode==='mobile'){
    const body=JSON.stringify({
     ...result,
     incidents:snapshotIncidents.map(({reports,...incident})=>incident),
     snapshotMode:'mobile',
     historyLimited:selectedEvents.length<regionalEvents.length,
    });
    if(Buffer.byteLength(body)>4*1024*1024)throw workloadLimitError('MOBILE_SNAPSHOT_TOO_LARGE');
    return body;
   }
   const body=JSON.stringify(mode==='full'?result:{...result,snapshotMode:'compact',omittedSections:['incidentReports','shelterItems'],incidents:snapshotIncidents.map(({reports,...incident})=>incident),shelters:[],shelterPage:{...shelterPage,items:[]}});
   if(Buffer.byteLength(body)>12*1024*1024)throw workloadLimitError('SNAPSHOT_TOO_LARGE');
   return body;
  });
  return reply.type('application/json').send(body);
 });
 app.get('/v1/layers/events.geojson',readLimit,async(req,reply)=>load.run(async()=>{
  const {regionId}=regionQuery.parse(req.query);
  const {bbox:raw,source}=z.object({bbox:z.string().optional(),source:z.enum(['ALL','RCB','RSO','WCZK','IMGW_METEO','IMGW_HYDRO','PAA','SG','POLICE','PSP_INCIDENTS']).default('ALL')}).parse(req.query);
  const bbox=raw===undefined?undefined:z.tuple([z.number().min(-180).max(180),z.number().min(-90).max(90),z.number().min(-180).max(180),z.number().min(-90).max(90)]).refine(b=>b[0]<=b[2]&&b[1]<=b[3]).parse(raw.split(',').map(Number));
  if(bbox&&store.db.kind!=='postgres')return reply.code(503).send({error:'POSTGIS_REQUIRED'});
  const rows=(await store.spatialEvents(bbox)).filter(e=>!isUa(e)&&!e.isDemo&&(source==='ALL'||e.sources.some(s=>source==='WCZK'?s.id.startsWith('WCZK-'):s.id===source))&&(regionId==='PL'||!e.regions.length||e.regions.includes('PL')||e.regions.includes(regionId)));
  return {type:'FeatureCollection',features:rows.map(e=>({type:'Feature',id:e.id,geometry:e.geometry,properties:{title:e.title,eventType:e.eventType,severity:e.severity,lifecycle:e.lifecycle,messageContext:e.messageContext,validTo:e.validTo,publicationDate:e.publicationDate,sourceUrl:e.sources[0].url,sourceIds:e.sources.map(s=>s.id),layerId:e.sources.some(s=>s.id==='PAA')?'radiation':e.sources.some(s=>s.id==='SG')?'border':e.sources.some(s=>s.id==='POLICE'||s.id==='PSP_INCIDENTS')?'service_incidents':e.sources.some(s=>s.id.startsWith('WCZK-'))?'WCZK':'events',areaPrecision:e.areaPrecision}}))};
 }));
 app.get('/v1/incidents/:id/timeline',readLimit,async req=>load.run(async()=>publicTimeline(await store.incidentTimeline(z.object({id:z.string().regex(/^INC-[a-f0-9]{24}$/)}).parse(req.params).id))));
 app.get('/v1/incidents/:id/history',async req=>store.incidentHistory(z.object({id:z.string().regex(/^INC-[a-f0-9]{24}$/)}).parse(req.params).id));
 app.get('/v1/events/:id/timeline',async req=>publicTimeline(await store.timeline(z.object({id:z.string().max(150)}).parse(req.params).id)));
 await initializeSources(store);return app;
}

async function registerAdminRoutes(app:FastifyInstance,store:Store,adminToken:string|undefined,metricsToken:string|undefined,metrics:RequestMetrics){
 const authenticate=(token:string|undefined)=>async(req:FastifyRequest,reply:FastifyReply)=>{
  const actual=Buffer.from(req.headers.authorization??''),expected=Buffer.from(`Bearer ${token??''}`);
  if(!token||token.length<32||actual.length!==expected.length||!timingSafeEqual(actual,expected)){
   return reply.code(401).send({error:'UNAUTHORIZED'});
  }
 };
 // The hooks run at onRequest, before parsing or buffering a request body.
 const operatorAuth=authenticate(adminToken);
 const adminRateLimit={max:10,timeWindow:'1 minute'};
 const adminRoute={onRequest:operatorAuth,config:{rateLimit:adminRateLimit}};
 app.addContentTypeParser(['text/csv','application/csv'],{parseAs:'string',bodyLimit:32*1024*1024},(_req,body,done)=>done(null,body));
 app.get('/admin/metrics',{onRequest:authenticate(metricsToken),config:{rateLimit:adminRateLimit}},async()=>({version:APP_VERSION,requests:Object.fromEntries([...metrics].map(([key,{samples,...value}])=>{const sorted=[...samples].sort((a,b)=>a-b);return [key,{...value,p95Ms:sorted[Math.max(0,Math.ceil(sorted.length*0.95)-1)]??null,p95SampleCount:sorted.length}];})),operations:await operationalMetrics(store.db),sources:sourceHealth(await store.health()).map(s=>({id:s.id,state:s.state,lastSuccessfulSyncAt:s.lastSuccessfulSyncAt,errorCode:s.errorCode}))}));
 app.post('/admin/events',adminRoute,async req=>{const b=z.object({event:eventSchema,expectedRevision:z.number().int().nonnegative(),reason:z.string().min(10).max(1000)}).parse(req.body);await store.put({...b.event,reviewed:true},'operator',b.reason,b.expectedRevision);return {ok:true};});
 app.post('/admin/neptun',adminRoute,async req=>{const b=z.object({track:neptunTrackSchema,expectedRevision:z.number().int().nonnegative(),reason:z.string().min(10).max(1000)}).parse(req.body);await store.putNeptunTrack({...b.track,reviewed:true},'operator',b.reason,b.expectedRevision);return {ok:true};});
 let running=false;app.post('/admin/ingest',adminRoute,async(_req,r)=>{if(running)return r.code(409).send({error:'INGEST_RUNNING'});running=true;try{await ingest(store);if(process.env.UKRAINE_ALARM_API_KEY?.trim())await ingestUkraineLive(store);return {ok:true};}finally{running=false;}});
 const adminShelterImportRoute={onRequest:operatorAuth,bodyLimit:32*1024*1024,config:{rateLimit:{max:2,timeWindow:'10 minutes'}}};
 app.post('/admin/shelters/import',adminShelterImportRoute,async(req,r)=>{
  if(typeof req.body!=='string'||!req.body.trim())return r.code(400).send({error:'SHELTER_CSV_REQUIRED'});
  const started=Date.now(),now=new Date();
  try{
   const beforeText=await fetchPublic(SHELTER_RESOURCE),prepared=prepareOperatorShelterSnapshot(req.body,beforeText,now);
   const after=parseShelterResource(await fetchPublic(SHELTER_RESOURCE),new Date());
   if(after.dataDate!==prepared.metadata.catalogDataDate||after.sourceUpdatedAt!==prepared.metadata.catalogUpdatedAt||after.count!==prepared.metadata.catalogItemCount)return r.code(409).send({error:'SHELTER_EXPORT_CHANGED_DURING_IMPORT'});
   await initializeSources(store);
   const previous=(await store.health()).find(h=>h.id==='SHELTERS');
   if(!previous)return r.code(503).send({error:'SHELTER_SOURCE_NOT_INITIALIZED'});
   if(previous.sourceUpdatedAt&&Date.parse(prepared.metadata.sourceUpdatedAt)<Date.parse(previous.sourceUpdatedAt))return r.code(409).send({error:'SHELTER_SNAPSHOT_OLDER_THAN_LAST_GOOD'});
   const importedAt=new Date().toISOString();
   await store.applyShelterSync(prepared.shelters,{
    ...previous,...prepared.metadata,enabled:true,state:'HEALTHY',lastAttempt:importedAt,lastSuccess:importedAt,lastItemTime:prepared.metadata.sourceUpdatedAt,
    failureCount:0,responseTime:Date.now()-started,complete:true,coverage:'FACILITY_CATALOG',pagesFetched:1,itemCount:prepared.shelters.length,errorCode:null,adapterVersion:'operator-official-csv/1.0.0'
   });
   return {ok:true,itemCount:prepared.shelters.length,dataDate:prepared.metadata.dataDate,sourceUpdatedAt:prepared.metadata.sourceUpdatedAt,sourceContentHash:prepared.metadata.sourceContentHash,provenance:prepared.metadata.fallbackSelected};
  }catch(error){
   const code=error instanceof Error?error.message:'SHELTER_IMPORT_FAILED';
   if(/^SHELTER_[A-Z0-9_]{2,100}$/.test(code))return r.code(400).send({error:code});
   throw error;
  }
 });
}
