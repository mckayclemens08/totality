/* A pair of glasses drawn in points: turns slowly, drag to spin. Units are millimetres. */
{
const cv=document.querySelector('.glasses'),night=matchMedia('(prefers-color-scheme:dark)');
const still=matchMedia('(prefers-reduced-motion:reduce)').matches,c=cv.getContext('2d'),TAU=Math.PI*2;
let seed=11;const rnd=()=>{seed=(seed*16807)%2147483647;return seed/2147483647};
const pts=[];let W,H,D,small;
const bow=x=>-x*x/330;                       // the front curves round the face
/* aviator lens: a teardrop through these points, wide at the brow, low towards the cheek; [out from the nose, up] */
const drop=[[14,15.5],[33,19],[54,16.5],[63.5,6],[61,-11],[47,-26],[30,-26.5],[15,-12],[8.5,4]],mid=[36,-2];
const lens=(t,s,q=1)=>{const n=drop.length,u=((t%1+1)%1)*n,i=u|0,f=u-i,P=k=>drop[(i+k+n)%n];
  const v=[0,1].map(m=>{const p=P(-1)[m],a=P(0)[m],b=P(1)[m],e=P(2)[m];return a+.5*f*(b-p+f*(2*p-5*a+4*b-e+f*(3*(a-b)+e-p)))});
  return[s*(mid[0]+(v[0]-mid[0])*q),mid[1]+(v[1]-mid[1])*q]};
const add=(p,n,kind)=>pts.push({p,n,kind,s:rnd(),j:rnd(),a:rnd()*TAU,h:rnd()*2-1,far:.6+rnd()*1.1});
/* a tube along a path; w and h are its half thickness across and up */
const tube=(path,count,w,h,kind)=>{for(let i=0;i<count;i++){
  const t=(i+rnd())/count,e=.002,a=path(t),b=path(Math.min(1,t+e)),z=path(Math.max(0,t-e));
  let d=[b[0]-z[0],b[1]-z[1],b[2]-z[2]];const L=Math.hypot(...d);d=d.map(v=>v/L);
  let r=kind==='temple'?[0,1,0]:[0,0,1];let k=d[0]*r[0]+d[1]*r[1]+d[2]*r[2];r=r.map((v,q)=>v-k*d[q]);k=Math.hypot(...r);r=r.map(v=>v/k);
  const o=[d[1]*r[2]-d[2]*r[1],d[2]*r[0]-d[0]*r[2],d[0]*r[1]-d[1]*r[0]];
  const f=rnd()*TAU,q=.6,sg=v=>Math.sign(v)*Math.abs(v)**q,C=sg(Math.cos(f)),S=sg(Math.sin(f)),hh=typeof h==='function'?h(t):h,ww=typeof w==='function'?w(t):w;
  const n=[0,1,2].map(m=>o[m]*C+r[m]*S),l=Math.hypot(...n);
  add([0,1,2].map(m=>a[m]+o[m]*C*ww+r[m]*S*hh),n.map(v=>v/l),kind)}};
function build(){
  pts.length=0;seed=11;const k=small?.8:1.55,n=v=>Math.round(v*k);
  for(const s of[-1,1]){
    tube(t=>{const[x,y]=lens(t,s,1.02);return[x,y,bow(x)]},n(1500),.85,1,'rim');
    tube(t=>{const x=s*(62.5+t*7);return[x,11.5-t*.4,bow(x)-t*t*5]},n(110),1.5,1.1,'rim');
    tube(t=>{const b=Math.max(0,(t-.7)/.3),z=-17-t*122+b*b*4;return[s*(70+Math.sin(t*3)*2.5-b*4),11-b*b*25,z]},n(900),t=>.75+Math.max(0,t-.7)*2.2,t=>1.35+Math.max(0,t-.7)*3,'temple');
    tube(t=>[s*(10.5-Math.sin(t*3.14)*1.5),-1-t*5,-1-t*5.5],n(45),.5,.5,'rim');
    for(let i=0;i<n(75);i++){const a=rnd()*TAU,z=rnd()*2-1,r=Math.sqrt(1-z*z),v=[Math.cos(a)*r,Math.sin(a)*r,z];
      add([s*(9+v[0]*1.2-v[1]*.9),-7+v[1]*5,-7+v[2]*2.4],v,'rim')}
    for(let i=0;i<n(620);i++){const[X,y]=lens(rnd(),s,Math.sqrt(rnd())*.97);add([X,y,bow(X)+.4],[0,0,1],'lens')}
  }
  tube(t=>{const x=(t*2-1)*17;return[x,17+(1-(x/17)**2)*1.4,bow(x)+.8]},n(260),.85,1,'rim');
  tube(t=>{const x=(t*2-1)*9;return[x,5+(1-(x/9)**2)*2.8,bow(x)+.4]},n(140),.8,.95,'rim');
}
let turn=-.62,tilt=.16,spin=0,drag=null,born=null,last=0,seen=false;
function size(){const w=cv.clientWidth,h=cv.clientHeight;if(!w||!h)return;W=w;H=h;D=Math.min(devicePixelRatio||1,2);cv.width=W*D;cv.height=H*D;
  const s=W<=700;if(s!==small||!pts.length){small=s;build()}}
function draw(t){
  if(!W)return;
  const dark=night.matches,Q=Math.min(W/(small?238:232),H/(small?125:118)),C=Math.cos(turn),S=Math.sin(turn),ct=Math.cos(tilt),st=Math.sin(tilt),age=still?9:t-born;
  c.setTransform(D,0,0,D,0,0);c.clearRect(0,0,W,H);c.fillStyle=getComputedStyle(cv).color;
  for(const o of pts){
    const x0=o.p[0],y0=o.p[1]+3,z0=o.p[2]+50;
    const X=x0*C+z0*S,Z1=-x0*S+z0*C,Y=y0*ct-Z1*st,Z=y0*st+Z1*ct,f=430/(430-Z);
    const nz1=-o.n[0]*S+o.n[2]*C,nx=o.n[0]*C+o.n[2]*S,ny=o.n[1]*ct-nz1*st,nz=o.n[1]*st+nz1*ct;
    let x=W/2+X*Q*f,y=H/2-Y*Q*f,al,r;
    if(o.kind==='lens'){const g=Math.max(0,1-Math.abs(((o.p[0]*.8+o.p[1]*.6+turn*95)%130+130)%130-65)/16);al=(dark?.13:.2)+.5*g*Math.abs(nz);r=.95}
    else{const lit=Math.max(0,nx*-.35+ny*.55+nz*.76);al=nz>0?(dark?.36:.5)+.64*lit:(dark?.13:.2);r=(nz>0?1.35:1)*f}
    al*=Math.min(1,Math.max(.35,.78+Z/190));
    const m0=Math.min(1,Math.max(0,(age-o.s*.7)/1.7)),m=1-(1-m0)**3;
    if(m<1){x+=(Math.cos(o.a)*W*.42*o.far+W*.1*o.h)*(1-m);y+=Math.sin(o.a+m*1.4)*H*.4*o.far*(1-m);al=al*m+.3*(1-m)*Math.min(1,age*2)}
    if(!still&&o.kind!=='lens'){x+=Math.sin(t*.9+o.a)*.35;y+=Math.cos(t*.8+o.a*2)*.35}
    r=Math.max(.7,r*(small?1.05:1.3));c.globalAlpha=Math.min(1,al);c.fillRect(x-r/2,y-r/2,r,r);
  }
  c.globalAlpha=1;
}
new ResizeObserver(()=>{size();if(still)draw(0)}).observe(cv);size();
cv.addEventListener('pointerdown',e=>{drag=[e.clientX,e.clientY];spin=0;cv.setPointerCapture(e.pointerId)});
cv.addEventListener('pointermove',e=>{if(!drag)return;const d=(e.clientX-drag[0])*.009;turn+=d;spin=d;if(e.pointerType==='mouse')tilt=Math.max(-.5,Math.min(.8,tilt+(e.clientY-drag[1])*.005));drag=[e.clientX,e.clientY];if(still)draw(0)});
for(const n of['pointerup','pointercancel'])cv.addEventListener(n,()=>{drag=null});
if(still){draw(0);night.addEventListener('change',()=>draw(0))}else{
  const loop=ms=>{if(!seen)return;const t=ms/1000,dt=Math.min(.05,t-last);last=t;if(born===null)born=t;
    if(!drag){turn+=dt*.42+spin;spin*=.94;tilt+=(.16-tilt)*.02}draw(t);requestAnimationFrame(loop)};
  new IntersectionObserver(e=>{const v=e[e.length-1].isIntersecting;if(v&&!seen){seen=true;last=performance.now()/1000;requestAnimationFrame(loop)}else seen=v},{threshold:.15}).observe(cv);
}
}
