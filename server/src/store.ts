// Everything the server keeps: an SQLite database for the lists and words, and a folder of files named by their SHA-256.
import { createHash, randomBytes, randomUUID, scryptSync, timingSafeEqual } from 'node:crypto'
import { createReadStream, existsSync, mkdirSync, readdirSync, renameSync, rmSync, statfsSync, statSync } from 'node:fs'
import { open } from 'node:fs/promises'
import { join } from 'node:path'
import { DatabaseSync, type SQLInputValue } from 'node:sqlite'
import { CHUNK, type Config } from './config.ts'
import { full, HttpError, invalid, notFound } from './errors.ts'
import type { Blob, Checked, Entry, EntryKind } from './shape.ts'

const HOUR = 3_600_000
const DAY = 24 * HOUR
/** How long an old revision or a deleted notebook can be brought back. */
export const KEEP = 30 * DAY
/** How long a file that nothing refers to waits for the list that will name it. */
export const GRACE = DAY
const CODE_LIFE = 10 * 60_000
/** How long a PDF is one iPad's to bring in before another may, and how long desktops are told what became of it. */
const HOLD = 15 * 60_000
/** The part of the space that PDFs from desktops leave for the notes. */
const NOTES_SHARE = 1 / 4
const TELL = 7 * DAY
/** How long an iPad may still take up a wish to sync. Later it has long sent everything by itself. */
const WISH = 5 * 60_000
/** The most PDFs that can wait at once. */
const MOST_WAITING = 50
/** Without 0, O, 1, I, L and U, which are easily misread. */
const CODE_LETTERS = '23456789ABCDEFGHJKMNPQRSTVWXYZ'

export type Kind = 'ipad' | 'viewer'
export type Device = { id: string; name: string; kind: Kind }
export type DocKind = 'view' | 'backup' | 'library'
/** What a writer believes is stored: nothing yet, or this revision. */
export type Expected = { none: true } | { none: false; rev: number }
export type Change = { id: string; viewRev: number; backupRev: number; deleted: boolean }
export type Segment = { text: string; hit: boolean }
/** A PDF a desktop sent for an iPad to bring in. `problem` is why it couldn't. */
export type Parcel = { id: string; name: string; courseID: string | null; sha256: string; size: number }
export type Sent = { id: string; name: string; courseID: string | null; size: number; sentAt: string; doneAt: string | null; problem: string | null }
/** A desktop's wish that the iPad save and send now. `n` goes up with every step, and `problem` is why not all of it went. */
export type Sync = { n: number; id: string | null; state: 'none' | 'asked' | 'heard' | 'done'; problem: string | null }
export type Found = { kind: EntryKind; id: string; notebookID: string | null; number: number | null; snippet: Segment[] }

const SCHEMA = `
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) STRICT, WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS codes (hash BLOB PRIMARY KEY, expires INTEGER NOT NULL) STRICT, WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS devices (
  id TEXT PRIMARY KEY, name TEXT NOT NULL, kind TEXT NOT NULL, token BLOB NOT NULL,
  paired INTEGER NOT NULL, seen INTEGER NOT NULL, sent INTEGER, revoked INTEGER
) STRICT, WITHOUT ROWID;
-- One row for each notebook there has ever been. A revision of 0 means there is none now.
CREATE TABLE IF NOT EXISTS notebooks (
  id TEXT PRIMARY KEY, rev INTEGER NOT NULL, view INTEGER NOT NULL DEFAULT 0, backup INTEGER NOT NULL DEFAULT 0, deleted INTEGER
) STRICT, WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS notebooks_rev ON notebooks (rev);
-- Every revision of a view, a backup or the library. "ended" is when a newer one or a deletion took its place.
CREATE TABLE IF NOT EXISTS docs (
  rev INTEGER PRIMARY KEY, kind TEXT NOT NULL, id TEXT NOT NULL, json TEXT NOT NULL, device TEXT NOT NULL,
  made INTEGER NOT NULL, ended INTEGER
) STRICT;
CREATE INDEX IF NOT EXISTS docs_id ON docs (id, kind, rev);
CREATE INDEX IF NOT EXISTS docs_ended ON docs (ended) WHERE ended IS NOT NULL;
CREATE TABLE IF NOT EXISTS refs (rev INTEGER NOT NULL, sha256 TEXT NOT NULL, PRIMARY KEY (rev, sha256)) STRICT, WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS refs_sha256 ON refs (sha256);
CREATE TABLE IF NOT EXISTS blobs (sha256 TEXT PRIMARY KEY, size INTEGER NOT NULL, touched INTEGER NOT NULL) STRICT, WITHOUT ROWID;
-- The PDFs desktops sent for an iPad. "holder" is the iPad bringing one in, until "held". Once "done" the file is let go of.
CREATE TABLE IF NOT EXISTS inbox (
  id TEXT PRIMARY KEY, sha256 TEXT NOT NULL, size INTEGER NOT NULL, name TEXT NOT NULL, course TEXT, made INTEGER NOT NULL,
  holder TEXT, held INTEGER NOT NULL DEFAULT 0, done INTEGER, problem TEXT
) STRICT, WITHOUT ROWID;
-- What a search looks through. "owner" is the notebook, or "library", that the words came with.
CREATE TABLE IF NOT EXISTS entries (
  n INTEGER PRIMARY KEY, owner TEXT NOT NULL, kind TEXT NOT NULL, item TEXT NOT NULL, notebook TEXT, number INTEGER, text TEXT NOT NULL
) STRICT;
CREATE INDEX IF NOT EXISTS entries_owner ON entries (owner);
CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5 (text, content = 'entries', content_rowid = 'n', tokenize = 'unicode61 remove_diacritics 2', prefix = '2 3');
CREATE TRIGGER IF NOT EXISTS entries_added AFTER INSERT ON entries BEGIN
  INSERT INTO words (rowid, text) VALUES (new.n, new.text);
END;
CREATE TRIGGER IF NOT EXISTS entries_removed AFTER DELETE ON entries BEGIN
  INSERT INTO words (words, rowid, text) VALUES ('delete', old.n, old.text);
END;
`

const LIBRARY = 'library'
/** The revisions that can go when space runs out: replaced before ?1, and not of a deleted notebook, which could still be brought back. */
const SPARE = `ended IS NOT NULL AND ended < ?1 AND (kind = 'library' OR (SELECT deleted FROM notebooks WHERE notebooks.id = docs.id) IS NULL)`
/** A file that no list names and no PDF on its way to an iPad is. */
const LOOSE = `NOT EXISTS (SELECT 1 FROM inbox WHERE inbox.sha256 = blobs.sha256 AND done IS NULL)`
const sha256 = (data: string | Buffer) => createHash('sha256').update(data).digest()
const readable = (code: string) => code.toUpperCase().replace(/[^A-Z0-9]/g, '')

type Upload = { stop: () => void; done: Promise<void> }

export class Store {
  readonly config: Config
  readonly db: DatabaseSync
  private readonly now: () => number
  private readonly uploads = new Map<string, Upload>()
  private readonly waiting = new Set<() => void>()
  /** Only in memory: after a restart it is worth nothing. */
  private wish: Sync & { askedAt: number; device: string | null } = { n: 0, id: null, state: 'none', problem: null, askedAt: 0, device: null }
  /** The iPad that took up a wish and hasn't said yet that it is done. */
  private syncing: string | null = null
  /** When an iPad last waited whose app can't be asked. */
  private olderAt = -Infinity
  /** Nothing waits for a change any longer once the server is stopping. */
  isStopping = false

  constructor(config: Config, now: () => number = Date.now) {
    this.config = config
    this.now = now
    mkdirSync(join(config.data, 'blobs'), { recursive: true, mode: 0o700 })
    mkdirSync(join(config.data, 'partial'), { recursive: true, mode: 0o700 })
    this.db = new DatabaseSync(join(config.data, 'notes.sqlite'), { timeout: 10_000 })
    // secure_delete overwrites what is erased, which a purge promises.
    this.db.exec('PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA secure_delete = ON; PRAGMA temp_store = MEMORY;')
    this.write(() => {
      this.db.exec(SCHEMA)
      this.db.exec("INSERT INTO words (words, rank) VALUES ('secure-delete', 1)")
      this.run("INSERT OR IGNORE INTO meta VALUES ('server', ?), ('rev', '0')", randomUUID())
    })
  }

  close() {
    this.db.close()
  }

  // MARK: The database

  private all<T>(sql: string, ...values: SQLInputValue[]): T[] {
    return this.db.prepare(sql).all(...values) as T[]
  }

  private one<T>(sql: string, ...values: SQLInputValue[]): T | undefined {
    return this.db.prepare(sql).get(...values) as T | undefined
  }

  private run(sql: string, ...values: SQLInputValue[]) {
    return this.db.prepare(sql).run(...values)
  }

  private write<T>(work: () => T): T {
    this.db.exec('BEGIN IMMEDIATE')
    try {
      const result = work()
      this.db.exec('COMMIT')
      return result
    } catch (error) {
      this.db.exec('ROLLBACK')
      throw error
    }
  }

  get server(): { id: string; name: string } {
    return { id: this.one<{ value: string }>("SELECT value FROM meta WHERE key = 'server'")!.value, name: this.config.name }
  }

  get rev(): number {
    return Number(this.one<{ value: string }>("SELECT value FROM meta WHERE key = 'rev'")!.value)
  }

  /** Takes a new ID, over which every iPad sends all it has again and every desktop reads all of it again. */
  renew() {
    this.run("UPDATE meta SET value = ? WHERE key = 'server'", randomUUID())
  }

  private nextRev(): number {
    const rev = this.rev + 1
    this.run("UPDATE meta SET value = ? WHERE key = 'rev'", String(rev))
    return rev
  }

  // MARK: Devices

  /** A code to type on a device, good once and for ten minutes. */
  makeCode(): string {
    let code = ''
    // Bytes past the last whole run of letters are thrown away, so that every letter is as likely.
    const fair = 256 - 256 % CODE_LETTERS.length
    while (code.length < 8) {
      for (const byte of randomBytes(16)) if (byte < fair && code.length < 8) code += CODE_LETTERS[byte % CODE_LETTERS.length]
    }
    this.run('DELETE FROM codes WHERE expires <= ?', this.now())
    this.run('INSERT INTO codes VALUES (?, ?)', sha256(code), this.now() + CODE_LIFE)
    return `${code.slice(0, 4)}-${code.slice(4)}`
  }

  /** Uses up a code and gives the device its token, which is never stored and can't be shown again. */
  pair(code: string, device: Device): string | null {
    return this.write(() => {
      const used = this.run('DELETE FROM codes WHERE hash = ? AND expires > ?', sha256(readable(code)), this.now())
      return used.changes === 1 ? this.enroll(device) : null
    })
  }

  private enroll(device: Device): string {
    const token = randomBytes(32).toString('base64url')
    this.run('INSERT OR REPLACE INTO devices VALUES (?, ?, ?, ?, ?, ?, NULL, NULL)',
      device.id, device.name, device.kind, sha256(token), this.now(), this.now())
    return token
  }

  /** Sets the password that lets any desktop in, or takes it away. Only a salted hash of it is kept. */
  setPassword(password: string | null) {
    if (password === null) return void this.run("DELETE FROM meta WHERE key = 'password'")
    const salt = randomBytes(16)
    this.run("INSERT OR REPLACE INTO meta VALUES ('password', ?)", `${salt.toString('hex')}:${scryptSync(password, salt, 32).toString('hex')}`)
  }

  /** Gives a desktop its token for the password, where there is one. */
  signIn(password: string, device: Device): string | null {
    const kept = this.one<{ value: string }>("SELECT value FROM meta WHERE key = 'password'")?.value.split(':').map(part => Buffer.from(part, 'hex'))
    if (!kept || device.kind !== 'viewer' || !timingSafeEqual(scryptSync(password, kept[0], 32), kept[1])) return null
    return this.write(() => this.enroll(device))
  }

  device(token: string): Device | null {
    const hash = sha256(token)
    let found: (Device & { seen: number }) | null = null
    for (const row of this.all<Device & { token: Uint8Array; seen: number }>('SELECT id, name, kind, token, seen FROM devices WHERE revoked IS NULL')) {
      if (timingSafeEqual(row.token, hash)) found = row
    }
    if (!found) return null
    if (this.now() - found.seen > 5000) this.run('UPDATE devices SET seen = ? WHERE id = ?', this.now(), found.id)
    return { id: found.id, name: found.name, kind: found.kind }
  }

  devices() {
    return this.all<Device & { paired: number; seen: number; sent: number | null; revoked: number | null }>(
      'SELECT id, name, kind, paired, seen, sent, revoked FROM devices ORDER BY paired')
  }

  revoke(id: string): boolean {
    return this.run('UPDATE devices SET revoked = ? WHERE id = ? AND revoked IS NULL', this.now(), id).changes === 1
  }

  /** The iPad heard from last: when that was, and when it last changed something here. */
  lastSync(): { name: string; seenAt: string; sentAt: string | null } | null {
    const row = this.one<{ name: string; seen: number; sent: number | null }>(
      "SELECT name, seen, sent FROM devices WHERE kind = 'ipad' AND revoked IS NULL ORDER BY seen DESC LIMIT 1")
    if (!row) return null
    return { name: row.name, seenAt: new Date(row.seen).toISOString(), sentAt: row.sent === null ? null : new Date(row.sent).toISOString() }
  }

  // MARK: Files

  private path(hash: string): string {
    return join(this.config.data, 'blobs', hash.slice(0, 2), hash)
  }

  private partial(hash: string): string {
    return join(this.config.data, 'partial', hash)
  }

  private sizeOf(file: string): number {
    return statSync(file, { throwIfNoEntry: false })?.size ?? 0
  }

  /** What is in use, in bytes: files, unfinished uploads and the database. */
  used(): number {
    const { blobs } = this.one<{ blobs: number }>('SELECT coalesce(sum(size), 0) AS blobs FROM blobs')!
    const pages = this.one<{ bytes: number }>(
      'SELECT (page_count - freelist_count) * page_size AS bytes FROM pragma_page_count, pragma_freelist_count, pragma_page_size')!.bytes
    const partial = readdirSync(join(this.config.data, 'partial')).reduce((sum, name) => sum + this.sizeOf(this.partial(name)), 0)
    return blobs + pages + partial
  }

  free(): number {
    const disk = statfsSync(this.config.data)
    return Math.max(0, Math.floor(Math.min(this.config.limit - this.used(), disk.bavail * disk.bsize - this.config.reserve)))
  }

  /** Lets go of the oldest replaced revisions while `bytes` don't fit. What is current, or was deleted, is never let go of. */
  private makeRoom(bytes: number) {
    if (bytes <= this.free()) return
    const before = this.now() - GRACE
    // Nothing is given up for what would be refused all the same.
    if (!this.couldFit(bytes, before)) throw full()
    this.collect(before)
    while (bytes > this.free()) {
      const old = this.all<{ rev: number }>(`SELECT rev FROM docs WHERE ${SPARE} ORDER BY ended LIMIT 20`, before)
      if (old.length === 0) throw full()
      this.write(() => old.forEach(({ rev }) => this.forget(rev)))
      this.collect(before)
    }
  }

  /** Whether `bytes` would fit once every spare revision from before `before` were gone. The database gives nothing back to the disk, only files do. */
  private couldFit(bytes: number, before: number): boolean {
    const { words } = this.one<{ words: number }>(`SELECT coalesce(sum(length(CAST(json AS BLOB))), 0) AS words FROM docs WHERE ${SPARE}`, before)!
    const { files } = this.one<{ files: number }>(
      `WITH spare AS MATERIALIZED (SELECT rev FROM docs WHERE ${SPARE})
       SELECT coalesce(sum(size), 0) AS files FROM blobs WHERE touched < ?1 AND ${LOOSE}
       AND NOT EXISTS (SELECT 1 FROM refs WHERE refs.sha256 = blobs.sha256 AND rev NOT IN (SELECT rev FROM spare))`, before)!
    const disk = statfsSync(this.config.data)
    return bytes <= Math.min(this.config.limit - this.used() + words + files, disk.bavail * disk.bsize - this.config.reserve + files)
  }

  /** What is still to be sent of these files, and from where. Those already here are kept a while for the list to come. */
  missing(wanted: Blob[]): { sha256: string; offset: number }[] {
    return this.write(() => {
      const touch = this.db.prepare('UPDATE blobs SET touched = ? WHERE sha256 = ?')
      return wanted.filter(blob => touch.run(this.now(), blob.sha256).changes === 0)
        .map(blob => ({ sha256: blob.sha256, offset: this.offset(blob) }))
    })
  }

  private offset(blob: Blob): number {
    const size = this.sizeOf(this.partial(blob.sha256))
    return size > blob.size ? 0 : size
  }

  hasBlob(hash: string): boolean {
    return this.one('SELECT 1 FROM blobs WHERE sha256 = ?', hash) !== undefined
  }

  /** Adds one piece to a file. What arrives before a connection drops is kept. */
  async receive(blob: Blob, offset: number, body: AsyncIterable<Buffer>, stop: () => void, makesRoom = true): Promise<{ offset: number; done: boolean }> {
    // A second upload of the same file is most likely the same iPad, trying again after losing the first.
    for (let earlier = this.uploads.get(blob.sha256); earlier; earlier = this.uploads.get(blob.sha256)) {
      earlier.stop()
      await earlier.done
    }
    const { promise: done, resolve } = Promise.withResolvers<void>()
    this.uploads.set(blob.sha256, { stop, done })
    try {
      return await this.append(blob, offset, body, makesRoom)
    } finally {
      this.uploads.delete(blob.sha256)
      resolve()
    }
  }

  private async append(blob: Blob, offset: number, body: AsyncIterable<Buffer>, makesRoom: boolean) {
    const stored = this.one<{ size: number }>('SELECT size FROM blobs WHERE sha256 = ?', blob.sha256)
    if (stored) {
      if (stored.size !== blob.size) throw invalid('size is not the size of the file with this hash.')
      return { offset: blob.size, done: true }
    }
    const file = this.partial(blob.sha256)
    if (this.sizeOf(file) > blob.size) rmSync(file)
    let have = this.sizeOf(file)
    if (offset !== have) throw new HttpError(409, 'offset', 'Continue from the offset given.', { offset: have })
    if (makesRoom) this.makeRoom(blob.size - have)
    else if (blob.size - have > this.free() - this.config.limit * NOTES_SHARE) throw full()

    const handle = await open(file, have > 0 ? 'r+' : 'w', 0o600)
    try {
      for await (const piece of body) {
        const most = Math.min(blob.size, offset + CHUNK)
        if (have + piece.length > most) {
          await handle.truncate(offset)
          throw most === blob.size ? invalid('More was sent than size says.') : new HttpError(413, 'too_large', 'Send at most 4 MiB at a time.')
        }
        for (let written = 0; written < piece.length;) {
          const { bytesWritten } = await handle.write(piece, written, piece.length - written, have)
          written += bytesWritten
          have += bytesWritten
        }
      }
      if (have < blob.size) return { offset: have, done: false }
      await handle.sync()
    } finally {
      await handle.close()
    }

    const hash = createHash('sha256')
    for await (const piece of createReadStream(file)) hash.update(piece)
    if (hash.digest('hex') !== blob.sha256) {
      rmSync(file)
      throw new HttpError(422, 'hash', 'The file does not match its hash. Send it again from the start.')
    }
    const folder = join(this.path(blob.sha256), '..')
    const made = mkdirSync(folder, { recursive: true, mode: 0o700 })
    renameSync(file, this.path(blob.sha256))
    // On disk under its name before the database says it is here, whatever happens to the power.
    await syncFolder(folder)
    if (made) await syncFolder(join(folder, '..'))
    this.run('INSERT INTO blobs VALUES (?, ?, ?)', blob.sha256, blob.size, this.now())
    return { offset: blob.size, done: true }
  }

  blob(hash: string): { path: string; size: number } {
    const row = this.one<{ size: number }>('SELECT size FROM blobs WHERE sha256 = ?', hash)
    if (!row) throw notFound('This file is not on the server.')
    return { path: this.path(hash), size: row.size }
  }

  // MARK: PDFs on their way to an iPad

  /** Puts a PDF that is here in line for an iPad. The same ID again changes nothing. */
  post(parcel: Parcel) {
    this.write(() => {
      if (this.one('SELECT 1 FROM inbox WHERE id = ?', parcel.id)) return
      // The ID becomes the notebook's, so it can't be one there has been.
      if (this.one('SELECT 1 FROM notebooks WHERE id = ?', parcel.id)) throw invalid('id is in use.')
      const { waiting } = this.one<{ waiting: number }>('SELECT count(*) AS waiting FROM inbox WHERE done IS NULL')!
      if (waiting >= MOST_WAITING) throw new HttpError(409, 'too_many_waiting', 'Too many PDFs are waiting. Open the app on the iPad so that it can take them.')
      this.checkBlobs(new Map([[parcel.sha256, parcel.size]]))
      this.run('INSERT INTO inbox (id, sha256, size, name, course, made) VALUES (?, ?, ?, ?, ?, ?)',
        parcel.id, parcel.sha256, parcel.size, parcel.name, parcel.courseID, this.now())
    })
    this.wake()
  }

  /** Hands an iPad what waits, and keeps it from the others for a while. The same iPad is handed it again until it says it is done. */
  take(device: string): Parcel[] {
    return this.write(() => {
      const now = this.now(), free = 'done IS NULL AND (holder IS NULL OR holder = ?1 OR held < ?2)'
      const parcels = this.all<Parcel>(`SELECT id, name, course AS courseID, sha256, size FROM inbox WHERE ${free} ORDER BY made, id`, device, now)
      if (parcels.length > 0) this.run(`UPDATE inbox SET holder = ?1, held = ?3 WHERE ${free}`, device, now, now + HOLD)
      return parcels
    })
  }

  /** The iPad is still at work on what it was handed, so the others go on waiting. */
  hold(device: string) {
    this.run('UPDATE inbox SET held = ? WHERE holder = ? AND done IS NULL', this.now() + HOLD, device)
  }

  /** The iPad has it, or can't bring it in and says why. */
  finish(id: string, problem: string | null, device: string) {
    this.write(() => {
      const { changes } = this.run('UPDATE inbox SET done = ?, problem = ? WHERE id = ? AND done IS NULL', this.now(), problem, id)
      if (changes === 0 && !this.one('SELECT 1 FROM inbox WHERE id = ?', id)) throw notFound('This PDF was taken back.')
      // No notebook will name it, so it doesn't wait out the day that a file in no list is kept.
      if (problem !== null) this.run('UPDATE blobs SET touched = 0 WHERE sha256 = (SELECT sha256 FROM inbox WHERE id = ?)', id)
      this.hold(device)
    })
    this.wake()
  }

  /** Takes a PDF back that no iPad has yet, or strikes one that is done from the list. */
  unpost(id: string) {
    this.write(() => {
      const row = this.one<{ sha256: string }>('SELECT sha256 FROM inbox WHERE id = ?', id)
      if (!row) return
      this.run('DELETE FROM inbox WHERE id = ?', id)
      // Not wanted here, so it doesn't wait out the day that a file in no list is kept.
      this.run('UPDATE blobs SET touched = 0 WHERE sha256 = ?', row.sha256)
    })
    this.wake()
  }

  /** What desktops sent lately, the newest first. */
  sent(): Sent[] {
    const date = (time: number) => new Date(time).toISOString()
    return this.all<{ id: string; name: string; course: string | null; size: number; made: number; done: number | null; problem: string | null }>(
      'SELECT id, name, course, size, made, done, problem FROM inbox ORDER BY made DESC, id LIMIT 200')
      .map(row => ({ id: row.id, name: row.name, courseID: row.course, size: row.size, sentAt: date(row.made), doneAt: row.done === null ? null : date(row.done), problem: row.problem }))
  }

  // MARK: Sync Now

  get sync(): Sync {
    const { n, id, state, problem } = this.wish
    return { n, id, state, problem }
  }

  /**
   * A desktop wants what is on the iPad now. One that nobody took up yet will do for it too, and one that is being done won't, as
   * something may have been written since. Any wish with an `n` from this one's on covers it.
   */
  askSync(): { n: number; isBusy: boolean; isOld: boolean } {
    const now = this.now()
    if (this.wish.state !== 'asked' || now - this.wish.askedAt > WISH) {
      this.wish = { n: this.wish.n + 1, id: randomUUID(), state: 'asked', problem: null, askedAt: now, device: null }
      this.wake()
    }
    const seen = this.syncing === null ? undefined : this.one<{ seen: number }>('SELECT seen FROM devices WHERE id = ? AND revoked IS NULL', this.syncing)?.seen
    return { n: this.wish.n, isBusy: seen !== undefined && now - seen < 60_000, isOld: now - this.olderAt < 60_000 }
  }

  /** An iPad waits whose app is from before it could be asked. */
  meetOlder() {
    this.olderAt = this.now()
  }

  /** Hands the wish to the first iPad that asks. That one is handed it again until it says it is done, in case the answer was lost. */
  hearSync(device: string): string | null {
    this.olderAt = -Infinity
    // One that asks isn't at work any longer.
    if (this.syncing === device) this.syncing = null
    const { state, askedAt, id } = this.wish
    if (this.now() - askedAt > WISH || !(state === 'asked' || (state === 'heard' && this.wish.device === device))) return null
    this.syncing = device
    if (state === 'asked') {
      this.wish = { ...this.wish, n: this.wish.n + 1, state: 'heard', device }
      this.wake()
    }
    return id
  }

  /** One that was asked for again meanwhile isn't done yet. */
  finishSync(id: string, problem: string | null, device: string) {
    if (this.syncing === device) this.syncing = null
    if (this.wish.id !== id || this.wish.state !== 'heard' || this.wish.device !== device) return
    this.wish = { ...this.wish, n: this.wish.n + 1, state: 'done', problem }
    this.wake()
  }

  // MARK: Views, backups and the library

  private latest(kind: DocKind, id: string) {
    return this.one<{ rev: number; device: string; json: string; ended: number | null }>(
      'SELECT rev, device, json, ended FROM docs WHERE id = ? AND kind = ? ORDER BY rev DESC LIMIT 1', id, kind)
  }

  private conflict(rev: number, device: string): HttpError {
    const name = this.one<{ name: string }>('SELECT name FROM devices WHERE id = ?', device)?.name ?? ''
    return new HttpError(412, 'conflict', 'Something newer is stored.', { rev, device: { id: device, name } })
  }

  /** Stores a new revision once every file it names is here and nobody else got in between. */
  commit(kind: DocKind, id: string, checked: Checked, expected: Expected, device: Device): number {
    const json = JSON.stringify(checked.doc)
    this.makeRoom(Buffer.byteLength(json))
    const erases = kind === 'library' && this.one("SELECT 1 FROM meta WHERE key = 'purged'") !== undefined
    const rev = this.write(() => {
      const last = this.latest(kind, id)
      const current = last && last.ended === null ? last : undefined
      if (current?.json === json) {
        // Stored already: the answer was lost on the way, or another iPad has the same. A new revision would only look like a change.
        this.checkBlobs(checked.blobs)
        return current.rev
      }
      if (current) {
        if (expected.none || expected.rev !== current.rev) throw this.conflict(current.rev, current.device)
      } else if (!expected.none && expected.rev !== 0 && expected.rev !== last?.rev) {
        // Someone deleted it, or it was purged. An edit of the last revision there was still brings it back.
        const gone = this.one<{ rev: number }>('SELECT rev FROM notebooks WHERE id = ?', id)
        if (expected.rev !== gone?.rev) throw this.conflict(gone?.rev ?? 0, last?.device ?? '')
      }
      this.checkBlobs(checked.blobs)
      return this.store(kind, id, json, checked, device.id)
    })
    if (erases) this.sweepErased()
    this.wake()
    return rev
  }

  private checkBlobs(blobs: Map<string, number>) {
    const find = this.db.prepare('SELECT size FROM blobs WHERE sha256 = ?')
    const missing: { sha256: string; offset: number }[] = []
    for (const [sha256, size] of blobs) {
      const row = find.get(sha256) as { size: number } | undefined
      if (!row) missing.push({ sha256, offset: this.offset({ sha256, size }) })
      else if (row.size !== size) throw invalid('A file is not the size this list says.')
    }
    if (missing.length > 0) throw new HttpError(409, 'missing_blobs', 'Send these files first.', { missing })
  }

  private store(kind: DocKind, id: string, json: string, checked: Checked, device: string): number {
    const rev = this.nextRev(), now = this.now()
    this.run('UPDATE docs SET ended = ? WHERE id = ? AND kind = ? AND ended IS NULL', now, id, kind)
    // The library as it was before a purge can name what was purged, so it isn't kept.
    if (kind === 'library' && this.run("DELETE FROM meta WHERE key = 'purged'").changes > 0) this.erase(LIBRARY, true)
    this.run('INSERT INTO docs VALUES (?, ?, ?, ?, ?, ?, NULL)', rev, kind, id, json, device, now)
    const refer = this.db.prepare('INSERT INTO refs VALUES (?, ?)')
    for (const hash of checked.blobs.keys()) refer.run(rev, hash)
    if (kind !== 'library') {
      this.run(`INSERT INTO notebooks (id, rev, ${kind}) VALUES (?1, ?2, ?2) ON CONFLICT (id) DO UPDATE SET rev = ?2, ${kind} = ?2, deleted = NULL`, id, rev)
      // The notebook of a PDF is here, even if the iPad never got to say so.
      this.run('UPDATE inbox SET done = ? WHERE id = ? AND done IS NULL', now, id)
    }
    if (kind !== 'backup') this.index(id, checked.entries)
    this.run('UPDATE devices SET sent = ?, seen = ? WHERE id = ?', now, now, device)
    return rev
  }

  /** Changes only the entries that differ: most commits come from one page. */
  private index(owner: string, entries: Entry[]) {
    const key = (entry: Entry) => JSON.stringify([entry.kind, entry.item, entry.notebook, entry.number, entry.text])
    const wanted = new Map(entries.map(entry => [key(entry), entry]))
    const remove = this.db.prepare('DELETE FROM entries WHERE n = ?')
    for (const row of this.all<Entry & { n: number }>('SELECT n, kind, item, notebook, number, text FROM entries WHERE owner = ?', owner)) {
      if (!wanted.delete(key(row))) remove.run(row.n)
    }
    const add = this.db.prepare('INSERT INTO entries (owner, kind, item, notebook, number, text) VALUES (?, ?, ?, ?, ?, ?)')
    for (const entry of wanted.values()) add.run(owner, entry.kind, entry.item, entry.notebook, entry.number, entry.text)
  }

  read(kind: DocKind, id: string = LIBRARY): { rev: number; json: string } {
    const last = this.latest(kind, id)
    if (!last || last.ended !== null) throw notFound(kind === 'library' ? 'No library has been sent yet.' : 'This notebook is not on the server.')
    return { rev: last.rev, json: last.json }
  }

  /** Forgets every revision, or only those that ended, and lets go of their files at once instead of in a day. */
  private erase(id: string, onlyEnded: boolean) {
    const which = `docs.id = ?${onlyEnded ? ' AND docs.ended IS NOT NULL' : ''}`
    const docs = this.all<{ rev: number }>(`SELECT rev FROM docs WHERE ${which}`, id)
    const hashes = this.all<{ sha256: string }>(`SELECT DISTINCT sha256 FROM refs JOIN docs USING (rev) WHERE ${which}`, id)
    docs.forEach(doc => this.forget(doc.rev))
    const age = this.db.prepare('UPDATE blobs SET touched = 0 WHERE sha256 = ?')
    hashes.forEach(({ sha256 }) => age.run(sha256))
  }

  /** Takes everything loose along: a page or half a file sent just before a lock is in no list yet. What another iPad was about to name, it sends again. */
  private sweepErased() {
    // Whatever its date: the clock may have been set back since.
    this.collect(Number.MAX_SAFE_INTEGER)
    for (const name of readdirSync(join(this.config.data, 'partial'))) if (!this.uploads.has(name)) rmSync(this.partial(name), { force: true })
    // The log still holds what was erased.
    this.db.exec('PRAGMA wal_checkpoint(TRUNCATE)')
  }

  /** Deletes a notebook. It can be brought back for 30 days, unless it is purged: then nothing of it stays. */
  remove(id: string, expected: Expected | null, purge: boolean, device: Device): number {
    const rev = this.write(() => {
      const row = this.one<{ rev: number; view: number; backup: number; deleted: number | null }>('SELECT * FROM notebooks WHERE id = ?', id)
      if (row && row.deleted === null && expected && (expected.none || expected.rev === 0 || ![row.rev, row.view, row.backup].includes(expected.rev))) {
        throw this.conflict(row.rev, this.one<{ device: string }>('SELECT device FROM docs WHERE rev = ?', row.rev)?.device ?? '')
      }
      const isEmpty = this.history(id).length === 0
      if (purge) {
        this.erase(id, false)
        // One that came from a desktop has its name there still.
        this.run('DELETE FROM inbox WHERE id = ? AND done IS NOT NULL', id)
        // Its wrong questions and homework are in the library's old revisions, and in the one there is until the next is sent.
        // The library goes before the notebooks, so that is so even of one that never came.
        this.erase(LIBRARY, true)
        this.run("INSERT OR REPLACE INTO meta VALUES ('purged', '1')")
      }
      // Not a throw, which would bring back what was just erased.
      if (!row) return null
      // Deleted already, and the answer was lost on the way. One that is now purged as well is news.
      if (row.deleted !== null && (!purge || isEmpty)) return row.rev
      const rev = this.nextRev(), now = this.now()
      this.run('UPDATE notebooks SET rev = ?, view = 0, backup = 0, deleted = coalesce(deleted, ?) WHERE id = ?', rev, now, id)
      this.index(id, [])
      this.run('UPDATE docs SET ended = ? WHERE id = ? AND ended IS NULL', now, id)
      this.run('UPDATE devices SET sent = ?, seen = ? WHERE id = ?', now, now, device.id)
      return rev
    })
    if (purge) this.sweepErased()
    if (rev === null) throw notFound('This notebook is not on the server.')
    this.wake()
    return rev
  }

  changes(since: number) {
    const rev = this.rev
    // A number from the future comes from before the server was put back from a copy. Everything is news then.
    const from = since > rev ? 0 : since
    const rows = this.all<{ id: string; view: number; backup: number; deleted: number | null }>(
      'SELECT id, view, backup, deleted FROM notebooks WHERE rev > ? ORDER BY rev', from)
    const notebooks: Change[] = rows.map(row => ({ id: row.id, viewRev: row.view, backupRev: row.backup, deleted: row.deleted !== null }))
    const library = this.latest('library', LIBRARY)
    return { rev, notebooks, libraryRev: library?.rev ?? 0 }
  }

  /** Waits until something changes, or for `limit` milliseconds. */
  change(limit: number, signal: AbortSignal): Promise<void> {
    return new Promise(resolve => {
      const end = () => {
        clearTimeout(timer)
        this.waiting.delete(end)
        signal.removeEventListener('abort', end)
        resolve()
      }
      const timer = setTimeout(end, limit)
      this.waiting.add(end)
      signal.addEventListener('abort', end)
    })
  }

  wake() {
    for (const end of Array.from(this.waiting)) end()
  }

  // MARK: Search

  search(query: string, most = 40): Found[] {
    const terms = (query.normalize('NFC').match(/[\p{L}\p{N}\p{M}]+/gu) ?? []).slice(0, 12)
    if (terms.length === 0) return []
    const match = terms.map(term => `"${term}"*`).join(' ')
    const find = this.db.prepare(
      `SELECT kind, item AS id, notebook AS notebookID, number, snippet(words, 0, char(1), char(2), '…', 18) AS snippet
       FROM words JOIN entries ON entries.n = words.rowid WHERE words MATCH ? AND kind = ? ORDER BY rank LIMIT ?`)
    const kinds: EntryKind[] = ['notebook', 'page', 'recording', 'mistake', 'homework']
    return kinds.flatMap(kind => find.all(match, kind, most) as (Omit<Found, 'snippet'> & { snippet: string })[])
      .map(row => ({ ...row, snippet: segments(row.snippet) }))
  }

  // MARK: Tidying

  private forget(rev: number) {
    this.run('DELETE FROM refs WHERE rev = ?', rev)
    this.run('DELETE FROM docs WHERE rev = ?', rev)
  }

  /** Erases the files nothing refers to that were last asked about before `before`. */
  private collect(before: number): number {
    const loose = this.all<{ sha256: string }>(
      `SELECT sha256 FROM blobs WHERE touched < ? AND NOT EXISTS (SELECT 1 FROM refs WHERE refs.sha256 = blobs.sha256) AND ${LOOSE}`, before)
    this.write(() => {
      const remove = this.db.prepare('DELETE FROM blobs WHERE sha256 = ?')
      loose.forEach(({ sha256 }) => remove.run(sha256))
    })
    loose.forEach(({ sha256 }) => rmSync(this.path(sha256), { force: true }))
    return loose.length
  }

  /** Done at the start and every hour: lets go of what is past its time, and of files a crash left behind. */
  clean(): { revisions: number; files: number } {
    const now = this.now()
    const old = this.all<{ rev: number }>('SELECT rev FROM docs WHERE ended < ?', now - KEEP)
    this.write(() => {
      old.forEach(({ rev }) => this.forget(rev))
      this.run('DELETE FROM codes WHERE expires <= ?', now)
      this.run('DELETE FROM devices WHERE revoked < ?', now - KEEP)
      this.run('DELETE FROM inbox WHERE done < ?', now - TELL)
    })
    let files = this.collect(now - GRACE)
    const stale = (path: string) => (statSync(path, { throwIfNoEntry: false })?.mtimeMs ?? now) < now - 2 * DAY
    for (const name of readdirSync(join(this.config.data, 'partial'))) {
      if (!this.uploads.has(name) && stale(this.partial(name))) rmSync(this.partial(name), { force: true }), files++
    }
    for (const folder of readdirSync(join(this.config.data, 'blobs'))) {
      for (const name of readdirSync(join(this.config.data, 'blobs', folder))) {
        if (!this.hasBlob(name) && stale(this.path(name))) rmSync(this.path(name), { force: true }), files++
      }
    }
    this.db.exec('PRAGMA optimize; PRAGMA wal_checkpoint(TRUNCATE)')
    return { revisions: old.length, files }
  }

  // MARK: For the admin command

  history(id: string) {
    return this.all<{ rev: number; kind: DocKind; made: number; ended: number | null; bytes: number }>(
      'SELECT rev, kind, made, ended, length(json) AS bytes FROM docs WHERE id = ? ORDER BY rev DESC', id)
  }

  titles(): { id: string; title: string; rev: number; deleted: number | null }[] {
    return this.all(`SELECT id, rev, deleted, coalesce((SELECT json ->> '$.title' FROM docs
      WHERE docs.id = notebooks.id AND kind = 'view' ORDER BY docs.rev DESC LIMIT 1), '') AS title FROM notebooks ORDER BY title`)
  }

  /** Makes old revisions current again, as new ones: one of them, or the last view and backup of a deleted notebook. */
  restore(id: string, revs: number[], check: (kind: DocKind, value: unknown, id: string) => Checked): number[] {
    return this.write(() => revs.map(rev => {
      const row = this.one<{ kind: DocKind; json: string; device: string }>('SELECT kind, json, device FROM docs WHERE rev = ? AND id = ?', rev, id)
      if (!row) throw notFound('There is no such revision.')
      return this.store(row.kind, id, row.json, check(row.kind, JSON.parse(row.json), id), row.device)
    }))
  }

  /** The files that are gone from the disk or no longer match their hash. */
  async damaged(): Promise<string[]> {
    const bad: string[] = []
    for (const { sha256: name } of this.all<{ sha256: string }>('SELECT sha256 FROM blobs')) {
      const hash = createHash('sha256')
      if (existsSync(this.path(name))) for await (const piece of createReadStream(this.path(name))) hash.update(piece)
      if (hash.digest('hex') !== name) bad.push(name)
    }
    return bad
  }

  /** Forgets that files are here. An iPad sends nothing it knows was sent, so the server takes a new ID to be offered everything again. */
  drop(hashes: string[]) {
    this.write(() => {
      hashes.forEach(hash => {
        this.run('DELETE FROM blobs WHERE sha256 = ?', hash)
        // Only the desktop has it, and it has to send it again.
        this.run("UPDATE inbox SET done = ?, problem = 'lost' WHERE sha256 = ? AND done IS NULL", this.now(), hash)
      })
      this.renew()
    })
    hashes.forEach(hash => rmSync(this.path(hash), { force: true }))
  }
}

/** Makes a rename last through a power cut. Some systems can't do that to a folder, Windows among them. */
async function syncFolder(path: string) {
  try {
    const folder = await open(path, 'r')
    try {
      await folder.sync()
    } finally {
      await folder.close()
    }
  } catch (error) {
    if (!['EPERM', 'EACCES', 'EISDIR', 'EINVAL', 'ENOTSUP', 'EBADF'].includes((error as NodeJS.ErrnoException).code ?? '')) throw error
  }
}

/** A snippet with its matches between the characters 1 and 2, as pieces that can be shown without reading any markup. */
export function segments(marked: string): Segment[] {
  return marked.split(/(\u0001[^\u0002]*\u0002)/).filter(part => part !== '')
    .map(part => part.startsWith('\u0001') ? { text: part.slice(1, -1), hit: true } : { text: part, hit: false })
}
