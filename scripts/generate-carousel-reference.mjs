// Independent oracle: only the pinned Electron production controller computes expectations.
import {execFileSync} from 'node:child_process';
import {writeFile} from 'node:fs/promises';
import {CarouselMotion} from '../../sono-player/src/layout/carouselMotion.ts';
const root = new URL('../', import.meta.url);
const original = new URL('../../sono-player/', import.meta.url);
const commit = execFileSync('git',['rev-parse','HEAD'],{cwd:original,encoding:'utf8'}).trim();
if(commit!=='a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d'||execFileSync('git',['diff',commit,'--','src','electron','public'],{cwd:original,encoding:'utf8'}).trim()) throw Error('Pinned source changed');
const cases=[];
for(const interval of [1000/60,1000/120]) for(const scenario of ['axis','hold-inertia','tail-reverse','wheel','drag','resize','navigation','outside','cancel','reduced']) {
 let now=0,id=0,sequence=0,actions=[],commits=[],tasks=new Map(),motion;
 const save=(type,extra={})=>actions.push({type,at:now/1000,...extra,snapshot:motion.snapshot(),commits:[...commits]});
 const add=(run,at,type)=>{const key=++id;tasks.set(key,{run,at,type});return key};
 const clock={now:()=>now,frame:run=>add(()=>run(now),(Math.floor(now/interval+1e-7)+1)*interval,'tick'),cancelFrame:id=>tasks.delete(id),timer:(run,ms)=>add(run,now+ms,'expire'),cancelTimer:id=>tasks.delete(id)};
 motion=new CarouselMotion({position:10.2,count:100,side:400,clock,paint:(s,settled)=>{if(settled)commits.push(s.position)}});
 function advance(ms){let end=now+ms;for(;;){let task=[...tasks].sort((a,b)=>a[1].at-b[1].at||a[0]-b[0])[0];if(!task||task[1].at>end)break;now=task[1].at;tasks.delete(task[0]);task[1].run();save(task[1].type);if(actions.length>10000)throw Error("Clock did not advance")}now=end}
 const send=(values={},hit=true)=>{let event={gesture:1,sequence:++sequence,timestamp:now,kind:'trackpad',finger:'none',momentum:'none',dx:0,dy:0,x:100,y:100,...values};motion.native(event,hit);save('native',{input:{...event,timestamp:event.timestamp/1000,trackpad:event.kind==='trackpad'},hit})};
 const call=(type,args=[])=>{motion[type](...args);save(type,{args})};
 if(scenario==='axis'){send({finger:'begin'});send({finger:'update',dx:3,dy:2});advance(20);send({finger:'update',dx:1,dy:-999});advance(100);send({finger:'update',dx:-5,dy:500});send({finger:'end'});advance(40);send({momentum:'begin',dx:5,dy:-300});advance(20);send({momentum:'end'});advance(500)}
 if(scenario==='hold-inertia'){send({finger:'begin',dy:180});advance(1000);send({finger:'end',dy:3});advance(40);send({momentum:'begin',dy:50});advance(20);send({momentum:'update',dy:5});send({momentum:'end',dy:1});advance(500)}
 if(scenario==='tail-reverse'){send({finger:'begin',dx:120});send({finger:'end'});advance(500);send({momentum:'update',dx:100});send({finger:'begin',gesture:1});send({finger:'begin',gesture:2,dx:-50});advance(10);send({sequence:1,finger:'update',gesture:1,dx:1000});send({finger:'end',gesture:2});advance(500)}
 if(scenario==='wheel'){send({kind:'wheel',dx:20});send({kind:'wheel',dx:100000});send({kind:'wheel',dx:-80});advance(160);send({kind:'wheel',dy:-100000});advance(500)}
 if(scenario==='drag'){call('beginDrag');call('drag',[12]);call('drag',[200]);advance(40);call('drag',[230]);call('endDrag');call('endDrag');advance(50);call('beginDrag');call('drag',[-40]);call('endDrag');advance(500)}
 if(scenario==='resize'){send({finger:'begin',dy:60});call('configure',[140,600,false]);advance(40);send({finger:'update',dy:80});call('configure',[8,320,false]);send({finger:'end'});advance(500)}
 if(scenario==='navigation'){call('navigate',[90]);advance(80);call('navigate',[30]);advance(40);send({finger:'begin',gesture:2,dx:-60});advance(25);call('blur');advance(500);call('navigate',[0]);call('close');advance(400)}
 if(scenario==='outside'){send({finger:'begin',dx:30},false);send({finger:'update',dx:90});send({finger:'end'});advance(500);send({gesture:2,finger:'begin',dy:30});send({gesture:2,finger:'cancel'});advance(500)}
 if(scenario==='cancel'){send({finger:'begin',dx:40});send({finger:'cancel',dx:20});send({finger:'end',dx:100});advance(400);send({gesture:2,finger:'begin',dy:45});advance(10);call('close');send({gesture:2,momentum:'begin',dy:80});advance(500)}
 if(scenario==='reduced'){call('configure',[100,400,true]);send({finger:'begin',dy:100});send({finger:'end'});advance(200);call('navigate',[99,false]);advance(30)}
 cases.push({name:`${scenario}@${interval}`,actions});
}
const out=new URL('Tests/Fixtures/carousel-motion-mainline.json',root);
await writeFile(out,JSON.stringify({commit,cases},null,2)+'\n');
console.log('Pinned controller cases:',cases.length,'actions:',cases.reduce((n,c)=>n+c.actions.length,0));
