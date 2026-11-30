// Run only to refresh the oracle from the pinned Electron product source.
// Node is a test-time tool; the native application has no JavaScript runtime.
import { RowMotion, defaults } from '../../sono-player/src/utils/queueRowMotion.mjs';
import { execFileSync } from 'node:child_process';
import { mkdir, writeFile, readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { getWallAssignment, forgetWallAssignment } from '../../sono-player/src/layout/wallAssignment.ts';
import { getLatticeGeometry, locateNearestInstance, contentBounds, initialWallAnchor, layoutExpandedBlock } from '../../sono-player/src/layout/finiteWall.ts';
import { wallMetrics, browseAnchor, expandedCoverSide } from '../../sono-player/src/layout/wallScene.ts';
import { carouselGeometry, carouselOffset, snapCarouselPosition } from '../../sono-player/src/layout/carousel.ts';
import { searchCameraRegion, constrainSearchCamera } from '../../sono-player/src/layout/searchCamera.ts';
import { filterPlaylistTracks } from '../../sono-player/src/services/playlistSearch.ts';
const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const electron = path.join(root, '../sono-player');
const commit = execFileSync('git', ['rev-parse', 'HEAD'], {cwd:electron,encoding:'utf8'}).trim();
if (commit !== 'a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d') throw Error('Wrong mainline commit');
if (execFileSync('git',['diff',commit,'--','src','electron','public'],{cwd:electron,encoding:'utf8'}).trim()) throw Error('Product source differs from the baseline');
const titles = ['Alpha', '沈园外 (DJ版)', '沈园外', 'ＬＯＶＥ', 'A long title © with WWW', '一二三四五六七八九', 'i', 'M', 'a b', '同名', '同名', 'Last'];
const cases=[];
for (const count of [0,1,2,5,6,12,13,30,61]) for (const [width,height] of [[1440,900],[1024,720],[800,600],[899,700],[900,700]]) for (const search of [false,true]) {
  const tracks=Array.from({length:count},(_,i)=>({provider:'local',mediaId:`fixture-${i}`,title:titles[i%titles.length],artist:i%2?'Singer A':'歌手 B'}));
  const playlist={accountId:'local',id:'local-library',title:'本地音频',tracks};
  forgetWallAssignment();
  const assignment=getWallAssignment(playlist);
  const scene={width,height,scale:Math.max(.72,Math.min(1.25,width/1440,height/900))};
  const metrics=wallMetrics(count,scene,search), g=getLatticeGeometry(count,metrics,assignment,search);
  const items=tracks.map((_,i)=>locateNearestInstance(g,count,i,{x:0,y:0},metrics));
  const bounds=contentBounds(g,count,metrics);
  const expansions=[...new Set([0,Math.min(11,count-1),count-1])].filter(i=>i>=0&&i<count).map(index=>({index,rects:(()=>{
    const active=items[index],reflow=layoutExpandedBlock(g,count,active,metrics);
    return items.map(item=>{ const r=reflow.get(item.instanceId)??item;return [r.x,r.y,r.width,r.height] });
  })()}));
  const cameraInputs=[{x:0,y:0},{x:10000,y:-10000},{x:-10000,y:10000},{x:70,y:-20}];
  const region=searchCameraRegion(items,metrics);
  const cameras=search && count ? cameraInputs.map(input=>({input,output:constrainSearchCamera(input,region,bounds,scene,metrics)})) : [];
  const anchor=initialWallAnchor(g,count,metrics,bounds);
  cases.push({count,width,height,search,tracks,side:expandedCoverSide(metrics),anchor:browseAnchor(scene,metrics),bounds,
    initialAnchor:anchor,cameras,assignment:Array.from({length:count},(_,i)=>assignment.blocks.get(Math.floor(i/12))[i%12]),
    rects:items.map(r=>[r.x,r.y,r.width,r.height]),expansions,
    neighbor:{offset:carouselOffset(1,expandedCoverSide(metrics)),transform:carouselGeometry(1,expandedCoverSide(metrics)).transform}});
}
const rowTraces=[];
for (const deltas of [[-15,-30,-50],[-150,-120],[-600],[30,30],[5],[100,-120]]) {
 const row=new RowMotion({...defaults,commitOnCross:false},300), frames=[];
 row.begin(0); let time=0;
 for(const dx of deltas){time+=16;row.update(dx,time)}
 row.end(time+16);
 for(let i=0;i<60;i++){row.advance(1/60);frames.push({x:row.x,v:row.v,button:row.button.x,height:row.visuals.height,opacity:row.visuals.opacity,mode:row.mode})}
 rowTraces.push({deltas,frames});
}
// Execute the pinned hook's measurement body against bounded DOM measurements.
const scrollingSource = await readFile(path.join(electron, 'src/components/wall/ScrollingText.tsx'), 'utf8');
const constants = [...scrollingSource.matchAll(/const TEXT_SCROLL_\w+ = [^;]+;/g)].map(match => match[0]).join('\n');
const effect = scrollingSource.match(/useLayoutEffect\(\(\) => \{([\s\S]*?)\n  }, \[text\]\);/)[1]
  .replaceAll('container.current!', 'container.current').replaceAll(' as HTMLSpanElement', '');
const measureText = new Function('container', 'ResizeObserver', constants + effect);
const reading = [0, 1, 2, 40, 100, 400].map(overflow => {
  const styles = {}, line = {clientWidth: 200, firstElementChild: {scrollWidth: 200 + overflow}, dataset: {}, style: {setProperty: (key, value) => styles[key] = value}};
  measureText({current: line}, class {observe() {} disconnect() {}});
  return {width: 200, measured: 200 + overflow, active: line.dataset.overflow === 'true', duration: parseFloat(styles['--text-scroll-duration']), easing: styles['--text-scroll-easing']};
});
const target=path.join(root,'Tests/Fixtures/alignment-mainline.json');
await mkdir(path.dirname(target),{recursive:true});
await writeFile(target,JSON.stringify({commit,cases,rowTraces,reading,sortNames:['阿2.wav','阿10.wav','a2.wav','a10.wav','沈.wav','迷.wav','B.wav','b.wav'].sort((a,b)=>a.localeCompare(b,'zh-CN',{numeric:true})),snap:[0,.25,.5,.75,1].map(t=>snapCarouselPosition(.2,1,t)),filter:filterPlaylistTracks({tracks:[{title:'ＬＯＶＥ A',artist:'歌手'},{title:'Love B',artist:'Other'}]},'love 歌手').map(t=>t.title)},null,2)+'\n');
console.log(`Mainline oracle: ${cases.length} cases → ${target}`);
