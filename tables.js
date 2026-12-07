'use strict';

// Shared roster policy: hosts count even when they are not seated; guests are table-local.
function tableAccounts(type, game) {
  const players = type === 'blitz' ? game.participants.map(p=>p.player_id) : game.board.players.map(p=>p.account_id);
  return [...new Set([game.host_id,...players].filter(Boolean))];
}
function tableConflict(type, games, accounts, exceptId) {
  const ids = new Set(accounts);
  return games.find(g=>g.id !== exceptId && g.status === 'active' && tableAccounts(type,g).some(id=>ids.has(id)));
}
function preferredTable(type,games,me) {
  return games.find(g=>g.status === 'active' && tableAccounts(type,g).includes(me));
}
function selectedTable(type,games,key,me) {
  const id=sessionStorage.getItem(key);
  if (id) return games.find(g=>g.id===id && ['active','completed'].includes(g.status));
  const own = preferredTable(type,games,me);
  if (own) sessionStorage.setItem(key,own.id);
  return own;
}
function unavailableTable() {
  return '<section><h2>Table unavailable</h2><p>This table has ended or is no longer available.</p>'+actionButton('Back to Tables','page','data-page="Tables"')+'</section>';
}

// A table is a projection of an existing game, not a second source of game state.
// Keep game type in its identity: IDs belong to independent game stores.
function activeTables(room, online = []) {
  const me = room.me.id;
  const tables = [];
  function add(type, game, host, players, status, needsAction) {
    const mine = host === me || players.some(p => p.id === me);
    tables.push({key:type + ':' + game.id, type, id:game.id, players,
      mine, status, needsAction:mine && needsAction, test:game.test_game === true,
      href:'?game=' + encodeURIComponent(type) + '&id=' + encodeURIComponent(game.id)});
  }
  for (const g of room.games || []) {
    if (g.status !== 'active') continue;
    const players = g.participants.map(p => ({id:p.player_id,name:p.display_name}));
    const round = g.rounds.find(r => r.number === g.current_round);
    const seat = g.participants.find(p => p.player_id === me);
    add('blitz',g,g.host_id,players,'Round ' + g.current_round,
      !!seat && !round?.scores.some(s => s.participant_id === seat.id));
  }
  for (const g of room.farkle_games || []) {
    if (g.status !== 'active') continue;
    const b = g.board, current = b.players[b.current];
    add('farkle',g,g.host_id,b.players.map(p => ({id:p.account_id,name:p.name})),
      (current?.name || 'Player') + ' is up · ' + (b.mode === 'virtual' ? 'Virtual dice' : 'Physical dice'),
      current?.account_id === me);
  }
  for (const g of room.flip7_games || []) {
    if (g.status !== 'active') continue;
    const seat = g.roster.findIndex(p => p.id === me);
    add('flip7',g,g.host,g.roster,'Round ' + (g.rounds.length + 1),seat >= 0 && g.pending[seat] == null);
  }
  for (const g of online) {
    if (!['lobby','playing','intermission'].includes(g.phase)) continue;
    const players = g.players.map(p => ({id:p.id,name:room.players.find(a => a.id === p.id)?.name || (p.id.startsWith('cpu-') ? 'Computer' : 'Player')}));
    const seat = g.players.findIndex(p => p.id === me);
    const actor = g.pending?.actor ?? g.turn;
    const ready = ['lobby','intermission'].includes(g.phase);
    add('flip7-online',g,g.host,players,ready ? (g.phase === 'lobby' ? 'Waiting for players' : 'Round ' + g.round + ' complete') : (players[actor]?.name || 'Player') + ' is up',
      seat >= 0 && (ready ? !g.players[seat].ready : actor === seat));
  }
  return tables.sort((a,b) => Number(b.needsAction)-Number(a.needsAction) || a.key.localeCompare(b.key));
}

function tablesLobby() {
  const tables = activeTables(state,onlineSession === token ? onlineGames : []);
  const labels = {blitz:'Dutch Blitz',farkle:'Farkle',flip7:'Flip 7 · Manual','flip7-online':'Flip 7 · Online'};
  const cards = rows => rows.map(t => `<article class="table-card${t.needsAction ? ' table-action' : ''}">
    <div class="table-card-heading"><h3>${labels[t.type]}</h3>${t.needsAction ? '<strong class="table-badge">'+(t.type === 'farkle' || t.type === 'flip7-online' && t.status.includes('is up') ? 'Your turn' : 'Action needed')+'</strong>' : ''}</div>
    <p>${escape(t.status)}${t.test ? ' · Test game' : ''}</p>
    <p class="table-players">${t.players.map(p => escape(p.name)).join(' · ')}</p>
    <a class="table-resume" href="${escape(t.href)}" data-table-type="${t.type}" data-table-id="${escape(t.id)}">${t.mine ? 'Resume table' : 'Open table'}<span class="table-sr"> ${labels[t.type]} with ${t.players.map(p=>escape(p.name)).join(', ')}</span> →</a>
  </article>`).join('');
  const mine = tables.filter(t=>t.mine), others = tables.filter(t=>!t.mine);
  return `<section aria-labelledby="your-tables"><h2 id="your-tables">Your tables <small>(${mine.length})</small></h2>
    <p>Pick up where you left off.</p><div class="table-grid">${cards(mine)}</div>${mine.length ? '' : '<p>You have no active tables. Choose a game below to get started.</p>'}
    <p class="muted" role="status">${escape(onlineError ? 'Online tables could not refresh: '+onlineError : onlineSession === token && onlineLastList ? 'Tables update automatically.' : 'Loading online tables…')}</p></section>
    ${others.length ? '<details data-disclosure="other-tables"><summary>Other active tables ('+others.length+')</summary><div class="table-grid">'+cards(others)+'</div></details>' : ''}
    <section><h2>Play a game</h2><div class="actions">${[['Play','Dutch Blitz'],['Farkle','Farkle'],['Flip7','Flip 7 · Manual'],['Flip7Online','Flip 7 · Online']].map(([p,label])=>actionButton(label,['Play','Farkle'].includes(p)?'new_table':'page',`data-page="${p}"`)).join('')}</div></section>`;
}

function tableAddress(type,id) {
  const url = new URL(location.href);
  if (type && id) {url.searchParams.set('game',type);url.searchParams.set('id',id);}
  else {url.searchParams.delete('game');url.searchParams.delete('id');}
  window.history.replaceState(null,'',url.href);
}

function openTable(type,id) {
  const routes = {blitz:['Play',viewedGameKey],farkle:['Farkle',farkleViewedKey],flip7:['Flip7','catio-flip7-viewed-game'],'flip7-online':['Flip7Online',null]};
  const route = routes[type];
  if (!route) return;
  page = route[0];
  tableAddress(type,id);
  if (route[1]) sessionStorage.setItem(route[1],id);
  else {
    if(onlineSession !== token){onlineSession=token;onlineGames=[];}
    onlineGeneration++;onlineClearAnnouncements();onlineSelected=id;onlineAnimation=null;
    onlineLastEvent=onlineGames.find(g=>g.id===id)?.events?.at(-1)?.id||0;
    void onlineRefresh(true);onlineSchedule(0);
  }
}

document.addEventListener('click',e=>{
  const link=e.target.closest('a[data-table-type]');
  if(!link||e.button!==0||e.metaKey||e.ctrlKey||e.shiftKey||e.altKey)return;
  e.preventDefault();if(busy)return;
  openTable(link.dataset.tableType,link.dataset.tableId);notice('');render();
});

if (typeof module !== 'undefined') module.exports = {activeTables,tableAccounts,tableConflict,preferredTable,selectedTable};
