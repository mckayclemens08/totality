{
/* Marble renderer. Loads a baked statue and draws it whole, in cut pieces, in slices or as dots. */
/* The file is gzipped; some hosts unpack it on the way, so check before unpacking. */
const load=async url=>{const r=await fetch(url);if(!r.ok)throw Error('statue '+r.status);const b=await r.arrayBuffer(),h=new Uint8Array(b,0,2);
 return h[0]===31&&h[1]===139?new Response(new Blob([b]).stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer():b};
window.Marble=async(cv,url)=>{
const gl=cv.getContext('webgl2',{antialias:true,alpha:true,premultipliedAlpha:true});if(!gl)throw Error('no WebGL 2');cv.addEventListener('webglcontextrestored',()=>location.reload());cv.addEventListener('webglcontextlost',e=>e.preventDefault());
const prog=(v,f)=>{const p=gl.createProgram();for(const[t,s]of[[gl.VERTEX_SHADER,v],[gl.FRAGMENT_SHADER,f]]){const o=gl.createShader(t);gl.shaderSource(o,'#version 300 es\nprecision highp float;precision highp int;precision highp sampler2DShadow;\n'+s);gl.compileShader(o);if(!gl.getShaderParameter(o,gl.COMPILE_STATUS))console.error(gl.getShaderInfoLog(o));gl.attachShader(p,o)}gl.bindAttribLocation(p,0,'a');gl.bindAttribLocation(p,1,'b');gl.linkProgram(p);const u={};for(let i=0;i<gl.getProgramParameter(p,gl.ACTIVE_UNIFORMS);i++){const q=gl.getActiveUniform(p,i).name;u[q.replace('[0]','')]=gl.getUniformLocation(p,q)}return{p,u}};
const XF=`in vec4 a,b;uniform mat3 R;uniform vec3 off,piv;uniform vec4 view;uniform float slice,time;uniform vec2 shift;
float r1(float n){return fract(sin(n*127.1)*43758.5453);}
vec3 body(vec3 p){float k=floor(p.y*13.);p.x+=slice*(r1(k)-.5)*1.5;p.z+=slice*(r1(k+40.)-.5)*.5;return R*(p-piv)+piv+off;}
vec4 proj(vec3 q){float z=view.z-q.z;return vec4((q.x+shift.x*0.)*view.x*view.w+shift.x*z,q.y*view.x+shift.y*z,(z*20.1-2.)/19.9,z);}`;
const LS=`uniform vec3 LX,LY,LZ,LS;vec3 lit(vec3 p){return vec3(dot(p,LX)/1.75,dot(p,LY)/1.75,-dot(p,LS)/2.5);}`;
const A=prog(`${XF}out vec3 P,N,W;out float ao;void main(){P=a.xyz*2.0479375;N=b.xyz;ao=a.w*2.0479375;vec3 q=body(P);W=q;gl_Position=proj(q);}`,
`in vec3 P,N,W;in float ao;out vec4 o;uniform mat3 R;uniform vec3 key,rim,amb,ink,paper,inside;uniform vec4 cut[4];uniform int style;uniform float halft;uniform float smix,marble,gain,view_z,fade;uniform sampler2DShadow S;${LS}
float h(vec3 p){p=fract(p*.3183+.1);p*=17.;return fract(p.x*p.y*p.z*(p.x+p.y+p.z));}
float ns(vec3 x){vec3 i=floor(x),f=fract(x);f=f*f*(3.-2.*f);return mix(mix(mix(h(i),h(i+vec3(1,0,0)),f.x),mix(h(i+vec3(0,1,0)),h(i+vec3(1,1,0)),f.x),f.y),mix(mix(h(i+vec3(0,0,1)),h(i+vec3(1,0,1)),f.x),mix(h(i+vec3(0,1,1)),h(i+vec3(1,1,1)),f.x),f.y),f.z);}
void main(){for(int i=0;i<4;i++)if(dot(P.xyz,cut[i].xyz)>cut[i].w)discard;
 if(marble<1.&&h(floor(P*150.))>marble)discard;
 if(!gl_FrontFacing){o=vec4(inside,1.)*fade;return;}
 vec3 n=normalize(N),v=normalize(transpose(R)*(vec3(0.,0.,view_z)-W));float nl=max(dot(n,LZ),0.),wrap=max((dot(n,LZ)+.35)/1.35,0.);
 vec3 s=lit(P+n*.012);float sh=0.;for(int i=0;i<9;i++){vec2 e=(vec2(float(i%3),float(i/3))-1.)/620.;sh+=texture(S,vec3(s.xy*.5+.5+e,s.z*.5+.4985));}sh/=9.;
 float vein=pow(1.-abs(ns(P*2.3+ns(P*5.)*1.4)*2.-1.),9.)*.10+ns(P*3.)*.05;vec3 al=vec3(.93,.915,.89)-vein*vec3(1.,.95,.86);
 float oc=ao*ao;vec3 c=al*(key*(nl*sh*.85+wrap*sh*.18)+amb*oc*(.72+.28*n.y)+rim*pow(max(dot(n,normalize(transpose(R)*vec3(-.8,.25,-.35))),0.),1.5)*ao);
 c+=al*vec3(.30,.14,.07)*key*smoothstep(0.,.35,nl)*(1.-smoothstep(.35,.8,sh))*sh*.6;
 vec3 hh=normalize(LZ+v);c+=key*sh*pow(max(dot(n,hh),0.),38.)*.13;c*=gain;c=c/(1.+c*.22)*1.12;c=pow(max(c,0.),vec3(.4545));float g=dot(c,vec3(.3,.6,.1));
 vec3 raw=c;if(style==1){mat2 r=mat2(.707,.707,-.707,.707);vec2 q=r*gl_FragCoord.xy/(halft);float d=length(fract(q)-.5);float t=smoothstep(.0,.12,d-(1.-smoothstep(.12,.92,g))*.74);c=mix(ink,paper,t);}
 if(style==2){float l=abs(fract((W.y*46.+g*2.2))-.5)*2.;c=mix(ink,paper,smoothstep(.0,.25,l-(1.-g)*1.05+.05));}
 if(style==3)c=mix(ink,paper,smoothstep(.42,.60,g));
 if(style>0)c=mix(raw,c,smix);o=vec4(c,1.)*fade;}`);
const B=prog(`in vec4 a;${LS}void main(){gl_Position=vec4(lit(a.xyz*2.0479375),1.);}`,'void main(){}');
const C=prog(`${XF}uniform float size,loose,seed,frag;uniform vec3 LZ;uniform vec2 clump;out float al;
void main(){vec3 p=a.xyz*2.0479375;float id=float(gl_VertexID);vec3 r=vec3(r1(id*.013+1.),r1(id*.017+7.),r1(id*.011+3.));
 vec3 cell=vec3(floor(p.x*2.6+.5),floor(p.y*2.6+.2),0.);float ci=cell.x*7.+cell.y*3.+20.;vec3 co=vec3(r1(ci)-.5,r1(ci+9.)-.5,r1(ci+5.)-.5);float an=(r1(ci+2.)-.5)*clump.x*1.6,cs=cos(an),sn=sin(an);vec3 cc=vec3(cell.x/2.6,(cell.y+.3)/2.6,0.);vec3 d=p-cc;d.xy=mat2(cs,sn,-sn,cs)*d.xy;p=mix(p,cc+d+vec3(cc.x*2.6,cc.y*.42,0.)+co*vec3(1.5,.25,1.1)+.03*sin(time*.4+ci),clump.x);
 vec3 q=body(p);vec3 f=(r-.5)*vec3(6.,3.6,4.)+.12*sin(time*.25+r.yzx*30.);float l=clamp((loose*1.3-r1(id*.019+5.))*3.+.0,0.,1.);l=l*l*(3.-2.*l);q=mix(q,f,l);q+=.0035*sin(time+r*40.);
 vec3 n=R*b.xyz;float nl=max(dot(b.xyz,LZ),0.);float z=view.z-q.z;gl_Position=proj(q);gl_PointSize=clamp(size/z,1.,9.);
 float front=smoothstep(-.12,.25,n.z);al=mix(front*(.17+1.1*nl*a.w*2.+.22*a.w),.16+.5*r.y,l)*smoothstep(.3,1.2,z);}`,
`in float al;out vec4 o;uniform vec3 ink;uniform float fade;void main(){float d=length(gl_PointCoord-.5);float k=al*fade*smoothstep(.5,.32,d);o=vec4(ink*k,k);}`);
const buf=await load(url),[nv,ni]=new Uint32Array(buf,0,2);
const vao=gl.createVertexArray();const mk=(t,d)=>{gl.bindBuffer(t,gl.createBuffer());gl.bufferData(t,d,gl.STATIC_DRAW)};
let dv=null,dn=0;
gl.bindVertexArray(vao);mk(gl.ARRAY_BUFFER,new Int16Array(buf,8,nv*4));gl.enableVertexAttribArray(0);gl.vertexAttribPointer(0,4,gl.SHORT,true,0,0);mk(gl.ARRAY_BUFFER,new Int8Array(buf,8+nv*8,nv*4));gl.enableVertexAttribArray(1);gl.vertexAttribPointer(1,4,gl.BYTE,true,0,0);mk(gl.ELEMENT_ARRAY_BUFFER,new Uint32Array(buf,8+nv*12,ni));
const SM=2048,tx=gl.createTexture(),fb=gl.createFramebuffer();gl.bindTexture(gl.TEXTURE_2D,tx);gl.texImage2D(gl.TEXTURE_2D,0,gl.DEPTH_COMPONENT24,SM,SM,0,gl.DEPTH_COMPONENT,gl.UNSIGNED_INT,null);for(const[a,b]of[[gl.TEXTURE_MIN_FILTER,gl.LINEAR],[gl.TEXTURE_MAG_FILTER,gl.LINEAR],[gl.TEXTURE_COMPARE_MODE,gl.COMPARE_REF_TO_TEXTURE],[gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE],[gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE]])gl.texParameteri(gl.TEXTURE_2D,a,b);
gl.bindFramebuffer(gl.FRAMEBUFFER,fb);gl.framebufferTexture2D(gl.FRAMEBUFFER,gl.DEPTH_ATTACHMENT,gl.TEXTURE_2D,tx,0);gl.drawBuffers([gl.NONE]);
const norm=v=>{const l=Math.hypot(...v)||1;return v.map(q=>q/l)},cross=(a,b)=>[a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];
const rot=(x,y,z)=>{const[a,b,c,d,e,f]=[Math.cos(x),Math.sin(x),Math.cos(y),Math.sin(y),Math.cos(z),Math.sin(z)];return[c*e,a*f+b*d*e,b*f-a*d*e,-c*f,a*e-b*d*f,b*e+a*d*f,d,-b*c,a*c]};/* column-major */
const mul=(A,B)=>{const o=[];for(let c=0;c<3;c++)for(let r=0;r<3;r++)o.push(A[r]*B[c*3]+A[3+r]*B[c*3+1]+A[6+r]*B[c*3+2]);return o};
const hex=h=>[1,3,5].map(i=>parseInt(h.slice(i,i+2),16)/255);
let lk='',W=1,H=1;const NO=new Float32Array([0,0,0,9,0,0,0,9,0,0,0,9,0,0,0,9]);
const M={rot,hex,size(d){W=cv.clientWidth;H=cv.clientHeight;cv.width=W*d;cv.height=H*d;M.d=d},
 /* s: r=[x,y,z] turn, z=distance, shift, light=[x,y,z] in the room, pieces, dots */
 draw(s){const base=rot(...s.r),L=norm(s.light),T=norm([0,1,2].map(i=>base[i*3]*L[0]+base[i*3+1]*L[1]+base[i*3+2]*L[2])),X=norm(cross(Math.abs(T[1])>.95?[0,0,1]:[0,1,0],T)),Y=cross(T,X),k=T.map(q=>Math.round(q*60)).join();
  gl.enable(gl.DEPTH_TEST);gl.disable(gl.BLEND);
  if(k!==lk&&s.marble!==0){lk=k;M.X=X;M.Y=Y;M.T=T;gl.useProgram(B.p);gl.uniform3fv(B.u.LX,X);gl.uniform3fv(B.u.LY,Y);gl.uniform3fv(B.u.LS,T);gl.bindFramebuffer(gl.FRAMEBUFFER,fb);gl.viewport(0,0,SM,SM);gl.clear(gl.DEPTH_BUFFER_BIT);gl.drawElements(gl.TRIANGLES,ni,gl.UNSIGNED_INT,0)}
  gl.bindFramebuffer(gl.FRAMEBUFFER,null);gl.viewport(0,0,cv.width,cv.height);gl.clearColor(0,0,0,0);gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
  const com=(g,p)=>{gl.uniformMatrix3fv(g.u.R,false,p&&p.t?mul(rot(...p.t),base):base);gl.uniform3fv(g.u.off,p&&p.o||[0,0,0]);gl.uniform3fv(g.u.piv,[0,0,0]);gl.uniform4f(g.u.view,2.4,1,s.z,H/W);gl.uniform2fv(g.u.shift,s.shift||[0,0]);gl.uniform1f(g.u.slice,s.slice||0);gl.uniform3fv(g.u.LZ,T);if(g.u.time)gl.uniform1f(g.u.time,s.time||0)};
  if(s.marble!==0){gl.useProgram(A.p);gl.uniform3fv(A.u.LX,M.X);gl.uniform3fv(A.u.LY,M.Y);gl.uniform3fv(A.u.LS,M.T);gl.uniform1f(A.u.view_z,s.z);gl.uniform1f(A.u.marble,s.marble??1);gl.uniform1f(A.u.gain,s.gain??1);gl.uniform1f(A.u.fade,s.fade??1);gl.uniform3fv(A.u.key,s.key||[1.16,1.06,.92]);gl.uniform3fv(A.u.amb,s.amb||[.20,.215,.25]);gl.uniform3fv(A.u.rim,s.rim||[.10,.12,.16]);
   for(const p of s.pieces||[{}]){com(A,p);const c=NO.slice(),F=rot(0,s.face||0,0);(p.c||[]).forEach((q,i)=>c.set([F[0]*q[0]+F[1]*q[1]+F[2]*(q[2]||0),F[3]*q[0]+F[4]*q[1]+F[5]*(q[2]||0),F[6]*q[0]+F[7]*q[1]+F[8]*(q[2]||0),q[3]],i*4));gl.uniform4fv(A.u.cut,c);gl.uniform1i(A.u.style,p.s||0);gl.uniform1f(A.u.halft,Math.max(5,H*M.d/125));gl.uniform1f(A.u.smix,p.m??1);gl.uniform3fv(A.u.ink,p.ink||[0,0,0]);gl.uniform3fv(A.u.paper,p.paper||[1,1,1]);gl.uniform3fv(A.u.inside,p.inside||[.8,.13,.08]);gl.drawElements(gl.TRIANGLES,ni,gl.UNSIGNED_INT,0)}}
  if(s.dots){gl.useProgram(C.p);com(C);gl.enable(gl.BLEND);gl.blendFunc(gl.ONE,gl.ONE_MINUS_SRC_ALPHA);gl.depthMask(false);if(s.marble===0||s.marble===undefined)gl.disable(gl.DEPTH_TEST);gl.uniform1f(C.u.size,(s.dotSize||8)*M.d*H/900);gl.uniform1f(C.u.loose,s.loose||0);gl.uniform2f(C.u.clump,s.clump||0,0);gl.uniform1f(C.u.fade,s.dots);gl.uniform3fv(C.u.ink,s.ink||[1,1,1]);gl.bindVertexArray(dv||vao);gl.drawArrays(gl.POINTS,0,Math.min(dn||nv,s.n||9e9));gl.bindVertexArray(vao);gl.depthMask(true)}
 }};return M};
}
