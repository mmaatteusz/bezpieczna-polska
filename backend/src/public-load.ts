const MiB=1024*1024;
const cacheByteLimit=16*MiB;
const cacheTtlMs=5000;

export function workloadLimitError(message:string){
 return Object.assign(new Error(message),{statusCode:503});
}

export class PublicLoad{
 private active=0;
 private cacheBytes=0;
 private readonly pending=new Map<string,Promise<string>>();
 private readonly cache=new Map<string,{body:string;bytes:number;expiresAt:number}>();
 constructor(private readonly maxConcurrent:number){}

 async run<T>(load:()=>Promise<T>):Promise<T>{
  if(this.active>=this.maxConcurrent)throw workloadLimitError('PUBLIC_API_BUSY');
  this.active++;
  try{return await load();}
  finally{this.active--;}
 }

 snapshot(key:string,load:()=>Promise<string>):Promise<string>{
  const cached=this.cache.get(key);
  if(cached&&cached.expiresAt>Date.now())return Promise.resolve(cached.body);
  const pending=this.pending.get(key);
  if(pending)return pending;
  const task=this.run(load).then(body=>{
   const bytes=Buffer.byteLength(body),now=Date.now();
   for(const [id,value] of this.cache){
    if(value.expiresAt<=now||id===key)this.evict(id);
   }
   while(this.cacheBytes+bytes>cacheByteLimit&&this.cache.size){
    this.evict(this.cache.keys().next().value!);
   }
   if(bytes<=cacheByteLimit){
    this.cache.set(key,{body,bytes,expiresAt:now+cacheTtlMs});
    this.cacheBytes+=bytes;
   }
   return body;
  }).finally(()=>this.pending.delete(key));
  this.pending.set(key,task);
  return task;
 }

 private evict(key:string){
  const cached=this.cache.get(key);
  if(!cached)return;
  this.cache.delete(key);
  this.cacheBytes-=cached.bytes;
 }
}
