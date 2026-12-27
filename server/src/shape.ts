// Checks what an iPad sends before any of it is stored, and picks out the files it names and the words to search.
// Fields this doesn't know are kept as they are, so that a newer app can add some.
import { invalid } from './errors.ts'

export type Blob = { sha256: string; size: number }
export type EntryKind = 'notebook' | 'page' | 'recording' | 'mistake' | 'homework'
export type Entry = { kind: EntryKind; item: string; notebook: string | null; number: number | null; text: string }
export type Checked = { doc: Record<string, unknown>; blobs: Map<string, number>; entries: Entry[] }

type Fields = Record<string, unknown>

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
const HASH = /^[0-9a-f]{64}$/
const DAY = /^\d{4}-\d{2}-\d{2}$/
const DATE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})$/
const IMAGES = new Set(['image/png', 'image/jpeg', 'image/heic', 'image/webp'])
const MOST = 50_000

/** A UUID in lowercase, or null. */
export function uuid(value: unknown): string | null {
  if (typeof value !== 'string') return null
  const id = value.toLowerCase()
  return UUID.test(id) ? id : null
}

export const isHash = (value: unknown): value is string => typeof value === 'string' && HASH.test(value)
export const isSize = (value: unknown): value is number => Number.isSafeInteger(value) && (value as number) >= 0

/** Text without the control characters that mark a search match, or that no line of notes has. */
export const plain = (text: string) => text.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, ' ')

function object(value: unknown, at: string): Fields {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) throw invalid(`${at} has to be an object.`)
  return value as Fields
}

function list(fields: Fields, key: string, at: string): Fields[] {
  const value = fields[key]
  if (value === undefined || value === null) return []
  if (!Array.isArray(value) || value.length > MOST) throw invalid(`${at}${key} has to be a list.`)
  return value.map((item, index) => object(item, `${at}${key}[${index}]`))
}

const missing = (value: unknown) => value === undefined || value === null

function text(fields: Fields, key: string, at: string, needed = false): string {
  const value = fields[key]
  if (missing(value) && !needed) return ''
  if (typeof value !== 'string') throw invalid(`${at}${key} has to be text.`)
  return value
}

function words(fields: Fields, key: string, at: string): string[] {
  const value = fields[key]
  if (missing(value)) return []
  if (!Array.isArray(value) || value.some(item => typeof item !== 'string')) throw invalid(`${at}${key} has to be a list of words.`)
  return value
}

/** Leaves the ID in lowercase in the object, so that everything read back compares alike. */
function id(fields: Fields, key: string, at: string, needed = false): string | null {
  if (missing(fields[key]) && !needed) return null
  const value = uuid(fields[key])
  if (!value) throw invalid(`${at}${key} has to be a UUID.`)
  fields[key] = value
  return value
}

function numeric(fields: Fields, key: string, at: string, least = 0): number | null {
  const value = fields[key]
  if (missing(value)) return null
  if (typeof value !== 'number' || !Number.isFinite(value) || value < least) throw invalid(`${at}${key} has to be a number.`)
  return value
}

function pattern(fields: Fields, key: string, at: string, shape: RegExp, what: string) {
  const value = fields[key]
  if (missing(value)) return
  if (typeof value !== 'string' || !shape.test(value) || Number.isNaN(Date.parse(value))) throw invalid(`${at}${key} has to be ${what}.`)
}

const date = (fields: Fields, key: string, at: string) => pattern(fields, key, at, DATE, 'an ISO 8601 date')
const day = (fields: Fields, key: string, at: string) => pattern(fields, key, at, DAY, 'a day such as 2027-01-08')

function note(blobs: Map<string, number>, blob: Fields, at: string) {
  if (!isHash(blob.sha256)) throw invalid(`${at}.sha256 has to be 64 lowercase hex digits.`)
  if (!isSize(blob.size)) throw invalid(`${at}.size has to be a whole number.`)
  const other = blobs.get(blob.sha256)
  if (other !== undefined && other !== blob.size) throw invalid(`${at}.size differs from another file with the same hash.`)
  blobs.set(blob.sha256, blob.size)
}

function image(fields: Fields, key: string, at: string, blobs: Map<string, number>) {
  if (missing(fields[key])) return
  const blob = object(fields[key], at + key)
  note(blobs, blob, at + key)
  if (!IMAGES.has(blob.type as string)) throw invalid(`${at}${key}.type has to be a picture's.`)
}

/** Paths are never opened here, but an iPad restoring the notebook will write them. */
export function isSafePath(path: string): boolean {
  return path.length > 0 && path.length <= 500 && !/[\u0000-\u001f\u007f\\]/.test(path)
    && path.split('/').every(part => part !== '' && part !== '.' && part !== '..')
}

function files(fields: Fields, at: string, blobs: Map<string, number>, needed: boolean) {
  if (missing(fields.files) && !needed) return
  const all = Object.entries(object(fields.files, `${at}files`))
  if (all.length > MOST) throw invalid(`${at}files has too many files.`)
  all.forEach(([path, blob], index) => {
    if (!isSafePath(path)) throw invalid(`${at}files has a path that isn't allowed (number ${index + 1}).`)
    note(blobs, object(blob, `${at}files[${index}]`), `${at}files[${index}]`)
  })
}

const join = (...parts: string[]) => plain(parts.filter(part => part.trim()).join('\n'))

export function checkView(value: unknown, notebook: string): Checked {
  const doc = object(value, 'The view')
  const blobs = new Map<string, number>()
  const entries: Entry[] = []
  const title = text(doc, 'title', '', true)
  for (const key of ['createdAt', 'modifiedAt', 'deletedAt']) date(doc, key, '')
  id(doc, 'courseID', '')
  entries.push({ kind: 'notebook', item: notebook, notebook, number: null, text: join(title, words(doc, 'tags', '').join(' ')) })
  list(doc, 'pages', '').forEach((page, index) => {
    const at = `pages[${index}].`
    const item = id(page, 'id', at, true)!
    const number = numeric(page, 'number', at) ?? index + 1
    numeric(page, 'width', at, 1)
    numeric(page, 'height', at, 1)
    image(page, 'image', at, blobs)
    const found = join(text(page, 'bookmark', at), words(page, 'tags', at).join(' '), text(page, 'text', at))
    if (found) entries.push({ kind: 'page', item, notebook, number, text: found })
  })
  list(doc, 'recordings', '').forEach((recording, index) => {
    const at = `recordings[${index}].`
    const item = id(recording, 'id', at, true)!
    numeric(recording, 'duration', at)
    const found = join(text(recording, 'title', at), text(recording, 'text', at))
    if (found) entries.push({ kind: 'recording', item, notebook, number: null, text: found })
  })
  list(doc, 'cards', '').forEach((card, index) => {
    const at = `cards[${index}].`
    id(card, 'id', at, true)
    id(card, 'pageID', at)
    day(card, 'due', at)
    for (const side of ['front', 'back']) {
      if (missing(card[side])) continue
      const face = object(card[side], at + side)
      text(face, 'text', `${at}${side}.`)
      image(face, 'image', `${at}${side}.`, blobs)
    }
  })
  // What is in Recently Deleted isn't found by a search.
  return { doc, blobs, entries: missing(doc.deletedAt) ? entries : [] }
}

export function checkBackup(value: unknown): Checked {
  const doc = object(value, 'The backup')
  if (!isSize(doc.schemaVersion)) throw invalid('schemaVersion has to be a whole number.')
  date(doc, 'modifiedAt', '')
  const blobs = new Map<string, number>()
  files(doc, '', blobs, true)
  return { doc, blobs, entries: [] }
}

export function checkLibrary(value: unknown): Checked {
  const doc = object(value, 'The library')
  const blobs = new Map<string, number>()
  const entries: Entry[] = []
  list(doc, 'courses', '').forEach((course, index) => {
    const at = `courses[${index}].`
    id(course, 'id', at, true)
    id(course, 'parentID', at)
    text(course, 'name', at, true)
    text(course, 'color', at)
    numeric(course, 'order', at, -Infinity)
  })
  list(doc, 'homework', '').forEach((homework, index) => {
    const at = `homework[${index}].`
    const item = id(homework, 'id', at, true)!
    id(homework, 'courseID', at)
    const notebook = id(homework, 'notebookID', at)
    id(homework, 'pageID', at)
    day(homework, 'due', at)
    date(homework, 'doneAt', at)
    entries.push({ kind: 'homework', item, notebook, number: null, text: join(text(homework, 'title', at, true)) })
  })
  list(doc, 'mistakes', '').forEach((mistake, index) => {
    const at = `mistakes[${index}].`
    const item = id(mistake, 'id', at, true)!
    id(mistake, 'courseID', at)
    const notebook = id(mistake, 'notebookID', at)
    id(mistake, 'pageID', at)
    date(mistake, 'createdAt', at)
    day(mistake, 'due', at)
    image(mistake, 'image', at, blobs)
    const found = join(text(mistake, 'latex', at), text(mistake, 'answer', at), text(mistake, 'reason', at))
    if (found) entries.push({ kind: 'mistake', item, notebook, number: null, text: found })
  })
  files(doc, '', blobs, false)
  return { doc, blobs, entries }
}

/** The list in POST /v1/blobs/missing. */
export function checkWanted(value: unknown): Blob[] {
  const blobs = new Map<string, number>()
  list(object(value, 'The request'), 'blobs', '').forEach((blob, index) => note(blobs, blob, `blobs[${index}]`))
  return Array.from(blobs, ([sha256, size]) => ({ sha256, size }))
}
