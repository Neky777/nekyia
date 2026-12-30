
const $=id=>document.getElementById(id)
let data, english=false, editing=false, projects=new Map(), query=''
const text=(en,ru)=>english?en:ru
const send=(action,params={})=>window.webkit.messageHandlers.overview.postMessage({action,...params})
const say=message=>{const live=$('status');if(live.textContent!==message)live.textContent=message}
function node(tag,cls='',title=''){
 const el=document.createElement(tag)
 el.className=cls
 el.textContent=title
 return el
}
function button(cls,action){
 const el=node('button',cls)
 el.type='button'
 el.onclick=action
 return el
}
function icon(key){
 const shape=document.createElementNS('http://www.w3.org/2000/svg','svg')
 const ref=document.createElementNS(shape.namespaceURI,'use')
 ref.setAttribute('href','#i-'+key)
 shape.setAttribute('class','icon')
 shape.setAttribute('aria-hidden','true')
 shape.append(ref)
 return shape
}
function label(id,s){$(id).textContent=s}
function tool(id,s,glyph){
 const el=$(id)
 el.replaceChildren(icon(glyph))
 el.title=s
 el.setAttribute('aria-label',s)
}
function time(seconds,el=node('time')){
 if(!seconds){el.textContent='—';return el}
 const date=new Date(seconds*1000)
 const elapsed=Math.max(0,Math.floor((Date.now()-date.getTime())/60000))
 const unit=elapsed<60?text('m',' мин'):elapsed<1440?text('h',' ч'):text('d',' дн.')
 const count=elapsed<60?elapsed:elapsed<1440?Math.floor(elapsed/60):Math.floor(elapsed/1440)
 const value=!elapsed?text('now','сейчас'):elapsed<1440*30?count+unit:date.toLocaleDateString(english?'en-US':'ru-RU',{day:'numeric',month:'short'})
 const stamp=date.toISOString(),title=date.toLocaleString(english?'en-US':'ru-RU')
 if(el.textContent!==value)el.textContent=value
 if(el.dateTime!==stamp)el.dateTime=stamp
 if(el.title!==title)el.title=title
 return el
}
// Reuse only rows with identical labels and action targets. Keep duplicates
// distinct and release every row that leaves the visible list.
const signature=Symbol()
function syncRows(parent,items,fields,make){
 const old=new Map()
 for(const row of parent.children){
   const key=row[signature]
   if(!old.has(key))old.set(key,[])
   old.get(key).push(row)
 }
 const rows=items.map(item=>{
   const key=JSON.stringify(fields(item))
   const row=old.get(key)?.shift()
   if(row){
     const clock=row.querySelector('time')
     if(clock&&item.time)time(item.time,clock)
     return row
   }
   const fresh=make(item)
   fresh[signature]=key
   return fresh
 })
 for(const group of old.values())for(const row of group)row.remove()
 let next=parent.firstElementChild
 for(const row of rows){
   if(next===row)next=row.nextElementSibling
   else parent.insertBefore(row,next)
 }
}
function periodStart(){
 const hours={shift:12,day:24,week:168}[$('range').value]||24
 return Date.now()/1000-hours*3600
}
function activityInRange(){
 const from=periodStart()
 return data.activity.filter(e=>e.time>from||e.outcome==='running')
}
function reportNotice(){
 const rows=data.projects
 if(rows.some(p=>p.reportPhase==='disconnected'))return text('Some task reports are unavailable. See Summary.','Часть отчётов недоступна. См. сводку.')
 if(rows.some(p=>p.reportPhase==='loading'))return text('Loading task reports…','Загрузка отчётов…')
 return ''
}
function intro(){
 const now=new Date(),h=now.getHours()
 const greeting=h<5?text('Welcome back','Доброй ночи'):h<12?text('Good morning','Доброе утро'):h<18?text('Good afternoon','Добрый день'):text('Good evening','Добрый вечер')
 const day=now.toLocaleDateString(english?'en-US':'ru-RU',{weekday:'long',month:'long',day:'numeric'})
 const clock=now.toLocaleTimeString(english?'en-GB':'ru-RU',{hour:'2-digit',minute:'2-digit',hour12:false})
 const edit=button('quiet',personalize)
 edit.id='editName'
 edit.dataset.key='editName'
 $('date').replaceChildren(node('span','',day[0].toUpperCase()+day.slice(1)),node('span','',clock),edit)
 const title=text('Personalize your greeting','Изменить имя')
 tool('editName',title,'edit')
 const hello=$('hello')
 hello.textContent=greeting
 if(data.name)hello.append(', ',node('bdi','',data.name))
 hello.append('.')
 hello.title=title
 const recent=activityInRange()
 const changed=new Set(recent.map(x=>x.id)).size
 const finished=recent.filter(e=>e.complete).length
 const pending=data.attention.length
 const stats=$('summary')
 stats.replaceChildren()
 function metric(n,description){
   const span=node('span')
   span.append(node('b','',String(n)),' '+description)
   stats.append(span)
 }
 if(!projects.size){stats.textContent=text('Your workspace is ready.','Рабочее пространство готово.');return}
 const form=(n,one,few,many)=>({one,few,other:many,many}[new Intl.PluralRules('ru').select(n)])
 if(changed)metric(changed,text(changed===1?'active project':'active projects',form(changed,'активный проект','активных проекта','активных проектов')))
 if(finished)metric(finished,text(finished===1?'task completed':'tasks completed',form(finished,'задача выполнена','задачи выполнены','задач выполнено')))
 if(pending)metric(pending,text('for review','на проверку'))
 if(!changed&&!pending)stats.textContent=reportNotice()||text('No activity in this period.','За этот период новых событий нет.')
}
function projectRows(announce=false){
 const q=query.trim().toLocaleLowerCase()
 const items=[]
 for(const p of projects.values()){
   if(q&&!(p.title+' '+p.status).toLocaleLowerCase().includes(q))continue
   items.push(p)
 }
 syncRows($('rows'),items,p=>[p.id,p.icon,p.title,p.status,p.time],p=>{
   const row=button('project',()=>send('project',{id:p.id}))
   row.dataset.key='project'+p.id
   row.append(icon(p.icon),node('strong','',p.title),node('span','desc',p.status),time(p.time))
   row.title=p.title+' · '+p.status
   return row
 })
 if(!items.length)$('rows').append(node('p','empty',text('No matching projects','Проекты не найдены')))
 if(announce)say(q
  ?items.length?text(items.length===1?'1 project found':items.length+' projects found','Найдено проектов: '+items.length):text('No matching projects','Проекты не найдены')
  :text(projects.size===1?'1 project':projects.size+' projects','Проектов: '+projects.size))
}
let outcome='all'
function eventFields(e){
 return [english,e.action,e.id,e.card,e.job,e.time,e.outcome,e.icon,e.detail,projects.get(e.id).title]
}
function updateRow(event,decision){
 const {action,id,detail,card}=event
 const title=projects.get(id).title
 const row=button(decision?'decision':'event',()=>send(action,card?{id,card}:event.job?{id,job:event.job}:{id}))
 row.dataset.key=[row.className,action,id,card||event.job||event.time].join('-')
 if(event.outcome==='review')row.classList.add('review')
 row.title=title+' · '+detail
 const copy=node('span')
 const head=node('strong','',title)
 const body=node('span','desc',detail)
 row.append(icon(event.icon),copy)
 if(decision){
   head.append(node('span','dot'))
   copy.append(head,body)
   const call=node('span','action')
   call.append(node('span','',action==='art'?text('Review','Смотреть'):text('Read','Прочитать')),icon('open'))
   row.append(call)
 }else{
   const top=node('span','row')
   top.append(head,time(event.time))
   copy.append(top,body)
 }
 return row
}
function recap(entries){
 const tasks=entries.filter(e=>e.job && (e.action==='reports'||e.action==='project'))
 const totals=new Map()
 for(const event of entries)totals.set(event.outcome,(totals.get(event.outcome)||0)+1)
 const visible=tasks.length||totals.get('review')
 $('recap').hidden=!visible
 if(!visible||!totals.get(outcome))outcome='all'
 if(!visible)return
 const states=$('states')
 states.setAttribute('aria-label',text('Filter team activity','Фильтр событий команды'))
 const filters=[]
 for(const [value,title] of [
   ['all',text('All','Все')],
   ['review',text('Review','Проверить')],
   ['returned',text('Reported','С отчётом')],
   ['running',text('Running','В работе')]
 ]){
   const count=totals.get(value)
   if(value!=='all'&&!count)continue
   const item=button('state',()=>{
     outcome=value
     activity(true)
     $('events').scrollTop=0
     $(item.id)?.focus({preventScroll:true})
   })
   item.id='state-'+value
   item.dataset.key=item.id
   item.setAttribute('aria-pressed',String(value===outcome))
   item.append(title)
   if(value!=='all')item.append(node('b','',String(count)))
   filters.push(item)
 }
 states.replaceChildren(...filters)
 const reported=$('reported')
 const measured=tasks.filter(e=>Number.isSafeInteger(e.tokens)&&e.tokens>=0)
 reported.hidden=!measured.length
 if(!measured.length)return
 const locale=english?'en-US':'ru-RU'
 const number=new Intl.NumberFormat(locale)
 const tokens=number.format(measured.reduce((sum,e)=>sum+e.tokens,0))
 const scope=measured.length+'/'+tasks.length
 const priced=measured.filter(e=>Number.isFinite(e.cost))
 const cost=priced.length===measured.length
     ? new Intl.NumberFormat(locale,{style:'currency',currency:'USD',maximumFractionDigits:4}).format(priced.reduce((sum,e)=>sum+e.cost,0)) : null
 reported.textContent=text('Tokens','Токены')+'  '+tokens+
   (cost?'  ·  ≈ '+cost:'')+'  ·  '+text(scope+' tasks reported','Данные по заданиям '+scope)
 reported.title=text('Reported worker totals for listed tasks. Cached input is counted once.','Итоги исполнителей по заданиям из списка. Кеш учтён один раз.')
}
function activity(announce=false){
 const entries=activityInRange()
 label('rangeName',$('range').selectedOptions[0].text)
 const control=$('range').closest('.range')
 const hasHistory=data.activity.length||data.brief?.items?.length
 $('activity').hidden=!projects.size&&!hasHistory&&!reportNotice()
 if(control)control.hidden=!hasHistory
 recap(entries)
 const recent=outcome==='all'?entries:entries.filter(e=>e.outcome===outcome)
 syncRows($('events'),recent.slice(0,120),eventFields,item=>updateRow(item,false))
 if(!recent.length)$('events').append(node('p','empty',reportNotice()||text('No activity yet','Пока нет событий')))
 if(recent.length>120)$('events').append(node('p','empty',text('Showing the latest 120 events.','Показаны последние 120 событий.')))
 if(announce)say(recent.length?text(recent.length===1?'1 event':'Showing '+recent.length+' events','Событий: '+recent.length):reportNotice()||text('No events','Событий нет'))
}
const briefOpen=new Set()
function briefVisible(item,from){
 if(item.group==='ongoing'||item.group==='unknown')return true
 return item.live||!item.time||item.time>from
}
function brief(){
 const section=$('brief'), items=data.brief?.items||[], from=periodStart()
 const defs=[
  ['needs',text('Needs attention','Требует внимания')],
  ['stopped',text('Stopped','Остановлено')],
  ['ongoing',text('In progress','В работе')],
  ['done',text('Completed','Завершено')],
  ['unknown',text('Unknown','Неизвестно')]
 ]
 const groups=defs.map(([key,title])=>({key,title,items:items.filter(item=>item.group===key&&briefVisible(item,from))})).filter(group=>group.items.length)
 label('briefRange',$('range').selectedOptions[0]?.text||'')
 $('briefRange').title=text('The brief follows the Activity period. Open tasks, blockers, requests on open jobs and unknown data stay visible.','Сводка следует периоду «Событий». Открытые задания, блокировки, запросы открытых заданий и неизвестные данные видны всегда.')
 if(!groups.length){section.hidden=true;$('briefBody').replaceChildren();return}
 section.hidden=false
 const nodes=[]
 for(const group of groups){
  const wrap=node('div','brief-group')
  wrap.dataset.group=group.key
  const heading=node('div','brief-label')
  heading.append(node('span','',group.title),node('b','',String(group.items.length)))
  wrap.append(heading)
  const open=briefOpen.has(group.key)
  const shown=open?group.items:group.items.slice(0,3)
  shown.forEach((item,index)=>{
   const project=projects.get(item.id), projectTitle=project?project.title:item.id
   const title=item.task||projectTitle
   const row=button('decision brief-item',()=>send(item.action,item.job?{id:item.id,job:item.job}:{id:item.id}))
   row.dataset.key=['brief',group.key,item.id,item.action,item.job||'',item.state,index].join('-')
   row.title=[projectTitle,item.task,item.state,item.context].filter(Boolean).join(' · ')
   const copy=node('span','brief-copy')
   copy.append(node('strong','',title))
   const desc=node('span','desc brief-meta')
   if(item.task)desc.append(node('span','',projectTitle),' · ')
   desc.append(node('span','',item.context?item.state+' · '+item.context:item.state))
   if(item.time)desc.append(' · ',time(item.time))
   copy.append(desc)
   const call=node('span','action')
   const action=item.action==='reconnect'
     ? (item.icon==='server'?text('Reconnect','Подключиться'):text('Retry','Повторить'))
     : item.action==='messages'||item.action==='resources'?text('Read','Прочитать'):text('Open','Открыть')
   call.append(node('span','',action),icon('open'))
   row.append(icon(item.icon),copy,call)
   wrap.append(row)
   if(item.request&&item.job){
    const link=button('brief-request',()=>send(item.request,{id:item.id,job:item.job}))
    link.dataset.key='request-'+item.id+'-'+item.job
    link.textContent=item.request==='resources'?text('View request','Открыть запрос'):text('View messages','К переписке')
    link.setAttribute('aria-label',[link.textContent,projectTitle,title].join(' · '))
    link.append(icon('open'))
    wrap.append(link)
   }
  })
  if(group.items.length>3){
   const more=button('brief-more',()=>{
    if(briefOpen.has(group.key))briefOpen.delete(group.key)
    else briefOpen.add(group.key)
    render()
   })
   more.dataset.key='brief-more-'+group.key
   more.setAttribute('aria-expanded',String(open))
   more.textContent=open?text('Show less','Свернуть'):text('Show '+(group.items.length-3)+' more','Ещё '+(group.items.length-3))
   wrap.append(more)
  }
  nodes.push(wrap)
 }
 $('briefBody').replaceChildren(...nodes)
}
function render(){
 const key=document.activeElement?.dataset.key
 intro()
 label('attentionTitle',!projects.size?text('Get started','Начало работы'):text('Needs attention','Требует внимания'))
 label('count',data.attention.length||'')
 syncRows($('attention'),data.attention,eventFields,item=>updateRow(item,true))
 $('projects').hidden=!projects.size
 if(!projects.size){
   query=''
   $('search').value=''
   if(!$('search').hidden){$('search').hidden=true;searchButton()}
   const start=node('div','start-actions')
   const add=button('primary',()=>send('new'))
   add.dataset.key='start-new'
   add.textContent=text('New project','Новый проект')
   const folder=button('alt',()=>send('openFolder'))
   folder.dataset.key='start-folder'
   folder.textContent=text('Open folder','Открыть папку')
   start.append(add,folder)
   $('attention').append(start)
 }else if(!data.attention.length){
   const empty=node('p','empty')
   const review=activityInRange().some(e=>e.outcome==='review')
   const needs=data.brief?.items?.some(item=>item.group==='needs'&&briefVisible(item,periodStart()))
   empty.append(icon('team'),needs?text('See Summary for team requests and blockers.','Запросы и блокировки команды — в сводке.'):review?text('See Activity for team requests and issues.','Запросы команды и проблемы смотри в событиях.'):reportNotice()||text('You’re all caught up.','Всё просмотрено.'))
   $('attention').append(empty)
 }
 projectRows()
 brief()
 activity()
 if(key)Array.from(document.querySelectorAll('[data-key]')).find(el=>el.dataset.key===key)?.focus({preventScroll:true})
}
function searchButton(){
 const open=!$('search').hidden
 tool('find',open?text('Close search','Закрыть поиск'):$('search').placeholder,open?'close':'find')
 $('find').setAttribute('aria-expanded',String(open))
 $('find').setAttribute('aria-controls','search')
}
function toggleSearch(){
 query=''
 $('search').value=''
 $('search').hidden=!$('search').hidden
 searchButton()
 projectRows()
 if(!$('search').hidden)$('search').focus()
 else $('find').focus({preventScroll:true})
}
let opener=null
function personalize(){
 editing=true
 opener=document.activeElement instanceof HTMLElement?document.activeElement:null
 $('name').value=data.name||''
 label('skip',data.name?text('Remove name','Убрать имя'):text('Skip for now','Пропустить'))
 $('welcome').hidden=false
 $('dashboard').hidden=true
 window.scrollTo(0,0)
 $('name').focus({preventScroll:true})
 $('name').select()
}
function save(value){
 if(!editing)return
 send('name',{value})
 editing=false
 $('dashboard').hidden=false
 $('welcome').hidden=true
 data.name=value.trim()
 intro()
 const back=opener?.id==='editName'?$('editName'):$('hello')
 opener=null
 back?.focus({preventScroll:true})
 if(!data.motion||matchMedia('(prefers-reduced-motion:reduce)').matches)return
 for(const el of document.querySelectorAll('.headline,.columns')){
  el.animate([{opacity:0,transform:'translateY(6px)'},{opacity:1,transform:'none'}],
     {duration:160,fill:'backwards',easing:'ease-out'})
 }
}
$('submit').onclick=()=>save($('name').value)
$('skip').onclick=()=>save('')
$('hello').onclick=personalize
$('name').onkeydown=e=>{
 if(e.key==='Enter'&&!e.isComposing){e.preventDefault();save($('name').value)}
}
$('search').oninput=e=>{query=e.target.value;projectRows(true)}
$('find').onclick=toggleSearch
$('range').onchange=()=>{outcome='all';render();$('events').scrollTop=0}
document.addEventListener('keydown',e=>{
 if(e.isComposing||e.altKey||e.metaKey||e.ctrlKey)return
 if(e.key==='Escape'){
   if(editing){e.preventDefault();save(data.name||'')}
   else if(!$('search').hidden){e.preventDefault();toggleSearch()}
 }else if(e.key==='/'&&!editing&&$('search').hidden&&projects.size){
   e.preventDefault();toggleSearch()
 }
})
let chromeLanguage=null
function localize(){
 label('welcomeLabel',text('Welcome to NEKYIA','Добро пожаловать в NEKYIA'))
 label('question',text('What should we call you?','Как тебя называть?'))
 $('name').placeholder=text('Your name','Твоё имя')
 $('name').setAttribute('aria-label',$('name').placeholder)
 $('submit').replaceChildren(text('Continue','Продолжить'),icon('next'))
 label('skip',data.name?text('Remove name','Убрать имя'):text('Skip for now','Пропустить'))
 label('briefTitle',text('Summary','Сводка'))
 $('briefTitle').title=text('Current work and recent events from loaded reports.','Текущая работа и недавние события по загруженным отчётам.')
 label('projectsTitle',text('Projects','Проекты'))
 label('activityTitle',text('Activity','События'))
 $('search').placeholder=text('Find a project','Найти проект')
 $('search').setAttribute('aria-label',$('search').placeholder)
 searchButton()
 $('range').setAttribute('aria-label',text('Activity period','Период событий'))
 $('range').options[0].textContent=text('Last 12 hours','За 12 часов')
 $('range').options[1].textContent=text('Last 24 hours','За сутки')
 $('range').options[2].textContent=text('Last 7 days','За неделю')
}
window.updateOverview=snapshot=>{
 const first=!data
 data=snapshot
 projects=new Map(data.projects.map(item=>[item.id,item]))
 english=data.english
 document.documentElement.dataset.theme=data.theme||'graphite'
 document.documentElement.lang=english?'en':'ru'
 document.documentElement.classList.toggle('still',!data.motion)
 document.body.classList.toggle('mono',data.mono)
 if(!data.motion)document.getAnimations().forEach(a=>a.cancel())
 if(chromeLanguage!==english){localize();chromeLanguage=english}
 render()
 document.body.classList.add('mounted')
 if(first&&data.welcome)personalize()
}
setInterval(()=>{if(data&&!editing&&!document.hidden&&!document.documentElement.classList.contains('paused'))render()},60000)
send('ready')
