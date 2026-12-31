/* usetotality.com. T runs through fourteen scenes as the page scrolls; the statue is optional and the page works without it. */
{
const $=s=>document.querySelector(s),$$=s=>[...document.querySelectorAll(s)],still=matchMedia('(prefers-reduced-motion:reduce)').matches;
const cl=v=>Math.max(0,Math.min(1,v)),st=(p,a,b)=>{const t=cl((p-a)/(b-a));return t*t*(3-2*t)},mix=(a,b,m)=>Array.isArray(a)?a.map((q,i)=>mix(q,b[i],m)):a+(b-a)*m;
const cv=$('.stage>canvas'),walk=$('.walk'),stage=$('.stage'),scs=$$('.sc');let mx=0,my=0,gx=0,gy=0,W,H,small;
const rgb=c=>`rgb(${c.map(q=>Math.round(q*255)).join()})`,hex=h=>[1,3,5].map(i=>parseInt(h.slice(i,i+2),16)/255);
let M=null;const START=draw=>{const fit=()=>{W=cv.clientWidth;H=cv.clientHeight;small=W<=760;M?.size(Math.min(devicePixelRatio||1,1.6))};new ResizeObserver(()=>{fit();if(still)draw(0)}).observe(cv);fit();Marble(cv,'/statue.bin.gz').then(q=>{M=q;fit();if(still)draw(0)}).catch(()=>{});
 if(still){draw(0);addEventListener('scroll',()=>draw(0),{passive:true});document.addEventListener('click',()=>setTimeout(()=>draw(9e9),0));return}
 addEventListener('pointermove',e=>{if(e.pointerType==='mouse'){gx=e.clientX/innerWidth*2-1;gy=1-e.clientY/innerHeight*2}},{passive:true});
 const loop=t=>{mx+=(gx-mx)*.05;my+=(gy-my)*.05;draw(t/1000);requestAnimationFrame(loop)};requestAnimationFrame(loop)};
const show=(e,o,y)=>{e.style.visibility=o<.01?'hidden':'visible';e.style.opacity=o;e.style.transform=`translate3d(0,${y||0}px,0)`};

const MAX=13.35,RED=hex('#cf2618'),INK=hex('#0b0b0b'),PAPER=hex('#efece3'),STONE=hex('#e6e5e1'),F=.42;
const vert=(a,b)=>[[-1,0,0,-a],[1,0,0,b]],red={s:1,ink:INK,paper:RED},bw={s:3,ink:INK,paper:PAPER},eng={s:2,ink:INK,paper:PAPER};
/* m: how much marble is in the scene. Most scenes have none; the product carries them. */
const S=[
 {m:1,r:[0,F,0],z:3.35,sh:.12,p:[{c:[[1,0,0,0],[0,-1,0,-.36]],o:[-.42,.05,0]},{c:[[1,0,0,0],[0,1,0,.36]],o:[-.50,-.05,0],...eng},{c:[[-1,0,0,0],[0,-1,0,-.1]],o:[.44,.08,0],...red},{c:[[-1,0,0,0],[0,1,0,.1]],o:[.50,-.03,0],...bw}]},
 {m:1,r:[0,.05,0],z:3.1,sh:.05},{m:1,r:[0,.62,0],z:3.1,sh:.05,slice:.62},
 {m:1,r:[0,F,0],z:3.3,sh:.06,band:RED,p:[{c:[[1,0,0,0]],o:[-.46,0,0]},{c:[[-1,0,0,0]],o:[.46,0,0],...red}]},
 {band:INK},{band:RED},{band:INK},{band:PAPER,w:1},
 {m:1,r:[0,F,0],z:4.3,sh:.06,band:RED,w:1,p:[{o:[-1.12,0,0],...bw},{o:[1.12,0,0],...bw}]},
 {},{},{bg:INK},{bg:RED},{m:1,r:[-.05,F,0],z:3.6,sh:.24}];
const near={r:[0,F,0],z:3.2,sh:.06};S.forEach((s,i)=>{if(!s.r)Object.assign(s,near)});
const band=$('.band'),half=$('.half'),disc=$('.disc'),phs=$$('.ph'),cuts=$$('.cut'),hid=$$('.hid'),btn=$('#allow');let see=0,want=0;
btn.addEventListener('click',()=>{want=1-want;btn.setAttribute('aria-pressed',!!want)});
START(time=>{
 const y=scrollY-walk.offsetTop,T=cl(y/(walk.offsetHeight-H))*MAX;if(y>walk.offsetHeight)return;see+=(want-see)*(still?1:.09);
 const i=Math.min(S.length-1,Math.floor(T+.5)),f=T-i,s=S[i],n=S[Math.min(S.length-1,Math.max(0,f<0?i-1:i+1))],e=st(Math.abs(f),.24,.5)*.5,g=k=>mix(k(s),k(n),e),open=i===0?1-st(f,.05,.44):1-st(Math.abs(f),.2,.46);
 const dk=g(q=>q.bg?1:0),bg=mix(s.bg||STONE,n.bg||STONE,e);stage.style.background=rgb(bg);stage.style.setProperty('--room',rgb(bg));stage.style.color=dk>.5?'#f6f5f1':'#0b0b0b';stage.style.setProperty('--sf',dk>.5?'#efece3':'#0b0b0b');stage.style.setProperty('--sb',dk>.5?'#0b0b0b':'#efece3');
 const am=mix(s.m||0,n.m||0,st(Math.abs(f),.26,.5)*(s.m&&n.m?.5:s.m?1:0)),alive=s.m?am:0;cv.style.visibility=alive<.01?'hidden':'visible';
 if(M&&alive>=.01){const kx=small?.72:1;M.draw({face:F,r:[g(q=>q.r[0])-my*.03,g(q=>q.r[1])+mx*.08+f*.14*(1-open*.6),0],z:g(q=>q.z)*(small?(i===8?1.25:1.3):1),shift:[0,g(q=>q.sh||0)+(small?(i===13?.08:.2):.0)-(1-alive)*.9],light:[-.7+mx*.15,.75,.45],slice:g(q=>q.slice||0),
  pieces:s.p?s.p.map(p=>({...p,m:st(open,0,.45),o:[p.o[0]*open*kx,p.o[1]*open+open*f*(p.o[0]>0?.10:-.10),p.o[2]*open],inside:p.s===1?INK:RED})):[{inside:[.3,.3,.3]}]})}
 band.style.background=rgb(s.band||RED);band.style.transform=`scaleX(${s.band?open*(s.w?1:small?.8:.40):0})`;
 half.style.transform=`translateX(${(1-(1-st(Math.abs(T-10),.22,.46)))*101}%)`;disc.style.transform=`scale(${st(T,12.55,13)*.84})`;
 scs.forEach(c=>{const t=+c.dataset.t,d=T-t;show(c,t===0?1-st(d,.2,.38):t===13?st(d,-.3,-.08):1-st(Math.abs(d),.27,.42),-d*H*.22)});
 phs.forEach(c=>{const t=+c.dataset.t,d=T-t,o=t===0?1-st(d,.3,.46):1-st(Math.abs(d),.32,.45),k=c.classList.contains('pl')?-1:c.classList.contains('pr')?1:0;c.style.visibility=o<.01?'hidden':'visible';c.style.opacity=o;c.style.transform=`translate3d(${mx*-6+k*Math.abs(d)*W*.12}px,${-d*H*.5}px,0)`});
 cuts.forEach(c=>{const d=T-c.dataset.t,o=1-st(Math.abs(d),.30,.44),l=c.classList.contains('l')?-1:1;c.style.visibility=o<.01?'hidden':'visible';c.style.opacity=o;c.style.transform=`translate3d(${l*Math.abs(d)*W*.22+mx*-16}px,${-d*H*(l<0?.9:.28)+my*10}px,0) rotate(${l*1.2-d*4*l}deg)`});
 hid.forEach((c,k)=>c.style.transform=`translateX(${st(see,k*.12,.6+k*.12)*(k%2?-120:120)}%)`);
});
}
