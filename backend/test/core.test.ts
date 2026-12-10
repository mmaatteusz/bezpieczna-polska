import {test} from 'node:test';import assert from 'node:assert/strict';import {readFileSync} from 'node:fs';
import {computeStatus,eventSchema,type Event,type Health} from '../src/domain.js';import {parseRso,parseRcbIndex,parseRcbArticle,fetchPublic,messageContext,rsoAdapter} from '../src/adapters.js';import {openDb,Store} from '../src/store.js';import {buildApp} from '../src/app.js';
const now=new Date('2026-09-18T10:00:00Z');
const event:Event=eventSchema.parse({id:'test-1',title:'Test syntetyczny',description:'Fixture, nie rzeczywisty alert',eventType:'FIRE',severity:'CRITICAL',verification:'CONFIRMED',lifecycle:'ACTIVE',messageContext:'ACTUAL',regions:['04'],geographicScope:'REGIONAL',publishedAt:now.toISOString(),retrievedAt:now.toISOString(),validFrom:'2026-09-18T09:00:00Z',validTo:'2026-09-18T11:00:00Z',sources:[{id:'RCB',name:'RCB',url:'https://www.gov.pl/web/rcb',tier:1}],instructions:[],officialWarning:true,reviewed:true,revision:1,correction:null,latitude:null,longitude:null,isDemo:false});
const health:Health={id:'RCB',name:'RCB',url:'https://www.gov.pl/web/rcb',state:'HEALTHY',lastSuccess:now.toISOString(),lastFailure:null,lastItemTime:now.toISOString(),failureCount:0,responseTime:100,maxAgeSeconds:600,complete:true};
test('no data is unknown',()=>assert.equal(computeStatus([],[],'04',now).hazardLevel,'UNKNOWN'));
test('green requires complete fresh configured sources',()=>assert.equal(computeStatus([],[health],'04',now).hazardLevel,'NO_ACTIVE_WARNINGS'));
test('partial coverage cannot turn green',()=>assert.equal(computeStatus([],[{...health,complete:false}],'04',now).hazardLevel,'UNKNOWN'));
test('intentionally disabled source is outside configured coverage',()=>assert.equal(computeStatus([],[health,{...health,id:'WCZK-04',enabled:false,state:'NOT_CONFIGURED',complete:false}],'04',now).hazardLevel,'NO_ACTIVE_WARNINGS'));
test('context source does not block status coverage',()=>assert.equal(computeStatus([],[health,{...health,id:'CERT',sourceClass:'CONTEXT',complete:false}],'04',now).hazardLevel,'NO_ACTIVE_WARNINGS'));
test('reference source does not block status coverage',()=>assert.equal(computeStatus([],[health,{...health,id:'PAA_MEASUREMENTS',sourceClass:'REFERENCE',complete:true,coverage:'MEASUREMENT_NETWORK'}],'04',now).hazardLevel,'NO_ACTIVE_WARNINGS'));
test('incomplete STATUS source still blocks green',()=>assert.equal(computeStatus([],[health,{...health,id:'RCB-SECONDARY',sourceClass:'STATUS',complete:false}],'04',now).hazardLevel,'UNKNOWN'));
test('source failure cannot turn green',()=>assert.equal(computeStatus([],[{...health,state:'BROKEN'}],'04',now).hazardLevel,'UNKNOWN'));
test('stale source cannot turn green',()=>assert.equal(computeStatus([],[{...health,lastSuccess:'2020-01-01T00:00:00Z'}],'04',now).hazardLevel,'UNKNOWN'));
test('official critical active warning raises local status',()=>assert.equal(computeStatus([event],[health],'04',now).hazardLevel,'ACTIVE_DANGER'));
test('country describes local danger as local',()=>assert.match(computeStatus([event],[health],'PL',now).displayText,/lokalne/));
test('another region is unaffected',()=>assert.equal(computeStatus([event],[health],'06',now).hazardLevel,'NO_ACTIVE_WARNINGS'));
for(const [key,value] of [['messageContext','EXERCISE'],['messageContext','TEST'],['verification','REFUTED'],['verification','UNVERIFIED'],['lifecycle','ENDED'],['lifecycle','CANCELLED'],['isDemo',true]] as const){test(`${key}=${value} cannot raise danger`,()=>assert.notEqual(computeStatus([{...event,[key]:value}],[health],'04',now).hazardLevel,'ACTIVE_DANGER'));}
test('expired warning remains last known uncertainty',()=>{const s=computeStatus([{...event,validTo:'2026-09-18T09:59:00Z'}],[health],'04',now);assert.equal(s.hazardLevel,'UNKNOWN');assert.deepEqual(s.lastKnownEventIds,['test-1']);});
test('OSINT cannot raise official critical status',()=>assert.notEqual(computeStatus([{...event,sources:[{...event.sources[0],tier:4}]}],[health],'04',now).hazardLevel,'ACTIVE_DANGER'));
test('RSO fixture contract maps province and valid times',()=>{const rows=parseRso(readFileSync('test/fixtures/rso.xml','utf8'),now);assert.equal(rows.length,2);assert.ok(rows.every(e=>e.regions.length&&e.validTo));assert.ok(rows.every(e=>!e.reviewed));});
test('RSO public communications feed never claims complete active-warning coverage',async()=>{const fixture=readFileSync('test/fixtures/rso.xml','utf8');const batch=await rsoAdapter.sync({now,fetchText:async()=>fixture});assert.equal(batch.events.length,2);assert.equal(batch.complete,false);assert.equal(batch.coverage,'RECENT_PUBLICATIONS');assert.equal(batch.pagesFetched,1);});
test('RSO structural change fails closed',()=>assert.throws(()=>parseRso('<newses/>'),/INCOMPLETE/));
test('RSO rejects XML entities',()=>assert.throws(()=>parseRso('<!DOCTYPE a [<!ENTITY x SYSTEM "file:///etc/passwd">]>'),/UNSAFE/));
test('RCB structural change fails closed',()=>assert.throws(()=>parseRcbIndex('<main/>'),/CONTRACT/));
test('RCB index fixture includes alert links',()=>assert.ok(parseRcbIndex(readFileSync('test/fixtures/rcb.html','utf8')).length));
test('RCB missing article selector fails closed',()=>assert.throws(()=>parseRcbArticle('<article>broken</article>','https://www.gov.pl/web/rcb/alert-rcb-test'),/CONTRACT/));
test('exercise detector never assumes actual from unknown text',()=>{assert.equal(messageContext('Ćwiczenia syren'),'EXERCISE');assert.equal(messageContext('Zwykły komunikat'),'UNKNOWN');});
test('fetch rejects private and arbitrary hosts',async()=>{await assert.rejects(fetchPublic('https://127.0.0.1/'),/DENIED/);await assert.rejects(fetchPublic('http://www.gov.pl/'),/DENIED/);});
test('event revisions are append-only, idempotent, conflict-safe and explain corrections',async()=>{const db=openDb(undefined,':memory:');const store=new Store(db);try{await store.init();assert.equal(await store.put({...event,reviewed:false}),true);assert.equal(await store.put({...event,reviewed:false,retrievedAt:'2026-09-18T10:01:00Z'}),false);await store.put({...event,correction:'Oficjalne sprostowanie',verification:'REFUTED'},'operator','Sprostowanie z oficjalnego źródła',1);await assert.rejects(store.put(event,'operator','Konflikt',1),/REVISION_CONFLICT/);assert.equal(await store.put({...event,reviewed:false}),false);const timeline=await store.timeline(event.id);assert.equal(timeline.length,2);assert.deepEqual(timeline[0].changes,[{field:'CREATED',from:null,to:1}]);assert.ok(timeline[1].changes.some(c=>c.field==='verification'&&c.from==='CONFIRMED'&&c.to==='REFUTED'));assert.ok(timeline[1].changes.some(c=>c.field==='correction'&&c.to==='Oficjalne sprostowanie'));}finally{await db.close();}});
test('API validates region and protects admin writes',async()=>{const db=openDb(undefined,':memory:');const store=new Store(db);await store.init();const app=await buildApp(store,'a'.repeat(40));try{const s=await app.inject('/v1/snapshot?regionId=04');assert.equal(s.statusCode,200);assert.equal(s.json().status.hazardLevel,'UNKNOWN');assert.equal((await app.inject('/v1/snapshot?regionId=INVALID')).statusCode,400);assert.equal((await app.inject({method:'POST',url:'/admin/events',payload:{}})).statusCode,401);const r=await app.inject({method:'POST',url:'/admin/events',headers:{authorization:'Bearer '+'a'.repeat(40)},payload:{event,expectedRevision:0,reason:'Test weryfikacji operatora'}});assert.equal(r.statusCode,200);}finally{await app.close();await db.close();}});

test('mobile snapshot bounds national history and ships incident reports once',async t=>{
 t.mock.timers.enable({apis:['Date'],now});
 const db=openDb(undefined,':memory:'),store=new Store(db);
 await store.init();
 await store.setHealth(health);
 await store.put(event);
 const data=await store.snapshot();
 const history=Array.from({length:220},(_,i)=>({
  ...event,id:'history-'+i,lifecycle:'ENDED' as const,description:'x'.repeat(30000),
 }));
 store.snapshot=async()=>({...data,events:[...history,event]});
 const app=await buildApp(store);
 try{
  const full=await app.inject('/v1/snapshot?regionId=PL');
  const mobile=await app.inject('/v1/snapshot?regionId=PL&mode=mobile');
  assert.equal(full.statusCode,200);assert.ok(full.rawPayload.length>4*1024*1024);
  assert.equal(mobile.statusCode,200);assert.ok(mobile.rawPayload.length<2*1024*1024);
  const payload=mobile.json();
  assert.equal(payload.snapshotMode,'mobile');assert.equal(payload.historyLimited,true);
  assert.deepEqual(payload.status,full.json().status);
  assert.equal(payload.events[0].id,event.id);
  assert.deepEqual(payload.incidents[0].relatedEventIds,[event.id]);
  assert.equal(payload.incidents[0].reports,undefined);
 }finally{await app.close();await db.close();}
});

test('public timeline hides operator notes and preserves the public correction',async()=>{
 const db=openDb(undefined,':memory:'),store=new Store(db);
 await store.init();
 await store.put({...event,correction:'Komunikat publiczny'},'operator','Notatka wewnętrzna operatora');
 const app=await buildApp(store);
 try{
  const response=await app.inject('/v1/events/test-1/timeline');
  assert.equal(response.statusCode,200);
  const [revision]=response.json();
  assert.equal(revision.payload.correction,'Komunikat publiczny');
  assert.equal(revision.reason,'Aktualizacja zweryfikowana przez operatora.');
  assert.equal((await store.timeline(event.id))[0].reason,'Notatka wewnętrzna operatora');
 }finally{await app.close();await db.close();}
});
