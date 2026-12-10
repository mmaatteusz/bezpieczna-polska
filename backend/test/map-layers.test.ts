import test from 'node:test';import assert from 'node:assert/strict';
import {mapQuery,mapLayers} from '../src/map-layers.js';import {Store,openDb} from '../src/store.js';import {buildApp} from '../src/app.js';
test('map rejects missing, reversed, malformed bbox, unknown region/filter and excessive zoom',()=>{
 for(const q of [{},{bbox:'1,2,3',zoom:5},{bbox:'1,2,1,4',zoom:5},{bbox:'181,0,182,2',zoom:5},{bbox:'1,2,3,4',zoom:30},{bbox:'1,2,3,4',zoom:5,availability:'OPEN_NOW'},{bbox:'1,2,3,4',zoom:5,regionId:'99'}])assert.equal(mapQuery.safeParse(q).success,false);
 assert.equal(mapQuery.parse({bbox:'14,49,25,55',zoom:5}).regionId,'PL');
 const neptun=mapLayers.find(l=>l.id==='NEPTUN');assert.equal(neptun?.authority,'OSINT');assert.equal(neptun?.geometry,'COARSE_LIVE_POINTS_AND_HISTORICAL_LINES');assert.equal(neptun?.mode,'LIVE_AND_HISTORY');const gps=mapLayers.find(l=>l.id==='gps_interference');assert.equal(gps?.authority,'OSINT');assert.equal(gps?.geometry,'DAILY_H3_POLYGONS');assert.equal(gps?.enabled,true);const ua=mapLayers.find(l=>l.id==='Ukraine_alerts');assert.equal(ua?.enabled,false);assert.equal(mapLayers.filter(l=>l.enabled).length,4);
});
test('viewport requires actual PostGIS; missing data is never fabricated',async()=>{
 const db=openDb(undefined,':memory:'),store=new Store(db);await store.init();const app=await buildApp(store);
 try{assert.equal((await app.inject('/v1/map/shelters?bbox=14,49,25,55&zoom=5')).statusCode,503);assert.equal((await app.inject('/v1/map/shelters')).statusCode,400);}finally{await app.close();await db.close();}
});

test('Polish warning map includes only current official alerts with mapped scope',async()=>{
 const db=openDb(undefined,':memory:'),store=new Store(db);
 await store.init();
 const app=await buildApp(store);
 const now=Date.now();
 const warning = {
  title:'Ostrzeżenie testowe',
  description:'Opis ostrzeżenia',
  eventType:'WEATHER',
  severity:'HIGH',
  lifecycle:'ACTIVE',
  verification:'CONFIRMED',
  messageContext:'ACTUAL',
  regions:['04'],
  geographicScope:'REGIONAL',
  publishedAt:null,
  retrievedAt:new Date(now).toISOString(),
  validFrom:new Date(now-60_000).toISOString(),
  validTo:new Date(now+60_000).toISOString(),
  sources:[{id:'IMGW_METEO',name:'IMGW-PIB',url:'https://danepubliczne.imgw.pl/',tier:1}],
  instructions:[],
  officialWarning:true,
  reviewed:false,
  revision:1,
  correction:null,
  latitude:null,
  longitude:null,
  areaPrecision:'PROVINCE_SUBSET',
  locationText:'TERYT: 0401',
 } as const;
 const {eventSchema}=await import('../src/domain.js');
 const rso={...warning,title:'Komunikat o możliwym hałasie',messageContext:'UNKNOWN',verification:'UNVERIFIED',
  sources:[{id:'RSO',name:'RSO',url:'https://komunikaty.tvp.pl/',tier:1}]} as const;
 try{
  for(const event of [
   {...warning,id:'eligible'},
   {...rso,id:'rso-current'},
   {...rso,id:'rso-no-expiry',validTo:null},
   {...rso,id:'rso-exercise',messageContext:'EXERCISE'},
   {...rso,id:'rso-training',title:'Trening syren'},
   {...rso,id:'rso-cancel-text',title:'Alert RCB: odwołanie'},
   {...rso,id:'rso-expired',validTo:new Date(now-1).toISOString()},
   {...rso,id:'rso-cancelled',lifecycle:'CANCELLED'},
   {...warning,id:'other-unknown',messageContext:'UNKNOWN'},
   {...warning,id:'missing-area',locationText:'Zlewnia rzeki'},
   {...warning,id:'point',latitude:53.12,longitude:18.01},
   {...warning,id:'future',validFrom:new Date(now+30_000).toISOString()},
   {...warning,id:'demo',isDemo:true},
   {...warning,id:'exercise',messageContext:'EXERCISE'},
   {...warning,id:'expired',validTo:new Date(now-30_000).toISOString()},
   {...warning,id:'cancelled'},
   {...warning,id:'cancelled',lifecycle:'CANCELLED'},
  ])await store.put(eventSchema.parse(event));
  const response=await app.inject('/v1/map/polish-warnings');
  assert.equal(response.statusCode,200);
  assert.equal(response.json().regionId,'PL');
  assert.deepEqual(response.json().events.map((e:{id:string})=>e.id),['eligible']);
  assert.equal(response.json().events[0].locationText,'TERYT: 0401');
  const overview=await app.inject('/v1/map/polish-warnings?mode=overview');
  assert.equal(overview.statusCode,200);
  assert.deepEqual(Object.keys(overview.json()).sort(),['events','includesRsoNotices','mode','regionId','schemaVersion','sources']);
  assert.equal(overview.json().mode,'overview');
  assert.equal(overview.json().includesRsoNotices,true);
  const rsoNotice=overview.json().events.find((e:{id:string})=>e.id==='rso-current');
  assert.equal(rsoNotice?.messageContext,'UNKNOWN');
  assert.equal(rsoNotice?.verification,'UNVERIFIED');
  assert.deepEqual(overview.json().events.map((e:{id:string})=>e.id),['eligible','missing-area','point','rso-current']);

 }finally{
  await app.close();
  await db.close();
 }
});
