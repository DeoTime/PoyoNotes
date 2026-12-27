// PDFs on their way to the iPad: chosen or dropped here, sent in pieces, and followed until the iPad has made a notebook of each.
import { ask, SignedOut } from './copy.js'
import { chooser, empty, h, icon, question } from './parts.js'
import { timeText } from './text.js'

const PIECE = 4 * 1024 * 1024
export const LARGEST = 200 * 1024 * 1024
const MOST_TRIES = 6

const PROBLEMS = {
  locked: 'It has a password. Save a copy without one and send that.',
  unreadable: 'The iPad couldn’t read it. It may be damaged.',
  empty: 'It has no pages.',
  lost: 'The server lost it. Send it again.',
}

const hex = buffer => Array.from(new Uint8Array(buffer), byte => byte.toString(16).padStart(2, '0')).join('')
export const titleOf = name => name.replace(/\.pdf$/i, '').trim() || 'PDF'

/** An error that trying again won't cure. */
class Refused extends Error {}

/** Sends one file after another. What is on its way is only here; what has arrived is in the server's list. */
export class Sender {
  /** `onChange` is called when the list is different, `onArrive` with each PDF the server has taken and `onFail` with each it hasn’t. */
  constructor({ onChange = () => {}, onArrive = () => {}, onFail = () => {}, pause = length => new Promise(resolve => setTimeout(resolve, length)) } = {}) {
    Object.assign(this, { onChange, onArrive, onFail, pause })
    this.items = []
    this.running = null
  }

  /** Whether something would be lost with the page: what is on its way, and what can be tried again. */
  get hasUnsent() { return this.items.some(item => !item.error || item.canRetry) }

  add(files, courseID) {
    for (const file of files) this.items.push({ id: crypto.randomUUID(), file, name: titleOf(file.name), courseID: courseID || null, gone: 0, error: null, stop: new AbortController() })
    return this.start()
  }

  retry(id) {
    const item = this.items.find(item => item.id === id)
    if (item) Object.assign(item, { error: null, gone: 0 })
    return this.start()
  }

  remove(id) {
    this.items.find(item => item.id === id)?.stop.abort()
    this.items = this.items.filter(item => item.id !== id)
    this.onChange()
  }

  clear() {
    for (const item of this.items) item.stop.abort()
    this.items = []
  }

  start() {
    this.onChange()
    return this.running ??= this.work().finally(() => { this.running = null })
  }

  async work() {
    for (let item = this.next(); item; item = this.next()) {
      try {
        await this.send(item)
        this.items = this.items.filter(other => other !== item)
        this.onArrive(item)
      } catch (error) {
        item.error = error instanceof SignedOut ? 'This computer is no longer connected.' : error instanceof Refused ? error.message : 'The server couldn’t be reached.'
        item.canRetry = !(error instanceof Refused) || error.canRetry === true
        // One that was cancelled is no longer listed.
        if (this.items.includes(item)) this.onFail(item)
      }
      this.onChange()
    }
  }

  next() { return this.items.find(item => !item.error) }

  async send(item) {
    const { file, stop: { signal } } = item
    if (file.size > LARGEST) throw new Refused('It is larger than 200 MB.')
    let hash
    try {
      if (!(await file.slice(0, 1024).text()).includes('%PDF-')) throw new Refused('This isn’t a PDF.')
      hash = hex(await crypto.subtle.digest('SHA-256', await file.arrayBuffer()))
    } catch (error) {
      if (error instanceof Refused) throw error
      // Moved, changed or taken away since it was chosen.
      throw new Refused('This file can’t be read any more. Choose it again.')
    }
    // An empty first piece asks how much of it is there already.
    let offset = 0, isAsking = true, isThere = false, failures = 0, restarts = 0
    for (;;) {
      signal.throwIfAborted()
      try {
        if (isThere) return void await ask('POST', '/viewer/inbox', { id: item.id, name: item.name, courseID: item.courseID, sha256: hash, size: file.size }, signal)
        const piece = file.slice(offset, isAsking ? offset : offset + PIECE)
        const { body } = await ask('PUT', `/viewer/files/${hash}?offset=${offset}&size=${file.size}`, piece, signal)
        offset = body.offset
        isThere = body.done
        isAsking = false
        failures = 0
        item.gone = offset
        item.onProgress?.()
      } catch (error) {
        if (signal.aborted || error instanceof SignedOut) throw error
        if (error.code === 'offset' && ++failures <= MOST_TRIES) {
          offset = error.offset
          isAsking = false
        } else if (['missing_blobs', 'hash'].includes(error.code) && ++restarts <= 3) {
          // The server let go of it in between, or it arrived damaged.
          offset = 0
          isAsking = true
          isThere = false
        } else if (error.status >= 400 && error.status < 500 || error.status === 507) {
          // Room may be made for it.
          throw Object.assign(new Refused(error.message), { canRetry: ['too_many_waiting', 'full'].includes(error.code) })
        } else {
          if (++failures > MOST_TRIES) throw error
          await this.pause(Math.min(30_000, 1000 * 2 ** (failures - 1)))
        }
      }
    }
  }
}

// MARK: The view

const sizeText = bytes => bytes >= 1e6 ? `${(bytes / 1e6).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1e3))} KB`

/** Folders in the order of the sidebar, each with the ones inside it. */
function folders(courses) {
  const list = (folder, depth) => [folder, ...depth < 8 ? courses.inside(folder.id).flatMap(unit => list(unit, depth + 1)) : []]
  return courses.top.flatMap(folder => list(folder, 0))
}

const row = (app, { name, courseID }, note, isLate, ...rest) => h('li', { class: 'row' }, h('span', { class: 'row-main' }, h('span', { class: 'row-title' }, name),
  h('span', { class: `row-note${isLate ? ' late' : ''}` }, [courseID && app.courses.path(courseID), note].filter(part => part).join(' · '))), ...rest)
const button = (name, key, onclick, label) => h('button', { type: 'button', class: 'button small', 'data-key': key, 'aria-label': label, onclick }, name)

function goingRow(app, item) {
  const { sender } = app, remove = name => button(name, `remove-${item.id}`, () => sender.remove(item.id), `${name} ${item.name}`)
  if (item.error) return row(app, item, item.error, true, item.canRetry && button('Try Again', `retry-${item.id}`, () => sender.retry(item.id), `Try ${item.name} again`), remove('Remove'))
  const bar = h('progress', { max: item.file.size || 1, value: item.gone, 'aria-label': `${item.name}, sent so far` })
  // Moved in place: the list isn't drawn again for every piece.
  item.onProgress = () => { bar.value = item.gone }
  const line = row(app, item, `Sending ${sizeText(item.file.size)}`, false, remove('Cancel'))
  line.querySelector?.('.row-main').append(bar)
  return line
}

async function takeBack(app, item) {
  try {
    await ask('DELETE', `/viewer/inbox/${item.id}`)
    app.copy.sent = app.copy.sent.filter(other => other.id !== item.id)
    app.draw()
  } catch {
    question('It is still listed', 'The server couldn’t be reached. Try again when this computer is online.', 'OK')
  }
}

function sentRow(app, item) {
  const strike = name => button(name, `strike-${item.id}`, () => takeBack(app, item), `${name} ${item.name}`)
  if (item.problem) return row(app, item, PROBLEMS[item.problem] ?? 'The iPad couldn’t bring it in.', true, strike('Remove'))
  if (!item.doneAt) return row(app, item, 'Waiting for the iPad. Open the app on it.', false, strike('Take Back'))
  return row(app, item, `On the iPad since ${timeText(new Date(item.doneAt))}`, false,
    app.copy.notebooks.has(item.id) && h('a', { class: 'button small', 'data-key': `open-${item.id}`, href: `#/notebook/${item.id}` }, 'Open'), strike('Remove'))
}

/** The page for sending. `state.course` is the folder the next files go in. */
export function sending(app, state) {
  const all = folders(app.courses), { items } = app.sender, { sent } = app.copy
  if (state.course && !app.courses.all.has(state.course)) state.course = ''
  const picker = h('input', { type: 'file', accept: 'application/pdf,.pdf', multiple: true, hidden: true, onchange: () => { app.sendFiles(picker.files); picker.value = '' } })
  return h('div', {}, h('header', { class: 'heading' }, h('h1', { tabindex: '-1' }, 'Send to iPad')),
    h('section', { class: 'plate drop', 'aria-label': 'Choose PDFs' }, icon('send'),
      all.length > 0 && chooser('Course', [['', 'No Course'], ...all.map(folder => [folder.id, app.courses.path(folder.id)])], state.course, value => { state.course = value }),
      h('button', { type: 'button', class: 'button primary', 'data-key': 'choose', onclick: () => picker.click() }, 'Choose PDFs…'), picker,
      h('p', { class: 'quiet' }, 'Or drop them anywhere on this page. The iPad makes a notebook of each one.')),
    items.length + sent.length === 0 ? app.copy.knowsSent ? empty('send', 'Nothing sent yet', 'PDFs you send are listed here until the iPad has them.')
      : h('p', { class: 'quiet' }, app.copy.online ? 'Looking for what was sent…' : 'What was sent can’t be shown while the server can’t be reached.')
      : [items.length > 0 && h('section', { class: 'plate' }, h('h2', {}, 'Sending'), h('ul', { class: 'rows' }, items.map(item => goingRow(app, item)))),
        sent.length > 0 && h('section', { class: 'plate' }, h('h2', {}, 'Sent'), h('ul', { class: 'rows' }, sent.map(item => sentRow(app, item))))])
}
