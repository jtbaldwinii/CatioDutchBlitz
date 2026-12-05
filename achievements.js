'use strict';

const achievements = {
  heat:['Double Heat','Get Hot Dice on consecutive rolls in one turn.'],
  roller:['High Roller','Bank at least 2,000 points in one turn.'],
  six:['Six Appeal','Roll six of a kind with virtual dice.'],
  sweep:['Clean Sweep','Blitz three rounds in a row.'],
  photo:['Photo Finish','Win a Blitz game by 1–4 points.'],
  comeback:['Comeback Kid','Come from behind on your final turn or round to win.'],
};

function achievementArt(badge) {
  return 'achievement-art/' + badge + '.jpg';
}

function achievementImage(badge) {
  return `<img class="achievement-art" src="${achievementArt(badge)}" width="48" height="48" alt="" decoding="async">`;
}

// Historical earnings count immediately. The first subsequent earning also celebrates.
const awardLaunch = Date.parse('2026-12-01T02:03:02Z');
const launchTurns = {'82d8b841-1475-4f94-8636-6ee7afd5734c':[5,2]};

function gameAwards(game,type) {
  const events = [];
  function earn(badge,account,name,guest,key,afterLaunch) {
    events.push({badge,account,name,owner:account || game.id+'/'+guest,key:game.id+'/'+key+'/'+badge,
      game:game.id,type,afterLaunch});
  }
  const modern = Date.parse(game.started_at) >= awardLaunch;
  const complete = game.status === 'completed';
  if (type === 'blitz') {
    const rounds = roundStandings(game);
    const streaks = new Map();
    for (const round of rounds) for (const p of round.ranked) {
      const streak = round.roundBlitzes.has(p.id) ? (streaks.get(p.id) || 0)+1 : 0;
      streaks.set(p.id,streak);
      if (streak && streak%3 === 0) earn('sweep',p.player_id,p.display_name,p.id,round.number+'/'+p.id,modern);
    }
    const last = rounds.at(-1), prior = rounds.at(-2);
    if (complete && last?.leaders.length === 1 && last.ranked.length >= 2) {
      const p = last.leaders[0];
      const margin = last.totals.get(p.id)-last.totals.get(last.ranked[1].id);
      if (margin > 0 && margin < 5) earn('photo',p.player_id,p.display_name,p.id,'end',modern);
      if (prior && !prior.leaders.some(l => l.id === p.id)) earn('comeback',p.player_id,p.display_name,p.id,'end',modern);
    }
  } else {
    const board = game.board, scores = board.players.map(() => 0), behind = [];
    const boundary = launchTurns[game.id];
    function scan(turn,index,finished) {
      const p = board.players[turn.player];
      let streak = 0;
      function award(badge,position) {
        const recent = modern || Boolean(boundary && (index > boundary[0] ||
          (index === boundary[0] && position >= boundary[1])));
        earn(badge,p.account_id,p.name,p.pos,index+'/'+position,recent);
      }
      turn.rolls.forEach((roll,i) => {
        streak = roll.hot ? streak+1 : 0;
        if (streak && streak%2 === 0) award('heat',i);
        if (board.mode === 'virtual' && roll.faces?.length === 6 && roll.faces.every(f => f === roll.faces[0])) award('six',i);
      });
      if (finished) {
        behind[p.pos] = scores[p.pos] < Math.max(...scores);
        scores[p.pos] += turn.banked || 0;
        if (turn.banked >= 2000) award('roller',turn.rolls.length);
      }
    }
    board.turns.forEach((t,i) => scan(t,i,true));
    if (!complete) scan({player:board.current,rolls:board.rolls},board.turns.length,false);
    const winners = board.players.filter(p => farkleWon(game,p.pos));
    if (complete && winners.length === 1 && behind[winners[0].pos]) {
      const p = winners[0];
      earn('comeback',p.account_id,p.name,p.pos,'end',modern || Boolean(boundary));
    }
  }
  return events;
}

function collectAwards(room) {
  const games = [...room.games.map(g => [g,'blitz']),...room.farkle_games.map(g => [g,'farkle'])]
    .filter(([g]) => ['active','completed'].includes(g.status))
    .sort(([a],[b]) => Date.parse(a.started_at)-Date.parse(b.started_at) || a.id.localeCompare(b.id));
  const earned = new Set(), celebrated = new Set(), events = [];
  for (const [game,type] of games) for (const event of gameAwards(game,type)) {
    event.time = Date.parse((event.badge === 'comeback' ? game.ended_at : null) || game.started_at);
    events.push(event);
  }
  events.sort((a,b) => a.time-b.time);
  for (const e of events) {
    const key = e.owner+'/'+e.badge;
    e.first = !earned.has(key);
    e.announce = e.afterLaunch && !celebrated.has(key);
    earned.add(key);
    if (e.announce) celebrated.add(key);
  }
  return events;
}

let awardEvents = [], awardTimer;
function updateAwards(room,previous) {
  const events = collectAwards(room);
  const old = new Set(awardEvents.map(e => e.key));
  awardEvents = events;
  if (!previous || document.hidden || !['Play','Farkle'].includes(page)) return;
  const fresh = events.filter(e => e.announce && !old.has(e.key) && e.type === (page === 'Play' ? 'blitz' : 'farkle'));
  if (!fresh.length) return;
  const region = byId('award-announcement');
  region.innerHTML = fresh.map(e => `<div class="achievement-celebration">${achievementImage(e.badge)}<span><b>${achievements[e.badge][0]}</b><br>${escape(e.name)}<span class="achievement-description">${escape(achievements[e.badge][1])}</span></span></div>`).join('');
  clearTimeout(awardTimer);
  awardTimer = setTimeout(() => region.replaceChildren(),3500);
}

function profileAwards(id) {
  const counts = new Map();
  for (const e of awardEvents) if (e.account === id) counts.set(e.badge,(counts.get(e.badge) || 0)+1);
  return `<section><h2>Achievements</h2>${counts.size ? `<ul class="achievement-list">${[...counts].map(([badge,count]) =>
    `<li>${achievementImage(badge)}<span><strong>${achievements[badge][0]}</strong> <span class="achievement-count">×${count}</span><span class="achievement-description">${achievements[badge][1]}</span></span></li>`).join('')}</ul>` : '<p>No achievements earned yet.</p>'}</section>`;
}

function summaryAwards(id) {
  const events = awardEvents.filter(e => e.game === id && (e.first || e.announce));
  return events.map(e => ({badge:e.badge,label:'Achievement · '+achievements[e.badge][0],text:e.name,description:achievements[e.badge][1]}));
}

function resultAchievements(id) {
 const awards = summaryAwards(id);
 if (!awards.length) return '';
 return `<section class="game-achievements"><h3>Achievements</h3><ul class="achievement-list">
   ${awards.map(award => `<li>${achievementImage(award.badge)}<span><strong>${achievements[award.badge][0]}</strong><br>${escape(award.text)}<span class="achievement-description">${escape(award.description)}</span></span></li>`).join('')}
   </ul></section>`;
}
