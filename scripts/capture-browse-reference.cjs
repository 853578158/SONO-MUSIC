// Captures the unmodified Electron product through its existing isolated fixture.
const { app, BrowserWindow } = require('electron');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { execFileSync } = require('node:child_process');
const original = path.resolve(__dirname, '../../sono-player');
const output = path.resolve(process.argv[2]);
const commit = execFileSync('git', ['rev-parse', 'HEAD'], {cwd: original, encoding: 'utf8'}).trim();
if (commit !== 'a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d' || execFileSync('git', ['diff', commit, '--', 'src', 'electron', 'public'], {cwd: original, encoding: 'utf8'}).trim()) throw Error('Reference product changed');
fs.mkdirSync(output, {recursive: true});
app.setPath('userData', path.join(output, 'profile'));
let win, server;
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
app.whenReady().then(async () => {
  const { createServer } = await import(pathToFileURL(path.join(original, 'node_modules/vite/dist/node/index.js')).href);
  server = await createServer({root: original, plugins: [{name: "native-platform-fixture", transform(code, id) { if (id.endsWith("/test/navigation-unified.tsx")) return code.replace("w.sonoDesktop = {", "w.sonoDesktop = { platform: 'darwin',"); }}], server: {host: '127.0.0.1', port: 0}}); await server.listen();
  win = new BrowserWindow({show: false, width: Number(process.argv[3] || 1440), height: Number(process.argv[4] || 900), useContentSize: true, titleBarStyle: 'hidden', webPreferences: {backgroundThrottling: false}});
  const run = code => win.webContents.executeJavaScript(code);
  async function until(code) {
    for (let i = 0; i < 500; i++) { if (await run(code)) return; await wait(20); }
    throw Error('Reference wait timed out: ' + code);
  }
  const states = [];
  async function capture(name) {
    await until(`document.querySelector('.playlist-stage')?.dataset.sourcePhase==='idle' && document.querySelector('.browse-stage')?.getAttribute('aria-busy')==='false'`);
    await until(`[...document.querySelectorAll('.photo-tile')].every(e=>e.getAnimations().every(a=>a.playState!=='running'))`);
    await until(`(()=>{const view=document.querySelector('.wall-viewport');if(!view)return true;const b=view.getBoundingClientRect();return [...view.querySelectorAll('.photo-tile')].every(e=>{const r=e.getBoundingClientRect();const visible=r.right>b.left&&r.left<b.right&&r.bottom>b.top&&r.top<b.bottom;return !visible||e.dataset.expanded==='true'||e.dataset.physicalState==='done'})})()`);
    await wait(80);
    states.push(await run(`(()=>{const s=auditPlayer.getSnapshot(),v=document.querySelector('.browse-stage').getBoundingClientRect();const frames={};for(const e of document.querySelectorAll('.photo-tile')){const r=e.getBoundingClientRect();const key=JSON.parse(e.dataset.track);frames[key[0]+'/'+key[1]]=[r.x-v.x,r.y-v.y,r.width,r.height]}return {name:${JSON.stringify(name)},expanded:s.browse.expandedKey?JSON.parse(s.browse.expandedKey)[1]:null,camera:[s.browse.position.x,s.browse.position.y],frames,viewport:[v.width,v.height]}})()`));
    fs.writeFileSync(path.join(output, name + '.png'), (await win.webContents.capturePage()).toPNG());
    console.log('ELECTRON_REFERENCE', name);
  }
  await win.loadURL(`http://127.0.0.1:${server.httpServer.address().port}/test/navigation-unified.html?layout=wall&count=48&artwork=1`);
  await until('window.auditPlayer && document.querySelector(".layout-button")');
  await capture('01-wall-rest');
  await run('window.referenceA=auditPlayer.getSnapshot().browse.playlist;auditPlayer.expand(referenceA.tracks[5],true)');
  await capture('02-wall-selected');
  await run('document.querySelector(".layout-button").click()'); await capture('03-carousel-selected');
  await run(`auditPlayer.browse({...referenceA,id:'302',title:'用户歌单乙',totalTracks:5,tracks:referenceA.tracks.slice(0,5).map((t,i)=>({...t,mediaId:String(101+i),title:'歌曲 '+(101+i),artists:[{id:'101',name:'歌手乙'}],album:{id:'202',name:'专辑乙'}}))},'root')`);
  await capture('04-carousel-other');
  await run('auditPlayer.browse(referenceA,"root")'); await capture('05-carousel-return');
  await run('document.querySelector(".layout-button").click()'); await capture('06-wall-return');
  await run('document.querySelector(".capsule-open").click()');
  await until('document.querySelector(".source-panel")?.classList.contains("is-open")');
  await wait(450); await capture('07-source-panel');
  const styles = await run(`(()=>{const selectors=['.app','.round-control','.search-input-shell','.playlist-capsule','.capsule-open','.photo-tile.expanded','.photo-copy strong','.photo-copy small','.photo-play','.carousel-caption strong','.carousel-caption small','.carousel-position','.playback-bar','.song-title','.catalog-back','.catalog-identity'];const properties=['color','backgroundColor','backgroundImage','opacity','fontFamily','fontSize','fontWeight','lineHeight','letterSpacing','borderRadius','borderWidth','borderTopColor','borderRightColor','borderBottomColor','borderLeftColor','backdropFilter','boxShadow','width','height','transform','transitionDuration','transitionTimingFunction'];return Object.fromEntries(selectors.map(selector=>{const node=document.querySelector(selector);if(!node)return [selector,null];const style=getComputedStyle(node);return [selector,Object.fromEntries(properties.map(property=>[property,style[property]]))]}))})()`);
  fs.writeFileSync(path.join(output, 'states.json'), JSON.stringify({commit, states, styles, animations: await run('auditAnimations')}, null, 2));
}).then(async () => { win?.destroy(); await server?.close(); app.exit(0); }).catch(async error => { console.error(error); win?.destroy(); await server?.close(); app.exit(1); });
