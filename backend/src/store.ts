import {radiationMeasurementSchema,type RadiationMeasurement} from './radiation.js';
import {correlate,type Incident} from './correlation.js';
import {DatabaseSync} from 'node:sqlite';
import {createHash,randomUUID} from 'node:crypto';
import pg from 'pg';
import {eventSchema,type Event,type Health} from './domain.js';
import {shelterSchema,searchText,type Shelter,type ShelterFilter} from './shelter.js';
import {neptunTrackSchema,type NeptunTrack} from './neptun.js';
import {initWorkerMetrics} from './operations.js';
import {initPushStore,queuePushChanges,type PushEventChange} from './push.js';
type Row=Record<string,unknown>;
export interface Db {
 kind:'postgres'|'sqlite';
 all(sql:string,params?:unknown[]):Promise<Row[]>;
 run(sql:string,params?:unknown[]):Promise<void>;
 transaction<T>(work:(db:Db)=>Promise<T>):Promise<T>;
 close():Promise<void>;
}
export function openDb(url?:string,path='bezpieczna.db',poolMax=Number(process.env.PG_POOL_MAX??10)):Db{
 if(url){
  const pool=new pg.Pool({connectionString:url,max:poolMax,connectionTimeoutMillis:5000,idleTimeoutMillis:30000,statement_timeout:30000,query_timeout:35000});
  const convert=(s:string)=>{let i=0;return s.replace(/\?/g,()=>`$${++i}`);};
  const handle=(client:pg.Pool|pg.PoolClient):Db=>({kind:'postgres',
   all:async(s,v=[]) => (await client.query(convert(s),v)).rows as Row[],
   run:async(s,v=[])=>{await client.query(convert(s),v);},
   transaction:async work=>{
    const c=await pool.connect();
    try{await c.query('BEGIN ISOLATION LEVEL REPEATABLE READ');const result=await work(handle(c));await c.query('COMMIT');return result;}
    catch(e){await c.query('ROLLBACK');throw e;}finally{c.release();}
   },close:async()=>pool.end(),
  });return handle(pool);
 }
 const d=new DatabaseSync(path);d.exec('PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;');
 const raw:Db={kind:'sqlite',all:async(s,v=[])=>d.prepare(s).all(...v as (string|number|null)[]) as Row[],run:async(s,v=[])=>{d.prepare(s).run(...v as (string|number|null)[]);},transaction:async()=>{throw new Error('NESTED_TRANSACTION_UNSUPPORTED');},close:async()=>d.close()};
 let tail:Promise<unknown>=Promise.resolve();
 const queued=<T>(job:()=>Promise<T>)=>{const result=tail.then(job);tail=result.catch(()=>{});return result;};
 return {...raw,all:(s,v)=>queued(()=>raw.all(s,v)),run:(s,v)=>queued(()=>raw.run(s,v)),close:()=>queued(()=>raw.close()),transaction:work=>queued(async()=>{
  d.exec('BEGIN');try{const result=await work(raw);d.exec('COMMIT');return result;}catch(e){d.exec('ROLLBACK');throw e;}
 })};
}
export class Store{
 constructor(readonly db:Db){}
 async init(options:{reconcile?:boolean}={}){
  if(this.db.kind==='postgres')await this.db.run('CREATE EXTENSION IF NOT EXISTS postgis');
  await this.db.run('CREATE TABLE IF NOT EXISTS event_revisions(event_id TEXT NOT NULL, revision INTEGER NOT NULL, payload TEXT NOT NULL, content_hash TEXT NOT NULL, actor TEXT NOT NULL, reason TEXT NOT NULL, recorded_at TEXT NOT NULL, PRIMARY KEY(event_id,revision))');
  await this.db.run('CREATE TABLE IF NOT EXISTS incident_revisions(incident_id TEXT NOT NULL,revision INTEGER NOT NULL,payload TEXT NOT NULL,content_hash TEXT NOT NULL,recorded_at TEXT NOT NULL,PRIMARY KEY(incident_id,revision))');
  await this.db.run('CREATE TABLE IF NOT EXISTS source_health(id TEXT PRIMARY KEY,payload TEXT NOT NULL)');
  await this.db.run('CREATE TABLE IF NOT EXISTS neptun_track_revisions(track_id TEXT NOT NULL,revision INTEGER NOT NULL,payload TEXT NOT NULL,content_hash TEXT NOT NULL,actor TEXT NOT NULL,reason TEXT NOT NULL,recorded_at TEXT NOT NULL,PRIMARY KEY(track_id,revision))');
  await this.db.run('CREATE TABLE IF NOT EXISTS radiation_measurements(station_id TEXT PRIMARY KEY,payload TEXT NOT NULL)');
  await this.db.run('CREATE TABLE IF NOT EXISTS shelters(id TEXT PRIMARY KEY,region_id TEXT NOT NULL,search_text TEXT NOT NULL,payload TEXT NOT NULL)');
  await this.db.run('CREATE INDEX IF NOT EXISTS shelter_region_idx ON shelters(region_id,id)');
  await initPushStore(this.db);
  await initWorkerMetrics(this.db);
  if(this.db.kind==='postgres'){
   // An indexed generated column keeps geometry and the audited event payload
   // in the same atomic write, including existing events during migration.
   await this.db.run(`ALTER TABLE event_revisions ADD COLUMN IF NOT EXISTS geom geometry(Geometry,4326) GENERATED ALWAYS AS (
    CASE WHEN payload::jsonb->'geometry' IS NOT NULL AND payload::jsonb->'geometry' <> 'null'::jsonb
     THEN ST_SetSRID(ST_GeomFromGeoJSON(payload::jsonb->'geometry'),4326)
     WHEN payload::jsonb->>'longitude' IS NOT NULL AND payload::jsonb->>'latitude' IS NOT NULL
     THEN ST_SetSRID(ST_MakePoint((payload::jsonb->>'longitude')::double precision,(payload::jsonb->>'latitude')::double precision),4326)
     ELSE NULL END) STORED CHECK (geom IS NULL OR ST_IsValid(geom))`);
   await this.db.run('CREATE INDEX IF NOT EXISTS event_geometry_gist ON event_revisions USING GIST (geom)');
   await this.db.run(`ALTER TABLE shelters ADD COLUMN IF NOT EXISTS geom geometry(Point,4326) GENERATED ALWAYS AS (ST_SetSRID(ST_MakePoint((payload::jsonb->>'longitude')::double precision,(payload::jsonb->>'latitude')::double precision),4326)) STORED`);
   await this.db.run('CREATE INDEX IF NOT EXISTS shelter_geometry_gist ON shelters USING GIST (geom)');
  }
  if(options.reconcile!==false)
   await this.db.transaction(async db=>{const s=new Store(db);await s.reconcileIncidents(await s.events());});
 }
 async events({activeOnly=false}:{activeOnly?:boolean}={}):Promise<Event[]>{
  const payload=this.db.kind==='postgres'?'r.payload::jsonb':'r.payload';
  const filter=activeOnly?` WHERE ${payload}->>'lifecycle'='ACTIVE'`:'';
  const rows=await this.db.all('SELECT r.payload FROM event_revisions r JOIN (SELECT event_id,MAX(revision) AS rev FROM event_revisions GROUP BY event_id) last ON r.event_id=last.event_id AND r.revision=last.rev'+filter);
  return rows.map(r=>eventSchema.parse(JSON.parse(r.payload as string))).sort((a,b)=>(b.publishedAt??b.publicationDate??'').localeCompare(a.publishedAt??a.publicationDate??'')||a.id.localeCompare(b.id));
 }
 async snapshot(mobileRegion?:string){return this.db.transaction(async db=>{
  const s=new Store(db);
  const events=mobileRegion?await s.mobileSnapshotEvents(mobileRegion):await s.events();
  return {events,health:await s.health(),incidents:await s.incidents(),radiationMeasurements:await s.radiationMeasurements()};
 });}
 private async mobileSnapshotEvents(region:string){
  const postgres=this.db.kind==='postgres';
  const document=postgres?'latest.payload::jsonb':'latest.payload';
  const regionScope=region==='PL'?'TRUE':postgres
   ? `(jsonb_array_length(${document}->'regions')=0 OR EXISTS (SELECT 1 FROM jsonb_array_elements_text(${document}->'regions') AS region(code) WHERE code IN ('PL',?)))`
   : `(json_array_length(${document},'$.regions')=0 OR EXISTS (SELECT 1 FROM json_each(${document},'$.regions') WHERE value IN ('PL',?)))`;
  const paa=postgres
   ? `EXISTS (SELECT 1 FROM jsonb_array_elements(${document}->'sources') AS source(item) WHERE item->>'id'='PAA')`
   : `EXISTS (SELECT 1 FROM json_each(${document},'$.sources') WHERE value->>'id'='PAA')`;
  // Keep the inputs to national and regional status/radiation intact. Limit
  // only the remaining, region-relevant history before reading it into Node.
  const statusRelevant=`(${document}->>'lifecycle' IN ('ACTIVE','SCHEDULED') OR
   (${document}->>'lifecycle'='UNKNOWN' AND ${document}->>'officialWarning' IN (${postgres?"'true'":'1'}))
   OR ${document}->>'securityLevel' IS NOT NULL OR ${paa})`;
  const rows=await this.db.all(`WITH latest AS (
   SELECT r.payload,r.event_id FROM event_revisions r
   JOIN (SELECT event_id,MAX(revision) AS rev FROM event_revisions GROUP BY event_id) current
   ON r.event_id=current.event_id AND r.revision=current.rev
  ), history AS (
   SELECT payload,event_id FROM latest WHERE NOT ${statusRelevant} AND ${regionScope}
   AND COALESCE(${document}->>'countryCode','PL')<>'UA'
   ORDER BY COALESCE(${document}->>'publishedAt',${document}->>'publicationDate','') DESC,event_id
   LIMIT 121
  )
  SELECT payload FROM latest WHERE ${statusRelevant}
  UNION ALL SELECT payload FROM history`,region==='PL'?[]:[region]);
  return rows.map(row=>eventSchema.parse(JSON.parse(String(row.payload))))
   .sort((a,b)=>(b.publishedAt??b.publicationDate??'').localeCompare(a.publishedAt??a.publicationDate??'')||a.id.localeCompare(b.id));
 }
 async get(id:string){const r=await this.db.all('SELECT payload FROM event_revisions WHERE event_id=? ORDER BY revision DESC LIMIT 1',[id]);return r.length?eventSchema.parse(JSON.parse(r[0].payload as string)):null;}
 async put(input:Event,actor='adapter',reason='Source content updated',expectedRevision?:number){
  return this.db.transaction(async db=>{const s=new Store(db);const change=await s.putRecord(input,actor,reason,expectedRevision);if(!change)return false;const events=await s.events();await s.reconcileIncidents(events);await queuePushChanges(db,[change],events,await s.incidents());return true;});
 }
 private async putRecord(input:Event,actor='adapter',reason='Source content updated',expectedRevision?:number){
  const e=eventSchema.parse(input);const previous=await this.get(e.id);
  if(expectedRevision!==undefined&&(previous?.revision??0)!==expectedRevision)throw new Error('REVISION_CONFLICT');
  if(actor==='adapter'&&previous?.reviewed)return null;
  // Formatting changes in upstream HTML must not generate user-facing alerts.
  const hash=(v:Event)=>{const {retrievedAt,revision,sourceContentHash,adapterVersion,...stable}=v;if(stable.securityLevel){stable.securityLevel={...stable.securityLevel,isActive:false};if(stable.lifecycle!=='CANCELLED')stable.lifecycle='SCHEDULED';}return createHash('sha256').update(JSON.stringify(stable)).digest('hex');};
  if(previous&&hash(previous)===hash(e))return null;
  const next={...e,revision:(previous?.revision??0)+1};
  try{await this.db.run('INSERT INTO event_revisions(event_id,revision,payload,content_hash,actor,reason,recorded_at) VALUES(?,?,?,?,?,?,?)',[next.id,next.revision,JSON.stringify(next),hash(next),actor,reason,new Date().toISOString()]);}catch(err){if(err instanceof Error&&/unique|duplicate/i.test(err.message))throw new Error('REVISION_CONFLICT');throw err;}
  return {previous,current:next} satisfies PushEventChange;
 }
 async applySync(events:Event[],health:Health){
  await this.db.transaction(async db=>{
   const s=new Store(db),changes:PushEventChange[]=[];
   for(const event of events){
    const change=await s.putRecord(event);
    if(change)changes.push(change);
   }
   const current=await s.events();
   if(health.state==='HEALTHY'&&health.lastSuccess&&health.enabled!==false&&health.complete&&
      health.sourceClass==='STATUS'&&health.absenceSemantics==='AUTHORITATIVE_EMPTY_SET'&&health.coverage==='ACTIVE_WARNINGS'){
    const listed=new Set(events.map(event=>event.id));
    for(const [index,event] of current.entries()){
     if(listed.has(event.id)||event.reviewed||event.sources.length!==1||event.sources[0].id!==health.id||
        (event.lifecycle!=='ACTIVE'&&event.lifecycle!=='SCHEDULED'))continue;
     const expired=event.validTo!==null&&Date.parse(event.validTo)<=Date.parse(health.lastSuccess);
     const change=await s.putRecord({
      ...event,lifecycle:expired?'EXPIRED':'ENDED',validTo:expired?event.validTo:null,retrievedAt:health.lastSuccess,
     },'adapter','No longer listed by the current official warnings feed');
     // An omission updates history without issuing an all-clear notification.
     if(change)current[index]=change.current;
    }
   }
   await s.reconcileIncidents(current);
   if(changes.length)await queuePushChanges(db,changes,current,await s.incidents());
   await s.setHealth(health);
  });
 }
 async applyShelterSync(items:Shelter[],health:Health){
  if(health.id!=='SHELTERS'||health.coverage!=='FACILITY_CATALOG'||!health.complete||!items.length||items.length!==health.itemCount||!health.sourceContentHash)throw new Error('SHELTER_INVALID_BATCH');
  // Validate the whole package before any user-visible replacement.
  const rows=items.map(s=>shelterSchema.parse(s));
  if(new Set(rows.map(s=>s.id)).size!==rows.length)throw new Error('SHELTER_DUPLICATE_ID');

  if(this.db.kind==='postgres'){
   const stage=`shelters_stage_${randomUUID().replaceAll('-','')}`;
   try{
    // Stage outside the final transaction so a large national catalog does not
    // hold locks or one long-running transaction while thousands of rows load.
    await this.db.run(`CREATE TABLE ${stage}(id TEXT PRIMARY KEY,region_id TEXT NOT NULL,search_text TEXT NOT NULL,payload TEXT NOT NULL)`);
    for(let i=0;i<rows.length;i+=500){
     const batch=rows.slice(i,i+500),params=batch.flatMap(s=>[s.id,s.regionId,searchText(`${s.municipality} ${s.county} ${s.address}`),JSON.stringify(s)]);
     await this.db.run(`INSERT INTO ${stage}(id,region_id,search_text,payload) VALUES ${batch.map(()=>'(?,?,?,?)').join(',')}`,params);
    }
    const staged=Number((await this.db.all(`SELECT COUNT(*) AS total FROM ${stage}`))[0].total);
    if(staged!==rows.length)throw new Error('SHELTER_STAGE_COUNT_MISMATCH');

    await this.db.transaction(async db=>{
     const scoped=new Store(db),previous=(await scoped.health()).find(h=>h.id==='SHELTERS');
     if(previous?.sourceUpdatedAt&&health.sourceUpdatedAt&&Date.parse(health.sourceUpdatedAt)<Date.parse(previous.sourceUpdatedAt))throw new Error('SHELTER_SNAPSHOT_OLDER_THAN_LAST_GOOD');
     if(previous?.sourceContentHash===health.sourceContentHash&&previous?.sourceUpdatedAt===health.sourceUpdatedAt&&previous?.dataDate===health.dataDate){
      await scoped.setHealth(health);return;
     }
     // Serialize catalog writers without blocking SELECT. MVCC readers retain
     // the old catalog until the delta and source health commit together.
     await db.run("SET LOCAL statement_timeout='120s'");
     await db.run("SET LOCAL lock_timeout='30s'");
     await db.run('LOCK TABLE shelters IN SHARE ROW EXCLUSIVE MODE');
     await db.run(`DELETE FROM shelters s WHERE NOT EXISTS (SELECT 1 FROM ${stage} t WHERE t.id=s.id)`);
     await db.run(`INSERT INTO shelters(id,region_id,search_text,payload) SELECT id,region_id,search_text,payload FROM ${stage} ORDER BY id
      ON CONFLICT(id) DO UPDATE SET region_id=excluded.region_id,search_text=excluded.search_text,payload=excluded.payload
      WHERE shelters.region_id IS DISTINCT FROM excluded.region_id OR shelters.search_text IS DISTINCT FROM excluded.search_text OR shelters.payload::jsonb IS DISTINCT FROM excluded.payload::jsonb`);
     await scoped.setHealth(health);
    });
   }finally{
    try{await this.db.run(`DROP TABLE IF EXISTS ${stage}`);}catch{}
   }
   return;
  }

  const incoming=rows.map(s=>({
   id:s.id,
   regionId:s.regionId,
   searchText:searchText(`${s.municipality} ${s.county} ${s.address}`),
   payload:JSON.stringify(s)
  }));
  await this.db.transaction(async db=>{
   const scoped=new Store(db),previous=(await scoped.health()).find(h=>h.id==='SHELTERS');
   if(previous?.sourceContentHash!==health.sourceContentHash||previous?.sourceUpdatedAt!==health.sourceUpdatedAt||previous?.dataDate!==health.dataDate){
    const current=await db.all('SELECT id,region_id,search_text,payload FROM shelters');
    const byId=new Map(current.map(row=>[String(row.id),row]));
    const incomingIds=new Set(incoming.map(row=>row.id));
    const changed=incoming.filter(row=>{
     const old=byId.get(row.id);
     if(!old)return true;
     if(String(old.region_id)!==row.regionId||String(old.search_text)!==row.searchText)return true;
     const oldPayload=String(old.payload);
     if(oldPayload===row.payload)return false;
     try{return JSON.stringify(shelterSchema.parse(JSON.parse(oldPayload)))!==row.payload;}
     catch{return true;}
    });
    const removed=current.map(row=>String(row.id)).filter(id=>!incomingIds.has(id));

    for(let i=0;i<changed.length;i+=200){
     const batch=changed.slice(i,i+200),params=batch.flatMap(row=>[row.id,row.regionId,row.searchText,row.payload]);
     await db.run(`INSERT INTO shelters(id,region_id,search_text,payload) VALUES ${batch.map(()=>'(?,?,?,?)').join(',')} ON CONFLICT(id) DO UPDATE SET region_id=excluded.region_id,search_text=excluded.search_text,payload=excluded.payload`,params);
    }
    for(let i=0;i<removed.length;i+=500){
     const batch=removed.slice(i,i+500);
     await db.run(`DELETE FROM shelters WHERE id IN (${batch.map(()=>'?').join(',')})`,batch);
    }
   }
   await scoped.setHealth(health);
  });
 }
 async shelterPage(filter:ShelterFilter){
  return this.db.transaction(db=>new Store(db).readShelterPage(filter));
 }
 private async readShelterPage({regionId,q,limit,offset,version,bbox}:ShelterFilter){
  const health=(await this.health()).find(h=>h.id==='SHELTERS')??null;
  if(version&&health?.sourceContentHash!==version)throw new Error('SHELTER_VERSION_CHANGED');
  const conditions:string[]=[],params:unknown[]=[];
  if(regionId!=='PL'){conditions.push('region_id=?');params.push(regionId);}
  if(q){conditions.push("search_text LIKE ? ESCAPE '!'");params.push('%'+searchText(q).replace(/[!%_]/g,s=>'!'+s)+'%');}
  if(bbox){
   if(this.db.kind!=='postgres')throw new Error('POSTGIS_REQUIRED');
   conditions.push('ST_Intersects(geom,ST_MakeEnvelope(?,?,?,?,4326))');params.push(...bbox);
  }
  const where=conditions.length?' WHERE '+conditions.join(' AND '):'';
  const total=Number((await this.db.all('SELECT COUNT(*) AS total FROM shelters'+where,params))[0].total);
  const rows=await this.db.all('SELECT payload FROM shelters'+where+' ORDER BY id LIMIT ? OFFSET ?',[...params,limit,offset]);
  return {items:rows.map(r=>shelterSchema.parse(JSON.parse(r.payload as string))),total,offset,limit,hasMore:offset+rows.length<total,version:health?.sourceContentHash??null,health,regionId,query:q};
 }
 async nearestShelters(latitude:number,longitude:number,limit:number){
  if(this.db.kind==='postgres'){
   const candidates=Math.max(100,Math.min(1000,limit*25));
   const rows=await this.db.all(`WITH p AS (SELECT ST_SetSRID(ST_MakePoint(?,?),4326) AS g),
    c AS (SELECT s.payload,s.geom FROM shelters s CROSS JOIN p ORDER BY s.geom <-> p.g LIMIT ?)
    SELECT c.payload,ST_DistanceSphere(c.geom,p.g) AS distance_m FROM c CROSS JOIN p ORDER BY distance_m LIMIT ?`,[longitude,latitude,candidates,limit]);
   return rows.map(r=>({point:shelterSchema.parse(JSON.parse(r.payload as string)),distanceMeters:Math.round(Number(r.distance_m))}));
  }
  const rad=(v:number)=>v*Math.PI/180;
  const distance=(s:Shelter)=>{
   const dLat=rad(s.latitude-latitude),dLon=rad(s.longitude-longitude),a=Math.sin(dLat/2)**2+Math.cos(rad(latitude))*Math.cos(rad(s.latitude))*Math.sin(dLon/2)**2;
   return 6371008.8*2*Math.atan2(Math.sqrt(a),Math.sqrt(1-a));
  };
  const rows=(await this.db.all('SELECT payload FROM shelters')).map(r=>shelterSchema.parse(JSON.parse(r.payload as string)));
  return rows.map(point=>({point,distanceMeters:Math.round(distance(point))})).sort((a,b)=>a.distanceMeters-b.distanceMeters||a.point.id.localeCompare(b.point.id)).slice(0,limit);
 }
 async spatialEvents(bbox?:[number,number,number,number]){
  if(this.db.kind==='postgres'){
   const rows=await this.db.all(`SELECT r.payload FROM event_revisions r JOIN (SELECT event_id,MAX(revision) AS rev FROM event_revisions GROUP BY event_id) last ON r.event_id=last.event_id AND r.revision=last.rev WHERE r.geom IS NOT NULL${bbox?' AND ST_Intersects(r.geom,ST_MakeEnvelope(?,?,?,?,4326))':''} ORDER BY r.event_id`,bbox);
   return rows.map(r=>eventSchema.parse(JSON.parse(r.payload as string)));
  }
  if(bbox)throw new Error('POSTGIS_REQUIRED');
  return (await this.events()).filter(e=>e.geometry!==null);
 }
 async nearbyEvents(latitude:number,longitude:number,radiusMeters:number,limit=50){
  if(this.db.kind!=='postgres')throw new Error('POSTGIS_REQUIRED');
  const rows=await this.db.all(`WITH p AS (
      SELECT ST_SetSRID(ST_MakePoint(?,?),4326) AS g
    ), latest AS (
      SELECT DISTINCT ON (event_id) event_id,payload,geom
      FROM event_revisions
      ORDER BY event_id,revision DESC
    )
    SELECT latest.payload,ST_DistanceSphere(latest.geom,p.g) AS distance_m
    FROM latest CROSS JOIN p
    WHERE latest.geom IS NOT NULL
      AND ST_DWithin(latest.geom::geography,p.g::geography,?)
    ORDER BY distance_m,latest.event_id
    LIMIT ?`,[longitude,latitude,radiusMeters,limit]);
  return rows.map(r=>({event:eventSchema.parse(JSON.parse(r.payload as string)),distanceMeters:Math.max(0,Math.round(Number(r.distance_m)))}));
 }
 async timeline(id:string){
  const rows=(await this.db.all('SELECT payload,actor,reason,recorded_at FROM event_revisions WHERE event_id=? ORDER BY revision',[id])).map(r=>({...r,actor:String(r.actor),reason:String(r.reason),recorded_at:String(r.recorded_at),payload:eventSchema.parse(JSON.parse(r.payload as string))}));
  let previous:Event|null=null;
  return rows.map(row=>{
   const current=row.payload,changes:{field:string;from:unknown;to:unknown}[]=[];
   if(!previous)changes.push({field:'CREATED',from:null,to:current.revision});
   else{
    for(const field of ['title','description','lifecycle','verification','validFrom','validTo','correction','regions','ukraine','geometry','geometrySource'] as const){
     const from=previous[field],to=current[field];
     if(JSON.stringify(from)!==JSON.stringify(to))changes.push({field,from,to});
    }
   }
   previous=current;
   return {...row,changes};
  });
 }
 async incidents():Promise<Incident[]>{
  const rows=await this.db.all('SELECT r.payload FROM incident_revisions r JOIN (SELECT incident_id,MAX(revision) AS rev FROM incident_revisions GROUP BY incident_id) last ON r.incident_id=last.incident_id AND r.revision=last.rev');
  return rows.map(r=>JSON.parse(r.payload as string) as Incident).sort((a,b)=>a.id.localeCompare(b.id));
 }
 private async reconcileIncidents(events:Event[]){
  const previous=await this.incidents(),byId=new Map(events.map(e=>[e.id,e]));
  for(const incident of correlate(events,previous)){
   const old=(await this.db.all('SELECT revision,content_hash FROM incident_revisions WHERE incident_id=? ORDER BY revision DESC LIMIT 1',[incident.id]))[0];
   const {revision,...stable}=incident;
   const hash=createHash('sha256').update(JSON.stringify({ ...stable,eventRevisions:incident.relatedEventIds.map(id=>[id,byId.get(id)!.revision])})).digest('hex');
   if(old?.content_hash===hash)continue;
   const next={...incident,revision:Number(old?.revision??0)+1};
   await this.db.run('INSERT INTO incident_revisions(incident_id,revision,payload,content_hash,recorded_at) VALUES(?,?,?,?,?)',[next.id,next.revision,JSON.stringify(next),hash,new Date().toISOString()]);
  }
 }
 async incidentTimeline(id:string){
  const [record]=await this.db.all('SELECT payload FROM incident_revisions WHERE incident_id=? ORDER BY revision DESC LIMIT 1',[id]);
  if(!record)return [];
  const incident=JSON.parse(String(record.payload)) as Incident;
  const rows:Awaited<ReturnType<Store['timeline']>>=[];
  for(const eventId of incident.relatedEventIds)rows.push(...await this.timeline(eventId));
  return rows.sort((a,b)=>String(a.recorded_at).localeCompare(String(b.recorded_at))||a.payload.id.localeCompare(b.payload.id)||a.payload.revision-b.payload.revision);
 }
 async incidentHistory(id:string){return (await this.db.all('SELECT payload,recorded_at FROM incident_revisions WHERE incident_id=? ORDER BY revision',[id])).map(r=>({...r,payload:JSON.parse(r.payload as string)}));}
 async neptunTracks():Promise<NeptunTrack[]>{
  const rows=await this.db.all('SELECT r.payload FROM neptun_track_revisions r JOIN (SELECT track_id,MAX(revision) AS rev FROM neptun_track_revisions GROUP BY track_id) last ON r.track_id=last.track_id AND r.revision=last.rev ORDER BY r.track_id');
  return rows.map(r=>neptunTrackSchema.parse(JSON.parse(r.payload as string)));
 }
 async neptunTrack(id:string){
  const rows=await this.db.all('SELECT payload FROM neptun_track_revisions WHERE track_id=? ORDER BY revision DESC LIMIT 1',[id]);
  return rows.length?neptunTrackSchema.parse(JSON.parse(rows[0].payload as string)):null;
 }
 async putNeptunTrack(input:NeptunTrack,actor='operator',reason='Historical OSINT track reviewed',expectedRevision?:number){
  const t=neptunTrackSchema.parse(input),previous=await this.neptunTrack(t.id);
  if(expectedRevision!==undefined&&(previous?.revision??0)!==expectedRevision)throw new Error('REVISION_CONFLICT');
  const stable=(v:NeptunTrack)=>{const {revision,...rest}=v;return rest;};
  const hash=(v:NeptunTrack)=>createHash('sha256').update(JSON.stringify(stable(v))).digest('hex');
  if(previous&&hash(previous)===hash(t))return false;
  const next={...t,reviewed:true,revision:(previous?.revision??0)+1};
  try{await this.db.run('INSERT INTO neptun_track_revisions(track_id,revision,payload,content_hash,actor,reason,recorded_at) VALUES(?,?,?,?,?,?,?)',[next.id,next.revision,JSON.stringify(next),hash(next),actor,reason,new Date().toISOString()]);}
  catch(err){if(err instanceof Error&&/unique|duplicate/i.test(err.message))throw new Error('REVISION_CONFLICT');throw err;}
  return true;
 }
 async neptunTimeline(id:string){
  const rows=await this.db.all('SELECT payload,actor,reason,recorded_at FROM neptun_track_revisions WHERE track_id=? ORDER BY revision',[id]);
  let previous:NeptunTrack|null=null;
  return rows.map(r=>{
   const current=neptunTrackSchema.parse(JSON.parse(r.payload as string)),changes:{field:string;from:unknown;to:unknown}[]=[];
   if(!previous)changes.push({field:'CREATED',from:null,to:current.revision});
   else for(const field of ['title','description','verification','startedAt','endedAt','directionText','observations'] as const){
    if(JSON.stringify(previous[field])!==JSON.stringify(current[field]))changes.push({field,from:previous[field],to:current[field]});
   }
   previous=current;return {actor:String(r.actor),reason:String(r.reason),recorded_at:String(r.recorded_at),payload:current,changes};
  });
 }
 async radiationMeasurements():Promise<RadiationMeasurement[]>{return (await this.db.all('SELECT payload FROM radiation_measurements ORDER BY station_id')).map(r=>radiationMeasurementSchema.parse(JSON.parse(r.payload as string)));}
 async applyRadiationSync(items:RadiationMeasurement[],health:Health){
  if(health.id!=='PAA_MEASUREMENTS'||!items.length)throw new Error('PAA_MEASUREMENTS_EMPTY');
  const rows=items.map(p=>radiationMeasurementSchema.parse(p));
  if(new Set(rows.map(p=>p.stationId)).size!==rows.length)throw new Error('PAA_DUPLICATE_STATION');
  await this.db.transaction(async db=>{const s=new Store(db),old=await s.radiationMeasurements();
   for(const p of rows){const prev=old.find(v=>v.stationId===p.stationId);if(prev&&(Date.parse(p.measuredAt)<Date.parse(prev.measuredAt)||Date.parse(p.sourceUpdatedAt)<Date.parse(prev.sourceUpdatedAt)))throw new Error('PAA_MEASUREMENT_REGRESSION');}
   await db.run('DELETE FROM radiation_measurements');
   for(const p of rows){
    const prev=old.find(v=>v.stationId===p.stationId);
    // Never trust a history supplied by the feed. A correction replaces the
    // current sample and never creates two values at one instant.
    const samples=new Map<number,number>();
    const end=Date.parse(p.measuredAt);
    if(prev&&prev.latitude===p.latitude&&prev.longitude===p.longitude){
     for(const [t,value] of prev.history??[])samples.set(t,value);
     samples.set(Date.parse(prev.measuredAt),prev.unit==='nSv/h'?prev.value/1000:prev.value);
    }
    const history=[...samples].filter(([t])=>t>=end-86400000&&t<end).slice(-288);
    await db.run('INSERT INTO radiation_measurements(station_id,payload) VALUES(?,?)',[p.stationId,JSON.stringify({...p,history:history.length?history:undefined})]);
   }
   await s.setHealth(health);
  });
 }
 async health():Promise<Health[]>{return (await this.db.all('SELECT payload FROM source_health ORDER BY id')).map(r=>JSON.parse(r.payload as string) as Health);}
 async setHealth(h:Health){await this.db.run('INSERT INTO source_health(id,payload) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload',[h.id,JSON.stringify(h)]);}
}
