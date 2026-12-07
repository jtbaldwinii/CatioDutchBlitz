'use strict';

const farkleViewedKey = 'catio-farkle-viewed-game';
const specialRolls = [
  ['Four of a kind',1000],['Five of a kind',2000],['Six of a kind',3000],
  ['Straight, 1–6',1500],['Three pairs',1500],['Four of a kind plus a pair',1500],['Two triplets',2500],
];
let hotDiceTimeout;

function celebrateHotDice(message) {
  const region = document.getElementById('hot-dice-announcement');
  region.innerHTML = `<div class="hot-dice-burst">
    <span class="hot-dice-spark" aria-hidden="true">✦</span>
    <div><strong>Hot Dice!</strong><span>${escape(message)}</span></div>
    <span class="hot-dice-spark" aria-hidden="true">✦</span>
  </div>`;
  clearTimeout(hotDiceTimeout);
  hotDiceTimeout = setTimeout(() => region.replaceChildren(),1900);
}

function announceSavedHotDice(previousGames, games) {
  const game = games.find(item => item.id === sessionStorage.getItem(farkleViewedKey));
  if (!game) return;
  const previous = previousGames?.find(item => item.id === game.id);
  if (!previous || previous.status !== 'active' || game.version <= previous.version) return;
  const before = previous.board;
  const {turns,rolls,current,players} = game.board;
  if (turns.length < before.turns.length) return;
  const newTurns = turns.slice(before.turns.length);
  const newRolls = newTurns.length ? rolls : rolls.slice(before.rolls.length);
  if (newRolls.some(roll => roll.hot)) {
    celebrateHotDice(`${players[current].name} unlocked all six dice.`);
    return;
  }
  for (let index = newTurns.length-1; index >= 0; index--) {
    const turn = newTurns[index];
    if (turn.rolls.slice(index === 0 ? before.rolls.length : 0).some(roll => roll.hot)) {
      celebrateHotDice(`${players[turn.player].name} cleared all six dice.`);
      return;
    }
  }
}

function trackFarkle(games, me) {
  // Explicit selections (including unavailable tables and setup) survive polling.
  if (sessionStorage.getItem(farkleViewedKey)) return;
  const active = me && preferredTable('farkle',games,me.id);
  if (active) sessionStorage.setItem(farkleViewedKey,active.id);
}

function farkleEndgameLabel(board) {
  return board.endgame_rule === 'extended' ? 'Extended Overtime' : 'Standard Final Round';
}

function farkleNewGame() {
  const choices = state.players.filter(player => player.status === 'approved');
  const options = choices.filter(player=>player.id!==state.me.id).map(player => `<option value="${escape(player.id)}" ${tableConflict('farkle',state.farkle_games,[player.id])?'disabled':''}>${escape(player.name)} (@${escape(player.username)})${tableConflict('farkle',state.farkle_games,[player.id])?' · At another Farkle table':''}</option>`).join('');
  return `<section><h2>New Farkle game</h2><form data-action="farkle_start">
    <label>Dice type<select name="mode"><option value="physical">Physical dice</option><option value="virtual" selected>Virtual dice</option></select></label>
    <label>Endgame rule<select name="endgame_rule" aria-describedby="farkle-endgame-help">
      <option value="standard">Standard Final Round</option>
      <option value="extended">Extended Overtime</option>
    </select></label>
    <p id="farkle-endgame-help" class="scoring-note">At 10,000 points, everyone else gets a final turn. In Extended Overtime, a new sole leader gives everyone else another turn.</p>
    <fieldset class="farkle-roster"><legend>Players in turn order</legend>
      ${Array.from({length:8},(_,index) => `<div class="farkle-seat">
        ${index===0 ? `<label class="check"><input type="checkbox" checked disabled> ${escape(state.me.name)} <span class="muted">(Host · you · Seat 1)</span></label><input type="hidden" name="seat0" value="${escape(state.me.id)}">` : `<label>Seat ${index+1}<select name="seat${index}"><option value="">Empty</option>${options}<option value="guest">Guest</option></select></label>`}
        ${index===0?"":`<label class="farkle-guest">Guest name<input name="guest${index}" maxlength="40"></label>`}
      </div>`).join('')}
    </fieldset>
    <p>Bank 500 points to get on the board.</p>
    <button class="primary">Start Farkle</button><p role="alert"></p>
  </form></section>`;
}

function farkleCounts(game, pos) {
  const turns = game.board.turns.filter(turn => turn.player === pos);
  return {
    turns:turns.length,
    farkles:turns.filter(turn => turn.farkle).length,
    forfeited:turns.reduce((sum,turn) => sum+turn.forfeited,0),
    hot:turns.reduce((sum,turn) => sum+turn.rolls.filter(roll => roll.hot).length,0),
    hotLoss:turns.reduce((sum,turn) => sum+(turn.rolls.some(roll => roll.hot) ? turn.forfeited : 0),0),
    bestBank:Math.max(0,...turns.map(turn => turn.banked)),
    biggestLoss:Math.max(0,...turns.map(turn => turn.forfeited)),
  };
}

function farkleWon(game, position) {
  return game.board.winners?.includes(position) ?? game.board.winner === position;
}

function farkleStandings(game) {
  const players = [...game.board.players].sort((a,b) => b.score-a.score);
  const completed = game.status === 'completed';
  return `<div class="standings"><h3>${completed ? 'Final standings' : 'Banked scores'}</h3>
    <ul class="standings-grid">${players.map(player => {
      const leading = completed ? farkleWon(game,player.pos) : player.score>0 && player.score===players[0].score;
      const counts = completed ? farkleCounts(game,player.pos) : null;
      return `<li class="standing${leading ? ' leading' : ''}">
        <div class="standing-name">${playerProfileLink(player.account_id,player.name,completed)}
        ${completed && leading ? '<span class="lead-label">Winner</span>' : ''}</div>
        <strong class="standing-total">${player.score.toLocaleString()}</strong>
        ${completed ? `<span class="round-delta">${counts.hot} hot dice · ${counts.forfeited.toLocaleString()} forfeited</span>`
          : `<span class="round-delta">${player.score < players[0].score ? `${(players[0].score-player.score).toLocaleString()} behind` : leading ? 'Leader' : ''}${!player.opened ? `${player.score < players[0].score || leading ? ' · ' : ''}Needs 500 to start` : ''}</span>`}
      </li>`;
    }).join('')}</ul></div>`;
}

function farkleTurnHistory(game) {
  if (!game.board.turns.length) return '';
  return `<details class="history-log" data-disclosure="turns-${escape(game.id)}"><summary>Turn and roll history <small>${game.board.turns.length}</small></summary>
    ${[...game.board.turns].reverse().map((turn, index) => `<details class="turn-record ${turn.farkle ? 'bust' : 'bank'}" data-disclosure="turn-${escape(game.id)}-${game.board.turns.length-index}"><summary><strong>Turn ${game.board.turns.length-index} · ${escape(game.board.players[turn.player].name)}</strong> <span>${turn.farkle ? `Farkle${turn.rolls.some(roll => roll.hot) ? ' after hot dice' : ''} · ${turn.forfeited.toLocaleString()} forfeited · 0 banked`
        : `${turn.banked.toLocaleString()} banked`}</span></summary>
      <ol>${turn.rolls.map(roll => `<li>${roll.farkle ? 'Farkle' : roll.points.toLocaleString()+(roll.hot ? ' · Hot dice' : '')}${roll.faces ? ` · Rolled ${roll.faces.join(', ')}${roll.kept ? ` · Kept ${roll.kept.map(index => roll.faces[index]).join(', ')}` : ''}` : ''}</li>`).join('')}</ol>
    </details>`).join('')}</details>`;
}

function farkleHighlights(game) {
  const records = [
    {label:'Biggest bank',value:0,names:[]},
    {label:'Costliest Farkle',value:0,names:[]},
    {label:'Longest Hot Dice streak',value:0,names:[]},
  ];
  for (const turn of game.board.turns) {
    let streak = 0, longest = 0;
    for (const roll of turn.rolls) {
      streak = roll.hot ? streak+1 : 0;
      longest = Math.max(longest,streak);
    }
    const name = game.board.players[turn.player].name;
    [turn.banked,turn.forfeited,longest].forEach((value,index) => {
      const record = records[index];
      if (!value || value < record.value) return;
      if (value > record.value) record.names = [];
      record.value = value;
      if (!record.names.includes(name)) record.names.push(name);
    });
  }
  return records.filter(record => record.value).map(record => ({
    label:record.label, text:record.names.join(' & ')+' · '+record.value.toLocaleString()+
      (record === records[2] ? (record.value === 1 ? ' roll' : ' rolls') : ' points')
  }));
}

function farkleResult(game, current = false) {
  const host = game.host_id === state.me.id || state.me.admin;
  const winners = game.board.players.filter(player => farkleWon(game,player.pos));
  const result = winners.length > 1 ? `${winners.map(player => escape(player.name)).join(' &amp; ')} tie for the win`
    : `${escape(winners[0]?.name ?? 'Player')} wins Farkle`;
  const highlights = farkleHighlights(game);
  return `<section class="history-game"><img class="farkle-heading" src="farkle-heading.jpg" alt="Catio Resort Farkle"><h2>${result}</h2>
    <p class="muted">${farkleEndgameLabel(game.board)}${game.board.finished_early ? ' · Finished early' : ''}</p>
    ${gameTiming(game)}${farkleStandings(game)}
    ${highlights.map(h => `<p><strong>${h.label}</strong> · ${escape(h.text)}</p>`).join('')}
    ${resultAchievements(game.id)}
    ${farkleTurnHistory(game)}
    <div class="actions">${resultShareButton('farkle',game.id)}
      ${current ? playAgainButton('farkle',game) : ''} ${current ? actionButton('Done','dismiss_farkle') : ''}
      ${host && !current ? farkleControl('Delete game','farkle_delete',game) : ''}
      ${host && game.can_undo && !tableConflict('farkle',state.farkle_games,tableAccounts('farkle',game),game.id) ? farkleControl('Undo final action','farkle_undo',game) : ''}
    </div></section>`;
}

function farkleControl(label, action, game) {
  return actionButton(label,action,`data-id="${escape(game.id)}" data-version="${game.version}"`);
}

const diePips = [[],[4],[0,8],[0,4,8],[0,2,6,8],[0,2,4,6,8],[0,2,3,5,6,8]];
let lastVirtualRoll;
let savedDicePreview;

function previewWatchedSave(game) {
  const previous = lastVirtualRoll;
  if (savedDicePreview && savedDicePreview.game.id === game?.id) return savedDicePreview;
  if (!previous || !game || previous.id !== game.id || previous.version >= game.version ||
      busy || !content.querySelector('.virtual-board') || content.querySelector('.virtual-save-preview')) return;
  const before = previous.board;
  if (before.players[before.current].account_id === state.me.id ||
      game.board.turns.length < before.turns.length) return;
  const finishedTurn = game.board.turns[before.turns.length];
  const rolls = finishedTurn?.rolls ?? game.board.rolls;
  const roll = rolls[before.rolls.length];
  if (!roll?.kept?.length) return;

  savedDicePreview = {game:previous,roll};
  setTimeout(() => {
    savedDicePreview = undefined;
    if (page === 'Farkle' && content.querySelector('.virtual-save-preview')) render();
  },1000);
  return savedDicePreview;
}

function virtualDie(face, kind = '', animate = false) {
  const pips = diePips[face];
  return `<span class="virtual-die" data-face="${face}" ${kind === 'selectable'
    ? 'aria-hidden="true"' : `role="img" aria-label="${kind === 'held' ? 'Kept die,' : 'Rolled'} ${face}"`}>
    ${Array.from({length:9},(_,index) => `<span class="${pips.includes(index) ? 'die-pip' : 'die-space'}" aria-hidden="true"></span>`).join('')}
    ${animate ? '<span class="die-reel" aria-hidden="true"><span>⚁<br>⚅<br>⚃<br>⚀<br>⚄<br>⚂</span></span>' : ''}</span>`;
}

function virtualDicePoints(dice) {
  if (!dice.length) return null;
  const counts = Array(6).fill(0);
  for (const die of dice) counts[die-1]++;
  let special = 0;
  if (dice.length === 6) {
    if (counts.filter(count => count === 3).length === 2) special = 2500;
    else if (counts.every(count => count === 1) || counts.filter(count => count === 2).length === 3 ||
      (counts.includes(4) && counts.includes(2))) special = 1500;
  }
  let total = 0;
  for (const [index,count] of counts.entries()) {
    if (!count) continue;
    const face = index+1;
    const single = face === 1 ? 100 : face === 5 ? 50 : 0;
    if (!single && count < 3) return special || null;
    const group = [0,0,0,face === 1 ? 3*single : face*100,1000,2000,3000];
    total += count < 3 ? count*single : group[count];
  }
  return Math.max(total,special);
}

function savedVirtualDice(rolls) {
  const saved = [];
  for (const roll of rolls) {
    if (roll.hot) saved.length = 0;
    else if (roll.faces && roll.kept) {
      saved.push(...roll.kept.map(index => roll.faces[index]));
    }
  }
  return saved;
}

function virtualSelectionSummary(points, subtotal, selectedCount, diceCount, minBank) {
  if (!points) return selectedCount ? 'Every selected die must score' : 'Select scoring dice';
  const total = subtotal+points;
  const remaining = minBank-total;
  return `${points.toLocaleString()} Selected, ${total.toLocaleString()} Total${selectedCount===diceCount ? ' · Hot dice' : ''}${remaining > 0 ? ` · ${remaining.toLocaleString()} more to bank` : ''}`;
}

function virtualDiceEntry(game, canScore, subtotal, preview) {
  const {dice,players,current,rolls,turns} = game.board;
  const previous = lastVirtualRoll;
  let animate = false;
  if (!preview && dice && previous?.id === game.id && game.version > previous.version) {
    const before = previous.board;
    const advancedTurn = turns.length > before.turns.length;
    const advancedRoll = turns.length === before.turns.length &&
      (rolls.length > before.rolls.length || (rolls.length === before.rolls.length && !before.dice));
    animate = advancedTurn || advancedRoll;
  }
  if (!preview) lastVirtualRoll = game;
  const draft = `virtual/${game.id}/${game.version}`;
  const selected = drafts.get(draft) ?? [];
  const saved = savedVirtualDice(rolls);
  const arriving = preview?.kept ?? [];
  const firstArrival = saved.length;
  if (preview) saved.push(...arriving.map(index => preview.faces[index]));
  const columns = Array.from({length:6},(_,index) => {
    const face = preview ? (arriving.includes(index) ? null : preview.faces[index]) : dice?.[index];
    const order = selected.indexOf(String(index));
    const rolled = !face ? '' : canScore ? `<label class="virtual-die-choice" ${order < 0 ? '' : `data-slot="${saved.length+order}"`}>
      <input type="checkbox" name="kept" value="${index}" data-face="${face}" ${selected.includes(String(index)) ? 'checked' : ''}
        aria-label="Keep die ${index+1}, ${face}">${virtualDie(face,'selectable',animate)}</label>` : virtualDie(face,'',animate);
    const source = arriving[index-firstArrival];
    return `<div class="virtual-column"><div class="virtual-slot">${rolled}</div>
      <div class="virtual-slot${source === undefined ? '' : ` virtual-slot-arriving" data-slot="${source}`}">${saved[index] ? virtualDie(saved[index],'held') : ''}</div></div>`;
  }).join('');
  const board = `<fieldset class="virtual-trays"><legend>Rolled dice</legend>
    <div class="virtual-board"><span class="virtual-saved-label">Saved dice</span>${columns}</div></fieldset>`;
  if (preview) return `${board}<p class="virtual-points virtual-save-preview" role="status">+${preview.points.toLocaleString()} saved</p>`;
  if (!canScore) return `${board}<p class="virtual-points">Waiting for the active player to ${dice ? 'choose dice' : 'roll'}.</p>`;
  const points = virtualDicePoints(selected.map(index => dice?.[Number(index)]));
  const needed = players[current].opened ? 0 : 500;
  return `<form class="farkle-entry virtual-entry" data-action="farkle_virtual_turn"
    data-game="${escape(game.id)}" data-version="${game.version}" data-draft="${escape(draft)}" data-subtotal="${subtotal}" data-min-bank="${needed}" data-saved="${saved.length}">
    ${board}
    <p class="virtual-points" role="status">${dice ? virtualSelectionSummary(points,subtotal,selected.length,dice.length,needed) : 'Roll to start'}</p>
    <div class="actions">${dice ? `<button class="primary" name="choice" value="farkle_virtual_continue" ${points ? '' : 'disabled'}>Roll again</button>
      <button name="choice" value="farkle_virtual_bank" ${points && subtotal+points>=needed ? '' : 'disabled'}>Bank</button><button class="secondary" name="choice" value="farkle_virtual_bust">Farkle</button>`
      : '<button class="primary" name="choice" value="farkle_virtual_roll">Roll six dice</button>'}</div>
    <p role="alert"></p>
  </form>`;
}

function updateVirtualSelection(form, input) {
  const order = (drafts.get(form.dataset.draft) ?? []).filter(index => index !== input.value);
  if (input.checked) order.push(input.value);
  drafts.set(form.dataset.draft,order);
  const dice = [...form.querySelectorAll('input[name=kept]')];
  const saved = Number(form.dataset.saved);
  for (const die of dice) {
    const position = order.indexOf(die.value);
    if (position < 0) delete die.parentElement.dataset.slot;
    else die.parentElement.dataset.slot = saved+position;
  }
  const points = virtualDicePoints(order.map(index => Number(dice[Number(index)].dataset.face)));
  const count = dice.length;
  const subtotal = Number(form.dataset.subtotal);
  const minBank = Number(form.dataset.minBank);
  if (points && order.length === count) celebrateHotDice('All six dice are available on the next roll.');
  form.querySelector('.virtual-points').textContent = virtualSelectionSummary(points,subtotal,order.length,count,minBank);
  form.querySelector('[value=farkle_virtual_continue]').disabled = !points;
  form.querySelector('[value=farkle_virtual_bank]').disabled = !points ||
    subtotal+points < minBank;
}

function lastFarkleTurn(board) {
  const turn = board.turns.at(-1);
  if (!turn) return '';
  const name = escape(board.players[turn.player].name);
  const result = turn.farkle
    ? `<strong class="farkle-last-outcome farkle-last-outcome-bust">Farkled</strong>${turn.rolls.some(roll => roll.hot) ? ' after hot dice' : ''} · ${turn.forfeited.toLocaleString()} forfeited`
    : `banked <strong class="farkle-last-outcome">${turn.banked.toLocaleString()} points</strong>`;
  return `<p class="farkle-last-turn"><strong>Last turn</strong> · ${name} ${result}</p>`;
}

function farklePlay() {
  const games = state.farkle_games;
  const completed = games.find(game => game.status === 'completed' && game.id === sessionStorage.getItem(farkleViewedKey));
  const selected = selectedTable('farkle',games,farkleViewedKey,state.me.id);
  if (!selected && sessionStorage.getItem(farkleViewedKey) && sessionStorage.getItem(farkleViewedKey)!=='new') return unavailableTable();
  const active = selected?.status === 'active' ? selected : undefined;
  const preview = previewWatchedSave(completed ?? active);
  if (completed && !preview) return farkleResult(completed,true);
  const game = preview?.game ?? active;
  if (!game) return farkleNewGame();
  const {players,current,queue,phase,rolls} = game.board;
  const player = players[current];
  const photo = state.players.find(account => account.id === player.account_id)?.photo;
  const next = phase === 'normal' ? players[(current+1)%players.length] : players[queue[1]];
  const host = game.host_id === state.me.id || state.me.admin;
  const canScore = !preview && (host || player.account_id === state.me.id);
  const subtotal = rolls.reduce((points,roll) => points+roll.points,0);
  const virtual = game.board.mode === 'virtual';
  const pendingBust = game.board.pending_bust;
  const playing = preview || game.board.dice || rolls.length || pendingBust;
  const started = Boolean(playing || game.board.turns.length);
  const bustPanel = pendingBust ? `<div class="farkle-bust" aria-label="Farkle result">
    <h3>${escape(player.name)} Farkled</h3>
    ${pendingBust.faces ? `<div class="virtual-dice" aria-label="Failed roll">${pendingBust.faces.map(face => virtualDie(face)).join('')}</div>` : ''}
    <p>${subtotal.toLocaleString()} forfeited · 0 banked</p>
    ${canScore ? farkleControl('Farkle &amp; pass turn','farkle_ack_bust',game)
      : '<p>Waiting for the active player or host to continue.</p>'}
  </div>` : '';
  return `<section class="farkle-play">
    ${started ? '' : gameReadiness('farkle',game)}
    ${farkleStandings(game)}
    <div class="farkle-turn-area">
    ${lastFarkleTurn(game.board)}
    <div class="farkle-turn">${accountAvatar(player.name,photo)}<div class="farkle-turn-info">
      <h2>${escape(player.name)} is ${playing ? 'playing' : 'up'}</h2><p>${next ? `${escape(next.name)} is next` : 'Last turn in this round'}</p>
      <p>${farkleEndgameLabel(game.board)}${phase === 'normal' ? '' :
        ` · ${phase === 'tie' ? 'Tiebreak · ' : ''}${queue.length} ${queue.length === 1 ? 'turn' : 'turns'} left`}</p>
      <strong>${subtotal.toLocaleString()} ${pendingBust ? 'forfeited' : 'at risk'}</strong>${!pendingBust && rolls.at(-1)?.hot ? ' <span class="hot-dice-tag">✦ Hot Dice · all six</span>' : ''}
    </div></div>
    ${bustPanel}
    ${pendingBust ? '' : virtual ? virtualDiceEntry(game,canScore,subtotal,preview?.roll) : canScore ? `<form class="farkle-entry" data-action="farkle_turn" data-game="${escape(game.id)}" data-version="${game.version}" data-draft="farkle/${escape(game.id)}/${game.version}">
      ${field('Points from this roll','points','number',`min="50" max="10000" step="50" inputmode="numeric" value="${escape(drafts.get('farkle/'+game.id+'/'+game.version)?.points)}"`)}
      <div class="actions" role="group" aria-label="Quick score entry">
        ${actionButton('⚀ +100','farkle_add_points','data-points="100" aria-label="Add one die, 100 points"')}
        ${actionButton('⚄ +50','farkle_add_points','data-points="50" aria-label="Add five die, 50 points"')}
        ${actionButton('Clear','farkle_clear_points','aria-label="Clear roll points"')}
      </div>
      <div class="special-rolls" role="group" aria-label="Special rolls">
        <strong>Special rolls</strong>
        <div class="special-roll-buttons">
          ${specialRolls.map(([name,points],index) => actionButton(`<span>${['4 of a kind','5 of a kind','6 of a kind','Straight','3 pairs','4 + pair','2 triplets'][index]}</span><small>${points.toLocaleString()}</small>`,'farkle_preset',`data-points="${points}" data-hot="${index >= 2}" aria-label="${name}, ${points} points${index >= 2 ? ', hot dice' : ''}"`)).join('')}
        </div>
      </div>
      <label class="check"><input name="hot" type="checkbox" ${drafts.get('farkle/'+game.id+'/'+game.version)?.hot ? 'checked' : ''}> Hot dice</label>
      <div class="actions"><button class="primary" name="choice" value="farkle_roll">Save roll</button>
        <button name="choice" value="farkle_bank">Bank</button>
        <button name="choice" value="farkle_bust" formnovalidate>Farkle</button></div>
      <p role="alert"></p>
    </form>` : `<p>Waiting for ${escape(player.name)} to record the roll.</p>`}
    </div>
    ${rolls.length ? `<p>Current rolls · ${rolls.map(roll => roll.points.toLocaleString()+(roll.hot ? ' (hot dice)' : '')).join(' · ')}</p>` : ''}
    <div class="actions game-share">${shareGameButton('farkle',game.id)}</div>
    ${farkleTurnHistory(game)}
    ${host && !preview ? `<div class="actions">${game.can_undo ? farkleControl('Undo last action','farkle_undo',game) : ''}${farkleControl('Finish game early','farkle_finish',game) + farkleControl('Cancel game','farkle_cancel',game)}</div>` : ''}
    ${started ? gameReadiness('farkle',game,true) : ''}
  </section>`;
}

function farkleHistory() {
  const games = state.farkle_games.filter(game => game.status === 'completed');
  return games.length ? games.map(game => farkleResult(game)).join('') : '<section><h2>Farkle history</h2><p>No completed games yet.</p></section>';
}

function farkleLeaderboard() {
  const players = new Map();
  for (const game of state.farkle_games.filter(game => game.status === 'completed')) {
    for (const player of game.board.players) {
      if (!player.account_id) continue;
      const stats = players.get(player.account_id) ?? {id:player.account_id,name:player.name,games:0,wins:0,best:0,hot:0};
      stats.games++;
      stats.wins += Number(farkleWon(game,player.pos));
      stats.best = Math.max(stats.best,player.score);
      stats.hot += farkleCounts(game,player.pos).hot;
      players.set(player.account_id,stats);
    }
  }
  const rows = [...players.values()].sort((a,b) => b.wins-a.wins || b.best-a.best || a.name.localeCompare(b.name)).slice(0,5);
  return `<section><h2>Farkle leaderboard</h2>
    ${rows.length ? `<table><thead><tr><th>Player</th><th>Games</th><th>Wins</th><th>Win %</th><th>Best score</th><th>Hot dice</th></tr></thead>
    <tbody>${rows.map(row => `<tr><td>${playerProfileLink(row.id,row.name)}</td><td>${row.games}</td><td>${row.wins}</td>
      <td>${Math.round(100*row.wins/row.games)}%</td><td>${row.best.toLocaleString()}</td><td>${row.hot}</td></tr>`).join('')}</tbody></table>`
      : '<p>No registered players have completed a Farkle game yet.</p>'}</section>`;
}

const bestRollScores = new Map();

function bestRollScore(faces) {
  const key = [...faces].sort().join('');
  if (bestRollScores.has(key)) return bestRollScores.get(key);
  let best = 0;
  for (let mask = 1; mask < (1 << faces.length); mask++) {
    const selected = faces.filter((_,i) => mask & (1 << i));
    best = Math.max(best,virtualDicePoints(selected) ?? 0);
  }
  bestRollScores.set(key,best);
  return best;
}

function recordedFaces(roll) {
  return Array.isArray(roll.faces) && roll.faces.length >= 1 && roll.faces.length <= 6 &&
    roll.faces.every(face => Number.isInteger(face) && face >= 1 && face <= 6);
}

function playerScoringReview(matches) {
  let calls = 0, scorable = 0, banks = 0, shortBanks = 0, missed = 0;
  let continues = 0, partial = 0;
  for (const [game,player] of matches) {
    if (game.board.mode !== 'virtual') continue;
    for (const turn of game.board.turns) {
      if (turn.player !== player.pos) continue;
      turn.rolls.forEach((roll,index) => {
        if (!recordedFaces(roll)) return;
        const best = bestRollScore(roll.faces);
        if (roll.farkle) {
          calls++;
          if (best > 0) scorable++;
        } else if (Array.isArray(roll.kept)) {
          if (index === turn.rolls.length-1 && turn.banked > 0) {
            banks++;
            if (best > roll.points) {
              shortBanks++;
              missed += best-roll.points;
            }
          } else {
            continues++;
            if (best > roll.points) partial++;
          }
        }
      });
    }
  }
  if (!(calls+banks+continues)) return '';
  const rows = [
    ['Farkle calls with scoring dice',scorable+' of '+calls],
    ['Banks with more points available',shortBanks+' of '+banks],
    ['Extra points available at bank',missed.toLocaleString()],
    ['Rerolls that kept fewer points than available',partial+' of '+continues],
  ];
  return `<section><h2>Virtual dice scoring review</h2><dl class="player-stats">${rows.map(([label,value]) =>
    `<div><dt>${label}</dt><dd>${value}</dd></div>`).join('')}</dl>
    <p>Bank comparisons use the final roll. Keeping fewer points on a reroll can leave more dice to throw.</p></section>`;
}

const scoringScenarios = [
    ['At least one 1',1,r => r.faces.includes(1)],['At least one 5',1,r => r.faces.includes(5)],
    ['Three or more of a kind',3,r => r.max >= 3],['Four or more of a kind',4,r => r.max >= 4],
    ['Five or more of a kind',5,r => r.max >= 5],['Six of a kind',6,r => r.max === 6],
    ['Three pairs',6,r => r.shape === '222'],['Four of a kind + a pair',6,r => r.shape === '24'],
    ['Two triplets',6,r => r.shape === '33'],['Straight',6,r => r.shape === '111111'],
    ['Hot Dice available',1,r => virtualDicePoints(r.faces) > 0],
    ['No scoring dice',1,r => bestRollScore(r.faces) === 0],
  ].map(([label,min,test]) => ({label,min,test}));

function rollPattern(faces) {
  const counts = Array(6).fill(0);
  for (const face of faces) counts[face-1]++;
  return {faces,max:Math.max(...counts),shape:counts.filter(Boolean).sort().join('')};
}

let fairRates;
function fairScenarioRates() {
  if (fairRates) return fairRates;
  const rates = scoringScenarios.map(() => Array(7).fill(0));
  // Count sorted hands once, weighted by the number of distinct orderings.
  function visit(hand,ways,repeat) {
    const size = hand.length;
    const pattern = rollPattern(hand);
    scoringScenarios.forEach((row,i) => {
      if (size >= row.min && row.test(pattern)) rates[i][size] += ways;
    });
    if (size === 6) return;
    const last = hand.at(-1);
    for (let face = last ?? 1; face <= 6; face++) {
      const copies = face === last ? repeat+1 : 1;
      visit([...hand,face],ways*(size+1)/copies,copies);
    }
  }
  visit([],1,0);
  fairRates = rates.map(row => row.map((hits,size) => hits/6**size));
  return fairRates;
}

function farkleGameStats() {
  const games = state.farkle_games.filter(g => g.status === 'completed' && g.board.mode === 'virtual');
  const scenarios = scoringScenarios.map(row => ({...row,hits:0,eligible:0}));
  const sizes = Array(7).fill(0);
  const rates = fairScenarioRates();
  let rolls = 0;
  for (const game of games) for (const turn of game.board.turns) for (const roll of turn.rolls) {
    if (!recordedFaces(roll)) continue;
    rolls++;
    sizes[roll.faces.length]++;
    const pattern = rollPattern(roll.faces);
    for (const row of scenarios) {
      if (roll.faces.length < row.min) continue;
      row.eligible++;
      if (row.test(pattern)) row.hits++;
    }
  }
  return `<section><h2>Farkle game stats</h2><p>${games.length} completed virtual games · ${rolls.toLocaleString()} recorded rolls</p>
    <p>Fair odds use your mix of eligible roll sizes and the current house rules. A roll can count in multiple rows.</p>
    <table><thead><tr><th>Scenario</th><th>Hits / eligible</th><th>Actual</th><th>Fair odds</th></tr></thead><tbody>${scenarios.map((row,i) => {
      const expected = rates[i].reduce((sum,rate,size) => sum+rate*sizes[size],0);
      const fair = row.eligible ? expected/row.eligible : row.min === 6 ? rates[i][6] : null;
      return `<tr><th scope="row">${row.label}</th><td>${row.hits.toLocaleString()} / ${row.eligible.toLocaleString()}</td>
        <td>${row.eligible ? (100*row.hits/row.eligible).toFixed(2)+'%' : '—'}</td><td>${fair === null ? '—' : (100*fair).toFixed(2)+'%'}</td></tr>`;
    }).join('')}</tbody></table></section>`;
}

function farkleProfileStats(id, blitzStats) {
  const matches = state.farkle_games.filter(game => game.status === 'completed')
    .map(game => [game,game.board.players.find(player => player.account_id === id)])
    .filter(([,player]) => player);
  const totalGames = matches.length+(blitzStats?.games ?? 0);
  const farkleWins = matches.filter(([game,player]) => farkleWon(game,player.pos)).length;
  const wins = farkleWins+(blitzStats?.wins ?? 0);
  const overall = totalGames ? `<section class="panel"><h2>Overall</h2><p>${totalGames} ${totalGames === 1 ? 'game' : 'games'} · ${wins} ${wins === 1 ? 'win' : 'wins'} · ${Math.round(wins/totalGames*100)}% win rate</p></section>` : '';
  if (!matches.length) return overall + '<section class="panel"><h2>Farkle stats</h2><p>No completed Farkle games yet.</p></section>';
  const counts = matches.map(([game,player]) => farkleCounts(game,player.pos));
  const sum = key => counts.reduce((total,count) => total+count[key],0);
  const metrics = [
    ['Games',matches.length],['Wins',farkleWins],['Win rate',Math.round(farkleWins/matches.length*100)+'%'],
    ['Best banked turn',Math.max(...counts.map(c => c.bestBank))],['Hot dice',sum('hot')],
    ['Farkle rate',Math.round(sum('farkles')/Math.max(1,sum('turns'))*100)+'%'],['Points forfeited',sum('forfeited')],
    ['Forfeited after hot dice',sum('hotLoss')],['Biggest loss',Math.max(...counts.map(c => c.biggestLoss))],
  ];
  return overall+`<section class="panel"><h2>Farkle stats</h2><dl class="player-stats">
    ${metrics.map(([label,value]) => `<div><dt>${label}</dt><dd>${value.toLocaleString()}</dd></div>`).join('')}</dl></section>`+playerScoringReview(matches);
}

