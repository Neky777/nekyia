// Runs against the local, bundled board using a disposable WebKit page.
// Requires Playwright with WebKit already installed.
const fs = require('node:fs')
const path = require('node:path')
const assert = require('node:assert/strict')
const {webkit} = require('playwright')
function boardHTML(root,paintRoot=root){
 const asset = name => fs.readFileSync(path.join(
  name==='Board.html'||name==='Library.js'?paintRoot:root,'Resources/Art'+name),'utf8')
 let html = asset('Board.html')
 for(const [key,file] of Object.entries({
  STUDIO_CSS:'Studio.css', LIBRARY_CSS:'Library.css', SKY_JS:'Sky.js',
  PREVIEW_JS:'Preview.js', LIBRARY_JS:'Library.js', STUDIO_JS:'Studio.js'
 })) html = html.replace('/*'+key+'*/',()=>asset(file))
 html = html.replace('__SCENE_B64__',Buffer.from(asset('Scene.js')).toString('base64'))
 html = html.replace('__DOCUMENT_B64__',Buffer.from(asset('Document.js')).toString('base64'))
 return html
}
module.exports=boardHTML

async function check(browser,english){
 const html=boardHTML(path.join(__dirname,'..'))
 const p=await browser.newPage({viewport:{width:956,height:672}})
 const errors=[]
 p.on('pageerror',e=>errors.push(e.message))
 await p.route('**/*',route=>route.abort())
 await p.evaluate(()=>{
  window.ops=[]
  window.webkit={messageHandlers:{prismArt:{postMessage:v=>window.ops.push(v)}}}
 })
 await p.setContent(english?html.replace('/*PRISM_LANG_EN*/false','true'):html)
 await p.evaluate(()=>{
  window.keys=[]
  addEventListener('message',e=>{if(e.source===document.querySelector('figure.live iframe')?.contentWindow)keys.push(e.data)})
 })
 const batch=Array.from({length:37},(_,i)=>({
  id:i.toString(16).padStart(32,'0'),kind:'html',width:640,height:400,title:'Draft '+i,
  content:'<script>onkeydown=e=>parent.postMessage(e.key,"*");parent.postMessage("ready","*")</script>'
 }))
 const camera=await p.evaluate(first=>{update([first],'');return [x,y,z]},batch[0])
 await p.locator('figure').click({timeout:3000})
 await p.waitForFunction(()=>document.activeElement.tagName==='IFRAME'&&keys[0]==='ready',null,{timeout:3000})
 await p.keyboard.press('m')
 await p.keyboard.press('Space')
 await p.waitForFunction(()=>keys.length>=3,null,{timeout:2000})
 assert.deepEqual(await p.evaluate(()=>keys),['ready','m',' '])
 assert.deepEqual(await p.evaluate(rest=>{studio.escape();update(rest,'');return [x,y,z]},batch.slice(1)),camera)
 // Input deltas accumulate immediately. Each burst updates the camera
 // and saves once, without touching any card's inline position or size.
 const movement=await p.evaluate(async()=>{
  const start=x, before=ops.length
  let writes=0
  const observer=new MutationObserver(records=>{writes+=records.length})
  for(const a of library.displayed()){
   for(const el of [a.el,a.label])observer.observe(el,{attributes:true,attributeFilter:['style']})
  }
  for(let n=0;n<120;n++)document.body.dispatchEvent(new WheelEvent('wheel',{deltaX:1,bubbles:true,cancelable:true}))
  await new Promise(requestAnimationFrame)
  const persisted=ops.slice(before).filter(m=>m.op==='layout'||m.op==='camera')
  const result=[Math.round(start-x),Math.round(start-new DOMMatrix(plane.style.transform).m41),
                writes+observer.takeRecords().length,persisted.map(m=>m.op),persisted.at(-1)?.value.x===x]
  observer.disconnect()
  x=start;paint();persist()
  return result
 })
 assert.deepEqual(movement,[120,120,0,['camera'],true])
 const result=await p.evaluate(()=>{
  const count=()=>document.querySelectorAll('iframe').length
  const r={board:count()}
  const pair=[...cards.values()].slice(0,2)
  studio.gallery()
  r.gallery=count()
  const cells=document.querySelectorAll('article')
  cells[0].click()
  const note=document.querySelector('textarea')
  note.value='Keep this';note.dispatchEvent(new Event('input'))
  cells[1].click();cells[0].click()
  r.review=document.querySelector('textarea').value
  studio.escape()
  library.remove(pair);r.trash=library.trash().length
  library.undo();r.restored=library.trash().length
  studio.gallery(true,false,false,pair)
  r.comparison=count()
  const first=document.querySelector('#room iframe')
  document.querySelector('#room aside button').click()
  r.reveal=first.isConnected
  studio.escape()
  library.newBoard()
  document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter'}))
  r.boards=state.library.boards.length
  r.newBoard=library.all().length
  return r
 })
 assert.deepEqual(result,{board:0,gallery:0,review:'Keep this',trash:2,restored:0,comparison:2,reveal:true,boards:2,newBoard:0})
 // An earlier save may finish after another design is already open.
 assert.equal(await p.evaluate(()=>{
  studio.open(null)
  studio.editor.add('text',{id:'draft',text:'Hello'})
  studio.editor.save()
  if(!document.querySelector('#room').inert)return false
  const next=[...cards.values()][0]
  studio.open(next);const editor=studio.editor
  studio.published('saved')
  return studio.editor===editor&&!document.querySelector('#room').hidden&&!document.querySelector('#room').inert
 }),true)
 // Open an immutable document, interact inside the sandbox and request all four frames.
 const sample=JSON.parse(require('node:child_process').execFileSync(
  process.execPath,[path.join(__dirname,'../tools/canvas-fig/phase-shift.mjs')],{encoding:'utf8'}))
 await p.evaluate(({title,height,target,document:d})=>{
  const card={id:'bc'.repeat(16),kind:'html',width:target.width,height,title,
   content:'<!doctype html><body><script type="application/json" id="nekyia-document">'+
     JSON.stringify({target,document:d})+'</script>'}
  studio.escape()
  update([card],card.id)
  studio.open(cards.get(card.id))
 },sample)
 await p.waitForFunction(()=>document.querySelector('#room footer')?.textContent.includes('1100 × '),null,{timeout:4000})
 await p.frameLocator('#room .sheet iframe').locator('[data-node="switch"]').click({timeout:3000})
 await p.waitForFunction(()=>document.querySelector('#room aside option[value=open]')?.selected,null,{timeout:3000})
 const sizes=p.locator('#room aside select').filter({has:p.locator('option[value="390"]')})
 await sizes.selectOption('390',{timeout:2000})
 await p.waitForFunction(()=>{
  const h=parseInt(document.querySelector('#room .sheet').style.height)
  return document.querySelector('#room footer').textContent.includes('390 × '+h)
 },null,{timeout:3000})
 const scope=p.locator('#room aside select').filter({has:p.locator('option[value=sizes]')})
 await scope.selectOption('sizes',{timeout:2000})
 const exportButton=p.locator('#room aside button').filter({hasText:'.fig'})
 await exportButton.click({timeout:2000})
 const request=await p.evaluate(()=>ops.findLast(v=>v.op==='fig').value)
 assert.equal(request.id,'bc'.repeat(16))
 assert.deepEqual(request.targets.map(t=>[t.width,t.state]),[[1100,'rest'],[1100,'open'],[390,'rest'],[390,'open']])
 await p.locator('#room aside textarea').first().fill('Revised edition',{timeout:2000})
 assert.equal(await exportButton.isDisabled(),true)
 const fork=await p.evaluate(()=>{
  studio.editor.save()
  const call=ops.findLast(v=>v.op==='studio').value
  studio.published('saved')
  return call
 })
 assert.equal(fork.action,'document')
 assert.equal(fork.args.parent,request.id)
 assert.equal(fork.args.target.state,'open')
 assert.equal(fork.args.target.width,390)
 assert.ok(JSON.stringify(fork.args.document).includes('Revised edition'))
 // A repeated click may discard an edit only for the same destination.
 assert.deepEqual(await p.evaluate(()=>{
  studio.escape()
  const siblings=['A','B','C'].map((title,i)=>({
   id:(240+i).toString(16).repeat(16),kind:'html',width:580,height:320,title,
   content:'<script type="application/json" id="prism-scene">'+
    JSON.stringify({v:1,group:'Version set',layers:[],controls:[]})+'</script>'
  }))
  update(siblings,'')
  studio.open(cards.get(siblings[0].id))
  const first=studio.editor, kept=[]
  first.add('text',{id:'draft',text:'Keep this note'})
  function choose(title){
   const button=[...document.querySelectorAll('#room .versions button')].find(b=>b.title===title)
   if(button)button.click()
   kept.push(studio.editor===first)
  }
  choose('B')
  studio.escape()
  kept.push(studio.editor===first)
  choose('B')
  choose('C')
  choose('C')
  return [kept,document.querySelector('#room .versions .active')?.title]
 }),[[true,true,true,true,false],'C'])
 await p.setViewportSize({width:356,height:656})
 assert.equal(await p.evaluate(()=>{
  studio.open([...cards.values()][0])
  const h=document.querySelector('#room header')
  return h.scrollWidth===h.clientWidth&&h.querySelector('.primary').getBoundingClientRect().right<=innerWidth
 }),true)
 assert.deepEqual(errors,[])
 await p.close()
 console.log('Canvas WebKit OK',english?'EN':'RU')
}

if(require.main===module)(async()=>{
 const browser=await webkit.launch()
 try{for(const english of [true,false])await check(browser,english)}
 finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1})
