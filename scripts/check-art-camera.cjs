// NODE_PATH="$(npm root -g)" node scripts/check-art-camera.cjs [path-to-alpha-90]
// Count UTF-8 JSON bytes in the mock bridge, not WebKit IPC framing or disk I/O.
const assert = require('node:assert/strict')
const path = require('node:path')
const {webkit} = require('playwright')
const boardHTML = require('./check-art-library.cjs')

async function open(browser,html){
 const page=await browser.newPage({viewport:{width:956,height:672}})
 await page.route('**/*',route=>route.abort())
 await page.evaluate(()=>{
  window.messages=[]
  window.webkit={messageHandlers:{prismArt:{postMessage:m=>messages.push(structuredClone(m))}}}
 })
 await page.setContent(html)
 return page
}

async function measure(browser,html,count,baseline){
 const page=await open(browser,html)
 const result=await page.evaluate(async count=>{
  const batch=Array.from({length:count},(_,i)=>({
   id:i.toString(16).padStart(32,'0'),title:'Sheet '+i,kind:'text',width:520,height:300,content:'Test'
  }))
  update(batch,'')
  const initial=messages.findLast(m=>m.op==='layout').value
  const start=[x,y,z], encoder=new TextEncoder()
  messages.length=0
  // One continuous gesture, 12 frames of pan followed by 12 frames of zoom.
  for(let frame=0;frame<24;frame++){
   for(let i=0;i<5;i++){
    const change=frame<12?{deltaX:2,deltaY:1}:{ctrlKey:true,deltaY:-1}
    document.body.dispatchEvent(new WheelEvent('wheel',{...change,clientX:478,clientY:336,bubbles:true,cancelable:true}))
   }
   await new Promise(requestAnimationFrame)
  }
  const saves=messages.filter(m=>m.op==='camera'||m.op==='layout')
  const last=saves.at(-1)
  const final=last.op==='camera'?last.value:JSON.parse(last.value)
  const transform=new DOMMatrix(plane.style.transform)
  const bytes=value=>encoder.encode(typeof value==='string'?value:JSON.stringify(value)).length
  const summary={
   count,layouts:saves.filter(m=>m.op==='layout').length,cameras:saves.filter(m=>m.op==='camera').length,
   payloadBytes:saves.reduce((sum,m)=>sum+bytes(m.value),0),
   allMessageBytes:messages.reduce((sum,m)=>sum+bytes(m),0),
   final:[x,y,z],saved:final.x===x&&final.y===y&&final.z===z,
   painted:Math.abs(transform.m41-x)<.1&&Math.abs(transform.m42-y)<.1&&Math.abs(transform.a-z)<.001,
   moved:x!==start[0]&&y!==start[1]&&z>start[2]
  }
  return {summary,layout:last.op==='layout'?last.value:initial,camera:last.op==='camera'?last.value:null,batch}
 },count)
 await page.close()
 const {summary}=result
 assert.equal(summary.layouts,baseline?24:0)
 assert.equal(summary.cameras,baseline?0:24)
 assert.ok(summary.saved&&summary.painted&&summary.moved)
 if(!baseline)assert.ok(summary.payloadBytes<=24*256)
 const reopened=await open(browser,html)
 const restored=await reopened.evaluate(({layout,camera,batch})=>{
  restore(layout,camera)
  update(batch,'')
  const saved=JSON.parse(messages.findLast(m=>m.op==='layout').value)
  const view=saved.library.boards[0].view
  return [x,y,z,manual,Object.keys(saved.positions).length,view.x,view.y,view.z,view.focus]
 },result)
 await reopened.close()
 assert.deepEqual(restored,[...summary.final,true,count,...summary.final,(count-1).toString(16).padStart(32,'0')])
 return {...summary,reopened:true}
}

async function checks(browser,html){
 const page=await open(browser,html)
 const state=await page.evaluate(async()=>{
  const card={id:'a'.repeat(32),title:'First',kind:'text',width:400,height:240,content:'One'}
  const saves=()=>messages.filter(m=>m.op==='layout'||m.op==='camera')
  update([card],'')
  const initial=saves().at(-1).value
  messages.length=0
  zoom(1)
  zoom(1.25,100,100,true)
  window.dispatchEvent(new Event('blur'))
  const last=saves().at(-1).value
  zoom(1.5,100,100,true)
  // A full save overtakes a queued frame. Undo must retain that frame's view.
  const expected=[x,y,z]
  library.remove([cards.get(card.id)])
  library.undo()
  await new Promise(requestAnimationFrame)
  const sequence=saves().map(m=>m.op)
  const [removed,restored]=saves().slice(-2).map(m=>JSON.parse(m.value))
  library.newBoard()
  document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter'}))
  const switched=JSON.parse(saves().at(-1).value)
  return {initial,last,sequence,expected,removed,restored,switched}
 })
 const {initial,last,sequence,expected,removed,restored,switched}=state
 assert.deepEqual(sequence,['camera','camera','layout','layout'])
 assert.equal(last.z,1.25)
 assert.deepEqual(removed.library.trash,['a'.repeat(32)])
 assert.deepEqual(restored.library.trash,[])
 assert.deepEqual(restored.positions,JSON.parse(initial).positions)
 for(const item of [removed,restored]){
  assert.deepEqual([item.x,item.y,item.z],expected)
  const view=item.library.boards[0].view
  assert.deepEqual([view.x,view.y,view.z],expected)
 }
 assert.notEqual(switched.library.active,'main')
 assert.deepEqual(switched.library.boards[0].view,restored.library.boards[0].view)
 // A background drag clears focus. Moving a card still saves its position.
 const start=await page.evaluate(()=>{
  fit(cards.keys().next().value)
  messages.length=0
  return [x,y]
 })
 async function drag(x,y){
  await page.mouse.move(x,y)
  await page.mouse.down()
  await page.mouse.move(x+20,y+10)
  await page.mouse.up()
 }
 await drag(35,350)
 const label=await page.locator('figure figcaption span[title]').boundingBox()
 await drag(label.x+5,label.y+5)
 const saves=await page.evaluate(()=>messages.filter(m=>m.op==='layout'||m.op==='camera'))
 assert.deepEqual(saves.map(m=>m.op),['camera','layout'])
 assert.deepEqual(saves[0].value,{board:'main',focus:'',x:start[0]+20,y:start[1]+10,z:2})
 const moved=JSON.parse(saves[1].value)
 assert.deepEqual(Object.values(moved.positions),[{x:10,y:5}])
 assert.deepEqual([moved.x,moved.y],[start[0]+20,start[1]+10])
 // A native close can detach the bridge before a frame or pagehide.
 assert.equal(await page.evaluate(async()=>{
  messages.length=0
  zoom(2.25,75,120,true)
  zoom(2.5,75,120,true)
  await Promise.resolve()
  const saved=messages.filter(m=>m.op==='camera')
  return !!paintFrame&&saved.length===1&&saved[0].value.z===2.5
 }),true)
 assert.equal(await page.evaluate(async()=>{
  messages.length=0
  zoom(3,75,120,true)
  window.dispatchEvent(new Event('pagehide'))
  const sent=messages.find(m=>m.op==='camera')
  await new Promise(requestAnimationFrame)
  return sent?.value.z===3&&messages.filter(m=>m.op==='camera').length===1
 }),true)
 await page.close()
 const test=await open(browser,html)
 const ok=await test.evaluate(({initial,last})=>{
  const original=JSON.parse(initial)
  for(const bad of [{board:'elsewhere'},{x:Infinity},{x:1e10},{y:null},{z:0},{z:6.1},{z:true},{focus:'bad'}]){
   restore(initial,{...last,...bad})
   if(x!==original.x||y!==original.y||z!==original.z)return false
  }
  restore(initial,last)
  return [x,y,z,manual,state.library.boards[0].view.focus]
 },{initial,last})
 assert.deepEqual(ok,[last.x,last.y,last.z,true,last.focus])
 await test.close()
}

;(async()=>{
 const browser=await webkit.launch()
 try{
  const html=boardHTML(path.join(__dirname,'..'))
  const reference=process.argv[2]&&boardHTML(path.resolve(process.argv[2]))
  await checks(browser,html)
  const runs=[]
  for(const count of [1000,4096]){
   const before=reference?await measure(browser,reference,count,true):undefined
   const after=await measure(browser,html,count,false)
   if(before)assert.deepEqual(after.final,before.final)
   runs.push({before,after})
  }
  console.log(JSON.stringify({webkit:browser.version(),viewport:[956,672],frames:24,eventsPerFrame:5,
   checks:'pre-paint save, blur, pagehide, save order, undo, board switch, drag, validation, reopen passed',runs},null,2))
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1})
