/* vielheit.org: thousands of points move through seven scenes as the page scrolls. */
{
const $=s=>document.querySelector(s), $$=s=>[...document.querySelectorAll(s)];
const still=matchMedia('(prefers-reduced-motion:reduce)').matches;
const cl=v=>Math.max(0,Math.min(1,v)), ease=t=>t*t*(3-2*t), step=(p,a,b)=>ease(cl((p-a)/(b-a)));
let seed=7; const rnd=()=>{seed=(seed*16807)%2147483647;return seed/2147483647};
const gauss=()=>(rnd()+rnd()+rnd()+rnd()-2)/1.15, TAU=6.2832;

const cv=$('canvas'),c=cv.getContext('2d'),stage=$('.stage'),story=$('.story'),scenes=$$('.scene'),N=scenes.length-1;
const names=['Messages','Mail','Calendar','Notes','Photos','Files','Groups','Maps','Music'];
const tags=names.map(n=>{const e=document.createElement('span');e.className='tag';e.textContent=n;stage.append(e);return e});
/* nine places spread evenly over a globe */
const globe=names.map((_,i)=>{const y=1-(i+.5)/9*2,r=Math.sqrt(1-y*y),a=i*2.39996;return[Math.cos(a)*r,y,Math.sin(a)*r]});
/* lines of writing: [left, width, row] */
const ROWS=13,words=[];
for(let j=0;j<ROWS;j++){let x=0;const end=j%5===4?.45:.93+rnd()*.07;while(x<end-.03){const w=Math.min(.05+rnd()*.13,end-x);words.push([x,w,j]);x+=w+.025}}
const total=words.reduce((n,w)=>n+w[1],0);

let W,H,D,small,pts=[],cx,cy,Q,ex,ey,R,cr,cen=[],mx=0,my=0,tx=0,ty=0,allowed=-99,T=0;
function size(){
  W=stage.clientWidth;H=stage.clientHeight;D=Math.min(devicePixelRatio||1,2);small=W<=700;
  cv.width=W*D;cv.height=H*D;
  const m=Math.min(W,H);
  cx=small?W/2:W*.735;cy=small?H*.31:H*.5;Q=small?Math.min(W*.38,H*.2):Math.min(H*.36,W*.215);
  ex=W/2;ey=H/2;R=small?W*.4:m*.37;cr=m*(small?.085:.075);
  const cols=small?64:112,rows=small?40:46,side=Math.floor(Math.sqrt(cols*rows));seed=7;pts=[];
  for(let j=0;j<rows;j++)for(let i=0;i<cols;i++){
    const n=pts.length,a=rnd()*TAU;let q=rnd()*total,w=0;while(w<words.length-1&&q>words[w][1])q-=words[w++][1];
    pts.push({u:(i+.5)/cols*2-1,d:j/rows,k:(rnd()*9)|0,k2:(rnd()*9)|0,link:rnd()<.42,x:gauss(),y:gauss(),z:gauss(),a,s:rnd(),e:rnd(),b:.45+rnd()*.55,
      wx:(words[w][0]+q)*2-1,wy:(words[w][2]+.5+(rnd()-.5)*.42)/ROWS*2-1,
      gx:(n%side+.5)/side*2-1,gy:(((n/side|0)%side)+.5)/side*2-1,
      far:-Math.log(1-rnd()*.985)*.13*(1.1+.55*Math.sin(a*2+.6)+.3*Math.sin(a*5))});
  }
}
/* where a point sits in each scene; writes x, y, size, brightness */
const form=[
(o,t,q)=>{const z=1+(1-o.d)*(1-o.d)*7,w=Math.sin(o.u*7+t*.5+o.d*4)*.5+Math.sin(o.u*3.1-t*.33+o.d*9)*.7;
  q[0]=W/2+o.u*W*2.3/z-mx*34/z;q[1]=H*.5+H*.62/z-w*H*.128/z-my*12/z;q[2]=2.7/z+.6;q[3]=cl(1.3/z+.24)},
(o,t,q)=>{const e=cen[o.k],a=t*.22+o.k,C=Math.cos(a),S=Math.sin(a),Z=o.x*S+o.z*C;
  q[0]=e[0]+(o.x*C-o.z*S)*cr;q[1]=e[1]+o.y*cr;q[2]=1.05+Z*.5;q[3]=cl(.62+Z*.45)},
(o,t,q)=>{const g=globe[o.k];let x=g[0],y=g[1],z=g[2];
  if(o.link){const h=globe[o.k2===o.k?(o.k+1)%9:o.k2],f=(o.e+t*.05)%1;x+=(h[0]-x)*f;y+=(h[1]-y)*f;z+=(h[2]-z)*f}
  else{x+=o.x*.15;y+=o.y*.15;z+=o.z*.15}
  const a=t*.16+mx*.3,C=Math.cos(a),S=Math.sin(a),X=x*C-z*S,Z=x*S+z*C,f=1/(1.25-Z*.22);
  q[0]=cx+X*Q*1.3*f;q[1]=cy+y*Q*1.3*f;q[2]=o.link?1:1.3+Z*.5;q[3]=cl((o.link?.42:.72)+Z*.34)},
(o,t,q)=>{const v=step(T,2.96+o.s*.12,3.1+o.s*.12),fl=Math.abs(Math.sin(o.a*9+t*(.4+o.e)))**3,J=2.4/Math.sqrt(pts.length);
  q[0]=cx+(o.wx+(o.gx+(o.e-.5)*J*1.6-o.wx)*v)*Q;q[1]=cy+(o.wy+(o.gy+(o.b-.72)*J*3-o.wy)*v)*Q*1.05;q[2]=1.35+fl*v*.9;q[3]=.85+(.12+fl*.88-.85)*v},
(o,t,q)=>{const z=1/(1.5-o.gy*.55),r=Math.hypot(o.gx,o.gy),age=t-allowed,w=age-r*1.1;
  const h=w>0?Math.sin(w*5)*Math.exp(-w*.75)*.2:0;
  q[0]=cx+o.gx*Q*1.75*z;q[1]=cy+(o.gy*.62*z+.02-h)*Q*1.25;q[2]=1.5*z+.25;q[3]=cl(.34+z*.3+Math.abs(h)*4)},
(o,t,q)=>{q[0]=(o.gx*.5+.5+o.gy/pts.length**.5*.5)*W;q[1]=H*.6+(o.s-.5)*1.4;q[2]=1.5;q[3]=.8},
(o,t,q)=>{const a=o.a+t*.03,r=R*(1.004+o.far);
  q[0]=ex+Math.cos(a)*r;q[1]=ey+Math.sin(a)*r;q[2]=.85;q[3]=cl(1-o.far*1.6)*o.b}
];
const A=[0,0,0,0],B=[0,0,0,0];
function draw(t){
  T=cl((scrollY-story.offsetTop)/(story.offsetHeight-H))*N;
  mx+=(tx-mx)*.06;my+=(ty-my)*.06;
  const op=scenes.map((s,i)=>1-step(Math.abs(T-i),.27,.4));
  scenes.forEach((s,i)=>{s.style.opacity=op[i];s.style.visibility=op[i]<.01?'hidden':'visible';
    if(!still&&i&&i<N)s.firstElementChild.style.transform=`translateY(${(i-T)*H*.16}px)`});
  if(!still)scenes[0].firstElementChild.style.transform=`translate3d(${mx*-12}px,${T*H*-.15}px,0)`;
  if(scrollY>story.offsetTop+story.offsetHeight)return;
  c.setTransform(D,0,0,D,0,0);c.clearRect(0,0,W,H);
  const rx=W*(small?.33:.37),ry=H*(small?.34:.35);
  cen=names.map((n,i)=>{const a=i/9*TAU-1.5708+Math.sin(t*.12)*.05;return[ex+Math.cos(a)*rx-mx*16,ey+Math.sin(a)*ry-my*10]});
  tags.forEach((e,i)=>{e.style.opacity=op[1];e.style.transform=`translate(${cen[i][0]}px,${cen[i][1]+cr*1.25}px) translateX(-50%)`});
  const g=step(T,5.62,5.9);
  if(g>0){
    const q=c.createRadialGradient(ex,ey,R*.96,ex,ey,R*2.3);
    q.addColorStop(0,`rgba(255,255,255,${.5*g})`);q.addColorStop(.12,`rgba(225,225,235,${.2*g})`);q.addColorStop(1,'rgba(200,200,215,0)');
    c.fillStyle=q;c.fillRect(0,0,W,H);
    c.fillStyle='#08080a';c.globalAlpha=g;c.beginPath();c.arc(ex,ey,R,0,TAU);c.fill();c.globalAlpha=1;
  }
  const i=Math.min(N-1,T|0),f=T-i,top=stage.getBoundingClientRect().top;
  const holes=op[0]>.01?[scenes[0].lastElementChild].map(e=>{const b=e.getBoundingClientRect();return[b.left,b.top-top,b.right,b.bottom-top]}):[];
  c.fillStyle='#fff';
  for(const o of pts){
    const m=step(f,.3+o.s*.14,.56+o.s*.14);
    let P=A;if(m<1)form[i](o,t,A);
    if(m>0){form[i+1](o,t,B);if(m===1)P=B;else{
      const dx=B[0]-A[0],dy=B[1]-A[1],s=Math.sin(m*3.1416)*.16;
      A[0]+=dx*m-dy*s;A[1]+=dy*m+dx*s;A[2]+=(B[2]-A[2])*m;A[3]+=(B[3]-A[3])*m}}
    const x=P[0],y=P[1];let al=P[3];
    if(x<-4||x>W+4||y<-4||y>H+4)continue;
    for(const h of holes)al*=1-op[0]*(1-step(Math.hypot(Math.max(h[0]-x,0,x-h[2]),Math.max(h[1]-y,0,y-h[3])),6,70));
    if(al<.02)continue;
    const r=Math.max(.6,P[2]*1.25);c.globalAlpha=al;c.fillRect(x-r/2,y-r/2,r,r);
  }
  c.globalAlpha=1;
  const l=step(T,5.8,5.97);
  if(l>0){const a=-.72,x=ex+Math.cos(a)*R,y=ey+Math.sin(a)*R,q=c.createRadialGradient(x,y,0,x,y,R*.5);
    for(const[s,v]of[[0,1],[.06,.9],[.13,.34],[.3,.12],[.6,.03],[1,0]])q.addColorStop(s,`rgba(255,255,255,${v*l})`);
    c.fillStyle=q;c.fillRect(x-R*.5,y-R*.5,R,R)}
}
const ro=new ResizeObserver(()=>{size();if(still)draw(0)});ro.observe(stage);size();
if(still){addEventListener('scroll',()=>draw(0),{passive:true});draw(0)}
else{
  $('#allow').addEventListener('click',()=>{allowed=performance.now()/1000});
  addEventListener('pointermove',e=>{if(e.pointerType==='mouse'){tx=e.clientX/innerWidth*2-1;ty=e.clientY/innerHeight*2-1}},{passive:true});
  const loop=t=>{draw(t/1000);requestAnimationFrame(loop)};requestAnimationFrame(loop);
}
}
