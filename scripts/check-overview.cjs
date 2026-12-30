// Offline, synthetic projects only. Timings measure JS and forced layout in WebKit.
const {webkit}=require('playwright')
const fs=require('node:fs')
const assert=require('node:assert/strict')
const path=require('node:path')
const file=path.join(process.argv[2]||'build/release/NEKYIA.app','Contents/Resources/Overview.html')
const measure=process.argv.includes('--measure')
async function run(browser,file,english){
 const w=await browser.newPage({viewport:{width:1220,height:800},offline:true,reducedMotion:'reduce',timezoneId:'UTC'})
 const errors=[]
 w.on('pageerror',e=>errors.push(String(e)))
 w.setDefaultTimeout(4000)
 await w.goto('about:blank')
 await w.evaluate(()=>{
   window.events=[]
   Object.defineProperty(window,'webkit',{value:{messageHandlers:{overview:{postMessage:e=>window.events.push(e)}}},configurable:true})
 })
 await w.setContent(fs.readFileSync(file,'utf8'))
 await w.evaluate(english=>{
   const check=(ok,label)=>{if(!ok)throw Error(label)}
   let now=Date.now()
   Date.now=()=>now
   const t=now/1000-30
   const project=id=>({id,title:'Project '+id,icon:'agents',time:t,status:'Running'})
   const event={id:'a',action:'reports',job:'job-1',icon:'team',detail:'Returned',time:t,outcome:'returned'}
   const art={id:'b',action:'art',card:'a'.repeat(32),icon:'artboard',detail:'Outline',time:t}
   const state={english,name:'',motion:false,mono:true,welcome:false,
     projects:[project('a'),project('b')],attention:[art],activity:[event,event,art],brief:{items:[]}}
   const update=()=>window.updateOverview(JSON.parse(JSON.stringify(state)))
   const rows=()=>[...document.querySelectorAll('#events .event')]
   const projects=()=>[...document.querySelectorAll('#rows .project')]
   const attention=()=>document.querySelector('#attention .decision')
   update()
   check(rows().length===3&&rows()[0]!==rows()[1],'duplicate events merged')
   const first=rows()[0],work=rows()[2],other=projects()[1]
   const clock=work.querySelector('time'),before=clock.textContent
   work.focus()
   now+=60000
   const latest={...event,job:'job-2',detail:'Blocked',outcome:'review'}
   state.activity.unshift(latest)
   state.projects.reverse()
   update()
   check(rows()[1]===first&&rows()[3]===work&&projects()[0]===other,'unmodified rows replaced')
   check(document.activeElement===work&&clock.textContent!==before,'focus or relative time lost')
   rows()[0].click()
   check(events.at(-1).job==='job-2'&&events.at(-1).action==='reports','wrong job after insert')
   rows()[3].click()
   check(events.at(-1).card===art.card&&events.at(-1).id==='b','wrong card')
   state.projects[0].title='Renamed'
   state.attention=[{...art,card:'f'.repeat(32)}]
   state.activity=[{...latest,detail:'Changed',action:'resources',job:'job-3'},art]
   state.english=!english
   update()
   check(rows().length===2&&rows()[1].textContent.includes('Renamed'),'stale title')
   check(rows()[0].classList.contains('review')&&rows()[0].textContent.includes('Changed'),'stale review')
   check(attention().textContent.includes(english?'Смотреть':'Review'),'stale language')
   rows()[0].click()
   check(events.at(-1).action==='resources'&&events.at(-1).job==='job-3','stale action')
   attention().click()
   check(events.at(-1).card===state.attention[0].card,'stale attention card')
   document.querySelector('#find').click()
   const field=document.querySelector('#search')
   field.value='renamed'
   field.dispatchEvent(new Event('input'))
   check(projects().length===1,'filter')
   projects()[0].click()
   check(events.at(-1).action==='project'&&events.at(-1).id==='b','stale project')
   state.projects=[]; state.attention=[]; state.activity=[]
   update()
   check(!projects().length&&!rows().length&&!attention()&&field.hidden,'stale rows')
   update()
   check(document.querySelectorAll('[data-key=start-folder]').length===1,'duplicate placeholder')
 },english)
 const results=measure?await w.evaluate(async english=>{
   const run=(count,frames)=>{
    const now=Math.trunc(Date.now()/1000)
    const id=i=>'C9600673-B2A0-47AE-A36A-'+String(i).padStart(12,'0')
    const projects=Array.from({length:count},(_,i)=>({id:id(i),title:'Demo '+i,icon:'artboard',status:'New on canvas',time:now-120-i*60}))
    const attention=projects.map((p,i)=>({id:p.id,icon:p.icon,action:'art',card:String(i).padStart(32,'0'),time:p.time,detail:'New work on the canvas'}))
    const activity=Array.from({length:count*40},(_,i)=>({id:id(i%count),icon:'artboard',action:'art',card:String(i).padStart(32,'0'),time:now-90-5*i,detail:'New work added to the canvas'}))
    const state={english,motion:false,mono:true,projects,attention,activity,brief:{items:[]},name:'Demo',welcome:false}
    const times=[]
    for(let i=0;i<frames+3;i++){
     state.name='Demo '+i
     if(i%2===0) {
       state.activity.pop()
       state.activity.unshift({...activity[0],card:String(90000+i).padStart(32,'0'),time:now})
       state.projects[i%count].time=now
     }
     const d=JSON.stringify(state)
     const s=performance.now()
     window.updateOverview(JSON.parse(d))
     const js=performance.now()
     void document.body.offsetHeight
     if(i>=3) times.push([js-s,performance.now()-s])
    }
    if(document.querySelectorAll('#events .event').length!==Math.min(120,activity.length)) throw Error('bad count')
    if(document.querySelectorAll('#rows .project').length!==count) throw Error('bad projects')
    const date=new Date(now*1000)
    const el=document.querySelector('#events time')
    if(el.title!==date.toLocaleString(english?'en-US':'ru-RU'))throw Error('bad title '+el.title)
    const key=document.querySelector('#events .event')
    key.focus()
    window.updateOverview(state)
    if(document.activeElement.dataset.key!==key.dataset.key) throw Error('lost focus')
    document.activeElement.click()
    if(events.at(-1).card!==activity[0].card) throw Error('stale routing')
    return times
   }
   return {normal:run(5,12),heavy:run(50,12)}
 },english):null
 await w.close()
 assert.deepEqual(errors,[])
 return results
}
;(async()=>{
 const browser=await webkit.launch()
 try {
  for(const english of [true,false]){
   const results=await run(browser,file,english)
   console.log('Overview OK',english?'EN':'RU',results?JSON.stringify(results):'')
  }
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exit(1)})
