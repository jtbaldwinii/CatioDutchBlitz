'use strict';

const rpcBase = 'https://jemiaglhjwyagfzmirdb.supabase.co/rest/v1/rpc/';
const key = 'sb_publishable_xFvS0OaLqhfnal1-IEa6lw_vLkzdxaJ';
const storageKey = 'catio-blitz-v2-session';
const byId = id => document.getElementById(id);
const content = byId('content');
const nav = byId('nav');
const passphraseDialog = byId('confirm-passphrase');
const passphraseForm = byId('confirm-passphrase-form');
const protectedActions = {
  flip7_cancel:'Cancel this Flip 7 game',
  flip7_delete:'Remove this Flip 7 game from history',
  farkle_cancel:'Cancel this Farkle game',
  farkle_delete:'Remove this completed Farkle game from History and the leaderboards',
  approve:'Change this player’s account status',
  issue_invite:'Create a registration invitation',
  issue_code:'Create a passphrase recovery code',
  delete_game:'Permanently delete this game and remove its results from the leaderboard',
};
let pendingConfirmation;
const notice = message => { byId('notice').textContent = message; };
const escape = value => String(value ?? '').replace(/[&<>"']/g, char =>
  ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'})[char]);
const deviceSession = typeof catioDeviceSession === 'undefined' ? null : catioDeviceSession;
let token = sessionStorage.getItem(storageKey) ?? deviceSession?.read();
let state;
let page = location.hostname === 'blitz.catioresort.com' ? 'Play' : 'Tables';
let selectedProfile;
let profileFrom;
let authPage = 'login';
let busy = false;
let pendingRead;
let displayed;
const drafts = new Map();
const rematches = new Map();
const photoEdits = new WeakMap();
const viewedGameKey = 'catio-blitz-viewed-game';
const deckPacks = {
  green: {name:'Original Green',decks:['red-carriage','green-pump','blue-plow','yellow-pail']},
  blue: {name:'Blue Expansion',decks:['red-plow','green-pail','blue-pump','yellow-carriage']},
  purple: {name:'Purple Expansion',decks:['orange-hat','navy-wheelbarrow','pink-watering_can','purple-butter_churn']},
};
const deckColors = {red:'Red',blue:'Blue',green:'Green',yellow:'Yellow',orange:'Orange',navy:'Navy blue',pink:'Pink',purple:'Purple'};
const deckSymbols = {
  carriage:['Carriage','M3 10h14l-2 6H5zm12 2 5-5M6 18a2 2 0 1 0 0 .1m10-.1a2 2 0 1 0 0 .1'],
  pump:['Pump','M6 21h12M10 21V5h4v16M8 5h8l4 4m-6 1H7l-3 3v3'],
  plow:['Plow','M3 4l7 10m-2 1 11-5-4 10H5zm7-3 4-7 3 2'],
  pail:['Pail','M5 9h14l-2 12H7zm2 0V7a5 5 0 0 1 10 0v2'],
  hat:['Hat','M3 16h18M6 16l2-8 4 1 4-1 2 8M8 13h8'],
  wheelbarrow:['Wheelbarrow','m3 8 3 8h10l2-5-15-3m14 5 4-4M9 16l-2 4m8-4 3 4m-2-1a2 2 0 1 0 4 0 2 2 0 1 0-4 0'],
  watering_can:['Watering can','M8 10h10v10H8zm10 2h3v5h-3M8 13 3 8 2 9l6 8m2-7V6h6v4'],
  butter_churn:['Butter churn','M7 8h10l-1 13H8zm-1 0h12M12 8V3m-3 0h6M8 13h8m-8 4h8'],
};

const gameLink = new URLSearchParams(location.search);
let openLinkedGame = gameLink.has('game');

function shareGameButton(type,id) {
  return actionButton('Share game','share_game',`data-game-type="${type}" data-id="${escape(id)}"`);
}

async function shareGame(type,id) {
  const game = (type === 'farkle' ? state.farkle_games : state.games)
    .find(item => item.id === id && item.status === 'active');
  if (!game) return notice('This game is no longer active.');
  const url = new URL('/',location.origin);
  url.searchParams.set('game',type);
  url.searchParams.set('id',id);
  const title = type === 'farkle' ? 'Farkle' : 'Dutch Blitz';
  try {
    if (navigator.share) {
      await navigator.share({title:'Catio Game Room',text:`${title} has started. Join the game!`,url:url.href});
      return;
    }
  } catch (error) {
    if (error.name === 'AbortError') return;
  }
  try {
    await navigator.clipboard.writeText(url.href);
    notice('Game link copied.');
  } catch {
    prompt('Copy this game link',url.href);
  }
}

function routeLinkedGame(next) {
  if (!openLinkedGame) return;
  openLinkedGame = false;
  const type = gameLink.get('game');
  const id = gameLink.get('id');
  const routes = {blitz:['Play',next.games],farkle:['Farkle',next.farkle_games],flip7:['Flip7',next.flip7_games],'flip7-online':['Flip7Online',null]};
  const route = routes[type];
  if (!route) return;
  if (!id) {page=route[0];return;}
  if (route[1] && !route[1].some(g=>g.id===id && ['active','completed'].includes(g.status))) {
    if (['blitz','farkle'].includes(type)) openTable(type,id);
    notice('The linked table is unavailable.');return;
  }
  openTable(type,id);
}

async function rpc(action, data = {}) {
  const pushAction = action.startsWith('turn_push_');
  const readiness = action.startsWith('game_presence_');
  const rememberedLogin = action === 'login' && data.remember_device === true;
  const creating = ['start','farkle_start'].includes(action);
  const endpoint = creating ? 'catio_create_table' : action.startsWith('flip7_') ? 'catio_flip7' : rememberedLogin ? 'catio_remembered_login' : readiness ? 'catio_game_presence' : pushAction ? 'catio_turn_push' : action.startsWith('farkle_') ? 'catio_farkle' : {state:'catio_room_state',photo:'catio_profile_photo',start:'catio_start_with_decks',finish:'catio_end_game',cancel:'catio_end_game',delete_game:'catio_delete_game',deck:'catio_set_deck'}[action] ?? 'catio_v2';
  const response = await fetch(rpcBase + endpoint, {
    method: 'POST',
    headers: { apikey: key, 'Content-Type': 'application/json' },
    body: JSON.stringify(rememberedLogin ? {data} : { action:['state','photo','delete_game','deck'].includes(action) ? undefined : pushAction ? action.slice('turn_push_'.length) : readiness ? action.slice('game_presence_'.length) : action.startsWith('flip7_') ? action.slice(6) : action, data:action === 'state' ? undefined : data, session_token:token }),
    signal: AbortSignal.timeout(12000),
    cache: 'no-store',
  });
  const result = await response.json();
  if (!response.ok || result.error) {
    throw Error(result.error || (result.code === 'P0001' ? result.message : 'The server could not save or load this request.'));
  }
  return result;
}

function clearSession() {
  if (passphraseDialog.open) passphraseDialog.close();
  deviceSession?.clear(token);
  token = null;
  state = undefined;
  displayed = undefined;
  selectedProfile = undefined;
  profileFrom = undefined;
  sessionStorage.removeItem(storageKey);
  sessionStorage.removeItem(viewedGameKey);
  sessionStorage.removeItem(farkleViewedKey);
  sessionStorage.removeItem('catio-flip7-viewed-game');
  if (shareDialog.open) shareDialog.close();
  drafts.clear();
  rematches.clear();
  awardEvents = [];
  byId('award-announcement').replaceChildren();
  byId('sync').textContent = '';
  authPage = 'login';
  render();
}

async function sync(force = false) {
  if (!token || (!force && (busy || document.hidden)) || pendingRead) return;
  const session = token;
  pendingRead = rpc('state').then(async next => {try {next.flip7_games=await rpc('flip7_list');} catch(e){next.flip7_games=state?.flip7_games||[]; if(page.startsWith('Flip7')) notice(e.message);} return next;});
  try {
    const next = await pendingRead;
    if (session !== token) return;
    trackFarkle(next.farkle_games,next.me);
    const flipFinished = trackFlipResults(next.flip7_games||[],state?.flip7_games,next.me);
    routeLinkedGame(next);
    if (page === 'Farkle' && !document.hidden) announceSavedHotDice(state?.farkle_games,next.farkle_games);
    if (!state || JSON.stringify(next.games) !== JSON.stringify(state.games) || JSON.stringify(next.farkle_games) !== JSON.stringify(state.farkle_games)) updateAwards(next,state);
    state = next;
    if (page === 'Flip7') flipRefreshStatus();
    byId('sync').textContent = 'Synced';
    if (force || (page === 'Flip7' && flipFinished) || (!busy && content.dataset.editing !== 'true' && !content.querySelector('input:focus, select:focus'))) {
      if (force || JSON.stringify(next) !== displayed) render();
    }
  } catch (error) {
    if (session !== token) return;
    if (error.message === 'Sign in required') {
      clearSession();
      notice('Your session ended. Please sign in again.');
    } else {
      byId('sync').textContent = 'Sync paused';
      if (force) notice(error.message);
    }
  } finally {
    pendingRead = undefined;
  }
}

function field(label, name, type = 'text', attributes = '') {
  return `<label>${label}<input name="${name}" type="${type}" ${attributes}></label>`;
}
const username = () => field('Username','username','text','required minlength="3" maxlength="24" autocomplete="username" autocapitalize="none"');
const password = (label, mode, name = 'password') =>
  field(label,name,'password',`required autocomplete="${mode}" ${mode === 'new-password' ? 'minlength="12" maxlength="72"' : ''}`);
const contact = (me = {}) =>
  field('Display name','name','text',`required maxlength="40" value="${escape(me.name)}"`) +
  field('Email (optional)','email','email',`maxlength="254" value="${escape(me.email)}"`) +
  field('Phone (optional)','phone','tel',`maxlength="40" value="${escape(me.phone)}"`);
const actionButton = (label, action, more = '') =>
  `<button type="button" class="secondary" data-action="${action}" ${more}>${label}</button>`;

function auth() {
  nav.innerHTML = [
    ['login','Sign in'],['register','Join with invite'],['recover','Recover passphrase'],
  ].map(([id,label]) => actionButton(label,'auth',`data-page="${id}" aria-current="${authPage === id}"`)).join('');
  const label = { login:'Sign in',register:'Join with an invitation',recover:'Recover passphrase' }[authPage];
  const inputs = authPage === 'login' ? password('Passphrase','current-password')
    : authPage === 'register' ? '<p>Ask a site administrator for an invitation code.</p>' +
      field('Invitation code','invite','text','required minlength="32" maxlength="32" autocapitalize="none" autocomplete="off" spellcheck="false"') +
      contact() + password('Passphrase (12 characters minimum)','new-password')
    : '<p>Ask a site administrator for a one-time recovery code.</p>' +
      field('Recovery code','code','text','required minlength="32" maxlength="32" autocapitalize="none" autocomplete="off"') +
      password('New passphrase','new-password');
  const remember = authPage === 'login' && deviceSession
    ? '<label class="check"><input type="checkbox" name="remember_device">Remember this device</label><p>Stay signed in for up to 7 days. Admin sign-ins last up to 8 hours.</p>' : '';
  content.innerHTML = `<section class="panel"><h2>${label}</h2><form data-action="${authPage}">
    ${username()}${inputs}${remember}<button class="primary">${label}</button></form></section>`;
}

function roundStandings(game) {
  const running = new Map(game.participants.map(player => [player.id, 0]));
  const blitzes = new Map(running);
  return game.rounds.filter(round => round.finalized_at).map(round => {
    const points = new Map(round.scores.map(score => [score.participant_id, score.points]));
    for (const [id, value] of points) running.set(id, running.get(id) + value);
    const roundBlitzes = new Set(round.scores.filter(score => score.remaining === 0).map(score => score.participant_id));
    for (const id of roundBlitzes) blitzes.set(id, blitzes.get(id) + 1);
    const ranked = [...game.participants].sort((a,b) => running.get(b.id) - running.get(a.id));
    const totals = new Map(running);
    const leaders = ranked.filter(player => totals.get(player.id) === totals.get(ranked[0].id));
    return { number:round.number, points, totals, ranked, leaders, roundBlitzes, blitzes:new Map(blitzes) };
  });
}

const blitzCount = count => `${count} ${count === 1 ? 'Blitz' : 'Blitzes'}`;
const signed = value => value > 0 ? `+${value}` : String(value);
const leaderNames = leaders => escape(leaders.map(player => player.display_name).join(' & '));

function accountAvatar(name, photo) {
  const initials = name.trim().split(/\s+/).slice(0,2).map(word => [...word][0]).join('').toUpperCase();
  return photo && /^\/9j\/[A-Za-z0-9+/]+={0,2}$/.test(photo)
    ? `<img class="account-avatar" src="data:image/jpeg;base64,${escape(photo)}" alt="" width="28" height="28">`
    : `<span class="account-avatar" aria-hidden="true">${escape(initials)}</span>`;
}

function playerProfileLink(id, name, showAvatar = false) {
  const account = state.players.find(player => player.id === id && player.status === 'approved');
  const label = `${showAvatar ? accountAvatar(name,account?.photo) : ''}${escape(name)}`;
  return account
    ? `<button type="button" class="profile-link" data-action="view_profile" data-id="${account.id}">${label}</button>`
    : label;
}

function standings(game, last, final = false) {
  const ranked = last?.ranked ?? game.participants;
  const lead = last?.leaders[0];
  let summary = 'Standings start after the first completed round.';
  if (final && lead) {
    summary = `${leaderNames(last.leaders)} ${last.leaders.length > 1 ? 'tied for the win' : 'won'}`;
  } else if (lead) {
    const margin = last.totals.get(lead.id) - last.totals.get(ranked[1].id);
    summary = last.leaders.length > 1
      ? `${leaderNames(last.leaders)} tied for the lead`
      : `${escape(lead.display_name)} leads by ${margin} ${margin === 1 ? 'point' : 'points'}`;
  }
  return `<div class="standings"><div class="standings-heading"><h3>${final ? 'Final standings' : 'Current standings'}</h3><span class="target-score">Target score <strong>${game.target}</strong></span></div><p>${summary}${last ? ` · After round ${last.number}` : ''}</p>
    <ul class="standings-grid">${ranked.map(player => {
      const leading = last?.leaders.includes(player);
      const tied = last?.leaders.length > 1;
      const label = final ? (tied ? 'Co-winner' : 'Winner') : (tied ? 'Tied lead' : 'Leader');
      return `<li class="${leading ? 'standing leading' : 'standing'}${final ? '' : ' blitz-standing-art'}">
        ${final ? '' : scoreDeckArt(player)}
        <div class="standing-name">${final ? playerProfileLink(player.player_id,player.display_name,true) : escape(player.display_name)}${leading ? ` <span class="lead-label">${label}</span>` : ''}${final ? ` ${deckMarker(player)}` : ''}</div>
        <strong class="standing-total">${last?.totals.get(player.id) ?? 0}</strong>
        <span class="blitz-count">${blitzCount(last?.blitzes.get(player.id) ?? 0)}</span>
        ${last ? `<span class="round-delta">${signed(last.points.get(player.id) ?? 0)} last round</span>` : ''}
      </li>`;
    }).join('')}</ul></div>`;
}

function rounds(game, results = roundStandings(game)) {
  if (!results.length) return '';
  return `<details class="history-log" data-disclosure="blitz-history-${escape(game.id)}"><summary>Round-by-round standings <small>${results.length}</small></summary>${[...results].reverse().map(round => `<div class="round-result">
    <h4>After round ${round.number}</h4>
    <p>${leaderNames(round.leaders)} ${round.leaders.length === 1 ? 'leading' : 'tied for the lead'}</p>
    <ul>${round.ranked.map(player => `<li>${playerProfileLink(player.player_id,player.display_name)} <strong>${round.totals.get(player.id)}</strong>
      <span class="muted">(${signed(round.points.get(player.id) ?? 0)} this round)</span>${round.roundBlitzes.has(player.id) ? ' <span class="blitz-count">Blitz</span>' : ''}</li>`).join('')}</ul>
    </div>`).join('')}</details>`;
}

function deckMarker(player) {
  const color = deckColors[player.deck_color];
  const symbol = deckSymbols[player.deck_symbol];
  if (!color || !symbol) return '';
  return `<span class="deck-marker" data-color="${player.deck_color}">
    <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7"
      stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${symbol[1]}"/></svg>
    <span>${color} ${symbol[0]}</span></span>`;
}

function scoreDeckArt(player) {
  const color = deckColors[player.deck_color];
  const symbol = deckSymbols[player.deck_symbol];
  if (!color || !symbol) return '';
  return `<span class="deck-marker score-deck-art" data-color="${player.deck_color}" role="img" aria-label="${color} ${symbol[0]}">
    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${symbol[1]}"/></svg></span>`;
}

function gameDecks(game) {
  return (game.deck_packs ?? ['green']).flatMap(pack => deckPacks[pack]?.decks ?? []);
}

function deckOptions(game, host) {
  const editable = game.participants.filter(player => host || player.player_id === state.me.id);
  if (!editable.length) return '';
  const decks = gameDecks(game);
  return `<details class="deck-options"><summary>Deck markers</summary><div class="grid">${editable.map(player => `
    <form class="card" data-action="deck" data-game="${game.id}" data-player="${player.id}">
      <h3>${escape(player.display_name)}</h3>
      <fieldset><legend>Deck</legend>
        <label class="check"><input type="radio" name="deck" value="" ${player.deck_color ? '' : 'checked'}> No marker</label>
        ${decks.map(deck => {
          const [color,symbol] = deck.split('-');
          return `<label class="check"><input type="radio" name="deck" value="${deck}"
            ${player.deck_color === color && player.deck_symbol === symbol ? 'checked' : ''}>
            ${deckMarker({deck_color:color,deck_symbol:symbol})}</label>`;
        }).join('')}
      </fieldset>
      <button>Save deck marker</button><span role="alert"></span>
    </form>`).join('')}</div></details>`;
}

const dateFormat = new Intl.DateTimeFormat(undefined,{dateStyle:'medium'});
const timeFormat = new Intl.DateTimeFormat(undefined,{hour:'numeric',minute:'2-digit',timeZoneName:'short'});
const localDay = new Intl.DateTimeFormat('en-CA',{year:'numeric',month:'numeric',day:'numeric'});

function gameTiming(game) {
  const start = new Date(game.started_at);
  if (!Number.isFinite(start.getTime())) return '';
  const end = new Date(game.ended_at);
  return `<p class="game-timing">
    <time datetime="${escape(game.started_at)}">${dateFormat.format(start)}</time>
    <span>Started <time datetime="${escape(game.started_at)}">${timeFormat.format(start)}</time></span>
    ${game.ended_at && Number.isFinite(end.getTime()) ? `<span>Ended <time datetime="${escape(game.ended_at)}">
      ${localDay.format(start) !== localDay.format(end) ? dateFormat.format(end) + ', ' : ''}${timeFormat.format(end)}</time></span>` : ''}
  </p>`;
}

function playAgainButton(type,game) {
  const games = type === 'blitz' ? state.games : state.farkle_games;
  return tableConflict(type,games,[state.me.id,...tableAccounts(type,game)]) ? '' :
    actionButton('Play again','rematch',`data-game-type="${type}" data-id="${escape(game.id)}"`);
}

function fillRematchForm(form,game) {
  if (form.dataset.action === 'farkle_start') {
    const players = game.board.players;
    form.elements.mode.value = game.board.mode ?? 'physical';
    form.elements.endgame_rule.value = game.board.endgame_rule ?? 'standard';
    const others=players.filter(p=>p.account_id!==state.me.id);
    others.forEach((player,j) => {
      const index=j+1; if(index>=8)return;
      const seat = form.elements['seat'+index];
      seat.value = player.account_id ?? 'guest';
      if (seat.selectedIndex < 0) seat.value = '';
      form.elements['guest'+index].value = player.account_id ? '' : player.name;
    });
  } else {
    for (const input of form.querySelectorAll('[name=players]')) {
      input.checked = input.disabled || game.participants.some(player => player.player_id === input.value);
    }
    form.elements.guests.value = game.participants.filter(player => !player.player_id).map(player => player.display_name).join(', ');
    form.elements.target.value = game.target;
    form.elements.blitz_penalty.value = game.blitz_penalty ?? 2;
    for (const input of form.querySelectorAll('[name=deck_packs]')) {
      input.checked = (game.deck_packs ?? ['green']).includes(input.value);
    }
  }
}

function gameReadiness(kind,game,compact = false) {
  if (game.status !== 'active') return '';
  const players = readinessRoster(kind,game);
  if (game.host_id !== state.me.id && !players.some(player => player.id === state.me.id)) return '';
  const tag = compact ? 'details' : 'section';
  return `<${tag} class="${compact ? 'readiness-footer' : 'panel'}" data-disclosure="ready-${kind}-${escape(game.id)}" data-game-readiness data-kind="${kind}" data-game="${escape(game.id)}">
    ${compact ? '<summary>Game readiness</summary>' : '<h3>Game readiness</h3>'}<div data-readiness-content><p>Checking who’s here…</p></div></${tag}>`;
}

function readinessRoster(kind,game) {
  return kind === 'blitz'
    ? game.participants.map(player => ({id:player.player_id,name:player.display_name}))
    : game.board.players.map(player => ({id:player.account_id,name:player.name}));
}

let readinessPending = false;

async function refreshReadiness(action = 'heartbeat', ready = false) {
  const panel = content.querySelector('[data-game-readiness]');
  if (!token || !state || document.hidden || readinessPending) return;
  if (!panel) {
    if (action === 'heartbeat') {
      readinessPending = true;
      try { await rpc('game_presence_lobby'); } catch { /* Game sync handles sign-in and connection errors. */ }
      finally { readinessPending = false; }
    }
    return;
  }
  const {kind,game:id} = panel.dataset;
  const game = (kind === 'blitz' ? state.games : state.farkle_games).find(item => item.id === id);
  const session = token;
  readinessPending = true;
  try {
    const result = await rpc('game_presence_' + action,{kind,game:id,ready});
    if (session !== token || !panel.isConnected || !game) return;
    const body = panel.querySelector('[data-readiness-content]');
    if (!result.available) {
      body.textContent = 'Readiness is unavailable for this game.';
      return;
    }
    const players = readinessRoster(kind,game);
    const present = players.filter(player => result.players[player.id]?.status === 'present').length;
    const registered = players.filter(player => player.id).length;
    const readyCount = players.filter(player => result.players[player.id]?.ready).length;
    const mine = result.players[state.me.id]?.ready;
    const summary = registered && readyCount === registered ? 'All registered players are ready.'
      : result.announced ? 'The host has asked players to join.' : '';
    const list = players.map(player => {
      const status = result.players[player.id];
      const label = !player.id ? 'Guest · host-managed' : status?.ready ? 'Ready' :
        status?.status === 'present' ? 'Here' : status?.status === 'elsewhere' ? 'Online elsewhere'
        : status?.status === 'away' ? 'Away' : 'Not joined';
      return `<li>${escape(player.name)} · ${label}</li>`;
    }).join('');
    const controls = (result.joined ? actionButton(mine ? 'Mark not ready' : 'I’m ready',
      'game_presence_ready',`data-ready="${!mine}"`) : '') +
      (result.can_announce && !result.announced ? actionButton('Notify players to join','game_presence_announce') : '');
    const html = `<p>${present} of ${registered} registered players here · ${readyCount} ready</p>
      ${summary ? `<p>${summary}</p>` : ''}<ul>${list}</ul><div class="actions">${controls}</div>`;
    if (body.dataset.snapshot !== html) {
      body.innerHTML = html;
      body.dataset.snapshot = html;
    }
    if (action === 'announce') notice('Game invitation queued for players with notifications on.');
  } catch (error) {
    if (session === token && panel.isConnected) {
      if (action !== 'heartbeat') notice(error.message);
      const body = panel.querySelector('[data-readiness-content]');
      if (!body.dataset.snapshot) body.textContent = 'Could not check readiness. Retrying…';
    }
  } finally {
    readinessPending = false;
  }
}

function play() {
  const finished = state.games.find(game => game.id === sessionStorage.getItem(viewedGameKey) && game.status === 'completed');
  if (finished) {
    const results = roundStandings(finished);
    return `<section><h2>Game complete</h2>${gameTiming(finished)}${standings(finished,results.at(-1),true)}${rounds(finished,results)}
      ${resultAchievements(finished.id)}
      ${playAgainButton('blitz',finished)} ${resultShareButton('blitz',finished.id)} ${actionButton('Done','dismiss_result')}</section>`;
  }
  const game = selectedTable('blitz',state.games,viewedGameKey,state.me.id);
  if (!game && sessionStorage.getItem(viewedGameKey) && sessionStorage.getItem(viewedGameKey)!=='new') return unavailableTable();
  if (!game) {
    const choices = state.players.filter(p => p.status === 'approved').sort((a,b)=>Number(b.id===state.me.id)-Number(a.id===state.me.id)).map(p =>
      `<label class="check"><input type="checkbox" name="players" value="${p.id}" ${p.id === state.me.id ? 'checked disabled' : tableConflict('blitz',state.games,[p.id]) ? 'disabled' : ''}>
      ${escape(p.name)} ${tableConflict('blitz',state.games,[p.id]) ? '<span class="muted">(At another Blitz table)</span>' : ''} ${p.id===state.me.id?' <span class="muted">(Host · you)</span>':''} <span class="muted">@${escape(p.username)}</span></label>`).join('');
    return `<section><h2>New game</h2><form data-action="start"><fieldset><legend>Players</legend>${choices}</fieldset>
      ${field('Guest names (comma separated)','guests','text','maxlength="326"')}
      ${field('Winning score','target','number','required min="1" max="999" value="75"')}
      <label>Points deducted per card left in the Blitz pile
        <select name="blitz_penalty"><option value="2">2 points (standard deduction)</option><option value="1">1 point (house rule)</option></select>
      </label>
      <p class="scoring-note">Round scores have a minimum of 0 points.</p>
      <fieldset><legend>Deck packs in play</legend>
        ${Object.entries(deckPacks).map(([id,pack]) => `<label class="check"><input type="checkbox" name="deck_packs" value="${id}" ${id === 'green' ? 'checked' : ''}> ${pack.name}</label>`).join('')}
      </fieldset>
      <button class="primary">Start game</button></form></section>`;
  }
  const round = game.rounds.find(round => round.number === game.current_round);
  const results = roundStandings(game);
  const last = results.at(-1);
  const host = game.host_id === state.me.id || state.me.admin;
  const cards = game.participants.map(player => {
    const score = round.scores.find(score => score.participant_id === player.id);
    const id = `${game.id}/${round.number}/${player.id}`;
    const draft = drafts.get(id);
    const remaining = draft?.remaining ?? score?.remaining;
    return `<article class="card score-card"><div class="score-player"><h3>${escape(player.display_name)}${player.player_id ? '' : ' <span class="pill">Guest</span>'} ${deckMarker(player)}</h3>
      <p class="muted">${score ? `Round score submitted · ${signed(score.points)} points${score.remaining === 0 ? ' · Blitz' : ''}` : 'Waiting for score'}</p>
      <p class="mobile-player-total">${last?.totals.get(player.id) ?? 0} pts · ${blitzCount(last?.blitzes.get(player.id) ?? 0)}</p></div>
      ${host || player.player_id === state.me.id ? `<form data-action="score" data-draft="${id}" data-game="${game.id}" data-round="${round.number}" data-player="${player.id}">
        <div class="cards">${field('Played','played','number',`required min="0" max="40" inputmode="numeric" value="${escape(draft?.played ?? score?.played)}"`)}
        ${field('Left','remaining','number',`required min="0" max="10" inputmode="numeric" aria-label="Cards left" value="${escape(remaining)}" ${remaining != null && remaining !== '' && Number(remaining) === 0 ? 'class="blitz-zero"' : ''}`)}</div>
        <button class="primary" aria-label="${score ? 'Update score' : 'Submit score'} for ${escape(player.display_name)}"><span class="score-full-label">${score ? 'Update score' : 'Submit score'}</span><span class="score-short-label">${score ? 'Update' : 'Submit'}</span></button><p class="score-error" role="alert"></p></form>` : ''}</article>`;
  }).join('');
  const started = round.number > 1 || round.scores.length > 0;
  const ready = round.scores.length === game.participants.length;
  return `<section class="active-game"><div class="round-header"><h2>Round ${round.number}</h2><p>${round.scores.length} of ${game.participants.length} scores submitted</p>
    <p class="mobile-round-summary">Target ${game.target}${game.blitz_penalty === 1 ? ' · −1 per card left' : ''}${last ? ` · ${leaderNames(last.leaders)} ${last.leaders.length > 1 ? 'tied' : 'leads'} at ${last.totals.get(last.leaders[0].id)}` : ''}</p>
    ${game.blitz_penalty ? `<p class="scoring-note desktop-scoring-note">−${game.blitz_penalty} per card left in the Blitz pile · 0-point minimum</p>` : ''}${gameTiming(game)}</div>
    ${started ? '' : gameReadiness('blitz',game)}
    ${standings(game, last)}
    ${ready ? '<p>Exactly one player must report zero cards left in their Blitz pile. Update the scores to finish the round.</p>' : ''}
    <div class="actions game-share">${shareGameButton('blitz',game.id)}</div>
    <div class="grid score-grid">${cards}</div>${rounds(game, results)}
    ${deckOptions(game,host)}
    ${host && round.number > 1 && !round.scores.length ? actionButton('Reopen previous round','reopen',`data-id="${game.id}"`) : ''}
    ${game.host_id === state.me.id ? `<details class="game-controls"><summary>End game</summary>
      <div class="game-end-options"><div>
        <h3>Finish early</h3><p>${results.length ? 'Record the standings from completed rounds as the final result.' : 'Complete at least one round to record a final result.'}</p>
        ${actionButton('Finish game early','finish',`data-id="${game.id}" ${results.length ? '' : 'disabled'}`)}
      </div><div>
        <h3>Cancel game</h3><p>Remove this game from play and exclude it from the leaderboard and Dutch Blitz history.</p>
        <form data-action="cancel" data-game="${game.id}">
          ${password('Host passphrase','current-password')}
          <button class="primary">Cancel game</button><span role="alert"></span>
        </form>
      </div></div>
    </details>` : ''}${started ? gameReadiness('blitz',game,true) : ''}</section>`;
}

function completedPlayerStats(games) {
  const byPlayer = new Map();
  for (const game of games) {
    const results = roundStandings(game);
    const final = results.at(-1);
    if (!final) continue;
    for (const player of game.participants) {
      if (!player.player_id) continue;
      const row = byPlayer.get(player.player_id) || {id:player.player_id,name:player.display_name,games:0,wins:0,points:0,blitzes:0,rounds:0,bestGame:-Infinity,bestRound:-Infinity,recent:[]};
      const points = final.totals.get(player.id);
      const blitzes = final.blitzes.get(player.id);
      const won = final.leaders.includes(player);
      row.games++;
      row.wins += Number(won);
      row.points += points;
      row.blitzes += blitzes;
      row.rounds += results.length;
      row.bestGame = Math.max(row.bestGame,points);
      for (const round of results) row.bestRound = Math.max(row.bestRound,round.points.get(player.id) ?? 0);
      if (row.recent.length < 5) row.recent.push({ended:game.ended_at,points,blitzes,won});
      byPlayer.set(player.player_id,row);
    }
  }
  return byPlayer;
}

function history(leaderboard) {
  const games = state.games.filter(game => game.status === 'completed');
  if (!games.length) return `<section><h2>${leaderboard ? 'Blitz leaderboard' : 'Dutch Blitz history'}</h2><p>No completed games yet.</p></section>`;
  if (!leaderboard) {
    const entries = games.map(game => {
      const results = roundStandings(game);
      const last = results.at(-1);
      const admin = state.me.admin || game.host_id === state.me.id;
      return `<article class="card history-game">${gameTiming(game)}
        ${standings(game,last,true)}${rounds(game,results)}
        ${resultAchievements(game.id)}
        ${last ? resultShareButton('blitz',game.id) : ''}
        ${admin ? `<div class="actions">
          ${!tableConflict('blitz',state.games,tableAccounts('blitz',game),game.id) && last ? actionButton('Reopen final round','reopen',`data-id="${game.id}"`) : ''}
          ${actionButton('Delete game','delete_game',`data-id="${game.id}"`)}
        </div>` : ''}</article>`;
    });
    return `<section><h2>Dutch Blitz history</h2><div class="history-list">${entries.join('')}</div></section>`;
  }
  const stats = completedPlayerStats(games);
  const rows = [...stats.values()].sort((a,b) => b.wins-a.wins || b.points-a.points || a.name.localeCompare(b.name)).slice(0,5);
  return `<section><h2>Blitz leaderboard</h2><p>Registered players in completed games</p>
    ${rows.length ? `<table><thead><tr><th>Player</th><th>Games</th><th>Wins</th><th>Win %</th><th>Points</th><th>Blitzes</th></tr></thead>
    <tbody>${rows.map(r => `<tr><td>${playerProfileLink(r.id,r.name)}</td><td>${r.games}</td><td>${r.wins}</td><td>${Math.round(100*r.wins/r.games)}%</td><td>${r.points}</td><td>${r.blitzes}</td></tr>`).join('')}</tbody></table>`
    : '<p>No registered players have completed a game.</p>'}</section>`;
}

async function loadProfilePhoto(file) {
  if (!file?.size || file.size > 15 * 1024 * 1024 ||
    !/^image\/(jpeg|png|webp|gif|avif|heic|heif)$/i.test(file.type)) {
    throw Error('Choose a supported image under 15 MB.');
  }
  const source = await new Promise((resolve,reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(reader.result);
    reader.onerror = () => reject(Error('Could not read that photo.'));
    reader.readAsDataURL(file);
  });
  return decodeProfilePhoto(source);
}

async function decodeProfilePhoto(source) {
  const image = new Image();
  image.src = source;
  try { await image.decode(); }
  catch { throw Error('Could not open that photo. Try a JPEG or PNG.'); }
  return image;
}

function drawProfilePhoto(canvas, edit, dx = 0, dy = 0) {
  const {image,zoom} = edit;
  const {naturalWidth,naturalHeight} = image;
  const size = Math.min(naturalWidth,naturalHeight) / zoom;
  const pixels = canvas.getBoundingClientRect().width || canvas.width;
  const left = Math.max(0,Math.min(naturalWidth-size,edit.x-size/2-dx*size/pixels));
  const top = Math.max(0,Math.min(naturalHeight-size,edit.y-size/2-dy*size/pixels));
  edit.x = left + size/2;
  edit.y = top + size/2;
  const width = canvas.width;
  const ctx = canvas.getContext('2d');
  ctx.fillStyle = '#fff';
  ctx.fillRect(0,0,width,width);
  ctx.drawImage(image,left,top,size,size,0,0,width,width);
}

function saveProfileCrop(form) {
  if (!photoEdits.get(form)?.image) throw Error('Choose a photo and wait for the preview.');
  const canvas = form.querySelector('canvas');
  for (const quality of [.8,.65,.5]) {
    const photo = canvas.toDataURL('image/jpeg',quality).split(',')[1];
    if (photo && photo.length <= 22000) return photo;
  }
  throw Error('Could not resize that photo. Try a smaller image.');
}

function profileStats(account) {
  const games = state.games.filter(game => game.status === 'completed')
    .sort((a,b) => new Date(b.ended_at) - new Date(a.ended_at));
  const stats = completedPlayerStats(games).get(account.id);
  if (!stats) return '<section class="panel"><h2>Blitz stats</h2><p>No completed games yet.</p></section>';
  const metrics = [
    ['Games',stats.games],['Wins',stats.wins],['Win rate',Math.round(100*stats.wins/stats.games)+'%'],
    ['Rounds',stats.rounds],['Total points',stats.points],['Blitzes',stats.blitzes],
    ['Average per game',(stats.points/stats.games).toFixed(1)],['Average per round',(stats.points/stats.rounds).toFixed(1)],
    ['Best game',stats.bestGame],['Best round',stats.bestRound],
  ];
  return `<section class="panel"><h2>Blitz stats</h2><dl class="player-stats">
    ${metrics.map(([label,value]) => `<div><dt>${label}</dt><dd>${value}</dd></div>`).join('')}
    </dl><h3>Recent games</h3><table class="recent-games">
    <thead><tr><th>Date</th><th>Result</th><th>Points</th><th>Blitzes</th></tr></thead>
    <tbody>${stats.recent.map(game => `<tr><td>${dateFormat.format(new Date(game.ended))}</td>
      <td>${game.won ? 'Win' : 'Loss'}</td><td>${game.points}</td><td>${game.blitzes}</td></tr>`).join('')}</tbody>
    </table></section>`;
}

function turnPushSettings() {
  if (typeof catioTurnPush === 'undefined') return '';
  return `<section class="panel" data-turn-push><h2>Game notifications</h2>
    <p data-push-status role="status">${catioTurnPush.supported ? 'Checking notification status…'
      : 'Unavailable here. On iPhone, open Catio Games from the Home Screen icon.'}</p>
    <div class="actions" data-push-controls></div></section>`;
}

let turnPushBusy = false;

function turnPushRequest(session) {
  return (verb,data) => {
    if (!session || token !== session) throw Error('Sign in again to manage notifications.');
    return rpc('turn_push_' + verb,data);
  };
}

async function refreshTurnPush(panel) {
  if (!panel || !catioTurnPush.supported || turnPushBusy) return;
  const status = panel.querySelector('[data-push-status]');
  const controls = panel.querySelector('[data-push-controls]');
  try {
    const {enabled,permission} = await catioTurnPush.status(turnPushRequest(token));
    if (!panel.isConnected || turnPushBusy) return;
    status.textContent = enabled ? 'On for this device and sign-in.'
      : permission === 'denied' ? 'Off. Notifications are blocked in your device settings.'
      : 'Off for this device and sign-in.';
    controls.innerHTML = enabled
      ? actionButton('Send test notification','turn_push_test') +
        actionButton('Disable game notifications','turn_push_disable')
      : permission === 'denied' ? '' : actionButton('Enable game notifications','turn_push_enable');
  } catch {
    if (!panel.isConnected || turnPushBusy) return;
    status.textContent = 'Could not check notification status.';
    controls.innerHTML = actionButton('Check again','turn_push_refresh');
  }
}

function profile() {
  const mine = !selectedProfile || selectedProfile === state.me.id;
  const account = mine ? state.me : state.players.find(player => player.id === selectedProfile && player.status === 'approved');
  const back = profileFrom ? actionButton('Back to '+profileFrom,'back_from_profile') : '';
  if (!account) return `<section class="panel"><p>This player profile is unavailable.</p>${back}</section>`;
  const heading = `<section class="panel"><h2>${accountAvatar(account.name,account.photo)}${escape(account.name)}</h2>
    <p>@${escape(account.username)}</p>${back}</section>`;
  const blitz = completedPlayerStats(state.games.filter(game => game.status === 'completed')).get(account.id);
  const stats = profileAwards(account.id) + farkleProfileStats(account.id,blitz) + profileStats(account) + flipProfile(account.id);
  if (!mine) return heading + stats;
  const others = state.players.filter(player => player.status === 'approved' && player.id !== account.id);
  const directory = others.length ? `<section class="panel"><h2>Players</h2><ul class="player-directory">
    ${others.map(player => `<li>${playerProfileLink(player.id,player.name,true)}</li>`).join('')}</ul></section>` : '';
  return heading + stats + directory + turnPushSettings() + editProfile();
}

function editProfile() {
  const photo = state.me.photo && /^\/9j\/[A-Za-z0-9+/]+={0,2}$/.test(state.me.photo);
  return `<section class="panel"><h2>Edit profile</h2>
    <div class="profile-photo">
      ${photo ? `<img src="data:image/jpeg;base64,${escape(state.me.photo)}" alt="Your profile photo" width="88" height="88">` : ''}
      <form data-action="photo"><p class="scoring-note">Signed-in players can see your photo in game results.</p><label>Profile photo<input name="file" type="file" accept="image/jpeg,image/png,image/webp,image/gif,image/avif,image/heic,image/heif"></label>
        <div class="photo-crop" hidden>
          <canvas width="128" height="128" tabindex="0" role="img" aria-label="Profile photo crop preview" aria-describedby="photo-position-help"></canvas>
          <p id="photo-position-help" class="scoring-note">Drag the photo or use the arrow keys to position it.</p>
          <label>Zoom <input type="range" name="zoom" min="1" max="3" step="0.05" value="1"></label>
        </div>
        <div class="actions"><button disabled>Save photo</button>${photo ? actionButton('Edit current photo','edit_photo') + actionButton('Remove photo','photo') : ''}</div><span role="alert"></span>
      </form>
    </div>
    <form data-action="profile">
    ${contact(state.me)}<button>Save profile</button></form></section>
    <section class="panel"><h2>Change passphrase</h2><form data-action="password">
    ${password('Current passphrase','current-password','old')}${password('New passphrase','new-password')}<button>Change passphrase</button></form></section>`;
}

function accounts() {
  const users = state.players;
  return `<section><h2>Player accounts</h2><div class="actions">${actionButton('Create invitation code','issue_invite')}</div>${users.length ? '' : '<p>No player accounts to manage.</p>'}
    <div class="grid">${users.map(p => `<article class="card"><h3>${playerProfileLink(p.id,p.name,true)}</h3><p>@${escape(p.username)} · ${p.admin ? 'Site administrator' : escape(p.status)}</p>
    ${p.admin ? '' : `<div class="actions">${p.status !== 'approved' ? actionButton('Approve','approve',`data-id="${p.id}" data-status="approved"`) : ''}
    ${p.status !== 'disabled' ? actionButton('Disable','approve',`data-id="${p.id}" data-status="disabled"`) : ''}
    ${p.status === 'approved' ? actionButton('Create recovery code','issue_code',`data-id="${p.id}"`) : ''}</div>`}</article>`).join('')}</div></section>`;
}

function leaderboard() {
  return history(true) + farkleLeaderboard() + flipLeaderboard();
}

function render() {
  content.dataset.editing = 'false';
  if (!state) {
    if (!token) auth();
    else {
      nav.innerHTML = actionButton('Sign out','logout');
      content.innerHTML = '<section><p>Connecting to the game room…</p></section>';
    }
    return;
  }
  displayed = JSON.stringify(state);
  const pages = ['Tables','Play','Farkle','Flip7','Leaderboard','Profile'];
  if (state.me.admin) pages.push('Accounts');
  const sections = {History:'Play', FarkleHistory:'Farkle', FarkleStats:'Farkle',Flip7History:'Flip7',Flip7Online:'Flip7',Flip7OnlineHistory:'Flip7'};
  const section = sections[page] || page;
  nav.innerHTML = pages.map(label => actionButton(label === 'Play' ? 'Blitz' : label === 'Flip7' ? 'Flip 7' : label,'page',`data-page="${label}" aria-current="${section === label}"`)).join('') + actionButton('Sign out','logout');
  const gamePages = {
    Play: [['Play','Blitz play'], ['History','Blitz history']],
    Flip7: [['Flip7','Manual Play'],['Flip7History','Manual History'],['Flip7Online','Online Play'],['Flip7OnlineHistory','Online History']],
    Farkle: [['Farkle','Farkle play'], ['FarkleHistory','Farkle history'], ['FarkleStats','Game stats']]
  };
  const gameNav = gamePages[section]
    ? `<div class="actions farkle-nav">${gamePages[section].map(([target,label]) => actionButton(label,'page',`data-page="${target}" aria-current="${page === target}"`)).join('')}</div>` : '';
  const expanded = new Set(Array.from(content.querySelectorAll('details[data-disclosure][open]'), detail => detail.dataset.disclosure));
  content.innerHTML = gameNav + ({Tables:tablesLobby,Flip7:flipPlay,Flip7Online:onlinePlay,Flip7OnlineHistory:onlineHistory,Flip7History:flipHistory,Play:play,Farkle:farklePlay,FarkleHistory:farkleHistory,FarkleStats:farkleGameStats,Leaderboard:leaderboard,History:() => history(false),Profile:profile,Accounts:accounts})[page]();
  for (const detail of content.querySelectorAll('details[data-disclosure]')) {
    if (expanded.has(detail.dataset.disclosure) && (!detail.dataset.disclosure.startsWith('flip-entry-') || detail.querySelector('.flip-save-status')?.textContent === 'Awaiting score' || detail.querySelector('.flip-save-status')?.textContent === 'Reopened — confirm score')) detail.open = true;
  }
  void refreshTurnPush(content.querySelector('[data-turn-push]'));
  void refreshReadiness();
  const setup = content.querySelector('form[data-action=start],form[data-action=farkle_start]');
  if (setup && rematches.has(setup.dataset.action)) fillRematchForm(setup,rematches.get(setup.dataset.action));
}

async function mutate(action, data, form) {
  if (busy) return;
  busy = true;
  const button = form?.querySelector(action === 'flip7_score' ? '[type=submit]' : 'button');
  const flipLabel = action === 'flip7_score' ? button?.textContent : null;
  if (flipLabel) button.textContent = 'Saving…';
  if (button) button.disabled = true;
  notice('');
  const formError = form?.querySelector('[role=alert]');
  if (formError) formError.textContent = '';
  try {
    if (pendingRead) await pendingRead.catch(() => {});
    if (action === 'photo') data = {photo:form ? saveProfileCrop(form) : null};
    let result;
    if (action === 'flip7_score') {
      result = await rpc(action,data);
    } else result = await rpc(action,data);
    rematches.delete(action);
    if (form === passphraseForm) passphraseDialog.close();
    if (action === 'login') {
      token = result.token;
      sessionStorage.setItem(storageKey,token);
      const couldRemember = !data.remember_device || deviceSession?.save(token,result.remembered_until);
      page = location.hostname === 'blitz.catioresort.com' ? 'Play' : 'Tables';
      await sync(true);
      void onlineRefresh(true);
      if (token && !couldRemember) notice('Signed in for this session. The device could not be remembered.');
    } else if (action === 'password' || action === 'logout') {
      clearSession();
      if (action === 'password') notice('Passphrase changed. Sign in again.');
    } else if (action === 'register' || action === 'recover') {
      authPage = 'login';
      render();
      notice(action === 'register' ? 'Account created. You can sign in now.' : 'Passphrase reset. You can now sign in.');
    } else if (action === 'issue_invite') {
      notice(`Share this invitation code privately. Multiple players can use it for 4 hours. ${result.code}`);
    } else if (action === 'issue_code') {
      notice(`Share this one-time code privately with the player. It expires in 24 hours. ${result.code}`);
    } else {
      if (form?.dataset.draft) drafts.delete(form.dataset.draft);
      if (['start','farkle_start'].includes(action)) openTable(action==='start'?'blitz':'farkle',result.game_id);
      if (action === 'reopen') openTable('blitz',data.game);
      await sync(true);
      if (byId('sync').textContent === 'Synced') {
        const message = {photo:data.photo ? 'Profile photo saved.' : 'Profile photo removed.',deck:'Deck marker saved.',finish:'Game finished.',cancel:'Game cancelled.',delete_game:'Game deleted from History and the leaderboard.',farkle_delete:'Game deleted from History and the leaderboard.'}[action];
        notice(message ?? (result.round_finalized ? 'Score saved. Round complete.' : 'Saved.'));
      }
    }
  } catch (error) {
    if (action.startsWith('farkle_') && error.message === 'The game changed. Refresh and try again') {
      if (form?.dataset.draft) drafts.delete(form.dataset.draft);
      if (form === passphraseForm && passphraseDialog.open) passphraseDialog.close();
      await sync(true);
      if (byId('sync').textContent === 'Synced') notice('The game changed. The latest turn is now shown.');
      return;
    }
    if (error.message === 'Sign in required') clearSession();
    if (formError?.isConnected && (form !== passphraseForm || passphraseDialog.open)) {
      formError.textContent = error.message;
      if (action === 'cancel' || form === passphraseForm) {
        form.elements.password.value = '';
        form.elements.password.focus();
      }
    } else notice(error.message);
  } finally {
    if (button) {button.disabled = false; if (flipLabel) button.textContent = flipLabel;}
    busy = false;
  }
}

document.addEventListener('click', async event => {
  const button = event.target.closest('button[type=button][data-action]');
  if (!button || busy) return;
  const { action,id,status,version } = button.dataset;
  if (action === 'share_game') {
    shareGame(button.dataset.gameType,id);
    return;
  }
  if (action === 'share_results') {
    openShareResults(button.dataset.gameType,id);
    return;
  }
  if (action === 'rematch') {
    const blitz = button.dataset.gameType === 'blitz';
    const games = blitz ? state.games : state.farkle_games;
    const game = games.find(item => item.id === id && item.status === 'completed');
    if (!game || tableConflict(blitz?'blitz':'farkle',games,[state.me.id,...tableAccounts(blitz?'blitz':'farkle',game)])) return;
    tableAddress();
    rematches.set(blitz ? 'start' : 'farkle_start',game);
    sessionStorage.setItem(blitz ? viewedGameKey : farkleViewedKey,'new');
    page = blitz ? 'Play' : 'Farkle';
    render();
    return;
  }
  if (action === 'dismiss_flip7_result') {
    sessionStorage.removeItem('catio-flip7-viewed-game');
    notice('');
    render();
    window.scrollTo(0,0);
    return;
  }
  if (action === 'dismiss_farkle') {
    sessionStorage.removeItem(farkleViewedKey);
    page = 'Tables';
    render();
    return;
  }
  if (action === 'farkle_add_points' || action === 'farkle_clear_points') {
    const field = button.closest('form').elements.points;
    if (action === 'farkle_clear_points') field.value = '';
    else {
      const next = (field.valueAsNumber || 0) + Number(button.dataset.points);
      if (next > Number(field.max)) return;
      field.value = next;
    }
    field.dispatchEvent(new Event('input',{bubbles:true}));
    return;
  }
  if (action === 'farkle_preset') {
    const form = button.closest('form');
    const field = form.elements.points;
    const hot = form.elements.hot;
    field.value = button.dataset.points;
    if (hot) {
      const wasChecked = hot.checked;
      hot.checked = button.dataset.hot === 'true';
      if (hot.checked && !wasChecked) hot.dispatchEvent(new Event('input',{bubbles:true}));
    }
    field.dispatchEvent(new Event('input',{bubbles:true}));
    // Keep the numeric keyboard closed when using a scoring preset.
    return;
  }
  if (action === 'farkle_finish' && !confirm('Finish this game using the banked scores? Unbanked points will be discarded.')) return;
  if (action === 'farkle_undo' && !confirm('Undo the last action in this Farkle game?')) return;
  if (action === 'game_presence_ready' || action === 'game_presence_announce') {
    if (readinessPending) return;
    button.disabled = true;
    try {
      await refreshReadiness(action.slice('game_presence_'.length),button.dataset.ready === 'true');
    } finally {
      button.disabled = false;
    }
    return;
  }
  if (action.startsWith('turn_push_')) {
    if (turnPushBusy) return;
    const panel = button.closest('[data-turn-push]');
    if (action === 'turn_push_refresh') {
      await refreshTurnPush(panel);
      return;
    }
    const request = turnPushRequest(token);
    turnPushBusy = true;
    for (const control of panel.querySelectorAll('button')) control.disabled = true;
    try {
      if (action === 'turn_push_test') {
        await catioTurnPush.test(request);
        notice('Test queued. Put Catio Games in the background and watch for the alert.');
      } else {
        await catioTurnPush.change(action === 'turn_push_enable',request);
      }
    } catch (error) {
      notice(error.message);
    } finally {
      turnPushBusy = false;
      await refreshTurnPush(content.querySelector('[data-turn-push]'));
    }
    return;
  }
  if (action === 'view_profile') {
    if (!state.players.some(player => player.id === id && player.status === 'approved')) return;
    profileFrom = page;
    selectedProfile = id;
    page = 'Profile';
    notice('');
    render();
    window.scrollTo(0,0);
    return;
  }
  if (action === 'back_from_profile') {
    page = profileFrom;
    selectedProfile = undefined;
    profileFrom = undefined;
    render();
    window.scrollTo(0,0);
    return;
  }
  if (action === 'edit_photo') {
    const form = button.closest('form');
    const source = state.me.photo;
    if (form && source) {
      form.elements.file.value = '';
      openPhotoEditor(form,() => decodeProfilePhoto('data:image/jpeg;base64,' + source));
    }
    return;
  }
  if (action === 'dismiss_result') {
    sessionStorage.removeItem(viewedGameKey);
    page = 'Tables';
    notice('');
    render();
    return;
  }
  if (action === 'new_table') {
    const blitz=button.dataset.page==='Play';
    const type=blitz?'blitz':'farkle', games=blitz?state.games:state.farkle_games;
    const own=preferredTable(type,games,state.me.id);
    if(own) {openTable(type,own.id);notice('Finish your current '+(blitz?'Dutch Blitz':'Farkle')+' table before starting another.');}
    else {tableAddress();sessionStorage.setItem(blitz?viewedGameKey:farkleViewedKey,'new');page=button.dataset.page;notice('');}
    render();return;
  }
  if (action === 'auth' || action === 'page') {
    if (action === 'page') tableAddress();
    if (action === 'auth') authPage = button.dataset.page;
    else {
      page = button.dataset.page;
      if(['Tables','Flip7Online','Flip7OnlineHistory'].includes(page)){onlineSelected=null;onlineClearAnnouncements();void onlineRefresh(true);}
      selectedProfile = undefined;
      profileFrom = undefined;
    }
    notice('');
    render();
    return;
  }
  if (action === 'reopen' && !confirm('Reopen this round for score corrections?')) return;
  if (action === 'finish' && !confirm('Finish now using completed rounds? Any scores in the current round will be discarded.')) return;
  const data = {id,status,game:button.dataset.game||id,version};
  if(action==='flip7_finish'&&!confirm('Finish using the closed rounds?'))return;
  if(action==='flip7_reopen'&&!confirm('Reopen the last round?'))return;
  if (Object.hasOwn(protectedActions,action)) {
    pendingConfirmation = {action,data};
    byId('confirm-passphrase-action').textContent = protectedActions[action] + '.';
    passphraseForm.reset();
    passphraseForm.querySelector('[role=alert]').textContent = '';
    passphraseDialog.showModal();
    return;
  }
  mutate(action,data);
});
async function openPhotoEditor(form, load) {
  content.dataset.editing = 'true';

  const edit = {zoom:1};
  photoEdits.set(form,edit);
  const error = form.querySelector('[role=alert]');
  const save = form.querySelector('button[type=submit], button:not([type])');
  const crop = form.querySelector('.photo-crop');
  const zoom = form.elements.zoom;
  crop.hidden = true;
  save.disabled = true;
  error.textContent = '';
  zoom.value = '1';
  if (!load) return;

  try {
    edit.image = await load();
    if (!form.isConnected || photoEdits.get(form) !== edit) return;
    edit.x = edit.image.naturalWidth/2;
    edit.y = edit.image.naturalHeight/2;
    crop.hidden = false;
    drawProfilePhoto(crop.querySelector('canvas'),edit);
    save.disabled = false;
  } catch (problem) {
    if (photoEdits.get(form) === edit) error.textContent = problem.message;
  }
}

passphraseForm.addEventListener('submit', event => {
  event.preventDefault();
  if (busy || !pendingConfirmation) return;
  const {action,data} = pendingConfirmation;
  const password = passphraseForm.elements.password.value;
  passphraseForm.elements.password.value = '';
  mutate(action,{...data,password},passphraseForm);
});
byId('cancel-passphrase').addEventListener('click',() => {
  if (!busy) passphraseDialog.close();
});
passphraseDialog.addEventListener('cancel',event => {
  if (busy) event.preventDefault();
});
passphraseDialog.addEventListener('close',() => {
  if (passphraseDialog.open) return;
  pendingConfirmation = undefined;
  passphraseForm.reset();
});

content.addEventListener('change', event => {
  const input = event.target;
  const virtual = input.closest('form[data-action="farkle_virtual_turn"]');
  if (virtual && input.name === 'kept') {
    updateVirtualSelection(virtual,input);
    return;
  }
  const form = input.closest('form[data-action="photo"]');
  if (!form || input.name !== 'file') return;
  const file = input.files[0];
  openPhotoEditor(form,file ? () => loadProfilePhoto(file) : null);
});

content.addEventListener('input', event => {
  const form = event.target.closest('form');
  if (!form) return;
  if (!form.dataset.draft) content.dataset.editing = 'true';
  if (form.dataset.action === 'photo' && event.target.name === 'zoom') {
    const edit = photoEdits.get(form);
    if (edit?.image) {
      edit.zoom = event.target.valueAsNumber;
      drawProfilePhoto(form.querySelector('canvas'),edit);
    }
  }
  if (form.dataset.action === 'farkle_virtual_turn') return;
  if (form.dataset.action === 'farkle_turn' && event.target.name === 'hot' && event.target.checked) {
    celebrateHotDice('All six dice are available on the next roll.');
  }
  if (form.dataset.draft) {
    drafts.set(form.dataset.draft,Object.fromEntries(new FormData(form)));
    if (event.target.name === 'remaining') {
      event.target.classList.toggle('blitz-zero',event.target.valueAsNumber === 0);
    }
  }
});
content.addEventListener('pointerdown', event => {
  const canvas = event.target.closest('.photo-crop canvas');
  if (!canvas || !event.isPrimary || event.button !== 0) return;
  const edit = photoEdits.get(canvas.closest('form'));
  if (!edit?.image) return;
  edit.drag = {id:event.pointerId,x:event.clientX,y:event.clientY};
  canvas.setPointerCapture(event.pointerId);
});

content.addEventListener('pointermove', event => {
  const canvas = event.target.closest('.photo-crop canvas');
  if (!canvas) return;
  const edit = photoEdits.get(canvas.closest('form'));
  if (!edit?.drag || edit.drag.id !== event.pointerId) return;
  drawProfilePhoto(canvas,edit,event.clientX-edit.drag.x,event.clientY-edit.drag.y);
  edit.drag.x = event.clientX;
  edit.drag.y = event.clientY;
});

content.addEventListener('lostpointercapture', event => {
  const canvas = event.target.closest('.photo-crop canvas');
  const edit = canvas && photoEdits.get(canvas.closest('form'));
  if (edit?.drag?.id === event.pointerId) delete edit.drag;
});

content.addEventListener('keydown', event => {
  const canvas = event.target.closest('.photo-crop canvas');
  const offset = {ArrowLeft:[-6,0],ArrowRight:[6,0],ArrowUp:[0,-6],ArrowDown:[0,6]}[event.key];
  if (!canvas || !offset) return;
  const edit = photoEdits.get(canvas.closest('form'));
  if (!edit?.image) return;
  event.preventDefault();
  drawProfilePhoto(canvas,edit,...offset);
});

content.addEventListener('submit', event => {
  event.preventDefault();
  const form = event.target;
  let action = form.dataset.action;
  const values = new FormData(form);
  const data = Object.fromEntries(values);
  if(action==='online_create'){onlineCommand('create',{players:values.getAll('players'),target:Number(data.target),test_game:values.has('test_game'),risk_assessment:values.has('risk_assessment'),bot_count:Number(data.bot_count||0),bot_style:data.bot_style||'mixed'});return;}
  if(action==='flip7_score'){mutate(action,flipFormData(form),form);return;}
  if(action==='flip7_start'){mutate(action,{players:[...[...new Set([state.me.id,...values.getAll('players')])].map(id=>({id})),...String(data.guests||'').split(',').map(name=>name.trim()).filter(Boolean).map(name=>({name}))]},form);return;}
  if (action === 'login' && deviceSession && values.has('remember_device')) data.remember_device = true;
  if (action === 'farkle_start') {
    data.seat0=state.me.id;
    data.players = Array.from({length:8},(_,index) => data['seat'+index] === 'guest'
      ? {name:data['guest'+index]} : {id:data['seat'+index]}).filter(player => player.id || player.name !== undefined && player.name !== null);
    for (const key of Object.keys(data)) if (key.startsWith('seat') || key.startsWith('guest')) delete data[key];
  }
  if (action === 'farkle_virtual_turn') {
    action = event.submitter?.value || '';
    if (!['farkle_virtual_roll','farkle_virtual_continue','farkle_virtual_bank','farkle_virtual_bust'].includes(action)) return;
    Object.assign(data,{game:form.dataset.game,version:form.dataset.version,kept:drafts.get(form.dataset.draft) ?? []});
  }
  if (action === 'farkle_turn') {
    action = event.submitter?.value || 'farkle_roll';
    data.game = form.dataset.game;
    data.version = form.dataset.version;
    data.hot = values.has('hot');
  }
  if (action === 'start') {
    data.players = [...new Set([state.me.id,...values.getAll('players')])].map(id => ({id}));
    data.players.push(...data.guests.split(',').map(name => name.trim()).filter(Boolean).map(name => ({name})));
    delete data.guests;
    data.deck_packs = values.getAll('deck_packs');
    const source = rematches.get('start');
    if (source) {
      const decks = gameDecks({deck_packs:data.deck_packs});
      for (const player of data.players) {
        const previous = source.participants.find(p => player.id ? p.player_id === player.id :
          !p.player_id && p.display_name === player.name);
        if (previous && decks.includes(previous.deck_color+'-'+previous.deck_symbol)) {
          player.color = previous.deck_color;
          player.symbol = previous.deck_symbol;
        }
      }
    }
  }
  if (action === 'score') {
    const {game,round,player} = form.dataset;
    Object.assign(data,{game,round,player});
  }
  if (action === 'cancel' || action === 'deck') data.game = form.dataset.game;
  if (action === 'deck') {
    data.player = form.dataset.player;
    [data.color,data.symbol] = (data.deck ?? '').split('-');
    delete data.deck;
  }
  mutate(action,data,form);
});
render();
sync(true);
setInterval(() => sync(),3000);
setInterval(() => refreshReadiness(),12000);
document.addEventListener('visibilitychange',() => { sync(); refreshReadiness(); });
window.addEventListener('online',() => sync());
window.addEventListener('storage',event => {
  if (deviceSession?.changed(event,token)) clearSession();
});

