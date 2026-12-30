// Per-session extension. Workers publish only their final answer and counters.
import { spawn, execFileSync } from "node:child_process"
import { createInterface } from "node:readline"
import { createConnection } from "node:net"

function worker(pi, path) {
  const notify = event => new Promise(resolve => {
    const socket = createConnection(path)
    socket.setTimeout(2500)
    socket.on("connect", () => socket.write(JSON.stringify(event) + "\n"))
    socket.on("data", () => socket.end())
    socket.on("timeout", () => socket.destroy())
    socket.on("error", () => socket.destroy())
    socket.on("close", () => resolve())
  })
  pi.on("agent_start", () => notify({start:true}))
  pi.on("agent_end", (event, ctx) => {
    const replies = event.messages.filter(m => m.role === "assistant")
    const last = replies.at(-1)
    const text = last?.content.filter(part => part.type === "text").map(part => part.text).join("\n")
    const answer = last?.stopReason === "aborted" ? "Pi interrupted" :
      last?.stopReason === "error" ? "Pi could not finish. Check the terminal." : text || "Pi returned no text."
    const usage = {input:0, cached:0, output:0}
    let costUSD
    for (const m of replies) {
      const u = m.usage
      if (!u) continue
      usage.input += u.input + (u.cacheRead ?? 0) + (u.cacheWrite ?? 0)
      usage.cached += u.cacheRead ?? 0
      usage.output += u.output
      if (typeof u.cost?.total === "number") costUSD = (costUSD ?? 0) + u.cost.total
    }
    return notify({answer: answer.slice(-32768), usage, costUSD, model:last?.model,
      thread:ctx.sessionManager.getSessionId()})
  })
}

export default function team(pi) {
  registerCanvas(pi)
  // Pi's --no-approve controls project trust, not write approvals.
  if (process.env.NEKYIA_PI_CONFIRM === "1") {
    pi.on("tool_call", async (event, ctx) => {
      if (["read", "ls", "find", "grep"].includes(event.toolName)) return
      const detail = event.input?.command ?? event.input?.path ?? ""
      const allowed = ctx.hasUI && await ctx.ui.confirm("NEKYIA · " + event.toolName, String(detail))
      if (!allowed) return { block: true, reason: "Permission not granted" }
    })
  }
  if (process.env.NEKYIA_WORKER_SOCKET) return worker(pi, process.env.NEKYIA_WORKER_SOCKET)
  if (process.env.NEKYIA_REPLY_HOST && process.env.NEKYIA_REPLY_SCOPE) {
    pi.on("agent_end", event => {
      const last = event.messages.filter(m => m.role === "assistant").at(-1)
      if (!last || ["aborted", "error", "toolUse"].includes(last.stopReason)) return
      if (!last.content.some(p => p.type === "text" && p.text.trim())) return
      const receipt = spawn(process.env.NEKYIA_REPLY_HOST, ["answered", "pi"], { stdio: "ignore" })
      receipt.on("error", () => {})
    })
  }
  const config = process.env.NEKYIA_TEAM_SPEC
  const exe = process.env.NEKYIA_TEAM_HOST
  const tools = JSON.parse(process.env.NEKYIA_TEAM_TOOLS)
  const child = spawn(exe, ["stdio", config], { stdio: ["pipe", "pipe", "ignore"] })
  const pending = new Map()
  let closed = false
  let nextID = 0
  function stop() {
    closed = true
    for (const {reject} of pending.values()) reject(new Error("NEKYIA team disconnected"))
    pending.clear()
    child.stdin.destroy()
  }
  child.on("error", stop)
  child.on("close", stop)
  child.stdin.on("error", stop)
  pi.on("session_shutdown", stop)
  createInterface({ input: child.stdout }).on("line", line => {
    const response = JSON.parse(line)
    const call = pending.get(response.id)
    if (!call) return
    pending.delete(response.id)
    if (response.error || response.result.isError) {
      call.reject(new Error(response.error?.message ?? response.result.content[0].text))
    } else call.resolve({content: response.result.content, details: {}})
  })
  for (const tool of tools) {
    pi.registerTool({
      name: "nekyia_" + tool.name, label: "NEKYIA · " + tool.name,
      description: tool.description, parameters: tool.inputSchema,
      execute(_id, args) {
        return new Promise((resolve, reject) => {
          if (closed) return reject(new Error("NEKYIA team unavailable"))
          const id = ++nextID
          pending.set(id, {resolve, reject})
          child.stdin.write(JSON.stringify({jsonrpc:"2.0", id, method:"tools/call",
            params: {name:tool.name, arguments:args}}) + "\n")
        })
      }
    })
  }
  // Pi registers its tools from the launch environment. Acknowledge the
  // catalog only after registration. ID 0 is outside the pending call map.
  child.stdin.write(JSON.stringify({jsonrpc:"2.0", id:0, method:"tools/list", params:{}}) + "\n")
}

// Same project-bound helper as the other harnesses. Never use a shell, even
// for pasted SVG or HTML. The helper only accepts one immutable card per call.
function registerCanvas(pi) {
  const exe = process.env.NEKYIA_CANVAS_HOST
  if (!exe || !process.env.NEKYIA_CANVAS_DIR) return
  const tools=JSON.parse(execFileSync(exe,["tools"],{encoding:"utf8",timeout:5000}))
  for (const {name,description,inputSchema:parameters} of tools) {
    const action=name.slice(7)
    pi.registerTool({
      name,label:"NEKYIA · Canvas · "+action,description,parameters,
      execute(_id,args) {
        return new Promise((resolve,reject)=>{
          const proc=spawn(exe,action==="read"?[action,args.id]:[action],{stdio:["pipe","pipe","ignore"],timeout:220000})
          const data=[]
          proc.stdout.on("data",chunk=>data.push(chunk))
          proc.on("error",reject)
          proc.stdin.on("error",reject)
          proc.on("close",code=>{
            if(code!==0)return reject(new Error("Canvas action failed"))
            try {
              const text=Buffer.concat(data).toString()
              const value=JSON.parse(text)
              const content=(value.images??[]).map(data=>({type:"image",data,mimeType:"image/png"}))
              delete value.images
              content.push({type:"text",text:JSON.stringify(value)})
              resolve({content,details:{}})
            } catch(error){reject(error)}
          })
          proc.stdin.end(["read","list"].includes(action)?"":JSON.stringify(args))
        })
      }
    })
  }
}
