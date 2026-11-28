'use strict';

function resultShareButton(gameType,id) {
  return actionButton('Share results','share_results',`data-game-type="${gameType}" data-id="${escape(id)}"`);
}

function shareRoster(gameType,id) {
  const game = (gameType === 'farkle' ? state.farkle_games : state.games)
    .find(item => item.id === id && item.status === 'completed');
  if (!game) return null;
  if (gameType === 'farkle') {
    return {title:'Farkle',players:[...game.board.players].sort((a,b) => b.score-a.score)
      .map(p => ({name:p.name,account:p.account_id,score:p.score,winner:p.pos === game.board.winner}))};
  }
  const last = roundStandings(game).at(-1);
  if (!last) return null;
  return {title:'Dutch Blitz',players:last.ranked.map(p => ({
    name:p.display_name,account:p.player_id,score:last.totals.get(p.id),winner:last.leaders.includes(p),
  }))};
}

const shareDialog = byId('share-results-dialog');
let shareData;
let shareFile;

function drawShareText(ctx,text,x,y,maxWidth,size,color,weight=700) {
  ctx.fillStyle = color;
  ctx.font = `${weight} ${size}px Georgia, serif`;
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

function drawGameIcon(ctx,title,x,y) {
  ctx.save();
  ctx.translate(x,y);
  ctx.rotate(-.16);
  ctx.fillStyle = '#e9c773';
  ctx.strokeStyle = '#294e49';
  ctx.lineWidth = 3;
  ctx.beginPath();
  ctx.roundRect(-25,-25,50,50,8);
  ctx.fill();
  ctx.stroke();
  ctx.fillStyle = '#294e49';
  if (title === 'Farkle') {
    for (const [px,py] of [[-12,-12],[12,-12],[0,0],[-12,12],[12,12]]) {
      ctx.beginPath();
      ctx.arc(px,py,3.6,0,Math.PI*2);
      ctx.fill();
    }
  } else {
    ctx.beginPath();
    ctx.moveTo(0,-17);
    ctx.lineTo(13,0);
    ctx.lineTo(0,17);
    ctx.lineTo(-13,0);
    ctx.closePath();
    ctx.fill();
  }
  ctx.restore();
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
    if (shareData !== data || data.revision !== revision) return;
    const canvas = byId('result-card-canvas');
    const winners = data.players.filter(p => p.winner).length;
    const heroHeight = 190;
    const rowHeight = 104;
    canvas.width = 900;
    canvas.height = 250 + winners*heroHeight + (data.players.length-winners)*rowHeight;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = '#f6ebd6';
    ctx.fillRect(0,0,canvas.width,canvas.height);
    ctx.textAlign = 'center';
    drawShareText(ctx,'CATIO RESORT',450,64,680,28,'#294e49');
    drawShareText(ctx,data.title.toUpperCase(),450,149,720,76,'#a8492e');
    spark(ctx,71,105,31,'#294e49');
    drawGameIcon(ctx,data.title,828,109);
    let y = 188;
    for (const [index,player] of data.players.entries()) {
      if (player.winner) {
        ctx.fillStyle = '#294e49';
        ctx.beginPath();
        ctx.roundRect(40,y,820,166,22);
        ctx.fill();
        shareAvatar(ctx,player,photos[index],139,y+83,61,'#e9c773');
        ctx.textAlign = 'left';
        drawShareText(ctx,winners>1?'CO-WINNER':'WINNER',229,y+42,450,25,'#e9c773');
        drawShareText(ctx,player.name,229,y+101,555,55,'#fffcf4');
        ctx.textAlign = 'right';
        drawShareText(ctx,player.score.toLocaleString(),822,y+150,500,55,'#fffcf4');
        y += heroHeight;
      } else {
        shareAvatar(ctx,player,photos[index],100,y+44,39,index%2 ? '#e9c773' : '#cccda7');
        ctx.textAlign = 'left';
        drawShareText(ctx,player.name,158,y+55,480,37,'#294e49');
        ctx.textAlign = 'right';
        drawShareText(ctx,player.score.toLocaleString(),823,y+55,160,37,'#294e49');
        ctx.fillStyle = '#d8c6a7';
        ctx.fillRect(54,y+89,792,2);
        y += rowHeight;
      }
    }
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
