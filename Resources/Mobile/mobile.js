'use strict'

const ru = navigator.language.startsWith('ru')
const t = (r, e) => ru ? r : e
const $ = id => document.getElementById(id)
const text = (id, value) => { if ($(id).textContent !== value) $(id).textContent = value }
const label = (id, value) => {
  $(id).setAttribute('aria-label', value)
  $(id).title = value
}
const tabs = [...document.querySelectorAll('nav button')]
const names = [t('Терминалы', 'Terminals'), t('Команда', 'Team'), t('План', 'Plan')]
const projectsTitle = t('Проекты', 'Projects')
const newTitle = t('Новый проект', 'New Project')
const enableCreation = t('На Mac открой Настройки → Remote. Отзови доступ, разреши создание проектов и подключи iPhone заново.',
  'On your Mac, open Settings → Remote. Revoke access, enable project creation and reconnect your iPhone.')
const loading = t('Загрузка…', 'Loading…')
const standalone = navigator.standalone || matchMedia('(display-mode: standalone)').matches
let ticket = location.hash.slice(1)
history.replaceState(null, '', '/')
document.documentElement.lang = ru ? 'ru' : 'en'
text('welcome', t('Подключить iPhone', 'Connect your iPhone'))
text('instructions', ticket
  ? t('Подтверди подключение к Mac. На iPhone будут видны все проекты и открытые терминалы.',
      'Confirm the connection to your Mac. Your iPhone will see all projects and open terminals.')
  : t('На Mac открой Настройки → Remote и введи здесь код для доступа ко всем проектам. Оба устройства должны быть в одной сети Tailscale.',
      'On your Mac, open Settings → Remote. Enter the code here to access all projects. Both devices must be on the same Tailscale network.'))
text('join', t('Подключиться', 'Connect'))
if (!standalone) text('install', t('Для уведомлений сначала выбери «Поделиться» → «На экран Домой». Открой NEKYIA с иконки и введи код с Mac.',
  'For notifications, choose Share → Add to Home Screen first. Open NEKYIA from its icon and enter the code from your Mac.'))
$('code').hidden = !!ticket
$('join').disabled = true
label('code', t('Восемь цифр с Mac', 'Eight digits from your Mac'))
label('exit', t('Отключить телефон', 'Disconnect phone'))
label('notifications', t('Уведомления', 'Notifications'))
$('backProjects').querySelector('span').textContent = projectsTitle
label('backProjects', t('Проекты · Назад к списку', 'Projects · Back to list'))
label('projectSearch', t('Поиск проектов', 'Search projects'))
$('projectSearch').placeholder = t('Поиск', 'Search')
$('newProject').querySelector('span').textContent = newTitle
text('liveLabel', t('Активны / всего', 'Live / total'))
text('onMac', t('Папка на Mac', 'Folder on your Mac'))
text('nameLabel', t('Название проекта', 'Project name'))
text('agentLabel', t('Первый агент', 'First agent'))
label('sessions', t('Терминал', 'Terminal'))
label('format', t('Перенос строк', 'Wrap lines'))
label('grid', t('Экран терминала', 'Terminal screen'))
label('message', t('Сообщение агенту', 'Message agent'))
label('submit', t('Отправить', 'Send'))
$('message').placeholder = t('Сообщение агенту', 'Message agent')
tabs.forEach((button, i) => {
  button.querySelector('span').textContent = names[i]
  button.onclick = () => select(button.dataset.tab, current)
})

let device, nonce, timer, toast, snapshot, registration, blackout
let online = false, sending = false, editing = false, linked = false
let project = '', current = '', seen = '', tab = 'projects', rendered = '', epoch = 0
let creation = null, returnTo = ''
let queue = Promise.resolve()
const drafts = new Map()
const selections = new Map()
const draftKey = () => project + '/' + current
const ready = t('Подключено', 'Connected')
const waiting = t('Восстанавливаю связь…', 'Reconnecting…')
const stale = t('Экран или план изменился. Проверь и повтори.', 'The screen or plan changed. Review before retrying.')
const uncertain = t('Нет подтверждения. Проверь результат перед повтором.', 'No confirmation. Check the result before retrying.')
const unsupported = t('Для уведомлений открой NEKYIA с экрана «Домой» iPhone.', 'For alerts, open NEKYIA from the iPhone Home Screen.')

function notice(message) {
  clearTimeout(toast)
  text('notice', message)
  $('notice').hidden = !message
  if (message) toast = setTimeout(() => notice(''), 6500)
}

// Only the browser's non-exportable signing key survives a reload. No session
// content, pairing code, agent draft or authorization token goes into storage.
function keyStore(value) {
  return new Promise((resolve, reject) => {
    const open = indexedDB.open('nekyia-device', 1)
    open.onupgradeneeded = () => open.result.createObjectStore('keys')
    open.onerror = () => reject(open.error)
    open.onsuccess = () => {
      const db = open.result
      const tx = db.transaction('keys', value === undefined ? 'readonly' : 'readwrite')
      const store = tx.objectStore('keys')
      const req = value === undefined ? store.get('phone') : value ? store.put(value, 'phone') : store.delete('phone')
      tx.oncomplete = () => { db.close(); resolve(req.result) }
      tx.onabort = () => { db.close(); reject(tx.error) }
    }
  })
}
const base64 = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes)))
async function post(data, key) {
  const body = JSON.stringify(data)
  const headers = { 'Content-Type': 'application/json', 'X-Nekyia': '1' }
  if (key) {
    headers['X-Signature'] = base64(await crypto.subtle.sign(
      { name: 'ECDSA', hash: 'SHA-256' }, key.privateKey, new TextEncoder().encode(body)))
  }
  const abort = new AbortController()
  const limit = setTimeout(() => abort.abort(), 8000)
  try {
    const response = await fetch('/api', { method: 'POST', headers, body, signal: abort.signal,
      credentials: 'omit', cache: 'no-store', redirect: 'error' })
    if (!response.ok) throw new Error(String(response.status))
    return await response.json()
  } finally { clearTimeout(limit) }
}

function api(action, values = {}, version) {
  const owner = device
  const run = queue.then(async () => {
    if (!linked || !owner || device !== owner || (version !== undefined && version !== epoch)) throw new Error('closed')
    if (!nonce) {
      const challenge = await post({ action: 'challenge' })
      if (!challenge.paired || device !== owner) throw new Error('403')
      nonce = challenge.nonce
    }
    const next = nonce
    nonce = null
    const result = await post({ ...values, action, nonce: next }, owner)
    if (device !== owner) throw new Error('closed')
    nonce = result.nonce
    if (result.error) throw new Error(result.error)
    return result
  })
  queue = run.catch(() => {})
  return run
}

function hideDesk(message) {
  clearTimeout(timer)
  clearTimeout(blackout)
  blackout = null
  notice('')
  $('desk').classList.remove('private')
  epoch++
  linked = online = sending = editing = false
  creation = snapshot = device = nonce = null
  project = current = seen = rendered = ticket = returnTo = ''
  $('message').value = $('code').value = $('projectSearch').value = $('projectName').value = ''
  $('desk').hidden = true
  $('connect').hidden = false
  $('code').hidden = false
  $('join').disabled = false
  drafts.clear()
  selections.clear()
  for (const id of ['project', 'sessions', 'activity', 'grid', 'steps', 'reports', 'hint', 'projectList',
    'projectCount', 'projectParent', 'firstAgent', 'createError', 'createStatus', 'createHelp']) $(id).replaceChildren()
  clearCreationError()
  $('notifications').removeAttribute('aria-pressed')
  text('problem', message)
  text('instructions', t('Подключись заново через Настройки → Remote на Mac.', 'Reconnect from Settings → Remote on your Mac.'))
}
function showDesk() {
  linked = true
  ticket = ''
  $('code').value = $('projectSearch').value = ''
  $('connect').hidden = true
  $('desk').hidden = false
  if ('serviceWorker' in navigator && standalone) {
    navigator.serviceWorker.register('/sw.js').then(() => navigator.serviceWorker.ready)
      .then(r => { registration = r }).catch(() => {})
  }
  select('projects')
}

async function boot() {
  try {
    const challenge = await post({ action: 'challenge' })
    if (challenge.paired) {
      device = await keyStore()
      if (!device) return hideDesk(t('Уже подключён другой браузер. Отключи его на Mac.', 'Another browser is paired. Disconnect it on your Mac.'))
      nonce = challenge.nonce
      return showDesk()
    }
    if (!crypto.subtle) throw new Error()
  } catch {
    text('problem', t('Проверь Tailscale и открой новую ссылку с Mac.', 'Check Tailscale and open a fresh link from your Mac.'))
  }
  $('join').disabled = false
}

$('pair').onsubmit = async event => {
  event.preventDefault()
  const code = ticket || $('code').value.replace(/\s/g, '')
  if (!ticket && !/^\d{8}$/.test(code)) return text('problem', t('Введи восемь цифр.', 'Enter eight digits.'))
  if ($('join').disabled) return
  $('join').disabled = true
  text('problem', '')
  try {
    const candidate = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign','verify'])
    const key = base64(await crypto.subtle.exportKey('raw', candidate.publicKey))
    // Never overwrite a working pairing on a duplicate scan.
    const check = await post({ action:'challenge' })
    if (check.paired) return await boot()
    await keyStore(candidate)
    const reply = await post({ action: 'pair', ticket: code, key })
    device = candidate
    nonce = reply.nonce
    showDesk()
  } catch {
    text('problem', t('Код не принят. Проверь его или создай новый на Mac.', 'Code not accepted. Check it or start a new connection on your Mac.'))
    ticket = ''
    $('code').hidden = false
    $('join').disabled = false
  }
}

function header(title, back) {
  text('project', title)
  $('mark').hidden = back
  $('backProjects').hidden = !back
  $('project').focus({ preventScroll:true })
}
function select(next, id = '', target = project, title = $('project').textContent) {
  const list = next === 'projects'
  const changed = project !== target || list
  if (list) returnTo = project
  ++epoch
  tab = next
  project = list ? '' : target
  current = id
  seen = rendered = ''
  snapshot = null
  notice('')
  // Clear the previous view before waiting for the next signed read.
  for (const key of ['grid', 'steps', 'reports', 'sessions', 'activity', 'hint', 'projectList']) $(key).replaceChildren()
  $('message').value = ''
  $('projects').hidden = !list
  $('createProject').hidden = true
  $('newProject').disabled = true
  $('projectEmpty').hidden = true
  $('liveLabel').hidden = true
  text('projectCount', loading)
  $('tabs').hidden = list
  tabs.forEach(button => {
    if (button.dataset.tab === tab) button.setAttribute('aria-current', 'page')
    else button.removeAttribute('aria-current')
  })
  $('screen').hidden = tab !== 'terminal'
  $('reports').hidden = tab !== 'team'
  $('steps').hidden = tab !== 'plan'
  $('chooser').hidden = $('noLive').hidden = $('compose').hidden = $('send').hidden = true
  $('grid').hidden = false
  if (changed) header(list ? projectsTitle : title, !list)
  text('connection', loading)
  updateInput()
  poll(epoch)
}
function openProject(id, name) {
  select('terminal', selections.get(id) || '', id, name)
}
function missingProject() {
  select('projects')
  notice(t('Проект больше недоступен.', 'This project is no longer available.'))
}
$('backProjects').onclick = () => {
  if (project) return select('projects')
  $('createProject').hidden = true
  $('projects').hidden = false
  header(projectsTitle, false)
  $('newProject').focus({ preventScroll:true })
}

function projectList(data) {
  const query = $('projectSearch').value.trim().toLocaleLowerCase()
  const rows = data.projects.filter(p => !query || (p.name + ' ' + p.place).toLocaleLowerCase().includes(query))
  text('projectCount', query
    ? t('Найдено ', 'Found ') + rows.length + ' / ' + data.projects.length
    : t('Все проекты · ', 'All projects · ') + rows.length)
  $('liveLabel').hidden = !rows.length
  $('projectEmpty').hidden = !!rows.length
  text('projectEmpty', query ? t('Ничего не найдено', 'No matching projects') : t('Проектов пока нет', 'No projects yet'))
  const key = JSON.stringify(rows)
  if (rendered === key) return
  rendered = key
  const list = $('projectList')
  const focused = document.activeElement?.dataset.project
  const position = list.scrollTop
  list.replaceChildren(...rows.map(p => {
    const row = $('projectRow').content.firstElementChild.cloneNode(true)
    row.dataset.project = p.id
    row.querySelector('use').setAttribute('href', p.remote ? '#server' : '#mac')
    row.querySelector('b').textContent = p.name
    row.querySelector('small').textContent = p.place
    const count = row.querySelector('.liveCount')
    count.textContent = p.live + ' / ' + p.total
    count.classList.toggle('active', p.live > 0)
    row.setAttribute('aria-label', p.name + ', ' + p.place + ', ' + t('активных терминалов ', 'live terminals ') +
      p.live + t(' из ', ' of ') + p.total)
    row.onclick = () => openProject(p.id, p.name)
    return row
  }))
  list.scrollTop = position
  if (returnTo && document.activeElement === $('project')) {
    const previous = [...list.children].find(row => row.dataset.project === returnTo)
    previous?.focus({ preventScroll:true })
    previous?.scrollIntoView({ block:'nearest' })
  } else if (focused) {
    [...list.children].find(row => row.dataset.project === focused)?.focus({ preventScroll:true })
  }
  returnTo = ''
}
$('projectSearch').oninput = () => {
  $('projectList').scrollTop = 0
  if (tab === 'projects' && snapshot) projectList(snapshot)
}

function creationControls() {
  if (tab !== 'projects' || !snapshot) return
  const allowed = snapshot.create && snapshot.agents.length > 0
  $('newProject').disabled = false
  const disabled = !allowed || !!creation
  $('createFields').hidden = !allowed
  $('projectName').disabled = $('firstAgent').disabled = disabled
  $('createSubmit').disabled = disabled || !online
  text('createHelp', !snapshot.create ? enableCreation : !allowed
    ? t('На Mac нет доступных агентов.', 'No agents are available on your Mac.') : '')
  text('createSubmit', creation ? t('Создаю…', 'Creating…') : t('Создать проект', 'Create Project'))
  text('createStatus', creation ? t('Жду подтверждения от Mac…', 'Waiting for your Mac…') : '')
}
function creationError(code) {
  const errors = {
    readonly:enableCreation,
    invalid:t('Проверь имя проекта и выбор агента.', 'Check the project name and first agent.'),
    busy:t('На Mac уже создаётся проект. Дождись завершения.', 'Your Mac is already creating a project. Wait for it to finish.'),
    exists:t('Такая папка уже есть. Выбери другое имя.', 'That folder already exists. Choose another name.'),
    failed:t('Не удалось создать проект. Проверь папку на Mac.', 'Could not create the project. Check the folder on your Mac.'),
    slow:t('Подожди немного и попробуй снова.', 'Wait a moment and try again.')
  }
  creation = null
  creationControls()
  const message = errors[code] || uncertain
  text('createError', message)
  if (tab !== 'projects') return
  if ($('createProject').hidden) return notice(message)
  if (code === 'invalid' || code === 'exists') {
    $('projectName').setAttribute('aria-invalid', 'true')
    $('projectName').focus()
  }
  $('createError').scrollIntoView({ block:'nearest' })
}
function projects(data) {
  projectList(data)
  text('projectParent', data.parent || t('Этот Mac', 'This Mac'))
  const agents = $('firstAgent')
  if (agents.length !== data.agents.length || data.agents.some((a,i) =>
    agents.options[i].value !== a.id || agents.options[i].text !== a.name)) {
    const selected = agents.value
    agents.replaceChildren(...data.agents.map(a => new Option(a.name, a.id)))
    if (data.agents.some(a => a.id === selected)) agents.value = selected
  }
  creationControls()
  if (!creation || !creation.submitted) return
  const result = data.creation
  // UUID strings from the Mac can differ in case from crypto.randomUUID().
  if (result?.request?.toLowerCase() !== creation.request.toLowerCase()) {
    if (creation.uncertain || Date.now() - creation.submitted > 30000) creationError()
    return
  }
  if (result.status === 'pending') return
  if (result.status !== 'done' || !result.project) return creationError(result.error || 'failed')
  creation = null
  $('projectName').value = ''
  creationControls()
  // Back while creating leaves the user at the list when the result arrives.
  const created = data.projects.find(p => p.id === result.project)
  if (!$('createProject').hidden) openProject(result.project, created?.name || loading)
  if (result.warning) notice(result.warning)
  else if (!project) notice(t('Проект создан на Mac.', 'Project created on your Mac.'))
}
$('newProject').onclick = () => {
  notice('')
  $('projects').hidden = true
  $('createProject').hidden = false
  header(newTitle, true)
  $('createProject').scrollTop = 0
  if (!$('projectName').disabled) $('projectName').focus()
}
function clearCreationError() {
  text('createError', '')
  $('projectName').removeAttribute('aria-invalid')
}
$('projectName').oninput = $('firstAgent').onchange = clearCreationError
$('createProject').onsubmit = async event => {
  event.preventDefault()
  if (creation || tab !== 'projects' || $('createProject').hidden || $('createSubmit').disabled) return
  const name = $('projectName').value.trim()
  const agent = $('firstAgent').value
  if (!name || !agent) return creationError('invalid')
  clearCreationError()
  const pending = { request:crypto.randomUUID() }
  creation = pending
  creationControls()
  try {
    await api('create', { request:pending.request, name, agent })
  } catch (e) {
    if (creation !== pending) return
    if (['readonly','invalid','busy','exists','failed','slow'].includes(e.message)) return creationError(e.message)
    // A missing acknowledgement is not permission to repeat the write.
    pending.uncertain = true
  }
  if (creation !== pending) return
  pending.submitted = Date.now()
  if (tab === 'projects') poll(++epoch)
}

function updateInput() {
  const allowed = project && online && linked && snapshot?.write && snapshot.canSend && seen && snapshot.current === current
  $('submit').disabled = !allowed || sending || !$('message').value.trim()
  $('sessions').disabled = !snapshot?.sessions?.some(s => s.live)
}
$('sessions').onchange = () => select('terminal', $('sessions').value)
$('format').onclick = () => $('format').setAttribute('aria-pressed', String($('grid').classList.toggle('wrap')))
$('message').oninput = () => {
  if (current && project) {
    if ($('message').value) drafts.set(draftKey(), $('message').value)
    else drafts.delete(draftKey())
  }
  updateInput()
}
$('send').onsubmit = async event => {
  event.preventDefault()
  if ($('submit').disabled) return
  const version = epoch
  const key = draftKey()
  const value = $('message').value
  const owner = device
  sending = true
  updateInput()
  try {
    await api('send', { project, id:current, text:value, ticket:seen })
    if (device !== owner) return
    if (drafts.get(key) === value) drafts.delete(key)
    if (draftKey() === key && $('message').value === value) $('message').value = ''
    if (version !== epoch) return
    notice(t('Передано в терминал', 'Sent to terminal'))
  } catch (e) {
    if (version !== epoch) return
    if (e.message === 'project') return missingProject()
    notice(e.message === 'input'
      ? t('Отправь одну строку без команд оболочки.', 'Send one line without shell commands.')
      : e.message === 'stale' ? stale : uncertain)
  } finally {
    if (device === owner) {
      sending = false
      if (version === epoch) seen = ''
      updateInput()
      if (version === epoch && linked) poll(++epoch)
    }
  }
}

function terminal(data) {
  const picker = $('sessions')
  const grid = $('grid')
  const session = data.sessions.find(s => s.id === data.current)
  const live = !!session?.live
  const sessions = data.sessions.map(s => [s.id, (s.leader ? '♛ ' : '') + s.name +
    (s.live ? '' : t(' · неактивен', ' · inactive')), s.live])
  const key = JSON.stringify(sessions)
  if (key !== rendered) {
    rendered = key
    picker.replaceChildren(...sessions.map(([id, name, live]) => {
      const option = new Option(name, id)
      option.disabled = !live
      return option
    }))
  }
  if (!live || current !== session.id || !seen) {
    current = session?.id || ''
    if (live) selections.set(project, current)
    $('message').value = live ? drafts.get(draftKey()) || '' : ''
    seen = ''
  }
  picker.value = current
  $('noLive').hidden = live
  $('chooser').hidden = !sessions.length
  $('format').hidden = grid.hidden = !live
  text('activity', session?.status || '')
  if (!live) {
    const other = data.sessions.some(s => s.live)
    text('noLiveTitle', other ? t('Терминал неактивен', 'Terminal inactive') : t('Нет активных терминалов', 'No live terminals'))
    text('noLiveHelp', other
      ? t('Выбери другой терминал или открой этот на Mac.', 'Choose another terminal or open this one on your Mac.')
      : t('Открой терминал на Mac. Команда и план уже доступны.', 'Open a terminal on your Mac. Team and Plan are still available.'))
    text('grid', '')
  } else if (data.rows || !seen || seen !== data.ticket) {
    const follow = !seen || grid.scrollHeight - grid.clientHeight - grid.scrollTop < 38
    const lines = data.rows?.join('\n').trimEnd()
    text('grid', lines || t('Нет доступного экрана. Проверь терминал на Mac.', 'No live screen. Check the terminal on your Mac.'))
    if (follow) grid.scrollTop = grid.scrollHeight
  }
  seen = live ? data.ticket || '' : ''
  $('compose').hidden = $('send').hidden = !data.write || !live
  text('hint', !data.write || !live ? '' : data.canSend
    ? t('Сообщение · ', 'Message · ') + session.kind
    : t('Ввод доступен у свободного агента с пустой строкой.', 'Input needs an idle agent and an empty prompt.'))
  updateInput()
}

function element(tag, value, parent) {
  const node = document.createElement(tag)
  if (value) node.textContent = value
  parent.append(node)
  return node
}
function sheet(data) {
  const key = JSON.stringify([data.plan, data.planState, data.workers, data.fresh, data.write, online, editing])
  if (key === rendered) return
  rendered = key
  const team = tab === 'team'
  const root = $(team ? 'reports' : 'steps')
  const position = root.scrollTop
  const expanded = [...root.querySelectorAll('details[open]')].map(d => d.dataset.id)
  root.replaceChildren()
  if (team) {
    element('h2', names[1], root)
    if (!data.fresh) element('p', t('Нет свежих данных команды.', 'No recent team data.'), root)
    else element('p', data.workers.length
      ? t('Последние задачи', 'Recent tasks')
      : t('У команды пока нет задач.', 'No team tasks yet.'), root)
    for (const worker of data.workers) {
      const row = element('article', '', root)
      element('small', worker.agent + ' · ' + worker.status, row)
      element('h3', worker.title, row)
      if (worker.report) {
        const report = element('details', '', row)
        report.dataset.id = worker.id
        report.open = expanded.includes(worker.id)
        element('summary', t('Результат', 'Result'), report)
        element('div', worker.report, report).className = 'report'
      }
    }
  } else {
    const plan = data.plan
    element('h2', plan?.title || names[2], root)
    const messages = {
      saving:t('Сохраняю…', 'Saving…'), loading:t('Загружаю…', 'Loading…'),
      changed:stale, unavailable:t('Не удалось обновить план.', 'Could not refresh the plan.')
    }
    if (messages[data.planState]) element('p', messages[data.planState], root)
    if (plan?.steps.length) {
      const complete = plan.steps.filter(s => s.status === 'done').length
      element('small', t('Готово ', 'Completed ') + complete + ' / ' + plan.steps.length, root)
      const progress = element('progress', '', root)
      progress.max = plan.steps.length
      progress.value = complete
      progress.setAttribute('aria-label', t('Выполнение', 'Progress'))
      const statuses = {
        pending:t('В очереди','Pending'), running:t('В работе','In progress'), blocked:t('Заблокировано','Blocked'),
        interrupted:t('Прервано','Interrupted'), done:t('Готово','Done')
      }
      for (const step of plan.steps) {
        const row = element('article', '', root)
        element('small', statuses[step.status], row)
        element('h3', step.title, row)
        if (!data.write || data.planState !== 'ready' || step.status === 'done') continue
        const add = (next, title) => {
          const button = element('button', title, row)
          button.disabled = editing || !online
          button.onclick = async () => {
            if (!button.isConnected || editing || !online || !confirm(title + ' · ' + step.title + '?')) return
            const version = epoch
            const owner = device
            editing = true
            sheet(data)
            try {
              await api('step', { project, revision:plan.revision, step:step.id, status:next })
            } catch (e) {
              if (version !== epoch) return
              if (e.message === 'project') return missingProject()
              notice(e.message === 'stale' ? stale : uncertain)
            } finally {
              if (device === owner) editing = false
              if (version === epoch && linked) poll(++epoch)
            }
          }
        }
        if (step.status === 'running') add('done', t('Завершить', 'Complete'))
        else if (step.status !== 'pending' || step.ready) add('running', t('В работу', 'Start'))
        if (['pending','running'].includes(step.status)) add('blocked', t('Заблокировать', 'Block'))
      }
    } else if (plan) element('p', t('План пока пуст.', 'No steps yet.'), root)
  }
  root.scrollTop = position
}
function refresh(data) {
  clearTimeout(blackout)
  blackout = null
  $('desk').classList.remove('private')
  snapshot = data
  online = true
  if (project) text('project', data.project)
  text('connection', data.write || data.create ? ready : t('Только просмотр', 'View only'))
  $('notifications').setAttribute('aria-pressed', String(data.push))
  if (tab === 'projects') projects(data)
  else if (tab === 'terminal') terminal(data)
  else sheet(data)
}
async function poll(version) {
  if (!linked || document.hidden || version !== epoch) return
  clearTimeout(timer)
  let limited = false
  try {
    const values = tab === 'projects' ? { tab } : { project, id:current, tab, seen }
    const data = await api('state', values, version)
    if (version === epoch) refresh(data)
  } catch (e) {
    if (version !== epoch) return
    if (project && e.message === 'project') return missingProject()
    if (e.message === '403' || e.message === 'closed') {
      return hideDesk(t('Нет доступа. Попроси новый код на Mac.', 'Access ended. Get a new code on your Mac.'))
    }
    limited = ['slow','409'].includes(e.message)
    if (!limited) {
      online = false
      text('connection', waiting)
      if (!blackout) blackout = setTimeout(() => {
        if (!online && linked) $('desk').classList.add('private')
      }, 10000)
      updateInput()
      if (tab === 'projects') creationControls()
      else if (tab !== 'terminal' && snapshot) sheet(snapshot)
    }
  }
  if (version === epoch && linked && !document.hidden) {
    const fast = tab === 'terminal' || (tab === 'projects' && creation)
    const interval = limited ? 300 : !online ? 2400 : fast ? 850 : 1800
    timer = setTimeout(() => poll(version), interval)
  }
}
$('notifications').onclick = async () => {
  if (!online || !snapshot) return
  if (!registration?.pushManager || !standalone || !('Notification' in window)) return notice(unsupported)
  const { push, pushKey } = snapshot
  const owner = device
  const button = $('notifications')
  button.disabled = true
  try {
    if (push) {
      await api('unsubscribe')
      const sub = await registration.pushManager.getSubscription()
      await sub?.unsubscribe()
      notice(t('Уведомления отключены', 'Notifications off'))
    } else {
      if (await Notification.requestPermission() !== 'granted') throw new Error()
      const previous = await registration.pushManager.getSubscription()
      if (previous) await previous.unsubscribe()
      const raw = pushKey.replace(/-/g,'+').replace(/_/g,'/')
      const key = Uint8Array.from(atob(raw), c => c.charCodeAt(0))
      const sub = await registration.pushManager.subscribe({ userVisibleOnly:true, applicationServerKey:key })
      const { endpoint, keys } = sub.toJSON()
      try {
        if (device !== owner) throw new Error('closed')
        await api('subscribe', {endpoint, p256dh:keys.p256dh, auth:keys.auth})
      }
      catch (e) { await sub.unsubscribe(); throw e }
      notice(t('Уведомления включены для этого подключения', 'Notifications on for this connection'))
    }
    if (linked && device === owner) poll(++epoch)
  } catch {
    if (device === owner) notice(t('Проверь разрешение на уведомления в настройках iPhone.', 'Check notification access in iPhone Settings.'))
  }
  finally { button.disabled = false }
}

$('exit').onclick = async () => {
  if (!confirm(t('Отключить телефон от Mac?', 'Disconnect from your Mac?'))) return
  let acknowledged = false
  try { await api('disconnect'); acknowledged = true } catch {}
  hideDesk(acknowledged ? t('Телефон отключён', 'Phone disconnected') :
    t('Ключ удалён с телефона. Заверши доступ на Mac.', 'Phone key cleared. Stop sharing on your Mac.'))
  try { await keyStore(null) } catch {}
  try { await (await registration?.pushManager.getSubscription())?.unsubscribe() } catch {}
}

document.addEventListener('visibilitychange', () => {
  clearTimeout(timer)
  if (!linked) return
  ++epoch
  if (document.hidden) {
    online = false
    $('desk').classList.add('private')
    text('connection', waiting)
    updateInput()
    creationControls()
  } else poll(epoch)
})
window.addEventListener('pageshow', event => {
  if (event.persisted && linked) poll(++epoch)
})
function fit() {
  const view = window.visualViewport
  if (!view || view.scale !== 1) return
  for (const root of [$('desk'), $('connect')]) {
    root.style.height = Math.round(view.height) + 'px'
    root.style.top = Math.round(view.offsetTop) + 'px'
  }
  if (document.activeElement === $('message')) $('grid').scrollTop = $('grid').scrollHeight
}
window.visualViewport?.addEventListener('resize', fit)
window.visualViewport?.addEventListener('scroll', fit)
fit()
boot()
