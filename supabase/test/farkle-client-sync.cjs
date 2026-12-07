'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

async function main() {
  const nodes = new Map();
  const requests = [];
  const games = version => ({
    games: [],
    farkle_games: [{id:'fixture-game',version}],
  });
  let latest = 2;
  const context = vm.createContext({
    URLSearchParams,
    AbortSignal,
    location:{search:''},
    document:{
      getElementById(id) {
        if (!nodes.has(id)) nodes.set(id,{dataset:{},addEventListener(){},querySelector(){return null;}});
        return nodes.get(id);
      },
      addEventListener(){},
    },
    window:{addEventListener(){}},
    sessionStorage:{getItem(){return null;},removeItem(){}},
    setInterval(){},
    trackFarkle(){},
    trackFlipResults(){},
    updateAwards(){},
    async fetch(url, options) {
      const body = JSON.parse(options.body);
      requests.push([url.split('/').at(-1),body]);
      if (body.action === 'list') return {ok:true,json:async()=>[]};
      if (body.action && body.data.version !== latest) {
        return {ok:false,json:async()=>({code:'P0001',message:'The game changed. Refresh and try again'})};
      }
      if (body.action) latest++;
      return {ok:true,json:async()=>body.action ? {} : games(latest)};
    },
  });

  const script = fs.readFileSync(path.join(__dirname,'../../blitz.js'),'utf8');
  vm.runInContext(script,context);
  vm.runInContext(`
    token = 'fixture-session';
    state = {games:[],farkle_games:[{id:'fixture-game',version:1}]};
    render = () => { globalThis.renderedVersion = state.farkle_games[0].version; };
  `,context);
  await vm.runInContext("mutate('farkle_bust',{game:'fixture-game',version:1})",context);
  assert.deepEqual(requests.map(([endpoint])=>endpoint),['catio_farkle','catio_room_state','catio_flip7']);
  assert.equal(context.renderedVersion,2);
  assert.equal(nodes.get('notice').textContent,'The game changed. The latest turn is now shown.');

  await vm.runInContext(`
    mutate('farkle_bank',{game:'fixture-game',version:state.farkle_games[0].version,points:600})
  `,context);
  assert.equal(requests[3][1].data.version,2);
  assert.equal(context.renderedVersion,3);
  console.log('Farkle stale client refresh and continued play passed');
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});

