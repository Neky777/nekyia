// Self-contained playback. This code always runs inside the artwork, never in the host.
;(()=>{
'use strict'
const scene=JSON.parse(document.getElementById('prism-scene').textContent)
const stage=document.createElement('div')
stage.id='prism-stage'
Object.assign(document.body.style,{margin:'0',background:scene.background||'#000',overflow:'hidden'})
Object.assign(stage.style,{position:'absolute',inset:'0',overflow:'hidden',pointerEvents:'none',zIndex:'20'})
document.body.append(stage)
const elements=new Map(), parameters=Object.create(null)
window.nekyiaParams=parameters
const px=n=>Number(n||0)+'px'
const ns='http://www.w3.org/2000/svg'
for(const l of scene.layers){
 let node
 if(l.type==='path'){
  node=document.createElementNS(ns,'svg')
  node.setAttribute('preserveAspectRatio','none')
  node.setAttribute('viewBox',l.viewBox||[0,0,l.w,l.h].join(' '))
  node.append(document.createElementNS(ns,'path'))
 }else node=document.createElement(l.type==='image'?'img':'div')
 node.dataset.layer=l.id
 stage.append(node)
 elements.set(l.id,node)
}
function paint(){
 for(const l of scene.layers){
  const p={...l,...(innerWidth<=(scene.breakpoint||600)?l.mobile:null)}
  for(const c of scene.controls)if(c.layer===l.id&&['x','y','w','h','rotate','opacity','fill','radius','fontSize','spacing','weight','strokeWidth'].includes(c.property))p[c.property]=parameters[c.id]
  const el=elements.get(l.id)
  Object.assign(el.style,{display:p.hidden?'none':'block',position:'absolute',boxSizing:'border-box',left:px(p.x),top:px(p.y),width:px(p.w),height:px(p.h),
   opacity:p.opacity??1,transform:'rotate('+Number(p.rotate||0)+'deg)',background:'transparent',overflow:'hidden',borderRadius:px(p.radius)})
  if(l.type==='text'){
   el.textContent=p.text??''
   Object.assign(el.style,{fontFamily:p.fontFamily||'system-ui',fontWeight:p.weight||400,fontSize:px(p.fontSize||40),letterSpacing:px(p.spacing),lineHeight:p.lineHeight||1.12,textAlign:p.align||'left',color:p.fill||'white',whiteSpace:'pre-wrap',overflowWrap:'anywhere'})
  }else if(l.type==='image'){
   if(/^data:image\/(png|jpeg|webp|svg\+xml)[;,]/.test(p.src)&&el.getAttribute('src')!==p.src)el.src=p.src
   el.style.objectFit=p.fit||'cover'
  }else if(l.type==='path'){
   const path=el.firstChild
   for(const [key,v] of Object.entries({d:p.d,fill:p.fill||'white',stroke:p.stroke||'none','stroke-width':p.strokeWidth||0}))path.setAttribute(key,v)
  }else{
   el.style.background=p.fill||'white'
   el.style.border=p.strokeWidth?px(p.strokeWidth)+' solid '+p.stroke:'none'
   if(l.type==='ellipse')el.style.borderRadius='50%'
  }
 }
}
for(const c of scene.controls)parameters[c.id]=c.value
paint()
addEventListener('resize',paint)
for(const l of scene.layers){
 if(l.motion?.length>1)elements.get(l.id).animate(l.motion,{duration:scene.duration||3000,fill:'both',iterations:scene.loop?Infinity:1})
}
window.nekyiaSeek=ms=>{
 for(const a of document.getAnimations()){a.pause();a.currentTime=ms}
 dispatchEvent(new CustomEvent('nekyia:seek',{detail:ms}))
}
addEventListener('message',e=>{
 if(e.source!==parent||!e.data)return
 if(e.data.type==='prism:seek'&&Number.isFinite(e.data.time))window.nekyiaSeek(e.data.time)
 if(e.data.type==='prism:play'){
  for(const a of document.getAnimations())a.play()
  dispatchEvent(new Event('nekyia:play'))
 }
 if(e.data.type==='prism:geometry'){
  const layer=scene.layers.find(l=>l.id===e.data.id)
  if(layer){for(const k of ['x','y','w','h'])layer[k]=e.data[k];paint()}
 }
 if(e.data.type==='prism:params'){
  for(const c of scene.controls)if(Object.hasOwn(e.data.values,c.id))parameters[c.id]=e.data.values[c.id]
  paint()
  dispatchEvent(new CustomEvent('nekyia:change',{detail:parameters}))
 }
})
})()
