// The sky belongs to the host. Neither canvas enters an exported scene.
// The star bitmap is redrawn only when the viewport or display scale changes.
const night=(()=>{
 const sky=$('#night'),stars=$('#stars'),trace=$('#trace')
 const sc=stars.getContext('2d'),tail=trace.getContext('2d')
 const reduced=matchMedia('(prefers-reduced-motion: reduce)')
 const pi=Math.PI,tau=pi*2,smooth=t=>clamp(t,0,1)**2*(3-2*clamp(t,0,1))
 let w=0,h=0,s=1,scale=0,timer=0,frame=0,resizeFrame=0,serial=0
 let mode='stars',comets=true,quiet=false
function seed(n){return ()=>((n=Math.imul(n,1664525)+1013904223>>>0)/4294967296)}
function single(c,x,y,r,a){
 c.globalAlpha=clamp(a,0,1);c.beginPath();c.arc(x,y,r,0,tau);c.fill()
}
function halo(c,x,y,r,a){
 c.save()
 const g=c.createRadialGradient(x,y,0,x,y,r)
 for(const [k,v] of [[0,.9],[.11,.32],[.25,.115],[.55,.025],[1,0]])g.addColorStop(k,'rgba(255,255,255,'+v+')')
 c.globalAlpha=clamp(a,0,1);c.fillStyle=g;c.fillRect(x-r,y-r,r*2,r*2);c.restore()
}
function glint(c,x,y,r,a){
 halo(c,x,y,r*2.1,a*.62)
 c.save();c.translate(x,y);c.scale(r*.82,r)
 c.fillStyle='white';c.globalAlpha=clamp(a,0,1)
 c.beginPath();c.moveTo(0,-1)
 for(let j=0;j<4;j++){c.bezierCurveTo(.07,-.105,.105,-.055,1,0);c.rotate(pi/2)}
 c.fill();c.restore()
 single(c,x,y,Math.max(.6,r*.114),a)
}
function field(){
 const lit=1,dens=1
 sc.clearRect(0,0,w,h);sc.fillStyle='#fff'
 const rr=seed(3918),scatter=()=>Math.sqrt(-2*Math.log(1-rr()))*Math.cos(tau*rr())
 const count=w*h/Math.max(.65,s*s)
 function point(x,y,r,a){
  if(x<0||x>w||y<0||y>h)return
  r*=s;a*=lit
  if(r>.92)halo(sc,x,y,7*r,a*.42)
  single(sc,x,y,r,a)
 }
 for(let i=0;i<Math.round(count/780*dens);i++){
  const x=rr()*w,y=rr()*h,m=rr()**4
  point(x,y,.34+rr()*.23+m*.47,.21+rr()*.36+m*.41)
 }
 for(let i=0;i<Math.round(count/360*dens);i++){
  const u=rr(),v=.99-u*.94+Math.sin(11*u)*.038
  const k=rr()**2
  point(u*w,h*(v+scatter()*(.033+rr()*.135)),.25+.32*k,.115+rr()*.27)
 }
 for(const [u,v,r,a] of [[.086,.263,6.8,.86],[.14,.748,3.8,.7],[.364,.090,3.1,.68],[.926,.435,4.7,.82],[.832,.837,7.4,.95],[.29,.87,3.2,.62],[.712,.139,3.8,.74]]){
  glint(sc,w*u,h*v,r*s,lit*a)
 }
 sc.globalAlpha=1
}
 function size(){
  const ratio=Math.min(devicePixelRatio||1,2,Math.sqrt(5000000/Math.max(1,innerWidth*innerHeight)))
  if(mode!=='stars'||!innerWidth||!innerHeight||(w===innerWidth&&h===innerHeight&&scale===ratio))return
  w=innerWidth;h=innerHeight;scale=ratio
  s=clamp(Math.sqrt(w*h/1024000),.84,1.42)
  for(const c of [stars,trace]){
   c.width=Math.round(w*scale);c.height=Math.round(h*scale)
   c.getContext('2d').setTransform(scale,0,0,scale,0,0)
  }
  field()
 }
 const paths=[[1.01,.006,.75,.142],[-.016,.67,.173,.922],[.998,.49,.855,.769],[.254,.008,.021,.165]]
function draw(ms,path){
 tail.clearRect(0,0,w,h)
 if(ms>=1220)return
 const [x0,y0,x1,y1]=path,dx=(x1-x0)*w,dy=(y1-y0)*h
 const t=ms/940,q=clamp(t,0,1),len=Math.hypot(dx,dy),x=x0*w+dx*q,y=y0*h+dy*q
 const fade=smooth(t*4.8)*(1-smooth((ms-615)/325)),lag=smooth(t*3)*(1-smooth((ms-645)/575))
 const reach=Math.min(len*q,195*s)*(1-.9*smooth((ms-905)/315)),p=tail
 p.save();p.translate(x,y);p.rotate(Math.atan2(dy,dx));p.fillStyle='#fff'
 function jet(b,a){
  const g=p.createLinearGradient(-reach,0,0,0)
  for(const [i,v] of [[0,0],[.28,.08],[.68,.37],[.92,.79],[1,1]])g.addColorStop(i,'rgba(255,255,255,'+v+')')
  p.globalAlpha=lag*a;p.fillStyle=g
  p.beginPath();p.moveTo(-reach,0);p.lineTo(0,-b*s);p.lineTo(0,b*s);p.closePath();p.fill()
 }
 jet(3.6,.06);jet(1.35,.21);jet(.64,.96)
 const r=seed(321)
 p.fillStyle='white'
 for(let i=0;i<38;i++){
  const f=r()**1.25
  single(p,-reach*f,(r()-.5)*s*(1+4*f),s*(.2+.46*r()),lag*(1-f)*.48)
 }
 p.restore();p.fillStyle='white'
 halo(p,x,y,s*16,fade*.82)
 glint(p,x,y,s*4.6,fade)
 single(p,x,y,s*1.3,fade)
 p.globalAlpha=1
}

 function stop(){
  clearTimeout(timer);timer=0
  cancelAnimationFrame(frame);frame=0
  tail.clearRect(0,0,w,h)
 }
 function allowed(){return mode==='stars'&&comets&&!quiet&&!document.hidden&&!reduced.matches}
 function schedule(first=false){
  if(!allowed()||timer||frame)return
  timer=setTimeout(launch,first?3200:48000+42000*Math.random())
 }
 function launch(){
  timer=0
  if(!allowed())return
  // Pick an empty corner once, outside all work and its labels.
  const ranges=Array.from(cards.values(),a=>[a.p.x*z+x-9,a.p.y*z+y-42,(a.p.x+a.width)*z+x+9,(a.p.y+a.height)*z+y+9])
  const free=([u,v,end,last])=>ranges.every(([l,t,r,b])=>
   Math.max(u,end)*w<l||Math.min(u,end)*w>r||Math.max(v,last)*h<t||Math.min(v,last)*h>b)
  const path=paths.slice(serial).concat(paths.slice(0,serial)).find(free)
  if(!path){schedule();return}
  serial=(paths.indexOf(path)+1)%paths.length
  const start=performance.now()
  function tick(now){
   const ms=Math.max(0,now-start)
   draw(ms,path)
   if(ms<1220)frame=requestAnimationFrame(tick)
   else{frame=0;schedule()}
  }
  frame=requestAnimationFrame(tick)
 }
 function sync(){
  // A large card, manual interaction and the layer editor all put the work first.
  const large=Array.from(cards.values()).some(a=>{
   const r=a.p.x*z+x,t=a.p.y*z+y
   return Math.max(0,Math.min(w,r+a.width*z)-Math.max(0,r))*
    Math.max(0,Math.min(h,t+a.height*z)-Math.max(0,t))>w*h*.53
  })
  quiet=!!(large||live||gesture||progress||!$('#room').hidden)
  sky.classList.toggle('quiet',quiet)
  if(!allowed())stop()
  else schedule()
 }
 function configure(background,animate){
  stop();mode=background;comets=animate
  document.body.dataset.sky=mode
  sky.hidden=mode!=='stars'
  if(mode!=='stars'){
   w=h=scale=0
   for(const c of [stars,trace])c.width=c.height=0
  }
  size();schedule(true);sync()
 }
 function reset(){stop();sync()}
 reduced.addEventListener('change',reset)
 document.addEventListener('visibilitychange',reset)
 window.addEventListener('resize',()=>{
  if(resizeFrame)return
  resizeFrame=requestAnimationFrame(()=>{resizeFrame=0;size();reset()})
 })
 return {configure,sync}
})()
