'use strict';

function resultShareButton(gameType,id) {
  return actionButton('Share results','share_results',`data-game-type="${gameType}" data-id="${escape(id)}"`);
}

function shareRoster(gameType,id) {
  const game = (gameType === 'farkle' ? state.farkle_games : state.games)
    .find(item => item.id === id && item.status === 'completed');
  if (!game) return null;
  if (gameType === 'farkle') {
    return {title:'Farkle',highlights:[...farkleHighlights(game),...summaryAwards(id)],players:[...game.board.players].sort((a,b) => b.score-a.score)
      .map(p => ({name:p.name,account:p.account_id,score:p.score,winner:farkleWon(game,p.pos)}))};
  }
  const last = roundStandings(game).at(-1);
  if (!last) return null;
  return {title:'Dutch Blitz',highlights:summaryAwards(id),players:last.ranked.map(p => ({
    name:p.display_name,account:p.player_id,score:last.totals.get(p.id),winner:last.leaders.includes(p),
  }))};
}

const shareDialog = byId('share-results-dialog');
let shareData;
let shareFile;

function drawShareText(ctx,text,x,y,maxWidth,size,color,family='Georgia, serif') {
  ctx.fillStyle = color;
  ctx.font = `900 ${size}px ${family}`;
  ctx.fillText(text,x,y,maxWidth);
}

function shareAvatar(ctx,player,image,x,y,radius,background) {
  ctx.save();
  ctx.beginPath();
  ctx.arc(x,y,radius,0,Math.PI*2);
  ctx.clip();
  ctx.fillStyle = background;
  ctx.fillRect(x-radius,y-radius,radius*2,radius*2);
  if (image) ctx.drawImage(image,x-radius,y-radius,radius*2,radius*2);
  else {
    const initials = player.name.trim().split(/\s+/).slice(0,2).map(word => [...word][0]).join('').toUpperCase();
    ctx.textAlign = 'center';
    drawShareText(ctx,initials,x,y+radius*.26,radius*1.6,radius*.76,'#302c25');
  }
  ctx.restore();
  ctx.beginPath();
  ctx.arc(x,y,radius,0,Math.PI*2);
  ctx.strokeStyle = '#fff3d9';
  ctx.lineWidth = radius>80 ? 8 : 4;
  ctx.stroke();
}

function spark(ctx,x,y,r,color) {
  ctx.fillStyle = color;
  ctx.beginPath();
  ctx.moveTo(x,y-r);
  ctx.lineTo(x+r*.23,y-r*.23);
  ctx.lineTo(x+r,y);
  ctx.lineTo(x+r*.23,y+r*.23);
  ctx.lineTo(x,y+r);
  ctx.lineTo(x-r*.23,y+r*.23);
  ctx.lineTo(x-r,y);
  ctx.lineTo(x-r*.23,y-r*.23);
  ctx.closePath();
  ctx.fill();
}

function drawGameIcon(ctx,title,x,y,angle,size) {
  ctx.save();
  ctx.translate(x,y);
  ctx.rotate(angle);
  ctx.scale(size/50,size/50);
  const dice = title === 'Farkle';
  const width = dice ? 50 : 36;
  ctx.fillStyle = '#a8492e';
  ctx.beginPath();
  ctx.roundRect(-width/2,-20,width,54,8);
  ctx.fill();
  ctx.fillStyle = '#fff0d3';
  ctx.beginPath();
  ctx.roundRect(-width/2,-25,width,50,8);
  ctx.fill();
  if (dice) {
    ctx.fillStyle = '#a8492e';
    for (const [px,py] of [[-12,-12],[12,-12],[0,0],[-12,12],[12,12]]) {
      ctx.beginPath();
      ctx.arc(px,py,3.6,0,Math.PI*2);
      ctx.fill();
    }
  } else {
    spark(ctx,0,0,12,'#a8492e');
  }
  ctx.restore();
}

function drawWinnerRibbon(ctx,x,y,label) {
  ctx.fillStyle = '#e9b645';
  ctx.beginPath();
  ctx.moveTo(x,y+4);
  ctx.quadraticCurveTo(x+168,y-18,x+336,y+4);
  ctx.lineTo(x+318,y+27);
  ctx.lineTo(x+336,y+52);
  ctx.quadraticCurveTo(x+168,y+34,x,y+52);
  ctx.lineTo(x+18,y+27);
  ctx.closePath();
  ctx.fill();
  ctx.textAlign = 'center';
  drawShareText(ctx,label,x+168,y+34,280,30,'#183e38','system-ui, sans-serif');
}

function drawPosterHeading(ctx,title) {
  ctx.textAlign = 'center';
  drawShareText(ctx,'C A T I O   R E S O R T',450,62,640,34,'#174740','system-ui, sans-serif');
  ctx.save();
  ctx.translate(450,179);
  ctx.rotate(-.024);
  drawShareText(ctx,title.toUpperCase(),0,5,682,title==='Farkle'?122:103,'#76331e');
  drawShareText(ctx,title.toUpperCase(),0,0,682,title==='Farkle'?122:103,'#b14523');
  ctx.restore();
  spark(ctx,76,118,39,'#246055');
  spark(ctx,119,169,19,'#c29133');
  spark(ctx,826,108,44,'#c29133');
  spark(ctx,797,169,19,'#246055');
}

function addPrintGrain(ctx,width,height) {
  let seed = 18375;
  const random = () => {
    seed = (Math.imul(seed,1664525)+1013904223)>>>0;
    return seed/4294967296;
  };
  ctx.save();
  for (const [color,opacity] of [['#4b321a',.075],['#fff5df',.13]]) {
    ctx.fillStyle = color;
    ctx.globalAlpha = opacity;
    for (let i=0;i<width*height/31;i++) {
      ctx.fillRect(random()*width,random()*height,random()*2+.4,random()*2+.4);
    }
  }
  ctx.restore();
}

function paintShareCard(canvas,data,photos,heading,awardArt = new Map()) {
  const winners = data.players.filter(player => player.winner).length;
  const heroHeight = 350;
  const rowHeight = 137;
  canvas.width = 900;
  const headingHeight = heading ? Math.round(900*heading.height/heading.width) : 220;
  canvas.height = headingHeight+31+(data.highlights ?? []).reduce((height,h) => height+(h.description ? 116 : 80),0) + winners*heroHeight + (data.players.length-winners)*rowHeight;
  const ctx = canvas.getContext('2d');
  ctx.fillStyle = '#f7ebd1';
  ctx.fillRect(0,0,canvas.width,canvas.height);
  if (heading) ctx.drawImage(heading,0,0,900,headingHeight);
  else drawPosterHeading(ctx,data.title);
  let y = headingHeight;
  for (const [index,player] of data.players.entries()) {
    if (player.winner) {
      ctx.fillStyle = '#124b43';
      ctx.beginPath();
      ctx.roundRect(23,y,854,heroHeight-15,38);
      ctx.fill();
      shareAvatar(ctx,player,photos[index],176,y+166,110,'#e9b645');
      drawWinnerRibbon(ctx,310,y+33,winners>1?'CO-WINNER':'WINNER');
      drawGameIcon(ctx,data.title,758,y+61,-.36,69);
      drawGameIcon(ctx,data.title,817,y+122,.27,58);
      spark(ctx,744,y+143,16,'#e9b645');
      ctx.textAlign = 'left';
      drawShareText(ctx,player.name,316,y+166,406,61,'#fff2d7');
      drawShareText(ctx,player.score.toLocaleString(),304,y+284,540,126,'#fff2d7');
      y += heroHeight;
    } else {
      shareAvatar(ctx,player,photos[index],103,y+58,48,index%2 ? '#b7673e' : '#a1aa76');
      ctx.textAlign = 'left';
      drawShareText(ctx,player.name,176,y+75,433,47,'#174740');
      ctx.textAlign = 'right';
      drawShareText(ctx,player.score.toLocaleString(),835,y+75,208,48,'#174740');
      if (index<data.players.length-1) {
        ctx.fillStyle = '#c29133';
        ctx.fillRect(44,y+121,806,3);
      }
      y += rowHeight;
    }
  }
  ctx.textAlign = 'left';
  for (const highlight of data.highlights ?? []) {
    const image = awardArt.get(highlight.badge);
    const textX = image ? 122 : 44;
    if (image) ctx.drawImage(image,44,y+8,58,58);
    drawShareText(ctx,highlight.label,textX,y+27,856-textX,24,'#a24724');
    drawShareText(ctx,highlight.text,textX,y+63,856-textX,32,'#174740');
    if (highlight.description) {
      drawShareText(ctx,highlight.description,textX,y+94,856-textX,24,'#514734','system-ui, sans-serif');
    }
    y += highlight.description ? 116 : 80;
  }
  addPrintGrain(ctx,canvas.width,canvas.height);
}

async function prepareShareCard() {
  const data = shareData;
  if (!data) return;
  const revision = Symbol();
  data.revision = revision;
  shareFile = undefined;
  const share = byId('send-result-image');
  const download = byId('download-result-image');
  const status = byId('share-result-status');
  share.disabled = download.disabled = true;
  status.textContent = 'Preparing card…';
  const withPhotos = byId('include-result-photos').checked;
  try {
    const photos = await Promise.all(data.players.map(async player => {
      const photo = withPhotos && state?.players.find(account => account.id === player.account)?.photo;
      if (!photo || !/^\/9j\/[A-Za-z0-9+/]+={0,2}$/.test(photo)) return null;
      const img = new Image();
      img.src = 'data:image/jpeg;base64,'+photo;
      try { await img.decode(); return img; } catch { return null; }
    }));
    const badges = new Set((data.highlights ?? []).map(highlight => highlight.badge).filter(Boolean));
    const awardArt = new Map(await Promise.all([...badges].map(async badge => {
      const image = new Image();
      image.src = achievementArt(badge);
      try { await image.decode(); return [badge,image]; } catch { return [badge,null]; }
    })));
    let heading;
    if (data.title === 'Farkle') {
      heading = new Image();
      heading.src = 'farkle-heading.jpg';
      await heading.decode();
    }
    if (shareData !== data || data.revision !== revision) return;
    const canvas = byId('result-card-canvas');
    paintShareCard(canvas,data,photos,heading,awardArt);
    const blob = await new Promise(resolve => canvas.toBlob(resolve,'image/png'));
    if (shareData !== data || data.revision !== revision) return;
    if (!blob) throw Error('Could not render the result card.');
    shareFile = new File([blob],`catio-${data.title.toLowerCase().replaceAll(' ','-')}-results.png`,{type:'image/png'});
    share.disabled = !navigator.canShare?.({files:[shareFile]});
    download.disabled = false;
    status.textContent = share.disabled ? 'Download the card to share it from this device.' : '';
  } catch (error) {
    if (shareData === data && data.revision === revision) status.textContent = 'Could not prepare the result card.';
  }
}

function openShareResults(gameType,id) {
  shareData = shareRoster(gameType,id);
  if (!shareData) return notice('These results are unavailable.');
  byId('include-result-photos').checked = false;
  shareDialog.showModal();
  prepareShareCard();
}

byId('include-result-photos').addEventListener('change',prepareShareCard);
byId('close-share-results').addEventListener('click',() => shareDialog.close());
shareDialog.addEventListener('close',() => { shareData = shareFile = undefined; });
byId('send-result-image').addEventListener('click',async () => {
  if (!shareFile) return;
  try { await navigator.share({files:[shareFile],title:'Catio game results'}); }
  catch (error) {
    if (error.name !== 'AbortError') byId('share-result-status').textContent = 'Download the card to share it from this device.';
  }
});
byId('download-result-image').addEventListener('click',() => {
  if (!shareFile) return;
  const url = URL.createObjectURL(shareFile);
  const link = document.createElement('a');
  link.href = url;
  link.download = shareFile.name;
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url),30000);
});
