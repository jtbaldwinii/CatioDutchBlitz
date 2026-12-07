const {test}=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const fs=require('node:fs');
const path=require('node:path');
const root=path.join(__dirname,'..');
const read=f=>fs.readFileSync(path.join(root,f),'utf8');
const context=vm.createContext({module:{exports:{}},document:{addEventListener(){}},URLSearchParams});
vm.runInContext(read('tables.js'),context);
const {activeTables}=context.module.exports;
const room={me:{id:'me'},players:[{id:'me',name:'Me'},{id:'other',name:'Other'}],games:[],farkle_games:[],flip7_games:[]};
test('all four game modes have distinct table identities and exact links',()=>{
 const r={...room,games:[{id:'same',status:'active',host_id:'me',current_round:1,participants:[{id:'seat',player_id:'me',display_name:'Me'}],rounds:[]}],
 farkle_games:[{id:'same',status:'active',host_id:'other',board:{players:[{account_id:'me',name:'Me'}],current:0,mode:'virtual'}}],
 flip7_games:[{id:'same',status:'active',host:'me',roster:[{id:'me',name:'Me'}],rounds:[],pending:{}}]};
 const online=[{id:'same',phase:'playing',host:'me',turn:0,players:[{id:'me'}]}];
 const tables=activeTables(r,online);
 assert.equal(tables.length,4);assert.equal(new Set(tables.map(t=>t.key)).size,4);
 for(const t of tables){assert.equal(t.href,`?game=${t.type}&id=same`);assert.equal(t.mine,true);assert.equal(t.needsAction,true);}
});
test('membership uses account identity, excludes ended games and prioritizes actions',()=>{
 const g=(id,status,account)=>({id,status,host_id:'other',board:{players:[{account_id:account,name:'Me'}],current:0}});
 const tables=activeTables({...room,farkle_games:[g('outsider','active','other'),g('mine','active','me'),g('done','completed','me'),g('cancel','cancelled','me')]},[{id:'ended',phase:'complete'}]);
 assert.equal(tables.length,2);assert.equal(tables[0].id,'mine');assert.equal(tables[1].mine,false);
});
test('saved scores and ready players have no pending-action badge; target selection uses actor',()=>{
 const r={...room,games:[{id:'b',status:'active',host_id:'me',current_round:1,participants:[{id:'seat',player_id:'me'}],rounds:[{number:1,scores:[{participant_id:'seat'}]}]}],flip7_games:[{id:'f',status:'active',host:'me',roster:[{id:'me'}],rounds:[],pending:{0:{score:0}}}]};
 const online=[{id:'ready',phase:'lobby',host:'me',players:[{id:'me',ready:true}]},{id:'target',phase:'playing',host:'other',turn:0,pending:{actor:1},players:[{id:'other'},{id:'me'}]}];
 const t=activeTables(r,online);assert.equal(t.find(x=>x.id==='target').needsAction,true);
 for(const id of ['b','f','ready'])assert.equal(t.find(x=>x.id===id).needsAction,false);
});
test('refresh preserves selected Farkle and manual Flip 7 among concurrent sessions',()=>{
 const c=vm.createContext({document:{addEventListener(){}},sessionStorage:new Map()});
 vm.runInContext('sessionStorage.getItem=k=>sessionStorage.get(k);sessionStorage.setItem=(k,v)=>sessionStorage.set(k,v);sessionStorage.removeItem=k=>sessionStorage.delete(k);',c);
 vm.runInContext(read('farkle.js')+'\nsessionStorage.setItem(farkleViewedKey,"second");trackFarkle([{id:"first",status:"active"},{id:"second",status:"active"}]);if(sessionStorage.getItem(farkleViewedKey)!=="second")throw Error("Selection lost");',c);
 vm.runInContext(read('flip7.js')+'\nsessionStorage.setItem("catio-flip7-viewed-game","second");trackFlipResults(["first","second"].map(id=>({id,status:"active",host:"me",roster:[]})),[],{id:"me"});if(sessionStorage.getItem("catio-flip7-viewed-game")!=="second")throw Error("Selection lost");',c);
});
test('all deep link modes route to their exact session',()=>{
 const source=read('blitz.js');
 const fn=source.slice(source.indexOf('function routeLinkedGame('),source.indexOf('\nasync function rpc('));
 for(const type of ['blitz','farkle','flip7','flip7-online']){
  let opened;
  const c=vm.createContext({openLinkedGame:true,gameLink:new URLSearchParams({game:type,id:'second'}),openTable:(...args)=>opened=args,notice:()=>assert.fail('Unexpected unavailable table')});
  vm.runInContext(fn,c);
  c.routeLinkedGame({games:[{id:'second',status:'active'}],farkle_games:[{id:'second',status:'active'}],flip7_games:[{id:'second',status:'active'}]});
  assert.deepEqual(opened,[type,'second']);
 }
});
