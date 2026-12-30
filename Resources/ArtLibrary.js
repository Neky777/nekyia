// Card files are immutable. Only the layout owns names, boards, pins and trash.
const library=(()=>{
 const room=$('#room'),home='main'
 const data=state.library={boards:[{id:home}],active:home,owner:{},titles:{},pins:[],trash:[]}
 const bins=new Set(),pins=new Set(),chosen=new Set(),deletions=[]
 const board=()=>data.boards.find(b=>b.id===data.active)
 const name=b=>b.name||L('Основная','Main')
 const owner=a=>data.owner[a.id]||home
 const belongs=a=>!!a&&owner(a)===data.active&&!bins.has(a.id)
 const all=()=>[...cards.values()].filter(belongs)
 const trash=()=>[...cards.values()].filter(a=>bins.has(a.id))
 const pinned=a=>pins.has(a.id)
 const selected=()=>[...chosen]
 let front=null,display=new Set(),initialized=false
 const visible=a=>display.has(a)
 const displayed=()=>display
 const foreground=()=>front
 function initialFocus(a){if(!front)front=a}
 function history(a){
  const result=[],seen=new Set()
  while(a&&!seen.has(a.id)){
   seen.add(a.id);result.push(a);a=cards.get(a.parent)
  }
  return result.reverse()
 }
 function snapshot(){
  const view={x,y,z,manual,focus:front?.id}
  board().view=view
  return view
 }
 function restore(saved,camera){
  if(!Array.isArray(saved?.boards)||saved.boards[0]?.id!==home){
   // Before boards, auto-layout put every revision to the right of its parent.
   // Keep manually arranged layouts but compact automatic ones on import.
   if(!manual)state.positions={}
   return
  }
  const ids=new Set()
  data.boards=saved.boards.filter(b=>{
   if(typeof b?.id!=='string'||ids.has(b.id))return false
   ids.add(b.id);return true
  })
  data.active=ids.has(saved.active)?saved.active:home
  if(camera?.board===data.active&&validView(camera)&&typeof camera.focus==='string'&&
     (!camera.focus||/^[0-9a-f]{32}$/.test(camera.focus))){
   x=camera.x;y=camera.y;z=camera.z;manual=true
   board().view={x,y,z,manual,focus:camera.focus||undefined}
  }
  for(const [id,b] of Object.entries(saved.owner||{}))if(ids.has(b))data.owner[id]=b
  for(const [id,t] of Object.entries(saved.titles||{}))if(typeof t==='string')data.titles[id]=t
  for(const [list,set] of [[saved.trash,bins],[saved.pins,pins]]){
   if(Array.isArray(list))for(const id of list)if(typeof id==='string')set.add(id)
  }
  data.trash=[...bins];data.pins=[...pins]
  syncTrash(true)
 }
 function setChosen(list){
  const had=!!chosen.size
  for(const a of chosen)a.el.classList.remove('chosen')
  chosen.clear()
  for(const a of list)if(visible(a)){chosen.add(a);a.el.classList.add('chosen')}
  if(had!==!!chosen.size)send('selection',!!chosen.size)
 }
 function pick(a,toggle=false){
  manual=true
  const previous=[...chosen,front]
  if(toggle){
   setChosen(chosen.has(a)?selected().filter(b=>b!==a):[...chosen,a])
   a=selected().at(-1)
  }else setChosen(a?[a]:[])
  front=a||null
  if(selection&&selection.a!==front)clearBox()
  if(previous.some(b=>b?.revised&&b!==front&&!chosen.has(b)&&!pinned(b))){
   rebuild();paint()
  }
  studio.select(front)
 }
 // Use only currently displayed works as obstacles. A revision can reuse the
 // previous slot, while siblings and pinned ancestors occupy separate slots.
 function arrange(previous){
  const placed=[],waiting=[],slots=new Set()
  // Prefer a card already on screen when opening an ancestor which shared
  // its slot. Never move the foreground card to make room for history.
  for(const a of [...display].sort((a,b)=>previous.has(b)-previous.has(a))){
   const p=state.positions[a.id]
   if(p&&Number.isFinite(p.x)&&Number.isFinite(p.y)&&!slots.has(p.x+','+p.y)){
    a.p=p;placed.push(a);slots.add(p.x+','+p.y)
   }
   else waiting.push(a)
  }
  if(!waiting.length)return
  let last=placed.at(-1),bottom=placed.reduce((h,b)=>Math.max(h,b.p.y+b.height),0)
  const overlaps=(a,p,b)=>p.x+a.width+48>b.p.x&&p.x<b.p.x+b.width+48&&p.y+a.height+96>b.p.y&&p.y<b.p.y+b.height+96
  for(const a of waiting){
   const parent=cards.get(a.parent)
   let p=parent&&belongs(parent)&&!visible(parent)&&state.positions[parent.id]
   if(!p||!Number.isFinite(p.x)||!Number.isFinite(p.y)||placed.some(b=>overlaps(a,p,b))){
    p={x:0,y:0}
    if(last){
     p={x:last.p.x+last.width+54,y:last.p.y}
     if(p.x+a.width>2240||placed.some(b=>overlaps(a,p,b)))p={x:0,y:bottom+102}
    }
   }
   a.p=state.positions[a.id]={x:p.x,y:p.y}
   placed.push(a);last=a;bottom=Math.max(bottom,a.p.y+a.height)
  }
 }
 function rebuild(){
  const list=all(),parents=new Set()
  // A trashed intermediate revision must not split a linear history.
  for(const a of list){
   let id=a.parent
   while(id&&!parents.has(id)){
    parents.add(id)
    if(!bins.has(id))break
    id=cards.get(id)?.parent
   }
  }
  if(!belongs(front))front=null
  const next=new Set()
  for(const a of list){
   a.revised=parents.has(a.id)
   if(!a.revised||pinned(a)||front===a||chosen.has(a)||live===a||selection?.a===a)next.add(a)
  }
  if(live&&!next.has(live))activate(null)
  if(selection&&!next.has(selection.a))clearBox()
  for(const a of display)if(!next.has(a)){
   a.el.querySelector('.art')?.remove();a.el.remove()
  }
  for(const a of next)if(!display.has(a))plane.append(a.el)
  const previous=display
  display=next
  if([...next].some(a=>!previous.has(a)))arrange(previous)
  if(selected().some(a=>!visible(a)))setChosen(selected())
  $('#empty').hidden=!!display.size;$('#hint').hidden=!display.size
  switcher.hidden=data.boards.length===1
  switcher.textContent=name(board())+'  ⌄'
  updateJump()
 }
 function receive(ids,unseen){
  if(initialized&&!ids.length)return
  // Resolve parents before children even if a batch is in reverse order.
  for(const id of ids){
   let a=cards.get(id)
   if(!a||data.owner[id])continue
   const path=new Set()
   while(a&&!data.owner[a.id]&&!path.has(a)){
    path.add(a);a=cards.get(a.parent)
   }
   const target=a?owner(a):data.active
   for(const child of path)data.owner[child.id]=target
  }
  if(!initialized)front=cards.get(board().view?.focus)||null
  for(const id of unseen??(initialized?ids:[]))pending.add(id)
  if(initialized){
   // Zoom and pan also count as interaction, even without a card click.
   if(manual&&!front&&display.size===1)front=display.values().next().value
  }
  rebuild()
  if(!initialized&&front&&room.hidden)studio.select(front)
  initialized=true
  syncTrash()
 }
 function switchTo(id){
  if(id===data.active)return
  snapshot();setChosen([]);clearBox()
  if(live)activate(null)
  data.active=id
  const v=board().view
  if(validView(v)){
   x=v.x;y=v.y;z=v.z;manual=!!v.manual
  }else{x=0;y=0;z=1;manual=false}
  front=cards.get(v?.focus)||null
  rebuild();studio.select(front);studio.refresh()
 }
 function visit(id){
  switchTo(id)
  paint();persist()
 }
 function reveal(a){
  if(!a||bins.has(a.id))return false
  if(live&&live!==a)activate(null)
  if(selection&&selection.a!==a)clearBox()
  switchTo(owner(a))
  manual=true;front=a;setChosen([]);rebuild();setChosen([a]);studio.select(a)
  return true
 }
 function change(){
  rebuild()
  if(room.hidden)studio.select(front)
  studio.refresh();paint();persist()
 }
 function move(list,id){
  for(const a of list){
   data.owner[a.id]=id;delete state.positions[a.id]
  }
  change()
 }
 function removeBoard(){
  const id=data.active
  if(id===home)return
  for(const [key,b] of Object.entries(data.owner))if(b===id){
   data.owner[key]=home;delete state.positions[key]
  }
  switchTo(home)
  data.boards=data.boards.filter(b=>b.id!==id)
  switcher.hidden=data.boards.length===1
  visit(home)
 }
 let lastTrash=new Set()
 function syncTrash(initial=false){
  const ids=new Set(bins)
  for(const [id,target] of studio.reviewTargets)if(bins.has(target))ids.add(id)
  if(!initial&&ids.size===lastTrash.size&&[...ids].every(id=>lastTrash.has(id)))return
  lastTrash=ids;send('trash',[...ids])
 }
 function discard(list,remove){
  const changed=[...new Set(list)].filter(a=>a&&cards.get(a.id)===a&&bins.has(a.id)!==remove)
  if(!changed.length)return false
  for(const a of changed){
   if(remove)bins.add(a.id)
   else bins.delete(a.id)
  }
  if(remove){
   deletions.push(changed)
   if(deletions.length>32)deletions.shift()
   showUndo(changed.length)
  }else{
   for(let i=deletions.length-1;i>=0;i--){
    deletions[i]=deletions[i].filter(a=>bins.has(a.id))
    if(!deletions[i].length)deletions.splice(i,1)
   }
   undoButton.hidden=true
  }
  data.trash=[...bins];send('undo',deletions.length>0);syncTrash();change()
  return true
 }
 const remove=list=>discard(list,true)
 const restoreCards=list=>discard(list,false)
 function undo(){
  if(!deletions.length||editing||gesture||progress||!room.hidden||live)return false
  return restoreCards(deletions.pop())
 }
 function deleteSelection(){
  if(!room.hidden||editing||live||gesture||progress)return false
  return remove(selected())
 }
 // Reading is established by a settled, legible viewport or an explicit
 // gallery/editor acknowledgement. Receipt alone says nothing about viewing.
 const pending=new Set(),read=new Set(),delta=new Set()
 let timer
 function shown(a){
  if(!a||!cards.has(a.id)||bins.has(a.id)||document.hidden)return
  const mark=id=>{
   pending.delete(id)
   if(!read.has(id)){
    if(!delta.size)queueMicrotask(report)
    read.add(id);delta.add(id)
   }
  }
  mark(a.id)
  for(const [id,target] of studio.reviewTargets)if(target===a.id)mark(id)
 }
 function report(){
  const ids=[...delta].filter(id=>!lastTrash.has(id))
  delta.clear()
  if(ids.length)send('shown',ids)
  updateJump()
 }
 const readable=()=>!document.hidden&&room.hidden&&!progress&&!gesture&&popup.hidden
 function observe(){
  clearTimeout(timer)
  if(!readable())return
  timer=setTimeout(()=>{
   if(!readable())return
   let loading=false
   for(const a of display){
    if(a.offscreen)continue
    const left=x+a.p.x*z,top=y+a.p.y*z,w=a.width*z,h=a.height*z
    const r=Math.min(innerWidth,left+w),b=Math.min(innerHeight-62,top+h)
    const l=Math.max(0,left),t=Math.max(0,top)
    if(r-l<Math.min(168,a.width*.65,innerWidth*.43)||b-t<Math.min(106,a.height*.55,innerHeight*.42))continue
    if((r-l)*(b-t)<.42*Math.min(w,innerWidth)*Math.min(h,innerHeight))continue
    if(!a.el.contains(document.elementFromPoint((l+r)/2,(t+b)/2)))continue
    const art=a.el.lastElementChild
    if(!art.matches('.art')||art.hasAttribute('data-art-thumb')||art.querySelector('img')?.complete===false){loading=true;continue}
    shown(a)
   }
   if(loading)observe()
  },180)
 }
 document.addEventListener('visibilitychange',observe)
 function updateJump(){
  let last,count=0
  for(const id of pending){
   const a=cards.get(studio.reviewTargets.get(id)||id)
   if(read.has(id)){pending.delete(id);continue}
   if(!a||bins.has(a.id))continue
   last=a;count++
  }
  jump.hidden=!count
  if(last){
   jump.textContent=L('Новое · ','New · ')+count+'  ↗'
   jump.title=last.title
   jump.onclick=()=>{fit(last.id);send('interactive',live?.id||'')}
  }
 }

 function button(parent,title,action,cls=''){
  const b=mk('button')
  b.textContent=b.title=title;b.className=cls;b.onclick=action;parent.append(b)
  return b
 }
 const tools=mk('div'),popup=mk('div')
 tools.id='boardTools';popup.id='boardMenu'
 tools.className=popup.className='studio'
 const switcher=button(tools,'',boards),jump=button(tools,'',null)
 const undoButton=button(tools,'',()=>{undo();send('interactive',live?.id||'')})
 switcher.hidden=jump.hidden=undoButton.hidden=popup.hidden=true
 document.body.append(tools,popup)
 let undoTimer,editing=false,anchor
 function showUndo(n){
  clearTimeout(undoTimer)
  undoButton.textContent=L('В корзине · ','Trashed · ')+n+L('   Отменить','   Undo')
  undoButton.hidden=false;undoTimer=setTimeout(()=>undoButton.hidden=true,5500)
 }
 function escape(){
  if(popup.hidden)return false
  popup.hidden=true;popup.replaceChildren()
  if(editing&&room.hidden)send('editing',false)
  editing=false;observe()
  return true
 }
 function show(event){
  event?.preventDefault()
  if(live)activate(null,false)
  if(room.hidden){manual=true;send('editing',true)}
  editing=true
  if(event){
   const rect=event.currentTarget?.getBoundingClientRect?.()
   anchor={x:event.clientX||rect?.left||16,y:event.clientY||rect?.bottom||16}
  }
  popup.replaceChildren();popup.hidden=false
 }
 function position(){
  popup.style.left=clamp(anchor.x,8,innerWidth-popup.offsetWidth-8)+'px'
  popup.style.top=clamp(anchor.y,8,innerHeight-popup.offsetHeight-8)+'px'
  popup.scrollTop=0
 }
 function item(title,run,cls=''){
  return button(popup,title,()=>{escape();run()},cls)
 }
 function input(title,value,apply){
  show()
  const label=mk('label'),field=mk('input')
  label.textContent=title;field.maxLength=100;field.value=value
  label.append(field);popup.append(label)
  const save=item(L('Сохранить','Save'),()=>apply(field.value.trim()),'primary')
  field.oninput=()=>save.disabled=!field.value.trim()
  field.onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing)save.click()}
  item(L('Отмена','Cancel'),()=>{})
  position();field.focus({preventScroll:true});field.select()
 }
 function newBoard(){
  if(!room.hidden||gesture||progress)return
  anchor={x:innerWidth/2-115,y:innerHeight/2-65}
  input(L('Новая доска','New board'),L('Доска ','Board ')+(data.boards.length+1),title=>{
   const b={id:'b'+Date.now().toString(36),name:title}
   data.boards.push(b);visit(b.id)
  })
 }
 function boards(e){
  show(e)
  for(const b of data.boards)item((b===board()?'✓  ':'')+name(b),()=>visit(b.id),b===board()?'active':'')
  item(L('Новая доска…','New board…'),newBoard,'divider')
  button(popup,L('Переименовать','Rename'),()=>input(L('Название доски','Board name'),name(board()),title=>{
   board().name=title;change()
  }))
  if(data.active!==home)button(popup,L('Удалить доску…','Delete board…'),()=>{
   show()
   const p=mk('p');p.textContent=L('Все работы перейдут на доску «','All works will move to “')+name(data.boards[0])+L('».','”.');popup.append(p)
   item(L('Удалить доску','Delete board'),removeBoard,'danger')
   item(L('Отмена','Cancel'),()=>{});position()
  })
  if(bins.size)item(L('Корзина','Trash'),()=>studio.gallery(false,false,true),'divider')
  position()
 }
 function rename(a,title){
  data.titles[a.id]=a.title=title
  a.caption.textContent=a.caption.title=title
  if(a.kind==='html'&&a!==live&&a.el.querySelector('.art'))mount(a)
  change()
 }
 function menu(a,e){
  if(!a||gesture||progress)return
  show(e)
  const onBoard=room.hidden
  if(onBoard&&!chosen.has(a))pick(a)
  const group=onBoard&&chosen.has(a)?selected():[a]
  if(bins.has(a.id)){
   item(L('Восстановить','Restore'),()=>restoreCards([a]));position();return
  }
  if(group.length===1){
   button(popup,L('Переименовать','Rename'),()=>input(L('Название работы','Work title'),a.title,t=>rename(a,t)))
   if(a.parent||a.revised)item(L('История версий','Version history'),()=>studio.versions(a))
  }
  const pin=!group.every(pinned)
  item(pin?L('Закрепить','Pin'):L('Открепить','Unpin'),()=>{
   for(const card of group){
    if(pin)pins.add(card.id)
    else pins.delete(card.id)
    card.el.classList.toggle('pinned',pin)
   }
   data.pins=[...pins];change()
  })
  if(data.boards.length>1)button(popup,L('Переместить на доску…','Move to board…'),()=>{
   show()
   for(const b of data.boards)if(b!==board())item(name(b),()=>move(group,b.id))
   position()
  })
  item(L('В корзину','Move to trash')+(group.length>1?' · '+group.length:''),()=>remove(group),'danger divider')
  if(onBoard&&bins.size)item(L('Открыть корзину','Open trash'),()=>studio.gallery(false,false,true))
  position()
 }
 function decorate(a,label){
  a.caption=label
  if(data.titles[a.id])a.title=label.title=label.textContent=data.titles[a.id]
  a.el.classList.toggle('pinned',pinned(a))
  a.el.oncontextmenu=e=>menu(a,e)
  const more=button(a.label,'•••',e=>menu(a,e),'cardMenu')
  more.title=L('Действия · ⇧ / ⌘ + клик для выбора нескольких работ','Actions · Shift / ⌘ + click to select multiple works')
  more.setAttribute('aria-label',more.title)
 }
 document.addEventListener('pointerdown',e=>{
  if(!popup.contains(e.target))escape()
  if(room.hidden)manual=true
 },true)
 document.addEventListener('keydown',e=>{
  if(e.key==='Escape'&&escape()){e.stopPropagation();e.preventDefault()}
 },true)
 window.addEventListener('resize',()=>{if(!popup.hidden)position()})
 return {all,trash,visible,displayed,foreground,selected,menu,remove,restoreCards,undo,deleteSelection,
  initialFocus,newBoard,history,pinned,shown,escape,observe,snapshot,restore,decorate,receive,pick,reveal}
})()
