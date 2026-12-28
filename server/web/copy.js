// The copy of the notes on this computer: kept in IndexedDB, with the pictures in the cache that sw.js reads, and brought up to date while the page is open.
import { filesOf } from './text.js'

const PICTURES = 'pictures'
const EMPTY = { since: 0, server: null, device: null, ipad: null, library: null, libraryRev: 0 }

const done = request => new Promise((resolve, reject) => {
  request.onsuccess = () => resolve(request.result)
  request.onerror = () => reject(request.error)
})

function openDatabase() {
  const request = indexedDB.open('notes', 1)
  request.onupgradeneeded = () => {
    request.result.createObjectStore('notebooks', { keyPath: 'id' })
    request.result.createObjectStore('meta')
  }
  return done(request)
}

export class SignedOut extends Error {}

/** Sends JSON, or a piece of a file as it is. */
export async function ask(method, path, content, signal) {
  const isPiece = content instanceof Blob
  const response = await fetch(path, {
    method, signal, cache: 'no-store', headers: { 'Content-Type': isPiece ? 'application/octet-stream' : 'application/json' },
    ...content === undefined ? {} : { body: isPiece ? content : JSON.stringify(content) },
  })
  const body = await response.json().catch(() => null)
  // Only the server's own refusal counts: a page put in between by something else must not erase the copy.
  if (response.status === 401 && body?.error === 'unauthorized') throw new SignedOut()
  if (!response.ok || body === null) throw Object.assign(new Error(body?.message ?? 'The server could not be reached.'), { status: response.status, code: body?.error, offset: body?.offset })
  return { body, tag: Number(/\d+/.exec(response.headers.get('ETag') ?? '')?.[0] ?? 0) }
}

export class Copy {
  /** `onChange` is told whether the notes themselves may look different, or only when the iPad was heard from. */
  constructor(onChange) {
    this.onChange = onChange
    this.notebooks = new Map()
    this.meta = { ...EMPTY }
    /** What changed since it was last saved here: a notebook by its ID, or null for one that went. An update cut short leaves some for the next to save. */
    this.unsaved = new Map()
    this.online = true
    /** Whether the first answer has come, so that "no notebooks" isn't said too early. */
    this.isRead = false
    this.pictures = { have: 0, all: 0, full: false }
    /** The PDFs sent to the iPad from any computer lately, as the server lists them. */
    this.sent = []
    this.knowsSent = false
    /** How far the sync that was asked for last has got. */
    this.sync = { n: 0, id: null, state: 'none', problem: null }
    /** Whether the notes themselves are being fetched, and not only waited for. */
    this.isTaking = false
    this.wakeUp = () => {}
  }

  get library() { return this.meta.library }
  get live() { return Array.from(this.notebooks.values()).filter(({ view }) => !view.deletedAt) }

  async open() {
    try {
      this.database = await openDatabase()
      const store = this.database.transaction(['notebooks', 'meta'])
      const [notebooks, meta] = await Promise.all([done(store.objectStore('notebooks').getAll()), done(store.objectStore('meta').get('meta'))])
      for (const notebook of notebooks) this.notebooks.set(notebook.id, notebook)
      if (meta) this.meta = { ...EMPTY, ...meta }
      this.isRead = this.meta.since > 0
    } catch {
      // A private window may refuse. The notes are then only in memory.
      this.database = null
    }
  }

  /** Saves what isn't saved yet, together with how far it goes. What didn't fit is tried again the next time. */
  async write() {
    if (!this.database) return this.unsaved.clear()
    const saving = [...this.unsaved]
    const transaction = this.database.transaction(['notebooks', 'meta'], 'readwrite')
    for (const [id, notebook] of saving) {
      if (notebook) transaction.objectStore('notebooks').put(notebook)
      else transaction.objectStore('notebooks').delete(id)
    }
    transaction.objectStore('meta').put(this.meta, 'meta')
    await new Promise(resolve => {
      transaction.oncomplete = () => {
        for (const [id, notebook] of saving) if (this.unsaved.get(id) === notebook) this.unsaved.delete(id)
        resolve()
      }
      transaction.onerror = transaction.onabort = resolve
    })
  }

  /** Leaves nothing of the notes on this computer. */
  async erase() {
    this.notebooks.clear()
    this.unsaved.clear()
    this.meta = { ...EMPTY }
    this.isRead = false
    this.sent = []
    this.knowsSent = false
    this.pictures = { have: 0, all: 0, full: false }
    if (this.database) {
      const transaction = this.database.transaction(['notebooks', 'meta'], 'readwrite')
      transaction.objectStore('notebooks').clear()
      transaction.objectStore('meta').clear()
      await new Promise(resolve => { transaction.oncomplete = transaction.onerror = transaction.onabort = resolve })
    }
    if ('caches' in self) await caches.delete(PICTURES)
  }

  /** Hears of changes as they are made, for as long as the page is open. Ends when this computer was disconnected. */
  async follow() {
    let failures = 0, waits = false
    addEventListener('online', () => this.wakeUp())
    document.addEventListener('visibilitychange', () => document.hidden || this.wakeUp())
    for (;;) {
      try {
        await this.update(waits)
        failures = 0
        waits = true
        this.keepPictures()
        // A page nobody looks at asks once a minute.
        if (document.hidden) await this.pause(60_000)
      } catch (error) {
        if (error instanceof SignedOut) {
          await this.erase()
          throw error
        }
        failures++
        // Asked without waiting after a failure, so that "Offline" goes away as soon as it can.
        waits = false
        if (this.online) { this.online = false; this.onChange(true) }
        await this.pause(Math.min(60_000, 2000 * 2 ** Math.min(failures - 1, 5)))
      }
    }
  }

  pause(length) {
    return new Promise(resolve => {
      const timer = setTimeout(resolve, length)
      this.wakeUp = () => { clearTimeout(timer); resolve() }
    })
  }

  async update(waits) {
    const { body: news } = await ask('GET', `/viewer/changes?since=${this.meta.since}&sync=${this.sync.n}${waits ? '&wait=25' : ''}`)
    if (this.meta.server && this.meta.server.id !== news.server.id) {
      // Another server's notes: what is here says nothing about them.
      await this.erase()
      return this.update(false)
    }
    const isAll = this.meta.since === 0 || news.rev < this.meta.since
    const sent = news.sent ?? []
    const isNews = news.rev !== this.meta.since || !this.isRead || !this.online || JSON.stringify(sent) !== JSON.stringify(this.sent)
    this.online = true
    // Before the rest is fetched, which may take a while: a PDF sent meanwhile is added to it.
    this.sent = sent
    this.knowsSent = true
    // So is that the iPad heard of a sync.
    if (news.sync && news.sync.state !== 'done') {
      this.sync = news.sync
      this.onSync?.()
    }
    const removed = news.notebooks.filter(notebook => notebook.deleted || notebook.viewRev === 0).map(notebook => notebook.id)
    if (isAll) {
      const listed = new Set(news.notebooks.map(notebook => notebook.id))
      for (const id of this.notebooks.keys()) if (!listed.has(id)) removed.push(id)
    }
    for (const id of removed) {
      this.notebooks.delete(id)
      this.unsaved.set(id, null)
    }

    if (news.libraryRev !== this.meta.libraryRev) {
      const { body, tag } = news.libraryRev === 0 ? { body: null, tag: 0 } : await ask('GET', '/v1/library')
      this.meta.library = body
      this.meta.libraryRev = tag
    }
    const wanted = news.notebooks.filter(notebook => !removed.includes(notebook.id) && this.notebooks.get(notebook.id)?.rev !== notebook.viewRev)
    const take = async () => {
      for (let next = wanted.shift(); next; next = wanted.shift()) {
        try {
          const { body, tag } = await ask('GET', `/v1/notebooks/${next.id}/view`)
          const notebook = { id: next.id, rev: tag, view: body }
          this.notebooks.set(next.id, notebook)
          this.unsaved.set(next.id, notebook)
        } catch (error) {
          // Deleted a moment ago, which the next answer will say.
          if (error.status !== 404) throw error
        }
      }
    }
    this.isTaking = true
    try {
      await Promise.all([take(), take(), take(), take()])
    } finally {
      this.isTaking = false
    }
    this.meta = { ...this.meta, since: news.rev, server: news.server, device: news.device, ipad: news.ipad }
    this.isRead = true
    // After the notes are here, so that a sync isn't said to be done before what it brought can be read.
    this.sync = news.sync ?? this.sync
    await this.write()
    this.onChange(isNews)
  }

  /** Fetches the pictures that aren't here yet, and lets go of those no longer on any page. One run at a time. */
  async keepPictures() {
    if (this.isKeeping || !('caches' in self)) return
    this.isKeeping = true
    const recent = this.live.sort((a, b) => String(b.view.modifiedAt ?? '').localeCompare(String(a.view.modifiedAt ?? '')))
    // Those in Recently Deleted are let go of as well.
    const wanted = filesOf(recent, this.library)
    try {
      const cache = await caches.open(PICTURES)
      const have = new Set()
      for (const request of await cache.keys()) {
        const hash = new URL(request.url).pathname.split('/').pop()
        if (wanted.has(hash)) have.add(hash)
        else await cache.delete(request)
      }
      const missing = [...wanted].filter(hash => !have.has(hash))
      this.report({ have: have.size, all: wanted.size, full: false })
      if (missing.length > 0) navigator.storage?.persist?.()
      const take = async () => {
        for (let hash = missing.shift(); hash; hash = missing.shift()) {
          const response = await fetch(`/v1/blobs/${hash}`)
          if (response.ok) {
            await cache.put(`/v1/blobs/${hash}`, response)
            this.report({ ...this.pictures, have: this.pictures.have + 1 })
          } else if (response.status !== 404) {
            missing.length = 0
          }
        }
      }
      await Promise.all([take(), take(), take()])
    } catch (error) {
      // Tried again with the next change, or a minute from now.
      if (error?.name === 'QuotaExceededError') this.report({ ...this.pictures, full: true })
    } finally {
      this.isKeeping = false
    }
  }

  report(pictures) {
    if (JSON.stringify(pictures) === JSON.stringify(this.pictures)) return
    this.pictures = pictures
    this.onPictures?.()
  }
}
