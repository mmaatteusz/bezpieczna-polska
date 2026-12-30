import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {generateKeyPairSync} from 'node:crypto';
import {DateTime} from 'luxon';
import {buildApp} from '../src/app.js';
import {eventSchema,computeStatus,type Event} from '../src/domain.js';
import {neptunTrackSchema} from '../src/neptun.js';
import {FcmProvider,PushService,queuePushChanges,type PushMessage,type PushProvider,type PushSendResult,type PushPlatform} from '../src/push.js';
import {parseRcbArticle} from '../src/rcb-adapter.js';
import {openDb,Store,type Db} from '../src/store.js';

const key=Buffer.alloc(32,7);
const secret='bp_push_'+ 'A'.repeat(43);
// Keep the dispatch clock safely after wall-clock queue insertion times. The
// production outbox is queued with its actual current timestamp.
const now=new Date(Date.now()+1000);
const iso=(offsetMs:number)=>new Date(now.getTime()+offsetMs).toISOString();

class FakeProvider implements PushProvider{
 sent:{platform:PushPlatform;token:string;title:string;message:PushMessage}[]=[];
 results:PushSendResult[]=[];
 isReady=true;
 ready(){return this.isReady;}
 async send(platform:PushPlatform,token:string,message:PushMessage){
  this.sent.push({platform,token,title:message.title,message});
  return this.results.shift()??{kind:'SUCCESS',code:'OK'};
 }
}
const basePreferences=(patch:Record<string,unknown>={})=>({
 criticalPoland:true,regionAlerts:true,watchedLocations:true,cyber:true,border:true,ukraine:false,
 regionId:'04',locations:[],...patch
});
const registerBody=(id:string,token='fcm_token_'+id.replace(/-/g,''),patch:Record<string,unknown>={})=>({
 installationId:id,platform:'ANDROID',token,appVersion:'0.1.0-alpha.15',language:'pl-PL',preferences:basePreferences(),...patch
});
const deviceA='11111111-1111-4111-8111-111111111111';
const deviceB='22222222-2222-4222-8222-222222222222';

function event(id:string,patch:Partial<Event>={}):Event{
 return eventSchema.parse({
  id:'push-fixture-'+id,title:'Oficjalne ostrzeżenie testowe',description:'Syntetyczny komunikat używany wyłącznie w testach push.',
  eventType:'WEATHER',severity:'CRITICAL',verification:'CONFIRMED',lifecycle:'ACTIVE',messageContext:'ACTUAL',
  regions:['04'],geographicScope:'REGIONAL',publishedAt:iso(-5*60000),publicationDate:iso(0).slice(0,10),
  retrievedAt:iso(-4*60000),validFrom:iso(-10*60000),validTo:iso(2*3600000),
  sources:[{id:'RCB',name:'RCB',url:'https://www.gov.pl/web/rcb/',tier:1}],instructions:['Zachowaj ostrożność.'],
  officialWarning:true,reviewed:false,revision:1,correction:null,latitude:null,longitude:null,geometry:null,
  locationText:'województwo kujawsko-pomorskie',areaPrecision:'PROVINCE',adapterVersion:'fixture',
  sourceContentHash:'a'.repeat(64),isDemo:false,...patch
 });
}
function uaEvent(id:string):Event{
 return eventSchema.parse({
  ...event(id),id:'UA-push-'+id,origin:'OFFICIAL_FOREIGN',countryCode:'UA',regions:[],geographicScope:'REGIONAL',
  sources:[{id:'UA',name:'UkraineAlarm',url:'https://map.ukrainealarm.com/',tier:1}],
  ukraine:{regionId:'fixture',regionName:'Obwód testowy',regionType:'State',parentRegionId:null,alertType:'AIR',kind:'OFFICIAL_ALERT',sourceUpdatedAt:iso(-5*60000)},
  geometry:null,geometrySource:undefined
 });
}
async function outbox(db:Db){return db.all('SELECT * FROM push_outbox ORDER BY event_revision,created_at,id');}
async function device(db:Db,id=deviceA){return (await db.all('SELECT * FROM push_devices WHERE device_id=?',[id]))[0];}
async function setup(){
 const db=openDb(undefined,':memory:'),store=new Store(db);await store.init();const provider=new FakeProvider(),push=new PushService(db,key,provider);
 return {db,store,provider,push};
}

test('device registration encrypts token and authenticated update rotates it',async()=>{
 const {db,push}=await setup();
 try{
  const first='fcm_token_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789',second='fcm_token_rotated_ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  await push.register(registerBody(deviceA,first),secret,now);
  let row=await device(db);
  assert.notEqual(row.token_ciphertext,first);assert.equal(String(row.token_ciphertext).includes(first),false);assert.equal(String(row.manage_secret_hash).includes(secret),false);
  const {installationId:_,...update}=registerBody(deviceA,second);void _;
  await push.update(deviceA,update,secret,new Date(+now+1000));
  row=await device(db);assert.notEqual(row.token_ciphertext,second);assert.notEqual(row.token_hash,null);
  await assert.rejects(push.update(deviceA,update,'bp_push_'+ 'B'.repeat(43),now),/PUSH_UNAUTHORIZED/);
 }finally{await db.close();}
});

test('unregister scrubs provider token and permanently closes pending delivery',async()=>{
 const {db,store,push}=await setup();
 try{
  const token='fcm_token_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';await push.register(registerBody(deviceA,token),secret,now);
  await store.put(event('unregister'));
  await push.unregister(deviceA,secret,new Date(+now+1000));const row=await device(db);
  assert.equal(Number(row.enabled),0);assert.equal(row.token_ciphertext,'revoked');assert.equal(String(row.token_hash).includes(token),false);
  assert.equal((await outbox(db))[0].state,'PERMANENT_FAILURE');assert.equal((await outbox(db))[0].last_error_code,'USER_UNREGISTERED');
 }finally{await db.close();}
});

test('event resync is idempotent and creates one outbox item',async()=>{
 const {db,store,push}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);const e=event('dedupe');
  assert.equal(await store.put(e),true);assert.equal(await store.put(e),false);
  const rows=await outbox(db);assert.equal(rows.length,1);assert.equal(rows[0].state,'PENDING');assert.equal(rows[0].category,'CRITICAL_PL');
 }finally{await db.close();}
});

test('push retention scrubs inactive preferences before deleting old terminal records',async()=>{
 const {db,store,push}=await setup();
 const old=new Date(+now-400*86400000);
 const policy={inactiveDays:365,disabledDays:30,historyDays:90};
 try{
  await push.register(registerBody(deviceA),secret,old);
  await push.register(registerBody(deviceB),secret,now);
  await store.put(event('retention'));
  await push.prune(policy,now);
  assert.equal((await device(db,deviceA)).disabled_reason,'INACTIVITY_EXPIRED');
  assert.equal((await device(db,deviceA)).token_ciphertext,'revoked');
  assert.deepEqual(JSON.parse(String((await device(db,deviceA)).preferences)).locations,[]);
  assert.equal((await outbox(db)).find(row=>row.device_id===deviceB)?.state,'PENDING');
  await db.run('UPDATE push_outbox SET created_at=?',[old.toISOString()]);
  await push.prune(policy,new Date(+now+31*86400000));
  assert.equal(await device(db,deviceA),undefined);
  assert.deepEqual((await outbox(db)).map(row=>[row.device_id,row.state]),[[deviceB,'PENDING']]);
 }finally{await db.close();}
});

test('revisions replace the same Android alert while unrelated events keep distinct tags',async()=>{
 const {db,store,push,provider}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);
  const first=event('notification-tag',{severity:'HIGH'});
  await store.put(first);await push.dispatchDue(now);
  await store.put({...first,severity:'CRITICAL'});await push.dispatchDue(now);
  await store.put(event('other-notification-tag',{title:'Niezależne zagrożenie',regions:['02'],eventType:'FIRE'}));await push.dispatchDue(now);
  assert.equal(provider.sent.length,3);
  const tags=provider.sent.map(sent=>sent.message.data.notificationTag);
  assert.equal(tags[0],tags[1]);assert.notEqual(tags[0],tags[2]);
  assert.ok(tags.every(tag=>typeof tag==='string'&&tag.length>0));
  assert.equal(provider.sent[1].message.data.kind,'ESCALATED');
 }finally{await db.close();}
});

test('FCM sends the stable replacement tag to Android without a live provider',async()=>{
 const original=globalThis.fetch,requests:Record<string,any>[]=[];
 const {privateKey}=generateKeyPairSync('rsa',{modulusLength:2048});
 const provider=new FcmProvider({project_id:'fixture',client_email:'fixture@example.test',private_key:privateKey.export({type:'pkcs8',format:'pem'}).toString()});
 globalThis.fetch=async(input,init)=>{
  if(String(input).includes('oauth2.googleapis.com'))return new Response(JSON.stringify({access_token:'synthetic-test-token',expires_in:3600}));
  requests.push(JSON.parse(String(init?.body)));
  return new Response(JSON.stringify({name:'projects/fixture/messages/test'}));
 };
 try{
  const message:PushMessage={title:'Alert',body:'Aktualizacja',collapseKey:'fixture-alert',data:{notificationTag:'REGION_ALERTS:fixture-alert'},androidChannelId:'bp_alerts_critical',ttlSeconds:120};
  assert.equal((await provider.send('synthetic-device-token',message)).kind,'SUCCESS');
  assert.equal(requests[0].message.android.notification.tag,'REGION_ALERTS:fixture-alert');
  assert.equal(requests[0].message.data.notificationTag,requests[0].message.android.notification.tag);
  assert.equal(requests[0].message.android.ttl,'120s');
  assert.equal(requests[0].message.android.notification.channel_id,'bp_alerts_critical');
 }finally{globalThis.fetch=original;}
});

test('retry is persisted and eventually delivers exactly once',async()=>{
 const {db,store,push,provider}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);await store.put(event('retry'));
  provider.results.push({kind:'RETRY',code:'TEMPORARY'},{kind:'SUCCESS',code:'OK'});
  assert.equal(await push.dispatchDue(now),1);let row=(await outbox(db))[0];assert.equal(row.state,'RETRY');assert.equal(Number(row.attempt_count),1);
  assert.equal(await push.dispatchDue(new Date(+now+31000)),1);row=(await outbox(db))[0];assert.equal(row.state,'ACCEPTED');assert.equal(Number(row.attempt_count),2);assert.equal(provider.sent.length,2);
  assert.equal(await push.dispatchDue(new Date(+now+62000)),0);
 }finally{await db.close();}
});

test('queued alert carries bounded TTL, event target and Android importance channel',async()=>{
 const {db,store,push,provider}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);
  await store.put(event('delivery-policy'));
  const queued=(await outbox(db))[0],payload=JSON.parse(String(queued.payload)) as PushMessage;
  assert.equal(payload.data.eventId,'push-fixture-delivery-policy');
  assert.equal(payload.androidChannelId,'bp_alerts_critical');
  assert.equal(payload.data.channelId,'bp_alerts_critical');
  assert.equal(payload.priority,'high');
  assert.ok(Number(payload.ttlSeconds)>0&&Number(payload.ttlSeconds)<=45*60);
  assert.ok(Date.parse(String(payload.expiresAt))>now.getTime());
  await push.dispatchDue(now);
  const sent=provider.sent[0].message;
  assert.equal((await outbox(db))[0].state,'ACCEPTED');
  assert.equal(sent.data.eventId,'push-fixture-delivery-policy');
  assert.ok(Number(sent.ttlSeconds)>0&&Number(sent.ttlSeconds)<=45*60);
 }finally{await db.close();}
});

test('outbox suppresses an older event revision before provider send',async()=>{
 const {db,store,push,provider}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);
  const e=event('superseded',{severity:'HIGH'});
  await store.put(e);
  await store.put({...e,description:e.description+' Aktualizacja.'});
  assert.equal((await outbox(db)).length,2);
  await push.dispatchDue(now);
  const rows=await outbox(db);
  assert.deepEqual(rows.map(r=>r.state),['SUPERSEDED','ACCEPTED']);
  assert.equal(rows[0].last_error_code,'EVENT_REVISION_SUPERSEDED');
  assert.equal(provider.sent.length,1);
 }finally{await db.close();}
});

test('expired queued alert is dropped instead of reaching the provider',async()=>{
 const {db,store,push,provider}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);
  await store.put(event('expired-before-send',{validTo:iso(5*60000)}));
  await push.dispatchDue(new Date(now.getTime()+6*60000));
  const row=(await outbox(db))[0];
  assert.equal(row.state,'EXPIRED');
  assert.equal(row.last_error_code,'MESSAGE_EXPIRED');
  assert.equal(provider.sent.length,0);
 }finally{await db.close();}
});

test('provider configuration outage does not consume retry budget',async()=>{
 const {db,store,push,provider}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);await store.put(event('provider-not-ready'));provider.isReady=false;
  for(let i=0;i<8;i++)await push.dispatchDue(new Date(+now+i*5*60000));
  const row=(await outbox(db))[0];assert.equal(row.state,'RETRY');assert.equal(Number(row.attempt_count),0);assert.equal(row.last_error_code,'PROVIDER_NOT_READY');assert.equal(provider.sent.length,0);
 }finally{await db.close();}
});

test('permanent invalid token disables and scrubs device',async()=>{
 const {db,store,push,provider}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);await store.put(event('invalid-token'));
  provider.results.push({kind:'PERMANENT_FAILURE',code:'FCM_INVALID_TOKEN',invalidToken:true});
  await push.dispatchDue(now);assert.equal((await outbox(db))[0].state,'PERMANENT_FAILURE');
  const row=await device(db);assert.equal(Number(row.enabled),0);assert.equal(row.token_ciphertext,'revoked');assert.equal(row.disabled_reason,'TOKEN_INVALID');
 }finally{await db.close();}
});

test('material correction, escalation and end create revision-specific notifications',async()=>{
 const {db,store,push}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);const e=event('lifecycle',{severity:'HIGH'});
  await store.put(e);
  await store.put({...e,description:e.description+' Korekta treści.',correction:'Doprecyzowano obszar.'});
  await store.put({...e,severity:'CRITICAL',description:e.description+' Korekta treści.',correction:'Doprecyzowano obszar.'});
  await store.put({...e,severity:'CRITICAL',lifecycle:'ENDED',validTo:iso(10*60000),description:e.description+' Korekta treści.',correction:'Alert zakończono.'});
  const rows=await outbox(db);assert.deepEqual(rows.map(r=>r.notification_kind),['NEW','CORRECTED','ESCALATED','ENDED']);assert.equal(new Set(rows.map(r=>r.dedupe_key)).size,4);
 }finally{await db.close();}
});

test('exercise, test, REFUTED and individual Police/PSP publications never enqueue',async()=>{
 const {db,store,push}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);
  await store.put(event('exercise',{messageContext:'EXERCISE'}));
  await store.put(event('test',{messageContext:'TEST'}));
  await store.put(event('refuted',{verification:'REFUTED'}));
  await store.put(event('police',{sources:[{id:'POLICE',name:'Policja',url:'https://policja.pl/',tier:1}],eventType:'PUBLIC_SAFETY'}));
  await store.put(event('psp',{sources:[{id:'PSP_INCIDENTS',name:'PSP',url:'https://www.gov.pl/web/kgpsp/',tier:1}],eventType:'FIRE'}));
  assert.equal((await outbox(db)).length,0);
 }finally{await db.close();}
});

test('Ukraine is an opt-in category and never becomes Polish push',async()=>{
 const {db,store,push}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);await store.put(uaEvent('off'));assert.equal((await outbox(db)).length,0);
  await push.preferences(deviceA,basePreferences({ukraine:true}),secret,new Date(+now+1000));
  await store.put(uaEvent('on'));const rows=await outbox(db);assert.equal(rows.length,1);assert.equal(rows[0].category,'UKRAINE');
  assert.equal(computeStatus([uaEvent('status')],[],'PL',now).hazardLevel,'UNKNOWN');
 }finally{await db.close();}
});

test('Ukraine feed disappearance records history without sending an all-clear push',async()=>{
 const {db,store,push,provider}=await setup();
 try{
  await push.register(registerBody(deviceA,undefined,{preferences:basePreferences({ukraine:true})}),secret,now);
  const active={...uaEvent('inferred-end'),validTo:null};
  await store.put(active);await push.dispatchDue(now);
  await store.put({...active,lifecycle:'ENDED',correction:'Bieżący feed nie zawiera już alarmu.'});
  assert.equal((await store.get(active.id))?.lifecycle,'ENDED');
  assert.equal((await outbox(db)).length,1);
  assert.equal(provider.sent.length,1);
  // A future adapter can still send an end with an official timestamp.
  const official={...uaEvent('official-end'),validTo:null};await store.put(official);
  await store.put({...official,lifecycle:'ENDED',validTo:iso(0)});
  assert.equal((await outbox(db)).filter(r=>r.notification_kind==='ENDED').length,1);
 }finally{await db.close();}
});

test('legacy pending Ukraine inferred endings are suppressed at dispatch',async()=>{
 const {db,store,push,provider}=await setup();
 try{
  await push.register(registerBody(deviceA,undefined,{preferences:basePreferences({ukraine:true})}),secret,now);
  const active={...uaEvent('legacy-end'),validTo:null};await store.put(active);
  await store.put({...active,lifecycle:'ENDED'});
  const latest=await store.get(active.id);
  await db.run("UPDATE push_outbox SET notification_kind='ENDED',event_revision=?",[latest!.revision]);
  await push.dispatchDue(now);
  assert.equal((await outbox(db))[0].last_error_code,'UA_CLEARANCE_UNCONFIRMED');
  assert.equal((await outbox(db))[0].state,'SUPERSEDED');
  assert.equal(provider.sent.length,0);
 }finally{await db.close();}
});

test('turning a category off cancels pending and retry notifications before provider send',async()=>{
 const {db,store,push,provider}=await setup();
 try{
  await push.register(registerBody(deviceA,undefined,{preferences:basePreferences({ukraine:true})}),secret,now);
  await store.put({...uaEvent('preferences'),validTo:null});
  provider.results.push({kind:'RETRY',code:'TEMPORARY'});
  await push.dispatchDue(now);
  await push.preferences(deviceA,basePreferences({ukraine:false}),secret,now);
  await push.dispatchDue(new Date(+now+31000));
  assert.equal(provider.sent.length,1);
  assert.equal((await outbox(db))[0].last_error_code,'PREFERENCES_CHANGED');
  assert.equal((await outbox(db))[0].state,'SUPERSEDED');
 }finally{await db.close();}
});

test('cyber and border remain separate opt-in push categories',async()=>{
 const {db,store,push}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);
  const cert=event('cert',{eventType:'CYBER',severity:'HIGH',lifecycle:'UNKNOWN',officialWarning:false,regions:[],geographicScope:'UNKNOWN',sources:[{id:'CERT',name:'CERT Polska',url:'https://example.com/cert',tier:1}]});
  const border=event('border',{eventType:'BORDER',severity:'HIGH',lifecycle:'UNKNOWN',officialWarning:false,sources:[{id:'SG',name:'Straż Graniczna',url:'https://example.com/sg',tier:1}]});
  const info=event('cert-info',{eventType:'CYBER',severity:'INFORMATIONAL',lifecycle:'UNKNOWN',officialWarning:false,regions:[],geographicScope:'UNKNOWN',sources:[{id:'CERT',name:'CERT Polska',url:'https://example.com/cert-info',tier:1}]});
  await store.put(cert);await store.put(border);await store.put(info);
  const rows=await outbox(db);
  assert.deepEqual(rows.map(r=>r.category).sort(),['BORDER','CYBER']);
  assert.equal(computeStatus([cert,border],[],'PL',now).hazardLevel,'UNKNOWN');
 }finally{await db.close();}
});

test('sourceHealth-only changes never enqueue push',async()=>{
 const {db,store,push}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);
  await store.setHealth({id:'RCB',name:'RCB',url:'https://www.gov.pl/web/rcb/',state:'HEALTHY',lastSuccess:now.toISOString(),lastFailure:null,lastItemTime:null,failureCount:0,responseTime:1,maxAgeSeconds:300,complete:false});
  await store.setHealth({id:'RCB',name:'RCB',url:'https://www.gov.pl/web/rcb/',state:'BROKEN',lastSuccess:now.toISOString(),lastFailure:new Date(+now+1000).toISOString(),lastItemTime:null,failureCount:1,responseTime:1,maxAgeSeconds:300,complete:false});
  assert.equal((await outbox(db)).length,0);
 }finally{await db.close();}
});

test('watched locations use current saved points only and do not invent geometry',async()=>{
 const {db,store,push}=await setup();
 try{
  const prefs=basePreferences({criticalPoland:false,regionAlerts:false,locations:[{id:'loc-1',label:'Dom',latitude:53.12,longitude:18.01,radiusKm:10,regionId:null}]});
  await push.register(registerBody(deviceA,undefined as never,{preferences:prefs}),secret,now);
  await store.put(event('near',{severity:'HIGH',latitude:53.123,longitude:18.008,geometry:null,areaPrecision:'EXACT'}));
  await store.put(event('outside-10km',{severity:'HIGH',latitude:53.25,longitude:18.01,geometry:null,areaPrecision:'EXACT'}));
  await store.put(event('far-same-region',{severity:'HIGH',latitude:54.35,longitude:18.65,geometry:null,areaPrecision:'EXACT'}));
  await store.put(event('unknown',{severity:'HIGH',latitude:null,longitude:null,geometry:null,areaPrecision:'UNKNOWN',regions:['06']}));
  const rows=await outbox(db);assert.equal(rows.length,1);assert.equal(rows[0].category,'WATCHED_LOCATIONS');
  const stored=JSON.parse(String((await device(db)).preferences));assert.equal(stored.locations.length,1);assert.equal('history' in stored,false);
 }finally{await db.close();}
});

test('watched radius reaches the edge of a polygon and accepts events across a regional boundary',async()=>{
 const {db,store,push}=await setup();
 const prefs=basePreferences({criticalPoland:false,regionAlerts:false,locations:[
  {id:'loc-1',label:'Dom',latitude:53.12,longitude:18.01,radiusKm:10,regionId:'04'},
 ]});
 const area=(south:number):Event['geometry']=>({type:'Polygon',coordinates:[
  [[18,south],[18.1,south],[18.1,south+0.3],[18,south+0.3],[18,south]],
 ]});
 try{
  await push.register(registerBody(deviceA,undefined,{preferences:prefs}),secret,now);
  const point=event('point-14km',{severity:'HIGH',latitude:53.25,longitude:18.01,areaPrecision:'EXACT',regions:['22']});
  await store.put(point);
  await store.put(event('near-edge',{severity:'HIGH',geometry:area(53.18),areaPrecision:'EXACT',regions:['22']}));
  await store.put(event('far-edge',{severity:'HIGH',geometry:area(53.25),areaPrecision:'EXACT',regions:['04']}));
  await store.put(event('county-without-geometry',{severity:'HIGH',areaPrecision:'PROVINCE_SUBSET'}));
  assert.deepEqual((await outbox(db)).map(row=>row.event_id),['push-fixture-near-edge']);
  await push.preferences(deviceA,{...prefs,locations:[{...prefs.locations[0],radiusKm:20}]},secret,now);
  await store.put({...point,id:'push-fixture-point-in-20km'});
  const queued=(await outbox(db)).map(row=>row.event_id);
  assert.equal(queued.length,2);
  assert.ok(queued.includes('push-fixture-point-in-20km'));
 }finally{await db.close();}
});

test('active RSO warnings use the selected province and ordinary reports require a watched radius',async()=>{
 const {db,store,push,provider}=await setup();
 const prefs=basePreferences({locations:[
  {id:'loc-1',label:'Dom',latitude:53.12,longitude:18.01,radiusKm:10,regionId:'04'},
 ]});
 const rso:Partial<Event>={
  sources:[{id:'RSO',name:'WCZK - Regionalny System Ostrzegania',url:'https://komunikaty.tvp.pl/',tier:1}],
  messageContext:'UNKNOWN',verification:'UNVERIFIED',officialWarning:false,severity:'HIGH',areaPrecision:'UNKNOWN',
 };
 try{
  await push.register(registerBody(deviceA,undefined,{preferences:prefs}),secret,now);
  await store.put(event('rso-high',{...rso,title:'Ostrzeżenie o marznących opadach'}));
  await store.put(event('rso-near',{...rso,title:'Zamknięta droga',severity:'NORMAL',latitude:53.15,longitude:18.01,regions:['22']}));
  await store.put(event('rso-far',{...rso,severity:'NORMAL',latitude:53.3,longitude:18.01}));
  await store.put(event('rso-no-point',{...rso,severity:'NORMAL'}));
  await store.put(event('rso-training',{...rso,title:'Ćwiczenia służb'}));
  await store.put(event('rso-without-expiry',{...rso,validTo:null}));
  await store.put(event('rso-relayed-rcb',{...rso,title:'Alert RCB - ostrzeżenie'}));
  await push.dispatchDue(now);
  const rows=(await outbox(db)).map(row=>[row.event_id,row.category,row.state]).sort();
  assert.deepEqual(rows,[
   ['push-fixture-rso-high','REGION_PL','ACCEPTED'],
   ['push-fixture-rso-near','WATCHED_LOCATIONS','ACCEPTED'],
  ]);
  assert.ok(provider.sent.every(sent=>sent.title.startsWith('Komunikat RSO:')));
 }finally{await db.close();}
});

test('an RCB publication with no official validity time is sent once through the regional queue',async t=>{
 const rcbNow=new Date('2026-12-07T10:15:00Z');
 t.mock.timers.enable({apis:['Date'],now:rcbNow});
 const {db,store,push,provider}=await setup();
 const localNow=DateTime.fromJSDate(rcbNow,{zone:'Europe/Warsaw'});
 const html=`<article><h2>Alert RCB - ostrzeżenie o skażeniu wody</h2>
  <div class="event-date">${localNow.toFormat('dd.MM.yyyy')}</div>
  <div class="editor-content"><p>Uwaga! Nie używaj wody z wodociągu.</p>
  <p>Alert RCB został wysłany do odbiorców na terenie powiatu bydgoskiego (woj. kujawsko-pomorskie).</p></div></article>`;
 try{
  await push.register(registerBody(deviceA),secret,rcbNow);
  await push.register(registerBody(deviceB,undefined,{preferences:basePreferences({regionId:'22'})}),secret,rcbNow);
  const alert=parseRcbArticle(html,'https://www.gov.pl/web/rcb/alert-rcb-test-fixture',localNow.toJSDate());
  assert.equal(alert.lifecycle,'UNKNOWN');
  assert.equal(alert.validTo,null);
  assert.equal(await store.put(alert),true);
  assert.equal(await store.put(alert),false);
  await push.dispatchDue(rcbNow);
  const [delivery,...remaining]=await outbox(db);
  assert.deepEqual(remaining,[]);
  assert.equal(delivery.state,'ACCEPTED');
  assert.equal(delivery.device_id,deviceA);
  assert.equal(delivery.category,'REGION_PL');
  const [sent]=provider.sent;
  assert.match(sent.title,/^Opublikowano: Alert RCB/);
  assert.match(sent.message.body,/części województwa/);
  assert.equal(sent.message.data.eventId,alert.id);
  assert.equal(sent.message.androidChannelId,'bp_alerts_warning');
  assert.equal((await store.get(alert.id))?.validTo,null);
 }finally{await db.close();}
});

test('date-only RCB dispatch is limited to the Warsaw publication date and confirmed recipient areas',async()=>{
 const {db,push}=await setup();
 const shortlyBeforeMidnight=new Date('2026-12-07T22:55:00Z');
 const fresh={lifecycle:'UNKNOWN',publicationDate:'2026-12-07',publishedAt:null,validFrom:null,validTo:null,severity:'NORMAL'} as const;
 try{
  await push.register(registerBody(deviceA),secret,shortlyBeforeMidnight);
  const events=[
   event('rcb-yesterday',{...fresh,publicationDate:'2026-12-06'}),
   event('rcb-tomorrow',{...fresh,publicationDate:'2026-12-08'}),
   event('rcb-exercise',{...fresh,messageContext:'EXERCISE'}),
   event('rcb-cancelled',{...fresh,lifecycle:'CANCELLED',officialWarning:false}),
   event('rcb-unknown-area',{...fresh,regions:[],geographicScope:'UNKNOWN',areaPrecision:'UNKNOWN'}),
   event('rcb-national',{...fresh,regions:['PL'],geographicScope:'NATIONAL',areaPrecision:'COUNTRY'}),
  ];
  await queuePushChanges(db,events.map(current=>({previous:null,current})),events,[],shortlyBeforeMidnight);
  const rows=await outbox(db);
  assert.deepEqual(rows.map(row=>row.event_id),['push-fixture-rcb-national']);
  assert.equal(JSON.parse(String(rows[0].payload)).expiresAt,'2026-12-07T23:00:00.000Z');
 }finally{await db.close();}
});

test('NEPTUN historical storage never enters operational push outbox',async()=>{
 const {db,store,push}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);
  await store.putNeptunTrack(neptunTrackSchema.parse({
   id:'NEPTUN-push-fixture',title:'Historyczny ślad testowy',description:'Fixture',objectType:'AIR_OBJECT',lifecycle:'ENDED',verification:'PROBABLE',
   startedAt:'2026-09-20T08:00:00Z',endedAt:'2026-09-20T10:00:00Z',directionText:null,
   observations:[
    {id:'n1',observedAt:'2026-09-20T08:10:00Z',latitude:52.1,longitude:21.0,precisionKm:20,locationText:'A',verification:'PROBABLE',source:{id:'OSINT-A',name:'A',url:'https://example.com/a',tier:3,origin:'OSINT'},note:null,correction:null},
    {id:'n2',observedAt:'2026-09-20T09:10:00Z',latitude:52.5,longitude:21.5,precisionKm:20,locationText:'B',verification:'PROBABLE',source:{id:'OSINT-B',name:'B',url:'https://example.com/b',tier:3,origin:'OSINT'},note:null,correction:null}
   ],revision:1,reviewed:true
  }),'operator','Historical fixture',0);
  assert.equal((await outbox(db)).length,0);
 }finally{await db.close();}
});

test('push API validates payloads, authenticates device management and rate limits registration',async()=>{
 const {db,store,push}=await setup();const app=await buildApp(store,undefined,push);
 try{
  const good=registerBody(deviceA);
  let response=await app.inject({method:'POST',url:'/v1/push/devices',headers:{authorization:'Bearer '+secret},payload:good});
  assert.equal(response.statusCode,200);assert.equal(response.body.includes(String(good.token)),false);
  response=await app.inject({method:'GET',url:'/v1/push/devices/'+deviceA,headers:{authorization:'Bearer '+secret}});
  assert.equal(response.statusCode,200);assert.equal(response.body.includes(String(good.token)),false);
  assert.equal((await app.inject({method:'GET',url:'/v1/push/devices/'+deviceA,headers:{authorization:'Bearer bp_push_'+ 'Z'.repeat(43)}})).statusCode,401);
  assert.equal((await app.inject({method:'POST',url:'/v1/push/devices',headers:{authorization:'Bearer '+secret},payload:{...registerBody(deviceB),token:'bad'}})).statusCode,400);
  assert.equal((await app.inject({method:'POST',url:'/v1/push/devices',headers:{authorization:'Bearer '+secret,'content-type':'application/json'},payload:JSON.stringify({...registerBody(deviceB),appVersion:'x'.repeat(17000)})})).statusCode,413);
 }finally{await app.close();await db.close();}
});

test('authenticated device self-test sends one provider message without entering operational outbox',async()=>{
 const {db,store,push,provider}=await setup();const app=await buildApp(store,undefined,push);
 try{
  await push.register(registerBody(deviceA),secret,now);
  let response=await app.inject({method:'POST',url:'/v1/push/devices/'+deviceA+'/test',headers:{authorization:'Bearer '+secret}});
  assert.equal(response.statusCode,200);
  assert.equal(JSON.parse(response.body).providerAccepted,true);
  assert.equal(provider.sent.length,1);
  assert.equal(provider.sent[0].title,'Bezpieczna Polska — test powiadomień');
  assert.equal((await outbox(db)).length,0);
  response=await app.inject({method:'POST',url:'/v1/push/devices/'+deviceA+'/test',headers:{authorization:'Bearer bp_push_'+ 'Z'.repeat(43)}});
  assert.equal(response.statusCode,401);
  provider.isReady=false;
  response=await app.inject({method:'POST',url:'/v1/push/devices/'+deviceA+'/test',headers:{authorization:'Bearer '+secret}});
  assert.equal(response.statusCode,503);
 }finally{await app.close();await db.close();}
});

test('registration endpoint bounds record creation with per-route rate limit',async()=>{
 const {db,store,push}=await setup();const app=await buildApp(store,undefined,push);
 try{
  const statuses:number[]=[];
  for(let i=0;i<11;i++){
   const suffix=String(i).padStart(12,'0'),id='44444444-4444-4444-8444-'+suffix;
   const token='fcm_token_rate_limit_'+String(i).padStart(24,'0');
   statuses.push((await app.inject({method:'POST',url:'/v1/push/devices',headers:{authorization:'Bearer '+secret},payload:registerBody(id,token)})).statusCode);
  }
  assert.ok(statuses.slice(0,10).every(v=>v===200));assert.equal(statuses[10],429);
  assert.equal(Number((await db.all('SELECT COUNT(*) AS n FROM push_devices'))[0].n),10);
 }finally{await app.close();await db.close();}
});

test('push secrets and provider tokens are absent from application logs',async()=>{
 const {db,store,push,provider}=await setup(),token='fcm_token_LOGLEAKCHECK_ABCDEFGHIJKLMNOPQRSTUVWXYZ',seen:string[]=[];
 const originalError=console.error,originalLog=console.log;console.error=(...a)=>seen.push(a.join(' '));console.log=(...a)=>seen.push(a.join(' '));
 try{
  await push.register(registerBody(deviceA,token),secret,now);await store.put(event('logs'));provider.results.push({kind:'PERMANENT_FAILURE',code:'INVALID'});
  await push.dispatchDue(now);
 }finally{console.error=originalError;console.log=originalLog;await db.close();}
 assert.equal(seen.join('\n').includes(token),false);assert.equal(seen.join('\n').includes(secret),false);
});

test('SQLite restart preserves device and pending outbox without plaintext token',async()=>{
 const dir=await mkdtemp(join(tmpdir(),'push-')),file=join(dir,'push.db'),token='fcm_token_RESTART_ABCDEFGHIJKLMNOPQRSTUVWXYZ';
 let db=openDb(undefined,file),store=new Store(db);await store.init();let provider=new FakeProvider(),push=new PushService(db,key,provider);
 try{
  await push.register(registerBody(deviceA,token),secret,now);await store.put(event('restart'));await db.close();
  db=openDb(undefined,file);store=new Store(db);await store.init();provider=new FakeProvider();push=new PushService(db,key,provider);
  assert.equal((await outbox(db))[0].state,'PENDING');await push.dispatchDue(now);assert.equal((await outbox(db))[0].state,'ACCEPTED');assert.equal(provider.sent[0].token,token);
 }finally{await db.close();await rm(dir,{recursive:true,force:true});}
});

test('PostGIS restart preserves push outbox and encrypted device token',{skip:!process.env.TEST_DATABASE_URL},async()=>{
 const dbId='33333333-3333-4333-8333-333333333333',eventId='postgis-'+Date.now(),token='fcm_token_POSTGIS_ABCDEFGHIJKLMNOPQRSTUVWXYZ';
 let db=openDb(process.env.TEST_DATABASE_URL),store=new Store(db);await store.init();let provider=new FakeProvider(),push=new PushService(db,key,provider);
 try{
  await db.run('DELETE FROM push_outbox WHERE device_id=?',[dbId]);await db.run('DELETE FROM push_devices WHERE device_id=?',[dbId]);
  await push.register(registerBody(dbId,token),secret,now);await store.put(event(eventId));await db.close();
  db=openDb(process.env.TEST_DATABASE_URL);store=new Store(db);await store.init();provider=new FakeProvider();push=new PushService(db,key,provider);
  assert.equal(Number((await db.all('SELECT COUNT(*) AS n FROM push_outbox WHERE device_id=?',[dbId]))[0].n),1);
  await push.dispatchDue(now);assert.equal(provider.sent[0].token,token);
  const old=new Date(+now-400*86400000);
  await push.unregister(dbId,secret,old);
  await db.run('UPDATE push_outbox SET created_at=? WHERE device_id=?',[old.toISOString(),dbId]);
  await push.prune({inactiveDays:365,disabledDays:30,historyDays:90},now);
  assert.equal(await device(db,dbId),undefined);
  assert.equal((await db.all('SELECT id FROM push_outbox WHERE device_id=?',[dbId])).length,0);
 }finally{
  await db.run('DELETE FROM push_outbox WHERE device_id=?',[dbId]);await db.run('DELETE FROM push_devices WHERE device_id=?',[dbId]);
  await db.run('DELETE FROM event_revisions WHERE event_id=?',['push-fixture-'+eventId]);await db.run("DELETE FROM incident_revisions WHERE payload LIKE ?",['%push-fixture-'+eventId+'%']);await db.close();
 }
});

test('PAA pushes only confirmed active warnings, never readings or exercises',async()=>{
 const {db,push}=await setup();
 try{
  await push.register(registerBody(deviceA),secret,now);
  const warning=event('paa',{eventType:'RADIATION',severity:'HIGH',sources:[{id:'PAA',name:'PAA',url:'https://www.gov.pl/web/paa/',tier:1}],radiationAssessment:{state:'WARNING',evidence:'Test'}});
  const queue=(current:Event)=>queuePushChanges(db,[{previous:null,current}],[current],[],now);
  assert.equal(await queue({...warning,sources:[{...warning.sources[0],id:'PAA_MEASUREMENTS'}]}),0);
  assert.equal(await queue({...warning,radiationAssessment:{state:'INFORMATION',evidence:null}}),0);
  assert.equal(await queue({...warning,messageContext:'EXERCISE'}),0);
  assert.equal(await queue({...warning,validTo:iso(-1000)}),0);
  assert.equal(await queue(warning),1);
  assert.match(String((await outbox(db))[0].payload),/PAA • Ostrzeżenie radiacyjne/);
 }finally{await db.close();}
});
