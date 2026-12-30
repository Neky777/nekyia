// NODE_PATH="$(npm root -g)" node scripts/check-art-paint.cjs [prior checkout] [--rounds 4]
// Compare just ArtBoard.html and ArtLibrary.js using the same bundled dependencies.
const assert=require('node:assert/strict')
const path=require('node:path')
const {webkit}=require('playwright')
const boardHTML=require('./check-art-library.cjs')
const root=path.join(__dirname,'..')

async function open(browser,html,count){
 const page=await browser.newPage({viewport:{width:956,height:672}})
 await page.route('**/*',route=>route.abort())
 await page.evaluate(()=>{
  window.webkit={messageHandlers:{prismArt:{postMessage(){}}}}
 })
 await page.setContent(html)
 await page.evaluate(count=>{
  night.configure('stars',false)
  const positions={},owner={}
  const batch=Array.from({length:count},(_,i)=>{
   const id=i.toString(16).padStart(32,'0')
   positions[id]={x:i%8*574,y:Math.floor(i/8)*402}
   owner[id]='main'
   return {id,title:'Sheet '+i,kind:'text',content:'Synthetic card',width:520,height:300}
  })
  const boards=[{id:'main'}]
  if(count===32){
   boards.push({id:'second'})
   owner[batch.at(-1).id]='second'
  }
  restore(JSON.stringify({positions,x:30,y:75,z:1,manual:true,library:{boards,owner,active:'main'}}))
  update(batch,'')
 },count)
 return page
}

async function controls(browser,html){
 const p=await open(browser,html,32)
 // Search the gallery for a card outside the camera, then reveal and drag it.
 await p.evaluate(()=>studio.gallery())
 await p.locator('#room aside input').first().fill('Sheet 29')
 assert.equal(await p.locator('.gallery article strong').textContent(),'Sheet 29')
 await p.locator('#room aside .details button').first().click()
 const caption=p.locator('figure figcaption span[title="Sheet 29"]')
 const box=await caption.boundingBox()
 assert.ok(box)
 await p.mouse.move(box.x+4,box.y+4)
 await p.mouse.down()
 await p.mouse.move(box.x+48,box.y+26)
 await p.mouse.up()
 await p.evaluate(()=>{
  const card=i=>cards.get(i.toString(16).padStart(32,'0'))
  const a=card(29)
  const check=(ok,what)=>{if(!ok)throw Error(what)}
  check(Math.abs(a.p.x-5*574-44/z)<.01&&Math.abs(a.p.y-3*402-22/z)<.01,'drag')
  library.pick(card(28),true)
  x-=3000;paint()
  check(a.label.style.visibility==='hidden'&&!a.el.querySelector('.art')&&library.selected().length===2,'selection during pan')
  zoom(.5)
  x=50-a.p.x*z;y=55-a.p.y*z;paint()
  const rect=a.el.getBoundingClientRect()
  check(a.label.style.visibility==='visible'&&a.el.classList.contains('chosen')&&a.el.querySelector('.art')&&
        Math.abs(rect.left-50)<.1&&Math.abs(rect.top-55)<.1&&a.label.style.width==='260px','re-entry')
  library.remove([a]);check(!a.el.isConnected,'trash')
  check(library.undo()&&a.el.isConnected&&a.el.querySelector('.art'),'undo')
  fit(card(31).id)
  check(state.library.active==='second'&&library.displayed().size===1&&!a.el.isConnected,'second board')
  fit(a.id)
  check(library.displayed().size===31&&a.el.querySelector('.art')&&library.selected()[0]===a,'return')
  const revision={id:'f'.repeat(32),parent:card(0).id,title:'Later',kind:'text',content:'New',width:520,height:300}
  update([revision],'')
  check(!library.visible(card(0))&&library.visible(cards.get(revision.id)),'revision')
  fit(card(0).id)
  check(!card(0).el.hidden&&card(0).el.querySelector('.art'),'history')
  fit()
  check(library.displayed().size===32&&[...library.displayed()].every(c=>c.el.querySelector('.art')),'fit all')
  const html={...revision,id:'e'.repeat(32),parent:null,kind:'html',content:'<p>Test</p>'}
  update([html],html.id)
  const active=cards.get(html.id)
  activate(active)
  check(live===active&&active.el.querySelector('iframe'),'activate')
  const start=x
  x+=4000;paint()
  check(!live&&!active.el.querySelector('.art'),'deactivate')
  x=start;paint()
  check(active.el.querySelector('.art')&&!active.el.querySelector('iframe')&&
        active.label.style.visibility==='visible','return at same zoom')
 })
 await p.close()
}

async function measure(browser,html,count){
 const p=await open(browser,html,count)
 const result=await p.evaluate(async()=>{
  const next=()=>new Promise(requestAnimationFrame)
  const anchor=cards.values().next().value
  const flushStyles=()=>anchor.label.getBoundingClientRect()
  function reset(){x=30;y=75;z=1;paint();flushStyles()}
  function step(mode){
   if(mode==='pan'){x-=17;y-=13}
   else setZoom(z*1.045,350,250)
   paint()
  }
  const result={}
  for(const mode of ['pan','zoom']){
   reset()
   await next()
   step(mode);flushStyles()
   let ms=0
   // Keep observers and counters out of the timed loop. Force layout on a
   // visible label each frame so deferred style work is included.
   for(let i=0;i<10;i++){
    await next()
    const start=performance.now()
    step(mode);flushStyles()
    ms+=performance.now()-start
   }
   const expected=[...library.displayed()].filter(a=>a.p.x*z+x<innerWidth+240&&(a.p.x+a.width)*z+x>-240&&
    a.p.y*z+y<innerHeight+240&&(a.p.y+a.height)*z+y>-240)
   if(plane.querySelectorAll('figure > .art').length!==expected.length||
      expected.some(a=>a.label.style.visibility!=='visible'||!a.el.querySelector('.art')||
                       Math.abs(parseFloat(a.label.style.width)-a.width*z)>.01)){
    throw Error('Camera and mounted cards disagree')
   }
   const end=[x,y,z]
   reset()
   let probes=0
   const matches=Element.prototype.matches
   const changes=new MutationObserver(()=>{})
   changes.observe(plane,{subtree:true,attributes:true,attributeFilter:['style']})
   try{
    Element.prototype.matches=function(s){if(s==='.art')probes++;return matches.call(this,s)}
    step(mode)
   }finally{Element.prototype.matches=matches}
   const labels=new Set(changes.takeRecords().map(m=>m.target).filter(e=>e.tagName==='FIGCAPTION')).size
   changes.disconnect()
   result[mode]={msFor10Frames:ms,previewChecksPerStep:probes,labelsStyledPerStep:labels,mountedWithMargin:expected.length,end}
  }
  return result
 })
 await p.close()
 return result
}

;(async()=>{
 const args=process.argv.slice(2)
 const prior=args.length&&!args[0].startsWith('--')?args.shift():null
 const rounds=args.length===0?1:args.length===2&&args[0]==='--rounds'?Number(args[1]):NaN
 assert.ok(Number.isInteger(rounds)&&rounds>=1&&rounds<=12,'Expected 1 to 12 rounds')
 const browser=await webkit.launch()
 try{
  const html=boardHTML(root)
  await controls(browser,html)
  const beforeHTML=prior&&boardHTML(root,path.resolve(prior))
  const runs=[]
  for(let round=1;round<=rounds;round++)for(const count of [1000,4096]){
   const order=!beforeHTML?['after']:round%2?['before','after']:['after','before']
   const pair={}
   for(const key of order)pair[key]=await measure(browser,key==='before'?beforeHTML:html,count)
   const {before,after}=pair
   for(const mode of ['pan','zoom']){
    if(before)assert.deepEqual(after[mode].end,before[mode].end)
    assert.ok(after[mode].previewChecksPerStep<20)
   }
   assert.equal(after.pan.labelsStyledPerStep,0)
   assert.ok(after.zoom.labelsStyledPerStep>0&&after.zoom.labelsStyledPerStep<20)
   runs.push({count,round,order,before,after})
  }
  console.log(JSON.stringify({webkit:browser.version(),viewport:[956,672],checks:'search, drag, selection, trash, undo, board switch, revisions, fit, live frame, viewport passed',runs},null,2))
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1})
