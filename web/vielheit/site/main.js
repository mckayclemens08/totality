/* Vielheit: every scene is printed in dots by one shader. T runs 0 to 6 with the scroll. */
(()=>{
const $=s=>document.querySelector(s),$$=s=>[...document.querySelectorAll(s)],still=matchMedia('(prefers-reduced-motion:reduce)').matches;
const cl=v=>Math.max(0,Math.min(1,v)),st=(p,a,b)=>{const t=cl((p-a)/(b-a));return t*t*(3-2*t)},mix=(a,b,m)=>a+(b-a)*m;
const cv=$('.ink'),src=$('.src'),walk=$('.walk'),stage=$('.stage'),scs=$$('.sc'),btn=$('#allow'),gl=cv.getContext('webgl2',{antialias:false}),plain=()=>document.documentElement.classList.add('flat');
if(!gl)return plain();
cv.addEventListener('webglcontextlost',e=>e.preventDefault());cv.addEventListener('webglcontextrestored',()=>location.reload());
let mx=0,my=0,gx=0,gy=0,W,H,D,small,M=null,wave=-99,on=0;
const names=['Messages','Photos','Mail','Calendar','Notes','Files','Tasks','Maps','Music','News','Groups','Health'];
const labs=names.map(n=>{const e=document.createElement('span');e.className='lab';e.textContent=n;stage.append(e);return e});
/* x, y, radius, depth; heights of the screen from the middle of the picture */
const wide=[[-.08,.12,.17,.2],[.24,.205,.105,.7],[-.40,.25,.085,.5],[.44,.04,.13,.35],[-.64,.07,.07,1],[.03,-.21,.095,.9],[.24,-.07,.07,.4],[.66,.20,.09,.8],[.70,-.13,.11,.55],[-.33,.02,.062,.3],[.44,-.28,.085,1],[.21,-.40,.075,.6]];
const tall=[[-.10,.20,.082,.2],[.10,.24,.052,.7],[.16,.12,.05,.5],[.03,.08,.062,.35],[-.15,.07,.042,1],[-.05,-.04,.048,.9],[.09,-.03,.044,.4],[-.17,-.06,.046,.8],[.17,-.01,.040,.55],[.01,-.15,.046,.3],[.14,-.13,.056,1],[-.12,-.17,.054,.6]];
const P=gl.createProgram(),sh=(t,s)=>{const o=gl.createShader(t);gl.shaderSource(o,s);gl.compileShader(o);if(!gl.getShaderParameter(o,gl.COMPILE_STATUS))console.error(gl.getShaderInfoLog(o));gl.attachShader(P,o)};
sh(gl.VERTEX_SHADER,`#version 300 es
void main(){vec2 p=vec2(gl_VertexID==1?3.:-1.,gl_VertexID==2?3.:-1.);gl_Position=vec4(p,0,1);}`);
sh(gl.FRAGMENT_SHADER,`#version 300 es
precision highp float;out vec4 o;uniform vec2 R,Q;uniform float T,cy,tm,wv,big,k,sm,split,band,face,px;uniform vec3 d[12];uniform vec4 K[3];uniform sampler2D F,X;
const vec3 INK=vec3(.043),STONE=vec3(.902,.898,.882),RED=vec3(.812,.149,.094);
float h(vec2 p){return fract(sin(dot(p,vec2(41.3,289.1)))*43758.5);}
float cell(vec2 p,float c,float a,out vec2 m){mat2 r=mat2(cos(a),-sin(a),sin(a),cos(a));vec2 q=r*p/c,i=floor(q)+.5;m=(i*c)*r;return length(q-i);}
float disc(float l,float r,float c){return 1.-smoothstep(-px/c,px/c,l-r);}
float clr(vec2 p){float a=1.;for(int i=0;i<3;i++){vec2 q=max(K[i].xy-p,p-K[i].zw);a*=smoothstep(.0,.10,length(max(q,0.)));}return a;}
float word(vec2 p,vec2 s){vec2 u=p/s+.5;return any(lessThan(u,vec2(0)))||any(greaterThan(u,vec2(1)))?0.:texture(X,vec2(u.x,1.-u.y)).r;}
void main(){float asp=R.x/R.y;vec2 p=(gl_FragCoord.xy-vec2(R.x*.5,R.y*(1.-cy)))/R.y;vec3 c=STONE;vec2 m;
 if(T<2.8){
  /* a red plate behind, printed a little out of line */
  float b=step(abs(p.x),band)*(sm>.5?step(-.30,p.y)*step(p.y,cy-.075):1.);c=mix(c,RED,b);
  float g=.030,l=cell(p+Q*.02+vec2(0,T*.16),g,.52,m),v=1.-smoothstep(.0,.95,length(m-vec2(.0,.0)));
  float ro=st0(T)*.40*smoothstep(.25,.95,length(m)/max(asp*.5,.5))*clr(m-Q*.02-vec2(0,T*.16));c=mix(c,RED,disc(l,ro,g)*step(.02,ro));
  float e=9.,n=9.;int w=0;for(int i=0;i<12;i++){float a=length(p-d[i].xy)-d[i].z;if(a<n){n=a;w=i;}float q=max(k-abs(e-a),0.)/max(k,1e-4);e=min(e,a)-q*q*k*.25;}
  vec3 ic=w==3?mix(RED,INK,smoothstep(1.22,1.38,T)):INK;c=mix(c,ic,1.-smoothstep(-px,px,e));
  if(face>.01){float z=sm>.5?.0052:.0060;l=cell(p,z,.785,m);vec2 u=m/(sm>.5?asp*.88:.70)+.5;vec4 f=texture(F,vec2(u.x,1.-u.y))*smoothstep(.0,.10,u.y)*step(u.y,.99);float y=dot(f.rgb,vec3(.333));y=pow(clamp((y-.12)/.80,0.,1.),1.9)*f.a;
   c=mix(c,STONE,disc(l,min(sqrt(y)*.68,.64)*face,z)*step(.02,y)*step(e,-.004));}
 }else if(T<4.9){
  float ax=sm>.5?p.y-.02:-p.x-p.y*.16,half_=sm>.5?.5:asp*.5;bool L=ax>split;float z=sm>.5?.0062:.0098;float l=cell(p,z,0.,m);
  vec2 ct=sm>.5?vec2(0,L?.150:-.13):vec2(L?-asp*.25:asp*.25,.03),s=sm>.5?vec2(asp*.9,asp*.45):vec2(asp*.44,asp*.22);
  vec2 a=m;if(!L){float t=floor(tm*2.+h(m)*9.);a=m+(vec2(h(m*7.+t),h(m*3.+t*1.7))-.5)*vec2(s.x*.9,s.y*.55);}
  float fade=1.-smoothstep(3.25,3.6,T);float t=word(a-ct,s)*fade;if(!L)t*=1.-smoothstep(s.y*.40,s.y*.5,abs(m.y-ct.y));
  vec3 bg=L?STONE:INK,fg=L?INK:STONE;c=mix(bg,fg,disc(l,t*.52,z)*step(.02,t));
  /* the sheet of dots that waits for an answer, then closes up into solid ink */
  float u=smoothstep(3.55,3.9,T);if(u>0.&&L){z=.034;l=cell(p,z,0.,m);float D=length(m),w=tm-wv-D*1.5,r=.10+.06*sin(D*22.-tm*1.3);if(w>0.)r=mix(r,.34,smoothstep(0.,.35,w))+exp(-w*2.)*sin(w*9.)*.16;
   float q=smoothstep(4.38+D*.12,4.72+D*.12,T);r=mix(r*clr(m),.76,q);c=mix(c,INK,disc(l,r*u,z));}
 }else{
  float z=.044,l=cell(p,z,.785,m),D=length(m);c=INK;float q=smoothstep(5.35+D*.16,5.68+D*.16,T);c=mix(c,RED,disc(l,q*.78,z)*step(.01,q));
  if(q>.5){z=.022;l=cell(p+vec2(0,(T-6.)*.3)+Q*.01,z,.785,m);float y=m.y+cy-1.,r=smoothstep(-.42,.08,m.y-(1.-1.)-.02+.0*y)*.70*smoothstep(5.65,5.95,T);c=mix(c,INK,disc(l,r,z)*step(.02,r));}
 }
 o=vec4(c,1);}`.replace('void main(){float asp','float st0(float t){return smoothstep(.15,.8,t)*(1.-smoothstep(1.3,1.7,t));}\nvoid main(){float asp'));
gl.linkProgram(P);if(!gl.getProgramParameter(P,gl.LINK_STATUS))return plain();gl.useProgram(P);gl.bindVertexArray(gl.createVertexArray());
const U=new Proxy({},{get:(o,n)=>o[n]??=gl.getUniformLocation(P,n)});
const tex=(unit)=>{const t=gl.createTexture();gl.activeTexture(gl.TEXTURE0+unit);gl.bindTexture(gl.TEXTURE_2D,t);for(const[a,b]of[[gl.TEXTURE_MIN_FILTER,gl.LINEAR],[gl.TEXTURE_MAG_FILTER,gl.LINEAR],[gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE],[gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE]])gl.texParameteri(gl.TEXTURE_2D,a,b);gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,1,1,0,gl.RGBA,gl.UNSIGNED_BYTE,null);return t};
tex(0);tex(1);gl.uniform1i(U.F,0);gl.uniform1i(U.X,1);
const words=()=>{const c=document.createElement('canvas');c.width=1024;c.height=512;const x=c.getContext('2d');x.fillStyle='#000';x.fillRect(0,0,1024,512);x.fillStyle='#fff';x.textAlign='center';x.textBaseline='middle';x.font='800 168px Geist, sans-serif';x.letterSpacing='-4px';['Dinner with','Priya, Friday','at 7:00.'].forEach((s,i)=>x.fillText(s,512,92+i*164,1000));gl.activeTexture(gl.TEXTURE1);gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,c)};
const show=(e,o,y)=>{e.style.visibility=o<.01?'hidden':'visible';e.style.opacity=o;e.style.transform=`translate3d(0,${y||0}px,0)`};
function draw(t){
 const y=scrollY-walk.offsetTop,T=cl(y/(walk.offsetHeight-H))*6.25;if(y>walk.offsetHeight)return;
 const cy=small?.34:.40,asp=W/H,L=small?tall:wide,a0=st(T,.12,.82),m=st(T,1.34,1.78),grow=st(T,2.42,2.78),R0=small?asp*.43:.37,R2=small?asp*.42:.335,d=new Float32Array(36);
 L.forEach((q,i)=>{const sx=small?1:asp/1.6,f=still?0:Math.sin(t*.5+i*2.1)*.006,far=3.4+q[3];let x=q[0]*sx+mx*.02*q[3],z=q[1]+f-(T-1)*-.16*q[3]+my*.012*q[3],r=q[2];
  if(i){x=mix(x*far,x,a0);z=mix(z*far+.2,z,a0)}else{x=mix(0,x,a0);z=mix(cy-.5,z,a0);r=mix(R0,r,a0)}
  x=mix(x,0,m);z=mix(z,0,m);r=mix(r*(i?st(T,.06,.35):1),i?R2*.6:R2,m)+grow*2.2;d.set([x,z,r],i*3);
  const lo=st(T,.62,.85)*(1-st(T,1.3,1.45)),e=labs[i];e.style.visibility=lo<.01?'hidden':'visible';e.style.opacity=lo;e.style.transform=`translate(${W/2+x*H}px,${H*cy-z*H}px) translate(-50%,-50%)`});
 const face=M?st(T,1.72,1.95):0;
 if(face>0&&T<2.8){M.draw({face:0,r:[.02-my*.05,-1.02+(T-2)*.5+mx*.2,0],z:2.95+grow*.3,shift:[.02,-.07],light:[-.80+mx*.35,.75,.60],key:[.90,.90,.90],amb:[.05,.05,.05],rim:[.02,.02,.02],pieces:[{inside:[.04,.04,.04]}]});gl.activeTexture(gl.TEXTURE0);gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,src)}
 const half=small?.62:asp*.5+.12,s3=T<3?mix(half,small?0:0,st(T,2.74,2.95)):mix(0,-half-.1,st(T,3.28,3.62));
 gl.uniform2f(U.R,cv.width,cv.height);gl.uniform2f(U.Q,mx,my);gl.uniform1f(U.T,T);gl.uniform1f(U.cy,cy);gl.uniform1f(U.tm,still?0:t);gl.uniform1f(U.wv,on?(still?-99:wave):1e9);gl.uniform1f(U.k,.16*Math.sin(m*Math.PI));gl.uniform1f(U.sm,small?1:0);gl.uniform1f(U.split,s3);gl.uniform1f(U.band,(small?asp*.38:asp*.135)*st(T,1.45,1.85));gl.uniform1f(U.face,face);gl.uniform1f(U.px,1/cv.height);gl.uniform3fv(U.d,d);
 const Z=new Float32Array(12),box=(k,e)=>{if(!e)return Z.set([9,9,9,9],k*4);const b=e.getBoundingClientRect(),o=stage.getBoundingClientRect().top;Z.set([(b.left-W/2)/H,cy-(b.bottom-o)/H-.02,(b.right-W/2)/H,cy-(b.top-o)/H+.02],k*4)},near=scs[Math.round(Math.min(6,T))];
 box(0,near.querySelector('h2'));box(1,near.querySelector('p'));Z.set([-9,cy-.06,9,9],8);gl.uniform4fv(U.K,Z);
 gl.drawArrays(gl.TRIANGLES,0,3);
 stage.classList.toggle('plain',T>5.55);
 scs.forEach(c=>{const i=+c.dataset.t,q=T-i;show(c,i===0?1-st(q,.12,.36):i===6?st(q,-.2,-.02):i===5?1-st(Math.abs(q),.2,.36):1-st(Math.abs(q),.27,.41),i===0||i===5?-q*H*.12:-q*H*.24)});
 const bo=1-st(Math.abs(T-4),.26,.42);btn.style.visibility=bo<.01?'hidden':'visible';btn.style.transform=`scale(${bo*(1+(still?0:Math.sin(t*1.6)*.012))})`;
}
const fit=()=>{W=stage.clientWidth;H=stage.clientHeight;small=W<=760;D=Math.min(devicePixelRatio||1,2);cv.width=W*D;cv.height=H*D;gl.viewport(0,0,cv.width,cv.height);if(still)draw(0)};
new ResizeObserver(fit).observe(stage);fit();
btn.addEventListener('click',()=>{on=1-on;wave=performance.now()/1000;btn.setAttribute('aria-pressed',!!on);btn.textContent=on?'Allowed':'Allow';if(still)draw(0)});
Promise.all([document.fonts.load('800 160px Geist'),document.fonts.ready]).then(()=>{words();if(still)draw(0)});
Marble(src,'/statue.bin.gz').then(m=>{m.size(1);M=m;if(still)draw(0)}).catch(()=>{});
if(still)addEventListener('scroll',()=>draw(0),{passive:true});
else{addEventListener('pointermove',e=>{if(e.pointerType==='mouse'){gx=e.clientX/innerWidth*2-1;gy=1-e.clientY/innerHeight*2}},{passive:true});
 const par=$$('.show .ph,.show>i,.pair i,.glasses'),dep=[-.10,.16,.24,-.06];
 const loop=t=>{par.forEach((e,i)=>{const b=e.parentNode.getBoundingClientRect(),q=(b.top+b.height/2-H/2)/H;if(Math.abs(q)<1.3)e.style.translate=`0 ${q*dep[i]*H}px`});mx+=(gx-mx)*.05;my+=(gy-my)*.05;draw(t/1000);requestAnimationFrame(loop)};requestAnimationFrame(loop)}
})();
