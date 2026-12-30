// Untrusted cards never become markup in the board document. All previews use mount().
const studio=(()=>{
 const actions=$('#actions'),room=$('#room'),reviews=new Map(),reviewTargets=new Map()
 const prefix='<script type="application/json" id="prism-scene">'
 const runtime=new TextDecoder().decode(Uint8Array.from(atob('__SCENE_B64__'),c=>c.charCodeAt(0)))
 const icon={
  add:'M10 2V18M2 10H18',edit:'M3 17L4 12L14 2L18 6L8 16ZM11 5L15 9',
  compare:'M2 4H8V16H2ZM12 4H18V16H12Z',archive:'M2 7L10 2L18 7L10 12ZM2 12L10 17L18 12',
  export:'M10 2V13M5 8L10 13L15 8M3 13V18H17V13',back:'M16 10H3M9 4L3 10L9 16',
  ref:'M3 12C3 7 7 3 12 3M18 8C18 13 13 17 8 17M4 16L16 4M10 4H16V10'
 }
 const word=(s,n=100)=>String(s??'').slice(0,n)
 const el=(tag,parent,text,cls)=>{
  const node=mk(tag)
  if(cls)node.className=cls
  if(text!==undefined)node.textContent=text
  parent?.append(node)
  return node
 }
 function button(parent,name,run,cls='',symbol=''){
  const b=el('button',parent,name,cls)
  if(icon[symbol])b.insertAdjacentHTML('afterbegin','<svg viewBox="0 0 20 20" aria-hidden="true"><path d="'+icon[symbol]+'"/></svg>')
  b.onclick=run;b.title=name;return b
 }
 const row=p=>el('div',p,undefined,'row')
 function field(parent,label,value,change,type='text',opts={}){
  const wrap=el('label',parent,label)
  const i=el(['area','select'].includes(type)?(type==='area'?'textarea':'select'):'input',wrap)
  if(i.tagName==='INPUT')i.type=type
  if(type==='select')for(const [id,title] of opts.choices)i.add(new Option(title,id))
  else Object.assign(i,opts)
  if(type==='checkbox')i.checked=!!value
  else i.value=value??''
  i.oninput=()=>{if(i.validity.valid)change(type==='checkbox'?i.checked:['range','number'].includes(type)?Number(i.value):i.value,i)}
  return i
 }
 function parse(c){
  if(c.kind!=='html'||!c.content.slice(0,260).includes(prefix))return null
  try{
   const s=JSON.parse(c.content.split(prefix)[1].split('</scr'+'ipt>')[0])
   return s.v===1&&Array.isArray(s.layers)&&s.layers.every(l=>l&&typeof l.id==='string')&&Array.isArray(s.controls)&&s.controls.every(c=>c&&typeof c.id==='string')?s:null
  }catch{return null}
 }
 function playback(s){
  const end='</scr'+'ipt>'
  return '<!doctype html><meta charset="utf-8"><body>'+prefix+JSON.stringify(s).replaceAll('<','\\u003c')+end+'<script>'+runtime+end+(s.program||'')
 }
 let current,mode='',pending=false,saveButton,aside,content,header,editor,dirty=false,discardTarget=null,refreshGallery
 function receive(c){
  if(c.kind!=='text'||!c.parent||!c.content.startsWith('NEKYIA-REVIEW/1\n'))return false
  try{
   const r=JSON.parse(c.content.slice(c.content.indexOf('\n')+1))
   if(!r||!['recommend','revise','experiment'].includes(r.verdict))return false
   if(!reviews.has(c.parent))reviews.set(c.parent,[])
   reviews.get(c.parent).unshift(r)
   reviewTargets.set(c.id,c.parent)
   return true
  }catch{return false}
 }
 function decorate(a){
  a.scene=parse(a)
  a.rating=el('span',null,'','rating')
  a.rating.style.flex='none'
  a.label.insertBefore(a.rating,a.label.children[2])
  a.label.ondblclick=e=>{if(!e.target.closest('button'))open(a)}
 }
 const verdicts={recommend:L('Выбор','Pick'),revise:L('Доработать','Refine'),experiment:L('Опыт','Experiment')}
 function rating(a){return verdicts[reviews.get(a.id)?.[0]?.verdict]||''}
 function select(a){current=a;toolbar()}
 function refresh(){
  for(const a of cards.values())a.rating.textContent=rating(a)
  if(!current)current=library.foreground()||library.all().at(-1)
  toolbar()
  if(refreshGallery)refreshGallery()
 }
 function toolbar(){
  actions.replaceChildren()
  const add=el('div',actions,undefined,'menuAnchor')
  const trigger=button(add,L('Создать','New'),()=>menu.hidden?showMenu():closeMenus(),'','add')
  const menu=el('div',add,undefined,'studioMenu')
  menu.hidden=true
  trigger.setAttribute('aria-haspopup','true')
  function showMenu(){menu.hidden=false;trigger.setAttribute('aria-expanded','true')}
  button(menu,L('Новый макет','New design'),()=>{closeMenus();open(null)})
  button(menu,L('Документ Figma','Figma document'),()=>{closeMenus();newDocument()})
  button(menu,L('Новая доска','New board'),()=>{closeMenus();library.newBoard()})
  button(actions,L('Работы','Works'),()=>gallery(),'','archive')
  const pair=library.selected()
  if(pair.length>=2)button(actions,L('Сравнить','Compare'),()=>gallery(true,false,false,pair),'','compare')
  button(actions,L('Референсы','References'),()=>gallery(false,true),'','ref')
 }
 function closeMenus(){
  const menu=document.querySelector('.studioMenu:not([hidden])')
  if(!menu)return false
  menu.hidden=true
  menu.previousElementSibling.setAttribute('aria-expanded','false')
  return true
 }
 document.addEventListener('pointerdown',e=>{if(!e.target.closest('.menuAnchor'))closeMenus()},true)
 const drafts=new Map()
 let submitted,saveTimer
 function restoreDrafts(json){
  try{for(const [id,data] of JSON.parse(json))if(typeof id==='string'&&data&&typeof data==='object')drafts.set(id,data)}catch{}
 }
 function flushDrafts(){
  if(!saveTimer)return
  clearTimeout(saveTimer);saveTimer=null
  send('drafts',JSON.stringify([...drafts]))
 }
 function record(key,value){
  if(value)drafts.set(key,value);else drafts.delete(key)
  if(drafts.size<=12){send('drafts',JSON.stringify([...drafts]));return}
  if(!saveTimer)saveTimer=setTimeout(flushDrafts,100)
 }
 room.addEventListener('focusout',flushDrafts)
 function resetEditor(){
  editor?.dispose?.()
  if(dirty)send('dirty',false)
  dirty=false;discardTarget=null;refreshGallery=null;editor=null;saveButton=null
  flushDrafts()
 }
 function escape(){
  if(closeMenus()){if(room.hidden)send('interactive','');return}
  if(!room.hidden)exit()
  else activate(null)
 }
 function exit(force=false){
  if(pending)return
  if(!force&&dirty&&discardTarget!==room){
   discardTarget=room;info(L('Есть правки. Сохрани версию или нажми «Назад» ещё раз для отмены.','Unsaved changes. Save the version or press Back again to cancel.'));return
  }
  mode='';resetEditor()
  room.replaceChildren();room.hidden=true;send('editing',false)
  paint()
 }
 function show(kind,title){
  $('#toast').hidden=true;activate(null,false);clearBox();stop();mode=kind;resetEditor()
  room.replaceChildren();room.hidden=false;night.sync()
  header=el('header',room)
  button(header,L('Назад','Back'),()=>exit(),'','back')
  el('b',header,title)
  content=el('div',room);aside=el('aside',room)
  send('editing',true)
 }
 function commit(action,args,key){
  if(pending)return
  pending=header;submitted=key;room.inert=true
  if(saveButton)saveButton.disabled=true
  send('studio',{action,args})
 }
 function published(key){
  const origin=pending
  pending=false;room.inert=false
  if(submitted){record(submitted,null);flushDrafts();submitted=null}
  if(origin!==header)return
  if(mode==='gallery'){
   refreshGallery?.(true);info(L('Сохранено','Saved'));return
  }
  exit(true);info(L('Версия сохранена','Version saved'))
 }
 function failed(){
  pending=false;room.inert=false;submitted=null
  if(saveButton)saveButton.disabled=false
  info(L('Не удалось сохранить. Проверь название, размеры и объём макета до 5 МБ.','Couldn\u2019t save. Check the title and dimensions, and keep the design under 5 MB.'))
 }
 function preview(parent,card,padding=0,run=false){
  const wrap=el('div',parent,undefined,'viewport')
  const sheet=el('div',wrap,undefined,'sheet')
  let scale=1,w=card.width,h=card.height
  function size(width=w,height=h){
   w=width;h=height
   scale=Math.max(.01,Math.min((wrap.clientWidth-padding)/w,(wrap.clientHeight-padding)/h,2))
   Object.assign(sheet.style,{width:w+'px',height:h+'px',transform:'scale('+scale+')'})
   sheet.style.setProperty('--pixel',(1/scale)+'px')
  }
  const watch=new ResizeObserver(()=>{if(wrap.isConnected)size();else watch.disconnect()})
  watch.observe(wrap);size()
  mount({...card,el:sheet},run)
  return {sheet,size,scale:()=>scale}
 }
 function give(a,p){
  button(p,L('Исходник','Source'),()=>send('export',a.id),'','export')
  button(p,L('Для агента','For agent'),()=>send('handoff',a.id))
 }
 function versions(a){
  const lineage=new Set(library.history(a))
  if(a.revised)for(const other of library.all())if(other!==a&&library.history(other).includes(a))lineage.add(other)
  gallery(false,false,false,[...lineage])
 }
 function gallery(blind=false,references=false,trash=false,subset=null){
  if(pending||dirty)return
  const history=subset&&!blind
  show('gallery',trash?L('Корзина','Trash'):history?L('История версий','Version history'):blind?L('Сравнение','Comparison'):references?L('Референсы','References'):L('Работы','Works'))
  const grid=content;grid.className='gallery'
  const available=()=>{
   if(trash)return library.trash().reverse()
   const items=library.all().reverse()
   if(subset)return subset.filter(a=>items.includes(a)).slice().reverse()
   return items
  }
  let list=available(),filtered=[],picked=current,chosen=new Set(),query='',group=''
  if(trash||history){
   button(header,L('Все работы','All works'),()=>gallery())
  }else if(!blind&&!references){
   button(header,L('Корзина','Trash'),()=>gallery(false,false,true))
  }
  if(blind){
   list=list.filter(a=>!a.scene?.source)
   for(let i=list.length-1;i>0;i--){const j=Math.floor(Math.random()*(i+1));[list[i],list[j]]=[list[j],list[i]]}
   picked=list[0]
  }
  const running=blind&&subset?.length===2&&list.length===2
  if(running)list.forEach(a=>library.shown(a))
  let revealed=!blind
  function draw(){
   grid.replaceChildren()
   filtered=list.filter(a=>(trash||subset||references||query||blind||library.visible(a))&&
    (!references||a.scene?.source||a.kind==='image')&&(!group||a.scene?.group===group)&&
    (!query||[a.title,a.scene?.note,a.scene?.source,a.scene?.group,rating(a)].join(' ').toLowerCase().includes(query.toLowerCase())))
   if(!filtered.includes(picked))picked=filtered[0]
   if(!filtered.length)el('p',grid,trash?L('Корзина пуста','Trash is empty'):references?L('Перетащи снимок из Finder или найди источник.','Drag an image from Finder or find a source.'):L('Подходящих работ пока нет.','No matching works yet.'))
   let count=0
   function more(){
    grid.querySelector('.more')?.remove()
    for(const a of filtered.slice(count,count+8)){
     const cell=el('article',grid,undefined,picked===a?'picked':'')
     const pos=list.indexOf(a),code=String.fromCharCode(65+pos%26)+(pos>=26?Math.floor(pos/26):'')
     count++
     const view=preview(cell,a,6,running)
     if(running)view.sheet.classList.add('play')
     const bar=el('div',cell,undefined,'caption')
     el('strong',bar,revealed?a.title:code,'ellipsis')
     if(revealed)el('em',bar,rating(a)||a.scene?.group||'')
     if(!running){
      const cb=el('input',bar);cb.type='checkbox';cb.checked=chosen.has(a.id);cb.title=L('Выбрать','Select')
      cb.onclick=e=>{e.stopPropagation();if(cb.checked)chosen.add(a.id);else chosen.delete(a.id);side()}
     }
     cell.onclick=()=>{
      grid.querySelector('.picked')?.classList.remove('picked');cell.classList.add('picked');picked=a
      if(!trash)library.shown(a)
      side()
     }
     if(!trash&&revealed)cell.oncontextmenu=e=>library.menu(a,e)
    }
    if(count<filtered.length)button(grid,L('Показать ещё','Show more'),more,'more')
   }
   more()
  }
  function side(){
   aside.replaceChildren()
   if(revealed&&!running){
    field(aside,L('Поиск по работам','Search works'),query,v=>{query=v;draw();details()})
    const groups=[...new Set(list.map(a=>a.scene?.group).filter(Boolean))]
    if(groups.length)field(aside,L('Подборка','Group'),group,v=>{group=v;draw();side()},'select',{choices:[['',L('Все','All')],...groups.map(s=>[s,s])]})
   }
   if(chosen.size>=2&&!trash)button(aside,L('Сравнить · ','Compare · ')+chosen.size,()=>gallery(true,false,false,list.filter(a=>chosen.has(a.id))),'wide active')
   if(chosen.size&&revealed)button(aside,(trash?L('Восстановить · ','Restore · '):L('В корзину · ','Move to trash · '))+chosen.size,()=>{
    const batch=list.filter(a=>chosen.has(a.id))
    chosen.clear()
    if(trash)library.restoreCards(batch);else library.remove(batch)
   },'wide')
   if(!revealed)button(aside,L('Раскрыть названия','Reveal titles'),()=>{
    revealed=true
    if(running){
     grid.querySelectorAll('article').forEach((cell,i)=>{
      const card=filtered[i]
      cell.querySelector('strong').textContent=card.title
      cell.oncontextmenu=e=>library.menu(card,e)
     })
    }else draw()
    side()
   },'wide')
   if(references){
    el('h3',aside,L('Поиск источников','Find sources'))
    const q=field(aside,L('Запрос в браузере','Search query'),'',()=>{})
    const line=row(aside)
    for(const [label,site] of [['Awwwards','site:awwwards.com '],[L('Веб','Web'),'']])button(line,label,()=>{if(q.value.trim())send('source','https://www.google.com/search?q='+encodeURIComponent(site+q.value.trim()))},'active')
   }
   el('div',aside,undefined,'details');details()
  }
  function details(){
   const body=aside.querySelector('.details');body.replaceChildren()
   const a=picked
   if(!a&&!references)return
   if(trash){
    if(a){
     el('h3',body,word(a.title))
     button(body,L('Восстановить','Restore'),()=>library.restoreCards([a]),'primary')
    }
    return
   }
   if(a&&revealed){
    el('h3',body,word(a.title))
    el('p',body,a.width+' × '+a.height+(a.parent?L(' · Версия',' · Version'):''))
    if(a.scene?.source)button(body,L('Открыть источник','Open source'),()=>send('source',a.scene.source),'wide active','ref')
    if(a.scene?.note)el('p',body,word(a.scene.note,2048))
    button(body,L('На холсте','On canvas'),()=>{exit();fit(a.id)},'wide')
    button(body,L('Открыть','Open'),()=>open(a),'wide')
    if(!history&&(a.revised||a.parent))button(body,L('История версий','Version history'),()=>versions(a),'wide')
    give(a,body)
    if(!chosen.size)button(body,L('В корзину','Move to trash'),()=>library.remove([a]),'wide')
   }
   if(references){
    el('h3',body,a?.kind==='image'?L('Привязать источник','Attach source'):L('Добавить источник','Add source'))
    const key='ref:'+(a?.id||'new')
    const fields={title:a?.kind==='image'?a.title:'',group,source:'',note:'',...drafts.get(key)}
    for(const [k,name] of [['title',L('Название','Title')],['group',L('Подборка','Group')],['source','https://'],['note',L('Что стоит изучить','What to study')]])field(body,name,fields[k],v=>{fields[k]=v;record(key,fields)},k==='note'?'area':'text',{maxLength:k==='note'?4096:2048})
    saveButton=button(body,L('Сохранить','Save'),()=>{
     if(!/^https:\/\//.test(fields.source)||!fields.note.trim()||!fields.title.trim()){info(L('Добавь название, источник и наблюдение','Add a title, source, and observation'));return}
     commit('reference',{...fields,...(a?.kind==='image'?{imageId:a.id,width:a.width,height:a.height}:{})},key)
    },'primary')
    return
   }
   el('h3',body,L('Рецензия','Review'))
   const key='review:'+a.id
   const saved=drafts.get(key)||{verdict:'recommend',note:''}
   const t=field(body,L('Что работает и что изменить','What works and what to change'),saved.note,v=>{saved.note=v;record(key,saved)},'area',{maxLength:4096})
   field(body,L('Статус','Status'),saved.verdict,v=>{saved.verdict=v;record(key,saved)},'select',{choices:Object.entries(verdicts)})
   saveButton=button(body,L('Записать','Add review'),()=>{
    if(!t.value.trim()){info(L('Напиши наблюдение','Write an observation'));return}
    commit('review',{id:a.id,verdict:saved.verdict,note:t.value,reviewer:L('Я','Me')},key)
   },'primary')
   if(revealed)for(const r of reviews.get(a.id)||[])el('p',body,[verdicts[r.verdict],r.reviewer].filter(Boolean).join(' · ')+'\n'+word(r.note,4096))
  }
  refreshGallery=(force=false)=>{
   const items=available()
   if(!blind)list=items
   else list=list.filter(a=>items.includes(a))
   for(const id of chosen)if(!list.some(a=>a.id===id))chosen.delete(id)
   if(!force&&list.includes(picked)&&(running||aside.contains(document.activeElement)&&document.activeElement.matches('input,textarea,select')))return
   const top=grid.scrollTop;draw();side();grid.scrollTop=top
  }
  draw();side()
 }
 const docPrefix='<script type="application/json" id="nekyia-document">'
 function readDocument(a){
  if(a?.kind!=='html'||!a.content.slice(0,280).includes(docPrefix))return null
  try{
   const data=JSON.parse(a.content.split(docPrefix)[1].split('</scr'+'ipt>')[0])
   const d=data.document,t=data.target
   if(d?.v!==1||!Array.isArray(d.pages)||!d.pages.length||d.pages.length>64||
    !Number.isInteger(t?.width)||t.width<320||t.width>2400||!d.pages.some(p=>p.id===t.page))return null
   if(d.states&&(!Array.isArray(d.states)||d.states.length>16||!d.states.includes(t.state)))return null
   if(d.widths&&(!Array.isArray(d.widths)||d.widths.length>12))return null
   let count=0
   function valid(n,depth=1){
    return depth<=24&&++count<=4096&&typeof n?.id==='string'&&typeof n.type==='string'&&
     (!n.children||Array.isArray(n.children)&&n.children.every(c=>valid(c,depth+1)))
   }
   if(!d.pages.every(p=>typeof p.name==='string'&&typeof p.id==='string'&&valid(p.root))||
    !Object.values(d.components||{}).every(n=>valid(n)))return null
   return data
  }catch{return null}
 }
 function newDocument(){
  show('editor',L('Новый документ','New document'))
  openDocument(null,{target:{page:'home',state:'rest',width:1100},document:{
   v:1,widths:[1100,390],states:['rest','open'],pages:[{id:'home',name:L('Главная','Home'),root:{
    id:'page',type:'frame',padding:44,gap:24,fill:'#F4F4F2',mobile:{padding:24},children:[
     {id:'title',type:'text',text:L('Новый макет','Untitled'),fontSize:76,weight:700,w:'fill',mobile:{fontSize:40}},
     {id:'action',type:'frame',fill:'#141414',padding:[14,24,14,24],radius:36,toState:'open',
      states:{open:{toState:'rest'}},children:[{id:'label',type:'text',fill:'#FFFFFF',text:L('Подробнее','Details'),states:{open:{text:L('Свернуть','Close')}}}]},
     {id:'details',type:'text',text:L('Второе состояние','Second state'),fontSize:24,w:'fill',hidden:true,states:{open:{hidden:false}}}
    ]}}]
  }})
 }
 function openDocument(a,{document:d,target:t}){
  const player=new TextDecoder().decode(Uint8Array.from(atob('__DOCUMENT_B64__'),c=>c.charCodeAt(0)))
  function html(){
   const end='</scr'+'ipt>'
   return '<!doctype html><meta charset="utf-8"><body>'+docPrefix+
    JSON.stringify({document:d,target:t}).replaceAll('<','\\u003c')+end+'<script>'+player+end
  }
  const name=a?word(a.title,94)+' · 2':L('Документ','Document')
  content.className='stage'
  let measuredHeight=0
  const height=()=>measuredHeight||(t.width<700?844:Math.min(a?.height||960,1100))
  const view=preview(content,{kind:'html',width:t.width,height:height(),content:html()},36,true)
  view.sheet.classList.add('play')
  const frame=view.sheet.querySelector('iframe'),bar=el('footer',content)
  const before=frame.srcdoc.split('<!doctype html>')[0]
  const status=el('span',bar,L('Проверяю макет…','Checking layout…'),'ellipsis')
  const widths=[...new Set([...(d.widths||[390,1440]),t.width])]
  const states=d.states||[]
  const selectors={}
  let timer,selected='',scope='states',sizeNote
  const title=field(aside,L('Название','Name'),name,()=>changed(false),'text',{maxLength:100})
  function choose(parent,k,label,values){
   if(values.length<2)return
   selectors[k]=field(parent,label,t[k],val=>{
    t[k]=k==='width'?Number(val):val
    measuredHeight=0;view.size(t.width,height())
    frame.contentWindow.postMessage({type:'nekyia:target',target:t},'*')
    status.textContent='…';controls();countFrames()
   },'select',{choices:values})
  }
  choose(aside,'page',L('Страница','Page'),d.pages.map(p=>[p.id,p.name]))
  const line=row(aside)
  choose(line,'width',L('Ширина','Width'),widths.map(w=>[w,w+' px']))
  choose(line,'state',L('Состояние','State'),states.map(s=>[s,s]))
  const tokens=row(aside)
  choose(tokens,'theme',L('Тема','Theme'),Object.keys(d.themes||{}).map(k=>[k,k]))
  choose(tokens,'locale',L('Язык','Language'),Object.keys(d.locales||{}).map(k=>[k,k]))
  function exportTargets(){
   const result=[]
   for(const page of scope==='all'?d.pages.map(p=>p.id):[t.page]){
    for(const width of ['all','sizes'].includes(scope)?widths:[t.width]){
     for(const state of scope==='one'||!states.length?[t.state]:states){
      result.push({...t,page,width,...(state?{state}:{})})
     }
    }
   }
   return result
  }
  let exportButton
  function countFrames(){
   if(!exportButton)return
   const total=exportTargets().length
   sizeNote.textContent=dirty?L('Сначала сохрани версию.','Save a version first.'):total>32?
    L('Выбери до 32 фреймов.','Choose up to 32 frames.'):L('Фреймов в файле · ','Frames in file · ')+total
   exportButton.disabled=dirty||total>32||!total
  }
  if(a){
   el('h3',aside,'Figma')
   const choices=[['states',L('Все состояния','All states')],['one',L('Текущий кадр','Current frame')],['sizes',L('Все размеры и состояния','All widths and states')]]
   if(d.pages.length>1)choices.push(['all',L('Все страницы и размеры','All pages and widths')])
   field(aside,L('Экспорт','Export'),scope,v=>{scope=v;countFrames()},'select',{choices})
   exportButton=button(aside,L('Сохранить .fig','Export .fig'),()=>send('fig',{id:a.id,targets:exportTargets()}),'','export')
   sizeNote=el('p',aside);countFrames()
  }
  const layers=el('div',aside)
  const issues=el('p',aside)
  function changed(redraw=true){
   if(!dirty)send('dirty',true)
   dirty=true;discardTarget=null
   header.querySelectorAll('[data-saved]').forEach(b=>b.disabled=true)
   countFrames()
   if(redraw){
    clearTimeout(timer)
    timer=setTimeout(()=>{if(frame.isConnected)frame.srcdoc=before+html()},135)
   }
  }
  function controls(){
   layers.replaceChildren()
   el('h3',layers,L('Слои','Layers'))
   const list=[]
   function walk(n,level,path){
    const key=path+'/'+n.id
    list.push({n,key,label:'\u2002'.repeat(level)+(n.mask?'◐ ':'')+word(n.name||n.id,64)})
    for(const c of n.children||[])walk(c,level+1,key)
   }
   walk(d.pages.find(p=>p.id===t.page).root,0,'page')
   for(const [key,n] of Object.entries(d.components||{})){
    walk(n,1,key)
    list.find(x=>x.key===key+'/'+n.id).label='◇ '+key
   }
   const current=list.find(x=>x.key===selected)||list.find(x=>x.n.type==='text')||list[0]
   selected=current.key
   field(layers,L('Слой','Layer'),selected,v=>{selected=v;controls()},'select',{choices:list.map(x=>[x.key,x.label])})
   const n=current.n
   const props=k=>{
    for(const o of [n.states?.[t.state],t.width<=(d.breakpoint??600)?n.mobile:null,n]){
     if(o&&Object.hasOwn(o,k))return o
    }
    return n
   }
   el('p',layers,[n.type,n.mask?L('Альфа-маска','Alpha mask'):null,n.component].filter(Boolean).join(' · '))
   for(const key of ['text','fill']){
    const base=props(key),value=base[key]
    if(typeof value!=='string')continue
    const dict=key==='text'?d.locales?.[t.locale]:d.themes?.[t.theme]
    const ref=value.startsWith('$')&&dict&&Object.hasOwn(dict,value.slice(1))?value.slice(1):null
    const label=(key==='text'?L('Текст','Text'):L('Цвет','Color'))+(ref?' · '+value:'')
    field(layers,label,ref?dict[ref]:value,v=>{if(ref)dict[ref]=v;else base[key]=v;changed()},key==='text'?'area':'color')
   }
   const alpha=props('opacity')
   field(layers,L('Непрозрачность','Opacity'),alpha.opacity??1,v=>{alpha.opacity=v;changed()},'range',{min:0,max:1,step:0.01})
   if(n.type==='path'){
    const path=props('d')
    field(layers,L('Контур SVG','SVG path'),path.d,v=>{path.d=v;changed()},'area')
   }
   if(n.type==='text'){
    const font=props('fontSize')
    field(layers,L('Кегль','Font size'),font.fontSize||16,v=>{font.fontSize=v;changed()},'number',{min:1,max:1024,required:true})
   }
  }
  function receive(event){
   if(event.source!==frame.contentWindow||event.data?.type!=='nekyia:report')return
   const r=event.data
   if(r.target?.page!==t.page||r.target.width!==t.width||!Array.isArray(r.issues)||!Number.isFinite(r.height))return
   const nextHeight=Math.min(2400,Math.max(160,Math.ceil(r.height)))
   if(measuredHeight!==nextHeight){
    measuredHeight=nextHeight
    view.size(t.width,measuredHeight)
   }
   if(states.includes(r.target.state)&&r.target.state!==t.state){
    t.state=r.target.state
    if(selectors.state)selectors.state.value=t.state
    controls()
   }
   status.textContent=t.width+' × '+r.height+'  ·  '+(r.issues.length?L('Замечаний','Issues')+' '+r.issues.length:L('Без переполнений','No overflow'))
   issues.textContent=r.issues.slice(0,8).map(x=>word(x?.id,64)+' · '+word(x?.kind,32)).join('\n')
  }
  window.addEventListener('message',receive)
  frame.onload=()=>frame.contentWindow?.postMessage({type:'nekyia:target',target:t},'*')
  function save(){
   if(!title.value.trim()||aside.querySelector(':invalid'))return info(L('Проверь поля','Check the fields'))
   commit('document',{title:title.value.trim(),document:d,target:t,height:height(),...(a?{parent:a.id}:{})})
  }
  saveButton=button(header,a?L('Сохранить версию','Save version'):L('Сохранить','Save'),save,'primary')
  editor={save,dispose:()=>{clearTimeout(timer);window.removeEventListener('message',receive)}}
  controls()
 }
 function open(a){
  show('editor',a?.title||L('Новый макет','New design'))
  if(a){
   select(a);library.shown(a)
   const host=el('div',header,undefined,'menuAnchor')
   const trigger=button(host,'•••',()=>{if(menu.hidden){menu.hidden=false;trigger.setAttribute('aria-expanded','true')}else closeMenus()})
   trigger.title=L('Действия','Actions')
   trigger.setAttribute('aria-label',trigger.title);trigger.setAttribute('aria-haspopup','true')
   const menu=el('div',host,undefined,'studioMenu')
   menu.hidden=true;give(a,menu);menu.onclick=closeMenus
   for(const b of menu.querySelectorAll('button'))b.dataset.saved='yes'
  }
  const design=readDocument(a)
  if(design)return openDocument(a,design)
  const w=a?.width||960,h=a?.height||540
  const raw=a?.kind==='html'&&!a.scene
  const s=a?.scene?structuredClone(a.scene):{v:1,layers:[],controls:[],background:'#000000',duration:3000}
  const form={title:a?word(a.title,94)+' · 2':L('Эскиз','Sketch'),width:w,height:h}
  if(raw)s.program=a.content
  else if(a&&!a.scene){
   if(a.kind==='text')s.layers.push({id:'text',type:'text',x:30,y:30,w:w-60,h:h-60,text:a.content,fontSize:24,fill:'#ffffff'})
   else s.layers.push({id:'image',type:'image',x:0,y:0,w,h,fit:'contain',src:a.kind==='image'?a.content:'data:image/svg+xml;charset=utf-8,'+encodeURIComponent(a.content)})
  }
  let selected=s.layers.at(-1),play=!!raw||!!s.program&&!s.layers.length,mobile=false,time=null
  content.className='stage'
  const present=preview(content,{width:w,height:h,kind:'html',content:playback(s)},44,true)
  const sheet=present.sheet,frame=sheet.querySelector('iframe')
  const bar=el('footer',content)
  const edit=button(bar,L('Слои','Layers'),()=>{play=false;mobile=false;size();overlay()})
  const run=button(bar,L('Запуск','Run'),()=>{play=true;overlay();frame.focus({preventScroll:true});frame.contentWindow.postMessage({type:'prism:play'},'*');time=null})
  const phone=button(bar,'390',()=>{mobile=!mobile;play=mobile;size();overlay()})
  phone.title=L('Проверить при 390 × 844','Check at 390 × 844')
  const range=el('input',bar);range.type='range';range.min='0';range.max=s.duration||3000;range.value=0
  const stamp=el('em',bar,L('0 мс','0 ms'))
  function post(data){frame.contentWindow?.postMessage(data,'*')}
  function seek(){
   time=+range.value;stamp.textContent=time+L(' мс',' ms');post({type:'prism:seek',time})
  }
  range.oninput=seek
  frame.onload=()=>{if(time!=null)seek()}
  function size(){present.size(mobile?390:form.width,mobile?844:form.height)}
  const changed=()=>{
   if(!dirty)send('dirty',true)
   dirty=true;discardTarget=null
   for(const b of header.querySelectorAll('[data-saved]')){b.disabled=true;b.title=L('Сначала сохрани новую версию','Save the new version first')}
  }
  let timer
  function render(){
   changed()
   clearTimeout(timer)
   timer=setTimeout(()=>{
    if(!frame.isConnected)return
    frame.srcdoc=frame.srcdoc.split('<!doctype html>')[0]+playback(s)
   },65)
  }
  function pos(handle,l){
   Object.assign(handle.style,{left:l.x+'px',top:l.y+'px',width:l.w+'px',height:l.h+'px',transform:'rotate('+Number(l.rotate||0)+'deg)'})
  }
  function overlay(){
   sheet.querySelectorAll('.handle').forEach(b=>b.remove())
   edit.classList.toggle('active',!play);run.classList.toggle('active',play&&!mobile)
   phone.classList.toggle('active',mobile);sheet.classList.toggle('play',play)
   if(play)return
   for(const l of s.layers){
    if(l.hidden)continue
    const handle=el('div',sheet,undefined,'handle'+(selected===l?' selected':''))
    pos(handle,l)
    if(selected===l)el('div',handle,undefined,'knob')
    handle.onpointerdown=e=>{
     if(e.button!==0)return
     const original={...l},resize=e.target.classList.contains('knob')
     selected=l;handle.setPointerCapture(e.pointerId)
     handle.onpointermove=t=>{
      const dx=Math.round((t.clientX-e.clientX)/present.scale()),dy=Math.round((t.clientY-e.clientY)/present.scale())
      if(resize){l.w=Math.max(1,original.w+dx);l.h=Math.max(1,original.h+dy)}
      else{l.x=original.x+dx;l.y=original.y+dy}
      pos(handle,l)
      changed()
      post({type:'prism:geometry',id:l.id,x:l.x,y:l.y,w:l.w,h:l.h})
     }
     handle.onlostpointercapture=()=>{handle.onpointermove=null;overlay();fields()}
    }
   }
  }
  function add(type,extras={}){
   const base={id:type+'-'+Math.random().toString(36).slice(2,7),type,x:Math.round(form.width*.12),y:Math.round(form.height*.2),
    w:Math.round(form.width*.4),h:Math.round(form.height*.42),fill:'#ffffff'}
   if(type==='text')Object.assign(base,{w:Math.round(form.width*.8),text:L('Текст','Text'),fontSize:Math.min(72,Math.round(form.width/9)),weight:500})
   if(type==='path')Object.assign(base,{viewBox:'0 0 100 100',d:'M50 0 Q50 50 100 50 Q50 50 50 100 Q50 50 0 50 Q50 50 50 0Z',w:120,h:120})
   selected=Object.assign(base,extras)
   s.layers.push(selected)
   play=false;mobile=false;size();render();overlay();fields()
  }
  function fields(){
   const scroll=aside.scrollTop
   aside.replaceChildren()
   const group=a?.scene?.group
   const siblings=group?library.all().filter(b=>b.scene?.group===group&&b.parent===a.parent):[]
   if(siblings.length>1){
    el('h3',aside,word(group,60))
    const versions=el('div',aside,undefined,'versions')
    for(const b of siblings){
     button(versions,b.title,()=>{
      if(pending)return
      if(a===b){discardTarget=null;return}
      if(dirty&&discardTarget!==b){discardTarget=b;info(L('Сохрани версию или нажми ещё раз, чтобы перейти без сохранения.','Save the version or press again to switch without saving.'));return}
      open(b)
     },'wide'+(a===b?' active':''))
    }
   }
   if(s.controls.length){
    el('h3',aside,L('Параметры','Parameters'))
    for(const c of s.controls){
     const type=c.type==='color'?'color':c.type==='toggle'?'checkbox':'range'
     const label=word(c.label||c.id,45)
     const display=()=>label+(type==='range'?'   '+c.value:'')
     field(aside,display(),c.value,(v,i)=>{
      c.value=v;changed()
      i.parentElement.firstChild.textContent=display()
      post({type:'prism:params',values:Object.fromEntries(s.controls.map(c=>[c.id,c.value]))})
     },type,type==='range'?{min:c.min??0,max:c.max??100,step:c.step??1}:{})
    }
   }
   el('h3',aside,L('Макет','Design'))
   field(aside,L('Название','Title'),form.title,v=>{form.title=v;changed()},'text',{maxLength:100})
   const dimensions=row(aside)
   for(const k of ['width','height'])field(dimensions,k==='width'?L('Ширина','Width'):L('Высота','Height'),form[k],v=>{form[k]=v;size();changed()},'number',{min:160,max:2400,required:true})
   field(aside,L('Фон','Background'),s.background||'#000000',v=>{s.background=v;render()},'color')
   el('h3',aside,L('Слои  /  ','Layers  /  ')+s.layers.length)
   const tools=row(aside)
   for(const [kind,label] of [['text',L('Т','T')],['rect','▭'],['ellipse','○'],['path','✦']]){
    const b=button(tools,label,()=>add(kind),'active');b.title={text:L('Текст','Text'),rect:L('Прямоугольник','Rectangle'),ellipse:L('Эллипс','Ellipse'),path:L('Контур SVG','SVG path')}[kind]
   }
   const layers=el('div',aside,undefined,'stack')
   for(const l of [...s.layers].reverse()){
    button(layers,(l.hidden?'· ':'')+word(l.type==='text'&&l.text?l.text:l.id,55),()=>{
     selected=l;play=false;mobile=false;size();overlay();fields()
    },selected===l?'active':'')
   }
   if(selected){
    const l=selected,index=s.layers.indexOf(l)
    const order=row(aside)
    for(const direction of [-1,1]){
     button(order,direction===1?L('Выше','Up'):L('Ниже','Down'),()=>{
      s.layers.splice(index,1);s.layers.splice(index+direction,0,l);render();overlay();fields()
     }).disabled=!s.layers[index+direction]
    }
    button(order,l.hidden?L('Вкл','Show'):L('Скрыть','Hide'),()=>{l.hidden=!l.hidden;render();overlay();fields()})
    const prop=(p,k,title,type='number',fallback=0)=>{
     field(p,title,l[k]??fallback,v=>{l[k]=v;render();overlay()},type,type==='number'?{step:'any',...(['w','h','fontSize'].includes(k)?{min:1}:{}),required:true}:{})
    }
    if(l.type==='text')prop(aside,'text',L('Текст','Text'),'area','')
    if(l.type==='path')prop(aside,'d',L('Контур SVG · d','SVG path · d'),'area','')
    for(const pair of [['x','y'],['w','h']]){
     const r=row(aside);for(const k of pair)prop(r,k,k.toUpperCase())
    }
    if(l.type==='text'){
     prop(aside,'fontFamily',L('Шрифт','Font'),'text','system-ui')
     const r=row(aside);prop(r,'fontSize',L('Кегль','Size'),'number',40);prop(r,'weight',L('Вес','Weight'),'number',400)
     const spacing=row(aside);prop(spacing,'spacing',L('Трекинг','Tracking'));prop(spacing,'lineHeight',L('Интерлиньяж','Line height'),'number',1.12)
    }
    if(l.type!=='image')prop(aside,'fill',L('Цвет','Color'),'text','#ffffff')
    const attributes=row(aside);prop(attributes,'rotate',L('Угол','Angle'));prop(attributes,'opacity',L('Плотность','Opacity'),'number',1)
    button(aside,L('Удалить слой','Delete layer'),()=>{
     s.layers.splice(index,1);s.controls=s.controls.filter(c=>c.layer!==l.id);selected=s.layers.at(-1);render();overlay();fields()
    },'wide')
   }
   el('p',aside,L('Перетащи изображение из Finder на макет, чтобы добавить слой.','Drag an image from Finder onto the design to add a layer.'))
   if(s.program)el('p',aside,L('Интерактивный код сохраняется целиком. Его можно изменить через агента.','Interactive code is saved in full. You can change it through the agent.'))
   aside.scrollTop=scroll
  }
  function save(){
   const args={...s,...form};delete args.v;delete args.source
   if(!form.title.trim()||aside.querySelector(':invalid')||(!s.program&&!s.layers.length)){info(L('Проверь поля и добавь хотя бы один слой','Check the fields and add at least one layer'));return}
   if(a?.scene||raw)commit('edit',{...args,id:a.id})
   else commit('draw',{...args,...(a?{parent:a.id}:{})})
  }
  saveButton=button(header,a?L('Сохранить версию','Save version'):L('Сохранить','Save'),save,'primary')
  editor={add,save,form,s}
  overlay();fields()
 }
 function image(c){
  if(!editor?.add)return false
  const r=Math.min(editor.form.width*.75/c.width,editor.form.height*.75/c.height,1)
  editor.add('image',{src:c.toDataURL('image/png'),w:Math.round(c.width*r),h:Math.round(c.height*r)})
  return true
 }
 room.onfocusin=()=>send('editing',true)
 room.onpointerdown=()=>send('editing',true)
 toolbar()
 return {select,refresh,receive,decorate,reviewTargets,open,gallery,versions,escape,restoreDrafts,published,failed,image,get editor(){return editor}}
})()
