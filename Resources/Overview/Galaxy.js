// Regenerate only the 38×38 ANSI half-block mark. All orbit geometry is decorative.
function constellation(){
  const dots=__pixels__
  let seed=106
  function rand(){seed=seed*16807%2147483647;return seed/2147483647}
  const sky=[],stars=[]
  for(let n=0;n<275;n++){
    const x=rand()*536,y=7+rand()*212
    const alpha=Math.min(1,x/75,(536-x)/60,y/28,(226-y)/28)*(.18+rand()*.66)
    if(Math.hypot(x-277,y-113)<57)continue
    const r=rand()>.91 ? .93 : .56
    sky.push(`<circle cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" r="${r}" opacity="${alpha.toFixed(2)}"/>`)
  }
  for(const [x,y,r] of [[81,120,3.8],[147,65,2.5],[443,144,3.5],[376,44,4.4],[220,194,3],[483,79,2.1],[117,179,1.6]]){
    stars.push(`<path class="twinkle" style="animation-delay:-${rand()*6}s" transform="translate(${x} ${y}) scale(${r})" d="M0 -1 Q.03 -.03 1 0 Q.03 .03 0 1 Q-.03 .03 -1 0 Q-.03 -.03 0 -1Z"/>`)
  }
  const tracks=[]
  for(const [i,rx,ry] of [[0,224,56],[1,186,43],[2,145,36]]){
    const d=[]
    for(let k=0;k<2600;k++){
      const a=rand()*2*Math.PI
      const dust=k>1500
      const r=1+(rand()-.5)*(dust ? .21 : .025)
      const x=Math.cos(a)*rx*r,y=Math.sin(a)*ry*r
      const opacity=(1-i*.13)*(.18+.68*Math.pow(Math.abs(Math.cos(a)),2))
      if(dust && rand()>.78)continue
      if(rand()<opacity)d.push(`M${x.toFixed(1)} ${y.toFixed(1)}h.56`)
    }
    tracks.push(`<ellipse rx="${rx}" ry="${ry}" stroke-width=".6" opacity="${i===1 ? .38 : .25}" ${i===2?'stroke-dasharray="1 3"':''}/><path d="${d.join('')}" stroke-width=".75" opacity=".7"/>`)
  }
  // Rotate in the plane of the disc, then project each orbit into an ellipse.
  // The inner ring travels faster. Counter-rotation keeps the satellites round.
  const rings=[[224,56,88,.79,2.2],[186,43,62,.43,2.85],[145,36,42,.14,1.7]].map(([a,b,period,phase,radius])=>{
    const dust=[]
    for(let n=0;n<265;n++){
      const angle=(n<92? -rand()*.7:rand()*2*Math.PI)
      const r=a+(rand()-.5)*(n<92?5:18)
      const x=r*Math.cos(angle), y=r*Math.sin(angle)
      dust.push(`M${x.toFixed(1)} ${y.toFixed(1)}h.42`)
    }
    return `<g transform="scale(1 ${b/a}) rotate(${360*phase})" style="--period:${period}s;--start:0s">
      <g class="orbiter">
        <path d="${dust.join('')}" fill="none" stroke="#fff" stroke-linecap="round" stroke-width="1.3" opacity=".85"/>
        <g transform="translate(${a} 0)"><g class="orbiter counter"><g transform="rotate(${-360*phase}) scale(1 ${a/b})">
          <circle r="${radius*2.1}" opacity=".08"/><circle r="${radius}"/>
        </g></g></g>
      </g>
    </g>`
  }).join('')

  const mark=dots.map(([x,y,g])=>`<path opacity="${(g/255).toFixed(3)}" d="M${x} ${y}h1v1h-1Z"/>`).join('')
  return `<svg viewBox="0 0 536 226" fill="#fff" aria-hidden="true">
    ${sky.join('')}
    <g transform="translate(277 113) rotate(-15)">
      <g fill="none" stroke="#fff">${tracks.join('')}</g>
      ${rings}
    </g>${stars.join('')}
    <g shape-rendering="crispEdges" transform="translate(201 37) scale(4)">${mark}</g>
  </svg>`
}
const emblem=constellation()
document.querySelectorAll('.sky').forEach(el=>el.innerHTML=emblem)
