'use strict';
const $=id=>document.getElementById(id)
const icon=name=>`<svg class="icon" aria-hidden="true"><use href="#i-${name}"/></svg>`
const text=(en,ru)=>russian?ru:en
const put=(id,copy)=>$(id).textContent=copy
const tool=(id,html,label)=>{
  $(id).innerHTML=html
  $(id).title=label
  $(id).setAttribute('aria-label',label)
}
const entry=document.body.dataset.entry
let russian=false,first=entry==='welcome',personal=first?'':null
let answers=[null,null],choices=[],filter=''
const reduced=matchMedia('(prefers-reduced-motion: reduce)')
function stopTransitions(){
 for(const el of document.querySelectorAll('.intro .sky,.headline,.columns')){
  if(el.getAnimations)el.getAnimations().forEach(animation=>animation.cancel())
 }
}
reduced.addEventListener('change',stopTransitions)
const demoStart=new Date()
const nowMinutes=()=>Math.floor((Date.now()-demoStart.getTime())/60000)

function projectData(){
 return [
  ['NEKYIA','lead',text('Default language','Язык по умолчанию'),text('Which language should Prism use on first launch?','Какой язык установить при первом запуске Prism?'),text('Reply','Ответить')],
  ['MERIDIAN','artboard',text('Homepage design','Главная страница'),text('Two homepage concepts are ready to review.','Готовы два варианта главной страницы.'),text('Review','Смотреть')],
  ['Trace','browser'],
  ['Orbit','git'],
  ['Selene','wave']
 ]
}
function activity(){
 // Project ID, relative minutes, icon, event, short project summary, completion.
 const log=[
  [0,5,'lead',text('Codex checked the English menus.','Codex проверил английское меню.'),text('Waiting for your reply','Ждёт твоего ответа'),false],
  [1,17,'artboard',text('Orbit and Fold are on the canvas.','На холсте «Орбита» и «Складка».'),text('Ready for review','Ждёт оценки'),true],
  [2,32,'browser',text('The homepage passed three layout checks.','Главная проверена на трёх экранах.'),text('Mobile layout verified','Проверка вёрстки пройдена'),true],
  [3,62,'git',text('Server AI started a build from main.','Сборка из ветки main запущена.'),text('Building on Server AI','Сборка на Server AI'),false],
  [4,135,'wave',text('All dependencies installed locally.','Зависимости установлены.'),text('Environment ready','Окружение готово'),true],
  [0,189,'team',text('All 181 tests passed for Prism 53.','В Prism 53 прошли все тесты.'),text('181 tests passed','181 тест пройден'),true],
  [3,1550,'git',text('Changes pushed to the review branch.','Изменения отправлены в ветку для проверки.')],
  [1,3150,'artboard',text('Reference images added to the canvas.','На холст добавлены референсы.')],
  [2,5900,'browser',text('The tablet preview is ready.','Готово превью для планшетов.')]
 ]
 return choices.map(({id,at})=>{
   const name=optionsFor(id)[answers[id]]
   return [id,at,id===0?'lead':'artboard',id===0?text('You chose “'+name+'” for first launch.','При первом запуске выбран вариант «'+name+'».'):text('You chose “'+name+'” for the homepage.','Для главной ты выбрал вариант «'+name+'».'),id===0?text('Language selected','Язык выбран'):text('Design selected','Макет выбран'),false]
 }).concat(log)
}
function optionsFor(id){
 return id===0?[text('System language','Как в системе'),'English','Русский']:[text('A · Orbit','A · Орбита'),text('B · Fold','B · Складка')]
}
function ago(min){
 const diff=Math.max(0,min+nowMinutes()),val=diff>=1440?Math.floor(diff/1440):diff>=60?Math.floor(diff/60):diff
 const unit=diff>=1440?text('d',' дн.'):diff>=60?text('h',' ч'):text('m',' мин')
 const when=new Date(demoStart.getTime()-min*60000)
 return `<time datetime="${when.toISOString()}" title="${when.toLocaleString(russian?'ru-RU':'en-US')}">${diff?val+unit:text('now','сейчас')}</time>`
}
function header(){
 document.documentElement.lang=russian?'ru':'en'
 put('pageTitle',first?text('Welcome','Знакомство'):text('Overview','Обзор'))
 $('ru').setAttribute('aria-pressed',String(russian))
 $('en').setAttribute('aria-pressed',String(!russian))
 $('personalize').hidden=first
 $('reset').hidden=first
 const label=text('Personalize','Изменить имя')
 tool('personalize',icon('edit')+'<span>'+label+'</span>',label)
 tool('reset',icon('reload'),text('Reset demo','Начать демо заново'))
}
function greeting(){
 const date=new Date()
 const hh=date.getHours()
 const greet=(entry==='welcome'&&hh<5)?text('Hello','Доброй ночи'):hh<5?text('Welcome back','Доброй ночи'):hh<12?text('Good morning','Доброе утро'):hh<18?text('Good afternoon','Добрый день'):text('Good evening','Добрый вечер')
 const name=personal??text('Alex','Алекс')
 const day=date.toLocaleDateString(russian?'ru-RU':'en-US',{weekday:'long',day:'numeric',month:'long'})
 const clock=date.toLocaleTimeString(russian?'ru-RU':'en-GB',{hour:'2-digit',minute:'2-digit',hour12:false})
 $('date').innerHTML=`<span>${day[0].toUpperCase()+day.slice(1)}</span><span>${clock}</span>`
 const label=$('hello')
 label.textContent=greet
 if(name){
   const b=document.createElement('bdi')
   b.textContent=name
   label.append(', ',b)
 }
 label.append('.')
 label.title=text('Edit your name','Изменить имя')
 const pending=answers.filter(v=>v===null).length
 const today=activity().filter(e=>e[1]+nowMinutes()<1440)
 const done=today.filter(e=>e[5]).length
 const projects=new Set(today.map(e=>e[0])).size
 $('summary').innerHTML=[
  text(`<b>${projects}</b> projects updated`,`<b>${projects}</b> проектов с обновлениями`),
  text(`<b>${done}</b> tasks completed`,`<b>${done}</b> задачи выполнены`),
  pending?text(`<b>${pending}</b> for review`,`<b>${pending}</b> на рассмотрении`):text('All caught up','Всё просмотрено')
 ].map(s=>'<span>'+s+'</span>').join('')
}
function renderRows(){
 const log=activity(),q=filter.trim().toLocaleLowerCase()
 const projects=projectData()
 const ids=[...new Set(log.map(line=>line[0]))]
 $('rows').innerHTML=ids.map(id=>{
   const [name,mark]=projects[id]
   const [,at,,,summary]=log.find(item=>item[0]===id)
   if(q && !(name+' '+summary).toLocaleLowerCase().includes(q))return ''
   return `<button class="project" data-project="${id}">${icon(mark)}<strong>${name}</strong><span class="desc">${summary}</span>${ago(at)}</button>`
 }).join('')||`<p class="empty">${text('No matching projects','Проекты не найдены')}</p>`
}
function renderActivity(){
 const week=$('range').value==='week'
 const period=week?7:1
 const options=[text('Last 24 hours','За сутки'),text('Last 7 days','За неделю')]
 $('range').setAttribute('aria-label',text('Activity period','Период событий'))
 options.forEach((s,i)=>$('range').options[i].textContent=s)
 put('rangeName',options[week?1:0])
 const projects=projectData()
 $('events').innerHTML=activity().filter(row=>row[1]+nowMinutes()<period*1440).map(([id,at,mark,desc])=>
  `<button class="event" data-project="${id}">${icon(mark)}<span><span class="row"><strong>${projects[id][0]}</strong>${ago(at)}</span><span class="desc">${desc}</span></span></button>`
 ).join('')||`<p class="empty">${text('No activity yet','Пока нет событий')}</p>`
}
function render(){
 header()
 $('welcome').hidden=!first
 $('dashboard').hidden=first
 if(first){
   put('welcomeLabel',text('Welcome to NEKYIA','Добро пожаловать в NEKYIA'))
   put('question',text('What should we call you?','Как тебя называть?'))
   $('name').placeholder=text('Your name','Твоё имя')
   $('name').setAttribute('aria-label',$('name').placeholder)
   put('skip',personal===null||personal?text('Continue without a name','Продолжить без имени'):text('Skip for now','Пропустить'))
   $('submit').innerHTML=text('Continue','Продолжить')+icon('next')
   return
 }
 greeting()
 const pending=[0,1].filter(i=>answers[i]===null)
 const projects=projectData()
 put('attentionTitle',text('Needs attention','Требует внимания'))
 put('count',pending.length||'')
 $('attention').innerHTML=pending.map(i=>{
  const [name,mark,,question,action]=projects[i]
  return `<button class="decision" data-answer="${i}">${icon(mark)}<span><strong>${name}<span class="dot"></span></strong><span class="desc">${question}</span></span><span class="action"><span>${action}</span>${icon('open')}</span></button>`
 }).join('')||`<p class="empty">${icon('team')}${text('No open questions. You’re all caught up.','Готово. Сейчас твоего ответа никто не ждёт.')}</p>`
 put('projectsTitle',text('Projects','Проекты'))
 put('activityTitle',text('Activity','События'))
 $('search').placeholder=text('Find a project','Найти проект')
 $('search').setAttribute('aria-label',$('search').placeholder)
 tool('find',icon($('search').hidden?'find':'close'),$('search').hidden?$('search').placeholder:text('Close search','Закрыть поиск'))
 renderRows()
 renderActivity()
}
function poster(index){
 // Two self-contained typographic covers for the illustrative studio brief.
 const lines=[]
 const tau=2*Math.PI
 if(index===0){
   for(let i=0;i<80;i++){
     const a=tau*i/80
     const cy=130+43*Math.sin(a*2),cx=307+62*Math.cos(a)
     lines.push(`<ellipse cx="${cx.toFixed(2)}" cy="${cy.toFixed(2)}" rx="39" ry="61" transform="rotate(${Math.round(110*Math.sin(a))} ${cx.toFixed(2)} ${cy.toFixed(2)})" opacity=".68"/>`)
   }
 }else{
   for(let i=0;i<52;i++){
     const x=33+i*6.5
     const up=149+17*Math.cos(i*.088)
     const b=179+12*Math.cos(.13*i)
     lines.push(`<path d="M${x} ${up} l28 -19 L${x+21} ${b} l-21 24Z" stroke="none" fill="white" opacity="${(.48+.44*Math.sin(i*.12)).toFixed(2)}"/>`)
   }
 }
 const type=index===0?'<text x="22" y="135" font-size="29" letter-spacing="-1.2">MERIDIAN®</text>':'<text x="15" y="94" font-size="78" textLength="384" lengthAdjust="spacingAndGlyphs" letter-spacing="-3">MERIDIAN</text>'
 return `<svg aria-hidden="true" viewBox="0 0 420 258"><g stroke="#fff" stroke-width=".8" fill="none">${lines.join('')}</g>
 <g fill="#fff" font-family="Helvetica Neue, Arial, sans-serif" font-weight="600">${type}
 <g font-size="8" letter-spacing=".5"><text x="22" y="22">DESIGN STUDIO</text><text x="368" y="22">MENU</text>
 <text x="22" y="240">SELECTED WORK</text><text x="355" y="240">01 — 06</text></g></g></svg>`
}
const modal=$('modal')
function panel(title,mark,caption,contents,wide=false){
 modal.classList.toggle('wide',wide)
 $('content').innerHTML=`<button class="quiet" aria-label="${text('Close','Закрыть')}" id="dismiss">${icon('close')}</button>
 <div class="kicker">${icon(mark)}${caption}</div><h2 id="dialogTitle">${title}</h2>${contents}`
 $('dismiss').onclick=()=>modal.close()
 if(!modal.open)modal.showModal()
 modal.scrollTop=0
 $('dismiss').focus({preventScroll:true})
}
function decide(id){
 const [name,mark,,question]=projectData()[id]
 const options=optionsFor(id)
 let selected=answers[id]
 const desc=id===0?text('Prism supports English and Russian. I suggest following the Mac’s language. If neither matches, Prism will open in English.','В Prism есть русский и английский. Предлагаю учитывать язык Mac. Если он не поддерживается, откроем Prism на английском.'):text('Which direction should we develop for the studio’s homepage?','Какой вариант возьмём за основу для сайта студии?')
 const title=id===0?question:text('Choose a homepage','Выбери главную страницу')
 const controls=options.map((s,i)=>`<button class="${id===1?'poster':'choice'}" data-choice="${i}" aria-pressed="${selected===i}">${id===1?poster(i):''}<span>${s}</span></button>`).join('')
 panel(title,mark,name+text(id===0?'  /  Codex':'  /  Canvas',id===0?'  /  Codex':'  /  Холст'),
 `<p>${desc}</p><div class="${id===1?'posters':'choices'}">${controls}</div>
 <div class="actions"><p class="foot">${text('Preview only. Nothing will be sent.','Пример. Ответ останется в макете.')}</p>
 <button id="apply" class="primary" disabled>${text('Save choice','Сохранить выбор')}</button></div>`,id===1)
 const buttons=[...modal.querySelectorAll('[data-choice]')]
 buttons.forEach((el,i)=>el.onclick=()=>{
   selected=i
   buttons.forEach((b,n)=>b.setAttribute('aria-pressed',String(i===n)))
   $('apply').disabled=selected===answers[id]
 })
 $('apply').onclick=()=>{
   if(selected===null)return
   answers[id]=selected
   choices=choices.filter(item=>item.id!==id)
   choices.unshift({id,at:-nowMinutes()})
   modal.close()
   render()
   put('status',text('Saved in the preview','Выбор сохранён в макете'))
   ;(document.querySelector('.decision')||$('find')).focus({preventScroll:true})
 }
}
function openProject(id){
 const [name,mark]=projectData()[id]
 const history=activity().filter(e=>e[0]===id)
 const [,,,last]=history[0]
 let body=`<p>${last}</p>`
 if(answers[id]===null)body+=`<p style="margin-top: .85rem">${projectData()[id][3]}</p>`
 if(history.length>1){
  body+=`<div class="history">${history.slice(1).map(([,at,,description])=>`<div class="record"><span>${description}</span>${ago(at)}</div>`).join('')}</div>`
 }
 if(id<2){
   const action=answers[id]!==null?text('Change choice','Изменить выбор'):projectData()[id][4]
   body+=`<div class="actions"><button class="primary" data-answer="${id}">${action}${icon('open')}</button></div>`
 }
 panel(name,mark,text('Projects','Проекты')+' / '+(id===3?'Server AI':text('This Mac','Этот Mac')),body)
}
function reveal(el){
 el.classList.remove('arrive')
 void el.offsetWidth
 el.classList.add('arrive')
}
function personalize(){
 stopTransitions()
 first=true
 $('name').value=personal??''
 render()
 reveal($('welcome'))
 $('name').focus()
 $('name').select()
}
function start(name){
 const mark=document.querySelector('#welcome .sky').getBoundingClientRect()
 personal=name
 first=false
 render()
 window.scrollTo(0,0)
 const sky=document.querySelector('.intro .sky')
 const end=sky.getBoundingClientRect()
 const dx=mark.x+mark.width/2-end.x-end.width/2
 const dy=mark.y+mark.height/2-end.y-end.height/2
 const size=box=>Math.min(box.width/536,box.height/226)
 if(innerWidth>660 && size(mark)>0 && size(end)>0 && sky.animate && !reduced.matches){
   sky.animate([{transform:`translate(${dx}px,${dy}px) scale(${size(mark)/size(end)})`},{transform:'none'}],
     {duration:460,easing:'cubic-bezier(.24,.74,.23,1)'})
   for(const sel of ['.headline','.columns']){
     document.querySelector(sel).animate([{opacity:0,transform:'translateY(6px)'},{opacity:1,transform:'none'}],
       {duration:230,delay:sel==='.headline'?125:175,fill:'backwards',easing:'ease-out'})
   }
 }else reveal($('dashboard'))
}
function reset(){
 stopTransitions()
 answers=[null,null]
 choices=[]
 filter=''
 $('search').hidden=true
 $('search').value=''
 $('range').value='day'
 personal=entry==='welcome'?'':null
 first=entry==='welcome'
 $('name').value=''
 render()
 if(first)$('name').focus()
}
function toggleSearch(){
 $('search').hidden=!$('search').hidden
 filter=''
 $('search').value=''
 render()
 if(!$('search').hidden)$('search').focus()
 else $('find').focus({preventScroll:true})
}
document.addEventListener('click',evt=>{
 const item=evt.target.closest('[data-answer],[data-project]')
 if(!item)return
 if(item.hasAttribute('data-answer'))decide(+item.dataset.answer)
 else openProject(+item.dataset.project)
})
modal.onclick=evt=>{if(evt.target===modal)modal.close()}
$('submit').onclick=()=>start($('name').value.trim())
$('name').onkeydown=evt=>{
 if(evt.key==='Enter'&&!evt.isComposing){evt.preventDefault();$('submit').click()}
}
$('en').onclick=()=>{russian=false;render()}
$('ru').onclick=()=>{russian=true;render()}
$('personalize').onclick=personalize
$('hello').onclick=personalize
$('skip').onclick=()=>start('')
$('reset').onclick=reset
$('find').onclick=toggleSearch
$('search').oninput=()=>{filter=$('search').value;renderRows()}
$('range').onchange=renderActivity
document.addEventListener('keydown',e=>{
 if(modal.open||e.isComposing||e.altKey||e.metaKey||e.ctrlKey)return
 if(e.key==='Escape'){
   if(first){e.preventDefault();start(personal)}
   else if(!$('search').hidden){e.preventDefault();toggleSearch()}
 }else if(e.key==='/'&&!first&&$('search').hidden){
   e.preventDefault()
   toggleSearch()
 }
})
function refreshTimes(){
 if(first||document.hidden)return
 greeting()
 document.querySelectorAll('time[datetime]').forEach(el=>{
   const since=Math.round((demoStart-new Date(el.dateTime))/60000)
   el.outerHTML=ago(since)
 })
}
setInterval(refreshTimes,60000)
document.addEventListener('visibilitychange',refreshTimes)
render()
