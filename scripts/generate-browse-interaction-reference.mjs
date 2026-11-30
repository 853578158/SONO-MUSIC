// Test oracle from the sole approved Electron revision; never used by the app.
import { execFileSync } from 'node:child_process';
import { writeFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { WallTransition, cameraProgress } from '../../sono-player/src/services/wallTransition.ts';
import { defaultPhysicalSettings, physicalDelay, rankPhysicalTiles, releasePhysicalCover } from '../../sono-player/src/hooks/usePhysicalStagger.ts';
import { carouselEntrance, carouselTransitionDelay } from '../../sono-player/src/services/layoutTransition.ts';
import { coverMaskFrames, coverMaskDuration } from '../../sono-player/src/services/coverMaskMotion.ts';
import { PlayerSession } from '../../sono-player/src/services/playerSession.ts';
import { getLatticeGeometry, locateNearestInstance } from '../../sono-player/src/layout/finiteWall.ts';
import { wallMetrics } from '../../sono-player/src/layout/wallScene.ts';
import { getWallAssignment, queueAtSlot, forgetWallAssignment } from '../../sono-player/src/layout/wallAssignment.ts';

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const original = path.join(root, '../sono-player');
const commit = execFileSync('git', ['rev-parse', 'HEAD'], {cwd: original, encoding: 'utf8'}).trim();
if (commit !== 'a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d' || execFileSync('git', ['diff', commit, '--', 'src', 'electron', 'public'], {cwd: original, encoding: 'utf8'}).trim()) throw Error('Reference source changed');
const arrivals = [];
for (const order of ['image-first', 'camera-first']) {
  const owner = new WallTransition();
  const flight = owner.begin({source:'fixture', targetId:'center', from:{x:0,y:0},to:{x:10,y:10},bounds:{left:0,top:0,right:10,bottom:10},targets:new Map(),cold:true,started:0});
  const phases = [flight.phase];
  if (order === 'image-first') { owner.ready(flight.id,100); phases.push(flight.phase); owner.arrive(flight.id,560); }
  else { owner.arrive(flight.id,560); phases.push(flight.phase); owner.ready(flight.id,800); }
  phases.push(flight.phase); owner.finish(flight.id); phases.push(flight.phase);
  arrivals.push({order,phases,wave:flight.waveStarted});
}
const rects = [{left:600,top:200,width:424,height:424},{left:1040,top:200,width:208,height:208},{left:100,top:650,width:136,height:136}];
const ranked = rankPhysicalTiles(rects.map((rect,element)=>({element,rect})),{x:812,y:412});
const physical = ranked.map(x=>({index:x.element,originX:x.originX,originY:x.originY,distance:x.distance,delay:physicalDelay(x.distance,120)}));
const late = {phase:'scheduled',started:0,delay:300,duration:460,scale:.2,originX:0,originY:0,coverReady:false};
releasePhysicalCover(late,900);
const tracks = Array.from({length:180},(_,i)=>({provider:'netease',mediaId:String(i+1),title:i%3 ? `Song ${i}` : `很长的标题 ${i}`,artist:'Artist'}));
forgetWallAssignment();
const progressive = [13,36,150,180].map(loaded=>{
  const assignment = getWallAssignment({accountId:'fixture',id:'p',title:'P',tracks:tracks.slice(0,loaded),totalTracks:180});
  const metrics=wallMetrics(180,{width:1440,height:900,scale:1});
  const geometry=getLatticeGeometry(180,metrics,assignment,false,true);
  return {loaded,slots:geometry.radial.slots};
});
const remoteCases=[];
for(const count of [1,2,5,6,12,13,30,61,1376]) {
  forgetWallAssignment();
  const rows=Array.from({length:count},(_,i)=>({provider:'netease',mediaId:String(i+1),title:i%3 ? `Song ${i}` : `很长的标题 ${i}`,artist:'Artist'}));
  const assignment=getWallAssignment({accountId:'900',id:'301',title:'P',tracks:rows,totalTracks:count});
  for(const [width,height] of [[1440,900],[1024,720],[800,600]]) {
    const scale=Math.max(.72,Math.min(1.25,width/1440,height/900));
    const metrics=wallMetrics(count,{width,height,scale});
    const g=getLatticeGeometry(count,metrics,assignment,false,true);
    const items=rows.map((_,i)=>locateNearestInstance(g,count,i,{x:0,y:0},metrics));
    remoteCases.push({count,width,height,rects:items.map(r=>[r.x,r.y,r.width,r.height])});
  }
}
const player = new PlayerSession({});
const a={accountId:'fixture',id:'playlist/A',title:'A',tracks};
const b={...a,id:'album/B',title:'B',collection:{kind:'album',id:'B'}};
const c={...a,id:'artist/C',title:'C',collection:{kind:'artist',id:'C'}};
const navigation=[];
const read = name => { const state=player.getSnapshot(); navigation.push({name,source:state.browse.playlist.id,back:state.navigation.backCount,position:state.browse.position,expanded:state.browse.expandedKey ? JSON.parse(state.browse.expandedKey)[1] : null}); };
player.browse(a,'root'); player.expand(tracks[4]); player.pan(80,-45); read('root');
player.browse(b,'catalog'); read('album');
player.browse(c,'catalog'); read('artist');
player.goBack(); read('back-album');
player.goBack(); read('back-root');
player.browse(b,'catalog'); player.browse(c,'catalog'); player.browse(a,'catalog'); read('ancestor');
player.browse(b,'root'); read('new-root');
const result={commit,settings:defaultPhysicalSettings,carousel:carouselEntrance,maskDuration:coverMaskDuration,camera:Array.from({length:61},(_,i)=>cameraProgress(i/60)),mask:coverMaskFrames().map(x=>x.opacity),physical,late,arrivals,progressive,remoteCases,navigation,carouselDelays:[1,2,4].map(distance=>({distance,enter:carouselTransitionDelay(distance,4,false),exit:carouselTransitionDelay(distance,4,true)}))};
const output=path.join(root,'Tests/Fixtures/browse-interaction-mainline.json');
await writeFile(output,JSON.stringify(result,null,2)+'\n');
console.log('Pinned interaction oracle:', output);
