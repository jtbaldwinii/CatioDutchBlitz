'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const fs=require('node:fs');
const path=require('node:path');
const read=f=>fs.readFileSync(path.join(__dirname,'..',f),'utf8');
function environment(){
 const storage=new Map(), nodes=new Map();
 const c=vm.createContext({module:{exports:{}},URL,URLSearchParams,AbortSignal,
  location:{hostname:'games.catioresort.com',href:'https://games.catioresort.com/',search:''},
  history:{replaceState(_state,_title,url){c.location.href=url;c.location.search=new URL(url).search;}},
  document:{hidden:false,addEventListener(){},getElementById(id){if(!nodes.has(id))nodes.set(id,{dataset:{},addEventListener(){},querySelector(){return null;},querySelectorAll(){return [];}});return nodes.get(id);}},
  window:{addEventListener(){},history:{replaceState(_state,_title,url){c.location.href=url;c.location.search=new URL(url).search;}}},setInterval(){},clearTimeout(){},setTimeout(){},
  sessionStorage:{getItem:k=>storage.get(k)??null,setItem:(k,v)=>storage.set(k,String(v)),removeItem:k=>storage.delete(k)},
  trackFlipResults(){},updateAwards(){},onlineRefresh(){},onlineClearAnnouncements(){},onlineSchedule(){}
 });
 for(const file of ['tables.js','farkle.js','blitz.js'])vm.runInContext(read(file),c);
 return {c,storage,nodes};
}
function game(type,id,host,players,status='active'){
 return type==='blitz'?{id,host_id:host,status,participants:players.map(p=>({player_id:p,display_name:p})),rounds:[]}:
 {id,host_id:host,status,board:{players:players.map(p=>({account_id:p,name:p}))}};
}
for(const type of ['blitz','farkle']){
 test(type+': default selection belongs to the signed-in player; explicit selection survives polling',()=>{
  const {c,storage}=environment(); c.games=[game(type,'other','them',['them']),game(type,'own','me',['me'])];
  c.kind=type;
  assert.equal(vm.runInContext("selectedTable(kind,games,'selected','me').id",c),'own');
  storage.set('selected','other');
  assert.equal(vm.runInContext("selectedTable(kind,games,'selected','me').id",c),'other');
  for(const id of ['missing','new']){storage.set('selected',id);assert.equal(vm.runInContext("selectedTable(kind,games,'selected','me')",c),undefined);}
 });
 test(type+': overlap uses registered identity and host; guests do not conflict',()=>{
  const {c}=environment();c.kind=type;c.games=[game(type,'one','host',['player',null])];
  for(const id of ['host','player'])assert.equal(vm.runInContext(`tableConflict(kind,games,['${id}']).id`,c),'one');
  assert.equal(vm.runInContext("tableConflict(kind,games,['other'])",c),undefined);
  assert.equal(vm.runInContext("tableConflict(kind,games,['player'],'one')",c),undefined);
  c.games[0].status='completed';assert.equal(vm.runInContext("tableConflict(kind,games,['player'])",c),undefined);
 });
}
test('creation opens the exact returned table; mutations and background changes preserve that selection',async()=>{
 const {c,storage}=environment();
 vm.runInContext(`token='fixture';render=()=>{};state={me:{id:'me'},games:[],farkle_games:[]};
   rpc=async(action)=>action==='start'||action==='farkle_start'?{game_id:'created'}:action==='flip7_list'?[]:{me:{id:'me'},games:[{id:'other',status:'active'},{id:'created',status:'active'}],farkle_games:[{id:'other',status:'active'},{id:'created',status:'active'}]};`,c);
 await vm.runInContext("mutate('start',{})",c);
 assert.equal(storage.get('catio-blitz-viewed-game'),'created');
 await vm.runInContext("mutate('farkle_start',{})",c);
 assert.equal(storage.get('catio-farkle-viewed-game'),'created');
 storage.set('catio-blitz-viewed-game','missing');
 await vm.runInContext("sync(true)",c);
 assert.equal(storage.get('catio-blitz-viewed-game'),'missing');
 assert.equal(storage.get('catio-farkle-viewed-game'),'created');
});
test('setup survives sync and other tables ending',async()=>{
 const {c,storage}=environment();storage.set('catio-blitz-viewed-game','new');storage.set('catio-farkle-viewed-game','new');
 vm.runInContext(`token='fixture';render=()=>{};rpc=async(action)=>action==='flip7_list'?[]:{me:{id:'me'},games:[{id:'other',status:'completed'}],farkle_games:[]};`,c);
 await vm.runInContext('sync(true)',c);
 assert.equal(storage.get('catio-blitz-viewed-game'),'new');assert.equal(storage.get('catio-farkle-viewed-game'),'new');
});
test('start requests use the creation endpoint with the original action and roster',async()=>{
 const {c}=environment();const requests=[];
 c.fetch=async(url,options)=>{requests.push({url,body:JSON.parse(options.body)});return {ok:true,json:async()=>({game_id:'exact'})};};
 for(const action of ['start','farkle_start']){
  c.action=action;
  await vm.runInContext("rpc(action,{players:[{id:'me'},{name:'Guest'}]})",c);
 }
 for(const [i,action] of ['start','farkle_start'].entries()){
  assert.ok(requests[i].url.endsWith('/catio_create_table'));
  assert.equal(requests[i].body.action,action);assert.equal(requests[i].body.data.players[1].name,'Guest');
 }
});
test('unavailable exact links retain the requested ID instead of substituting an active table',()=>{
 const {c,storage}=environment();
 for(const [type,key] of [['blitz','catio-blitz-viewed-game'],['farkle','catio-farkle-viewed-game']]){
  c.linkType=type;
  vm.runInContext("openLinkedGame=true;gameLink.set('game',linkType);gameLink.set('id','missing');routeLinkedGame({games:[],farkle_games:[]})",c);
  assert.equal(storage.get(key),'missing');
 }
});

test('switching from a shared link updates the reload target and setup clears stale routing',()=>{
 const {c,storage}=environment();
 c.location.href='https://games.catioresort.com/?game=blitz&id=old';
 vm.runInContext("openTable('farkle','new-exact')",c);
 assert.equal(new URL(c.location.href).searchParams.get('id'),'new-exact');
 assert.equal(new URL(c.location.href).searchParams.get('game'),'farkle');
 assert.equal(storage.get('catio-farkle-viewed-game'),'new-exact');
 vm.runInContext('tableAddress()',c);
 assert.equal(new URL(c.location.href).search,'');
});
