// A self-contained fictitious poster, shared by the desktop and .fig checks.
// node tools/canvas-fig/phase-shift.mjs | nekyia-canvas document
const text = (id, value, fontSize, style = {}) =>
  ({id, type:'text', text:value, fontSize, lineHeight:1.1, fill:'$ink', ...style})
const frame = (id, children, style = {}) => ({id,type:'frame',children,...style})
const width = 1100
const rule = id => ({id,type:'rect',fill:'$ink',opacity:.4,w:'fill',h:1})
const mark = {
  id:'mark', type:'path', d:'M0 0H7V14H0ZM10 4H17V18H10ZM20 8H27V22H20Z',
  viewBox:'0 0 27 22',w:27,h:22,fill:'$ink'
}
const entry = frame('entry',[
  text('action','$show',16,{fill:'$paper',weight:700,states:{open:{text:'$hide'}}}),
  {id:'arrow',type:'path',fill:'$paper',w:14,h:14,d:'M0 6H10L6 2L8 0L14 7L8 14L6 12L10 8H0Z'}
],{layout:'row',gap:24,align:'center',padding:[15,23,15,23],fill:'$ink',radius:30})
// Vector stripes inside an alpha mask. Each band has its own geometry and opacity.
const bands = Array.from({length:19},(_,i)=>{
  const k=i-9, r=Math.sqrt(1-(k/10)**2), y=144+k*15
  return {id:'band'+i,name:'Wave '+(i+1),type:'path',x:12,y:y-21,w:276,h:42,
    viewBox:'0 0 276 42',fill:'$ink',opacity:.95-Math.abs(k)*.021,
    d:'M-20 36 Q84 '+(k-30)+' 150 21 T305 4 V10 Q212 '+(66-k)+' 150 32 T-20 42Z',
    states:{open:{x:12+Math.round(r*31*Math.cos(i/3)),opacity:.3+r*.65}}}
})
const signal=frame('signal',[
  {id:'aperture',type:'ellipse',w:294,h:294,x:3,y:3,mask:true,fill:'#ffffff'},
  {id:'field',type:'rect',w:300,h:300,fill:'$hot'},...bands,
  {id:'sun',type:'ellipse',x:134,y:103,w:98,h:98,fill:'$paper',opacity:.86,states:{open:{x:48,y:140}}}
],{layout:'free',clip:true,w:300,h:300})
const root=frame('poster',[
  frame('header',[mark,text('edition','PS  /  08',16,{weight:700}),text('year','18—19.06',16)],{layout:'row',align:'center',justify:'between',w:'fill'}),
  rule('top'),
  frame('cover',[
    frame('title',[
      text('name','Phase\nShift',138,{weight:700,spacing:-9,lineHeight:.92,mobile:{fontSize:84,spacing:-5}}),
      text('subtitle','$sub',19,{w:'fill',mobile:{fontSize:16}})
    ],{gap:24,w:'fill'}),
    signal
  ],{w:'fill',layout:'row',align:'center',gap:18,padding:[18,0,18,0],mobile:{layout:'column',padding:0,gap:24}}),
  rule('bottom'),
  frame('strip',[
    text('time','18:00 — 02:00',19,{weight:700,mobile:{fontSize:14}}),
    {id:'switch',name:'Programme',type:'instance',component:'ticket',toState:'open',states:{open:{toState:'rest'}}}
  ],{w:'fill',layout:'row',align:'center',justify:'between',mobile:{layout:'column',align:'start',gap:16}}),
  frame('schedule',[
    rule('line'),
    text('first','18:00     A / Sine Room',26,{mobile:{fontSize:18}}),
    text('second','21:00     B / Afterimage',26,{mobile:{fontSize:18}}),
    text('third','23:30     C / Resonance',26,{mobile:{fontSize:18}})
  ],{w:'fill',gap:10,hidden:true,states:{open:{hidden:false}}})
],{fill:'$paper',gap:25,padding:[32,42,38,42],mobile:{gap:20,padding:[24,10,24,10]}})
const document={
  v:1,states:['rest','open'], widths:[width,390],breakpoint:780,components:{ticket:entry},
  themes:{paper:{paper:'#F1EFE6',ink:'#161515',hot:'#FF5428'},night:{paper:'#171713',ink:'#ECEDE2',hot:'#2857DF'}},
  locales:{
    en:{sub:'A festival of light and sound',show:'Programme',hide:'Close'},
    ru:{sub:'Фестиваль света и звука',show:'Программа',hide:'Свернуть'}
  },
  pages:[{id:'index',name:'Phase Shift',root}]
}
process.stdout.write(JSON.stringify({title:'Phase Shift',document,height:720,target:{page:'index',width,theme:'paper',locale:'en',state:'rest'}}))
