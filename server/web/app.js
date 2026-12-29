import { ask, Copy, SignedOut } from './copy.js'
import { offerInstall } from './install.js'
import { h, icon, iconButton, question } from './parts.js'
import { reader } from './reader.js'
import { Sender, sending } from './send.js'
import { SyncNow } from './sync.js'
import { cloth, Courses, dayKey, timeText } from './text.js'
import { cards, course, homework, library, search, wrong } from './views.js'

const root = document.getElementById('app'), said = document.getElementById('said')

const app = {
  copy: new Copy(isNews => { app.courses = new Courses(app.copy.library?.courses ?? []); drawSidebar(); if (isNews) app.draw(); app.sync.hear() }),
  courses: new Courses(),
  main: null,
  /** The course the next PDFs go in. */
  sending: { course: '' },
  sender: new Sender({
    onChange: () => { drawSidebar(); if (location.hash === '#/send') app.draw() },
    onArrive: item => {
      // Listed at once; the server's own list follows.
      if (!app.copy.sent.some(({ id }) => id === item.id)) app.copy.sent = [{ id: item.id, name: item.name, courseID: item.courseID, size: item.file.size, sentAt: new Date().toISOString(), doneAt: null, problem: null }, ...app.copy.sent]
      app.say(`${item.name} is on its way to the iPad`)
    },
    onFail: item => app.say(`${item.name}: ${item.error}`),
  }),
  sync: null,
  sendFiles(files) {
    if (files.length > 0) app.sender.add(Array.from(files), app.sending.course)
  },
  draw: () => show(true),
  say(text) { said.textContent = text },
}

app.sync = new SyncNow(app.copy, () => { drawFoot(); if (app.sync.text) app.say(app.sync.text) })
app.copy.onSync = () => app.sync.hear()

// MARK: The frame

let sidebar, foot, syncButton, syncNote, field, isPaired = false

function frame() {
  sidebar = h('nav', { class: 'side-nav', 'aria-label': 'Library' })
  foot = h('div')
  // Never drawn again, so that it keeps the focus. Not disabled while it runs, for the same reason.
  syncButton = h('button', { type: 'button', class: 'button small sync-now', title: 'Have the iPad save and send right now', onclick: () => app.sync.run() }, icon('sync'), 'Sync Now')
  syncNote = h('p', { class: 'quiet' })
  const install = h('div')
  offerInstall(install)
  // The address changes with every build, so a page that was left open asks again.
  document.addEventListener('visibilitychange', () => { if (!document.hidden && install.isConnected) offerInstall(install) })
  let timer
  const find = () => {
    clearTimeout(timer)
    const address = `#/search/${encodeURIComponent(field.value.trim())}`
    // One step back leaves the search, however much was typed.
    if (location.hash.startsWith('#/search/')) { history.replaceState(null, '', address); show() }
    else if (field.value.trim()) location.hash = address
  }
  field = h('input', {
    type: 'search', placeholder: 'Search your notes', 'aria-label': 'Search your notes', autocomplete: 'off', spellcheck: 'false', enterkeyhint: 'search', maxlength: '500',
    oninput: () => { clearTimeout(timer); timer = setTimeout(find, 250) },
    onkeydown: event => {
      if (event.key === 'Enter') { find(); openMenu(false) }
      if (event.key === 'Escape') { event.stopPropagation(); if (field.value) { field.value = ''; find() } else field.blur() }
    },
  })
  app.main = h('main', { id: 'main' })
  root.replaceChildren(
    h('button', { type: 'button', class: 'skip', onclick: () => (app.main.querySelector('.desk') ?? app.main.querySelector('h1'))?.focus() }, 'Skip to the notes'),
    h('div', { class: 'top' }, iconButton('menu', 'Menu', () => openMenu(!root.classList.contains('open')), { id: 'menu', 'aria-expanded': 'false', 'aria-controls': 'side' }), h('span', { class: 'top-title' }, 'PoyoNotes'),
      iconButton('search', 'Search', () => { openMenu(true); field.focus() })),
    h('div', { class: 'side', id: 'side' }, h('a', { class: 'mark', href: '#/' }, h('img', { src: '/icon-192.png', alt: '', draggable: 'false', width: '36', height: '36' }), 'PoyoNotes'),
      h('div', { class: 'field' }, icon('search'), field), sidebar,
      h('div', { class: 'side-foot' }, foot, syncButton, syncNote, install,
        h('div', { class: 'foot-buttons' }, h('button', { type: 'button', class: 'quiet-button', onclick: showKeys }, 'Keys'), h('button', { type: 'button', class: 'quiet-button', onclick: leave }, 'Disconnect…')))),
    h('div', { class: 'shade', onclick: () => openMenu(false) }), app.main)
}

function openMenu(isOpen) {
  root.classList.toggle('open', isOpen)
  document.getElementById('menu')?.setAttribute('aria-expanded', String(isOpen))
}

function drawSidebar() {
  if (!sidebar?.isConnected) return
  const { copy, courses } = app, here = location.hash || '#/', now = dayKey(new Date())
  const open = (copy.library?.homework ?? []).filter(item => !item.doneAt && item.due && item.due <= now).length
  const retry = (copy.library?.mistakes ?? []).filter(item => item.due && item.due <= now).length
  const link = (address, name, sign, count, note) => h('a', { href: address, 'aria-current': here === address ? 'page' : null, 'data-key': address }, sign, h('span', { class: 'side-name' }, name),
    count > 0 && h('span', { class: 'count', 'aria-label': `${count} ${note}` }, count))
  const folder = (item, depth) => [h('li', { class: `depth-${Math.min(depth, 3)}` }, link(`#/course/${item.id}`, item.name, h('span', { class: 'spine', cloth: cloth(item.color) }))),
    depth < 8 ? courses.inside(item.id).map(unit => folder(unit, depth + 1)) : null]
  const kept = document.activeElement?.closest?.('.side-nav') ? document.activeElement.dataset.key : null
  sidebar.replaceChildren(
    link('#/', 'All Notebooks', icon('books')), link('#/homework', 'Homework', icon('list'), open, 'due or overdue'),
    link('#/wrong', 'Wrong Questions', icon('cross'), retry, 'to retry'), link('#/cards', 'Flashcards', icon('cards')),
    link('#/send', 'Send to iPad', icon('send'), copy.sent.filter(item => !item.doneAt).length + app.sender.items.filter(item => !item.error).length, 'on the way'),
    ...courses.sorted.length > 0 ? [h('h2', { class: 'meta' }, 'Courses'), h('ul', {}, courses.top.map(item => folder(item, 0)))] : [])
  if (kept) Array.from(sidebar.querySelectorAll('[data-key]')).find(element => element.dataset.key === kept)?.focus()
  drawFoot()
}

function drawFoot() {
  if (!foot?.isConnected) return
  const { online, meta, pictures, isRead } = app.copy
  const seen = meta.ipad ? new Date(meta.ipad.seenAt) : null, sent = meta.ipad?.sentAt ? new Date(meta.ipad.sentAt) : null
  const saved = pictures.full ? 'This browser has no room for all the pages.' : pictures.have < pictures.all ? `Saving pages, ${pictures.have} of ${pictures.all}` : online ? 'Saved here for offline reading' : 'Reading the copy on this computer'
  const thread = h('progress', { max: pictures.all || 1, value: pictures.have, 'aria-label': 'Pages saved on this computer' })
  foot.replaceChildren(...[
    h('p', { class: 'status' }, h('span', { class: `light${online ? '' : ' off'}` }), h('span', {}, !online ? 'Offline' : seen ? `iPad last connected ${timeText(seen)}` : isRead ? 'No iPad is connected yet' : 'Connecting…')),
    sent && h('p', { class: 'quiet' }, `Last change ${timeText(sent)}`), isRead && h('p', { class: 'quiet' }, saved), ...pictures.have < pictures.all ? [thread] : [],
  ].filter(part => part))
  const { sync } = app
  syncButton.setAttribute('aria-disabled', String(sync.state !== null))
  syncNote.textContent = sync.text
  syncNote.hidden = !sync.text
  syncNote.classList.toggle('late', sync.isLate)
}

app.copy.onPictures = drawFoot

const KEYS = [['/', 'Search'], ['← →', 'Previous and next page or card'], ['Home End', 'First and last page'], ['+ − 0', 'Larger, smaller, fit the window'], ['G', 'Go to a page number'], ['B', 'Bookmarks and recordings'], ['Space', 'Turn a card over, or scroll'],
  ['Esc', 'Back'], ['?', 'This list']]

function showKeys() {
  const dialog = h('dialog', { class: 'notice', 'aria-labelledby': 'notice-title' }, h('h2', { id: 'notice-title' }, 'Keys'),
    h('dl', { class: 'keys' }, KEYS.map(([keys, what]) => h('div', {}, h('dt', {}, keys.split(' ').map(key => h('kbd', {}, key))), h('dd', {}, what)))),
    h('div', { class: 'notice-buttons' }, h('button', { type: 'button', class: 'button primary', onclick: () => dialog.close() }, 'Done')))
  dialog.addEventListener('close', () => dialog.remove())
  document.body.append(dialog)
  dialog.showModal()
}

async function leave() {
  if (!await question('Disconnect this computer?', 'Its copy of your notes is erased. The iPad and the server keep theirs. You need the password or a new code to connect again.', 'Disconnect')) return
  try {
    await ask('POST', '/viewer/leave', {})
  } catch (error) {
    if (!(error instanceof SignedOut)) return void question('Still connected', 'The server couldn’t be reached. Try again when this computer is online.', 'OK')
  }
  app.sender.clear()
  await app.copy.erase()
  location.hash = ''
  location.reload()
}

// MARK: Where one is

let shown = null

function route() {
  const [path, query] = location.hash.replace(/^#\/?/, '').split('?')
  const [name, id, page] = path.split('/')
  switch (name) {
    case '': return { title: null, draw: () => library(app) }
    case 'course': return { title: app.courses.all.get(id)?.name, draw: () => course(app, id) }
    case 'homework': return { title: 'Homework', draw: () => homework(app) }
    case 'wrong': return { title: 'Wrong Questions', draw: () => wrong(app) }
    case 'cards': return { title: 'Flashcards', draw: () => cards(app) }
    case 'send': return { title: 'Send to iPad', draw: () => sending(app, app.sending) }
    case 'search': {
      let words = ''
      try { words = decodeURIComponent(id ?? '') } catch { /* an address cut off half-way */ }
      return { title: 'Search', words, draw: () => search(app, words) }
    }
    case 'notebook': return { title: app.copy.notebooks.get(id)?.view.title, notebook: id, draw: () => reader(app, id, page, new URLSearchParams(query).get('recording')) }
    default: return { title: null, draw: () => library(app) }
  }
}

/** Draws the view the address names. `isSame` is a change to the notes, which leaves the place and the focus where they are. */
function show(isSame = false) {
  if (!isPaired) return
  const where = route()
  if (isSame && shown?.element.isReader && where.notebook === shown.notebook && app.copy.notebooks.get(where.notebook)?.rev === shown.element.rev) return
  const keep = isSame ? shown?.element.keep?.() : null, scroll = scrollY
  const key = isSame && app.main.contains(document.activeElement) ? document.activeElement.dataset.key ?? 'main' : null
  shown?.element.close?.()
  const element = where.draw()
  shown = { element, notebook: where.notebook }
  document.title = where.title ? `${where.title} · PoyoNotes` : 'PoyoNotes'
  root.classList.toggle('reading', Boolean(element.isReader))
  app.main.replaceChildren(element)
  if (where.words === undefined && document.activeElement !== field) field.value = ''
  else if (where.words !== undefined && document.activeElement !== field) field.value = where.words
  if (isSame) {
    scrollTo({ top: scroll, behavior: 'instant' })
    keep?.(element)
    if (key) (Array.from(element.querySelectorAll('[data-key]')).find(other => other.dataset.key === key) ?? element.querySelector('.desk') ?? element.querySelector('h1'))?.focus({ preventScroll: true })
    return
  }
  scrollTo({ top: 0, behavior: 'instant' })
  openMenu(false)
  drawSidebar()
  if (document.activeElement !== field) element.focusFirst ? element.focusFirst() : element.querySelector('h1')?.focus({ preventScroll: true })
}

addEventListener('hashchange', () => show())
addEventListener('keydown', event => {
  if (!isPaired || event.altKey || event.ctrlKey || event.metaKey || document.querySelector('dialog[open]')) return
  if (event.key === 'Escape' && root.classList.contains('open')) return openMenu(false)
  if (event.target.closest('input, select, textarea')) return
  if (event.key === '/') {
    event.preventDefault()
    if (matchMedia('(max-width: 899px)').matches) openMenu(true)
    field.select()
    field.focus()
  } else if (event.key === '?') showKeys()
  else if (shown?.element.keys?.(event)) event.preventDefault()
})

// MARK: Dropping PDFs

const hasFiles = event => isPaired && Array.from(event.dataTransfer?.types ?? []).includes('Files')
let isOver
addEventListener('dragover', event => {
  if (!hasFiles(event)) return
  event.preventDefault()
  event.dataTransfer.dropEffect = 'copy'
  root.classList.add('dropping')
  // It comes several times a second while files are held over the page, and nothing says for certain that they left.
  clearTimeout(isOver)
  isOver = setTimeout(() => root.classList.remove('dropping'), 300)
})
addEventListener('drop', event => {
  if (!hasFiles(event)) return
  event.preventDefault()
  root.classList.remove('dropping')
  // Dropped on a course, they go in it.
  const [, name, id] = location.hash.split('/')
  if (name !== 'send') app.sending.course = name === 'course' && app.courses.all.has(id) ? id : ''
  app.sendFiles(event.dataTransfer.files)
  location.hash = '#/send'
})
addEventListener('beforeunload', event => { if (app.sender.hasUnsent) event.preventDefault() })

// "Due today" and "3:42 PM" go stale by themselves.
let day = dayKey(new Date())
setInterval(() => {
  drawFoot()
  if (day !== dayKey(new Date())) { day = dayKey(new Date()); drawSidebar(); app.draw() }
}, 60_000)

// MARK: Pairing

const machine = () => /Windows/.test(navigator.userAgent) ? 'Windows PC' : /Mac/.test(navigator.userAgent) ? 'Mac' : /Android|iPhone/.test(navigator.userAgent) ? 'Phone' : 'Desktop'

function pairing(note) {
  isPaired = false
  document.title = 'Connect · PoyoNotes'
  root.classList.remove('reading', 'open')
  const problem = h('p', { class: 'problem', role: 'alert' }, note ?? '')
  const name = h('input', { id: 'name', type: 'text', value: machine(), maxlength: '80', autocomplete: 'off' })
  const code = h('input', { id: 'code', type: 'password', maxlength: '200', autocomplete: 'current-password', autocapitalize: 'none', spellcheck: 'false', required: true, 'aria-describedby': 'code-help' })
  const button = h('button', { type: 'submit', class: 'button primary' }, 'Connect')
  const submit = async event => {
    event.preventDefault()
    if (!code.value.trim()) return void (problem.textContent = 'Type the password first.', code.focus())
    button.disabled = true
    problem.textContent = ''
    try {
      await ask('POST', '/viewer/pair', { code: code.value, device: { name: name.value } })
      await begin()
    } catch (error) {
      problem.textContent = error.message || 'The server could not be reached.'
      button.disabled = false
      code.select()
    }
  }
  root.replaceChildren(h('main', { class: 'pair' }, h('form', { class: 'plate pair-card', onsubmit: submit, novalidate: true },
    h('img', { src: '/icon-192.png', alt: '', draggable: 'false', width: '72', height: '72' }), h('h1', { tabindex: '-1' }, 'Connect this computer'),
    h('p', { id: 'code-help' }, 'Type the server’s password, or a code made with its ', h('code', {}, 'pair'), ' command.'),
    h('label', { for: 'code' }, 'Password or Code'), code, h('label', { for: 'name' }, 'Name of this computer'), name, problem, button,
    h('p', { class: 'quiet' }, 'A copy of your notes is kept in this browser. Connect only a computer you trust.'))))
  code.focus()
}

async function begin() {
  isPaired = true
  frame()
  drawSidebar()
  show()
  try {
    await app.copy.follow()
  } catch (error) {
    if (!(error instanceof SignedOut)) throw error
    app.sync.reset()
    app.sender.clear()
    pairing('This computer is no longer connected. Its copy of the notes was erased.')
  }
}

async function start() {
  if ('serviceWorker' in navigator && isSecureContext) {
    // A policy for this one address, because the page's rules let no other text become a script's.
    const address = self.trustedTypes ? trustedTypes.createPolicy('viewer', { createScriptURL: text => { if (text !== '/sw.js') throw new TypeError(text); return text } }).createScriptURL('/sw.js') : '/sw.js'
    const hadOne = Boolean(navigator.serviceWorker.controller)
    navigator.serviceWorker.register(address).catch(() => {})
    // A new version is taken up when nobody is looking.
    navigator.serviceWorker.addEventListener('controllerchange', () => {
      if (hadOne) document.addEventListener('visibilitychange', () => { if (document.hidden && !app.sender.hasUnsent) location.reload() })
    })
  }
  await app.copy.open()
  app.courses = new Courses(app.copy.library?.courses ?? [])
  if (app.copy.isRead) return begin()
  try {
    await ask('GET', '/viewer/changes?since=0')
    await begin()
  } catch (error) {
    if (error instanceof SignedOut) pairing()
    else pairing('The server could not be reached.')
  }
}

start()
