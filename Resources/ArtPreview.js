// Only the selected board card and the editor get an executable document.
const artPreview=(()=>{
 const cache=new Map(),pending=new Map(),visible=new Set()
 const selector='[data-art-thumb]'
 let bytes=0
 function remember(id,url){
  bytes-=cache.get(id)?.length||0
  cache.delete(id);cache.set(id,url);bytes+=url.length
  while(cache.size>48||bytes>6*1024*1024){
   const first=cache.keys().next().value
   bytes-=cache.get(first).length;cache.delete(first)
  }
 }
 function forget(node){
  observer?.unobserve(node);visible.delete(node)
 }
 function resolve(node,url){
  forget(node)
  node.removeAttribute('data-art-thumb')
  if(!url)return
  const image=mk('img')
  image.alt=node.textContent
  image.decoding='async'
  image.onerror=()=>image.replaceWith(image.alt)
  image.src=url
  node.replaceChildren(image)
 }
 function receive(id,url){
  if(typeof id!=='string'||!id)return
  clearTimeout(pending.get(id));pending.delete(id)
  if(typeof url!=='string'||url.length>1500000||!/^data:image\/(jpeg|png);base64,[a-zA-Z0-9+/]+={0,2}$/.test(url))url=''
  remember(id,url)
  // Gallery and comparison views may clone a placeholder while work is in flight.
  for(const node of document.querySelectorAll(selector)){
   if(node.dataset.artThumb===id)resolve(node,url)
  }
  queueMicrotask(pump)
 }
 function pump(){
  for(const node of visible){
   if(pending.size>=2)break
   const id=node.dataset.artThumb
   if(!node.isConnected||!id){forget(node);continue}
   if(pending.has(id))continue
   if(cache.has(id)){resolve(node,cache.get(id));continue}
   pending.set(id,setTimeout(()=>receive(id,''),10000))
   try{send('thumbnail',id)}catch{receive(id,'')}
  }
 }
 const observer=typeof IntersectionObserver==='undefined'?null:new IntersectionObserver(entries=>{
  for(const {target,isIntersecting} of entries){
   if(!target.isConnected||!target.dataset.artThumb)forget(target)
   else if(isIntersecting)visible.add(target)
   else visible.delete(target)
  }
  pump()
 })
 function watch(node){
  if(!node.isConnected){forget(node);return}
  const id=node.dataset.artThumb
  if(cache.has(id))resolve(node,cache.get(id))
  else if(observer)observer.observe(node)
  else visible.add(node)
 }
 // Observe inserts as well as removals: a deep clone has no listeners, and a
 // detached gallery must not stay alive through an intersection observation.
 function visit(nodes){
  for(const root of nodes){
   if(root.nodeType!==1)continue
   if(root.matches(selector))watch(root)
   if(root.childElementCount)root.querySelectorAll(selector).forEach(watch)
  }
 }
 new MutationObserver(changes=>{
  for(const change of changes){
   visit(change.removedNodes);visit(change.addedNodes)
  }
  if(!observer)pump()
 }).observe(document.body,{childList:true,subtree:true})

 function thumbnail(a){
  const node=mk('div')
  node.style.cssText='width:100%;height:100%;display:grid;grid-template:100% / 100%;place-items:center;overflow:hidden;pointer-events:none;background:#000;color:#aaa;text-align:center;overflow-wrap:anywhere'
  node.style.fontSize=clamp(Math.min(a.width,a.height)/14,14,44)+'px'
  const title=mk('span')
  title.style.maxWidth='85%'
  // Gallery captions own the title, which may be hidden in blind comparisons.
  title.textContent=a.el.closest('.gallery')?L('Макет','Design'):a.title||L('Макет','Design')
  node.append(title)
  if(a.id){
   node.dataset.artThumb=a.id
   if(cache.has(a.id)){
    const url=cache.get(a.id)
    remember(a.id,url);resolve(node,url)
   }
  }
  return node
 }
 function focusBoard(){
  if(this.isConnected&&live?.el===this.parentElement&&live.el.classList.contains('live')){
   this.focus({preventScroll:true})
  }
 }
 function frame(content){
  const view=mk('iframe')
  view.setAttribute('sandbox','allow-scripts')
  view.setAttribute('allow',"camera 'none'; microphone 'none'; geolocation 'none'; clipboard-read 'none'; clipboard-write 'none'")
  view.referrerPolicy='no-referrer'
  view.tabIndex=-1
  view.addEventListener('load',focusBoard,{once:true})
  view.srcdoc=`<meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="frame-src 'none'"><style>body{margin:0}</style>`+content
  return view
 }
 function mount(a,live=false){
  let view
  if(a.kind==='html')view=live?frame(a.content):thumbnail(a)
  else if(a.kind==='text'){
   view=mk('pre');view.textContent=a.content
  }else{
   view=mk('img')
   if(a.kind==='svg')view.src='data:image/svg+xml;charset=utf-8,'+encodeURIComponent(a.content)
   else if(/^data:image\/(png|jpeg|webp|gif);base64,/.test(a.content))view.src=a.content
  }
  view.className='art'
  a.el.querySelector(':scope > .art')?.remove()
  a.el.append(view)
 }
 return {mount,receive}
})()
