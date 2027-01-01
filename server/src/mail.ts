// PDFs that came by email. The reader (../mail) leaves each in a folder with a note, and this puts it in line for an iPad.
// The reader sees none of the notes, and nothing here sees the mailbox.
import { createHash } from 'node:crypto'
import { constants } from 'node:fs'
import { open, readdir, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { CHUNK } from './config.ts'
import { HttpError, invalid } from './errors.ts'
import { isHash, isSize, plain, type Blob } from './shape.ts'
import type { Store } from './store.ts'

type Course = { id: string; parentID?: string | null; name: string }

const NOTE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.json$/
const LARGEST = 40_000_000
/** A desktop may be sending the same file, or the server stopped in the middle of it. Then it is picked up from where it is. */
const AGAIN = new Set(['offset', 'hash', 'missing_blobs'])

// MARK: Which course

/** The words of a name, without capitals, accents and signs. */
const words = (text: string) => text.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase().match(/[\p{L}\p{N}]+/gu) ?? []

/** The only one, or the only course when the rest are units inside one. Null when it could be any of several. */
function only(found: Course[], isTop: (course: Course) => boolean): Course | null {
  const top = found.filter(isTop)
  return found.length === 1 ? found[0] : top.length === 1 ? top[0] : null
}

/**
 * The course an email is for. Its tag may be the start of a name, as chem is of Chemistry, or of a word in it. Failing that, the
 * subject names it. Nothing is guessed: with two that fit equally well, the PDF comes in without a course.
 */
export function findCourse(courses: Course[], tag: string, subject: string): string | null {
  const byID = new Map(courses.map(course => [course.id, course])), isTop = (course: Course) => !course.parentID || !byID.has(course.parentID)
  const named = courses.map(course => ({ course, words: words(course.name) })).filter(entry => entry.words.length > 0)
  const pick = (fits: (name: string[], course: Course) => boolean) => named.filter(entry => fits(entry.words, entry.course)).map(entry => entry.course)
  /** With the course a unit is in, so that chem-unit1 is found when every course has a Unit 1. */
  const whole = (name: string[], { parentID }: Course) => [...words(byID.get(parentID ?? '')?.name ?? ''), ...name].join('')

  for (const text of [tag, subject]) {
    const wanted = words(text).join('')
    if (!wanted) continue
    const tries: ((name: string[], course: Course) => boolean)[] = [name => name.join('') === wanted, (name, course) => whole(name, course) === wanted]
    if (wanted.length > 1) tries.push(name => name.join('').startsWith(wanted), name => name.some(word => word.startsWith(wanted)))
    for (const fits of tries) {
      const found = pick(fits)
      if (found.length > 0) {
        const course = only(found, isTop)
        if (course) return course.id
        break
      }
    }
  }
  return findNamed(named, byID, words(subject))
}

/** Names in scripts that don't put spaces between words. */
const UNSPACED = /^[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}ー]{2,}$/u
const holds = (text: string[], name: string[]) => UNSPACED.test(name.join('')) ? text.join('').includes(name.join('')) : ` ${text.join(' ')} `.includes(` ${name.join(' ')} `)

/** The course a longer subject names, as "Chemistry worksheet 4" does, or the unit when it names one in that course too. */
function findNamed(named: { course: Course; words: string[] }[], byID: Map<string, Course>, subject: string[]): string | null {
  const said = named.filter(entry => holds(subject, entry.words))
  // Organic Chemistry isn't Chemistry.
  const found = said.filter(entry => !said.some(other => other.words.join(' ') !== entry.words.join(' ') && holds(other.words, entry.words))).map(entry => entry.course)
  const above = (course: Course) => {
    const line: string[] = []
    for (let at = byID.get(course.parentID ?? ''); at && at !== course && !line.includes(at.id); at = byID.get(at.parentID ?? '')) line.push(at.id)
    return line
  }
  const top = found.filter(course => above(course).length === 0)
  if (top.length > 1) return null
  const units = found.filter(course => above(course).length > 0 && (top.length === 0 || above(course).includes(top[0].id)))
  // A unit inside another that is named as well is the one that is meant.
  const inmost = units.filter(course => !units.some(other => above(other).includes(course.id)))
  return inmost.length === 1 ? inmost[0].id : top[0]?.id ?? null
}

function courses(store: Store): Course[] {
  try {
    return (JSON.parse(store.read('library').json) as { courses?: Course[] }).courses ?? []
  } catch {
    // None was sent yet.
    return []
  }
}

// MARK: Taking them in

/** A file of the folder and no link out of it. */
async function read(path: string, most: number): Promise<Buffer> {
  const file = await open(path, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0) | (constants.O_NONBLOCK ?? 0))
  try {
    const about = await file.stat()
    if (!about.isFile() || about.size > most) throw invalid('This is not what the mailbox reader leaves.')
    return await file.readFile()
  } finally {
    await file.close()
  }
}

async function takeIn(store: Store, folder: string, id: string) {
  const note = JSON.parse((await read(join(folder, `${id}.json`), 8192)).toString()) as Record<string, unknown> | null
  const { sha256, size } = note ?? {}
  if (!isHash(sha256) || !isSize(size) || size === 0 || size > LARGEST) throw invalid('The note names no file.')
  const text = (key: string) => typeof note?.[key] === 'string' ? plain(note[key] as string).replace(/\s+/g, ' ').trim() : ''
  const paper = await read(join(folder, `${id}.pdf`), LARGEST)
  if (paper.length !== size || createHash('sha256').update(paper).digest('hex') !== sha256 || !paper.subarray(0, 1024).includes('%PDF-')) throw invalid('This is not a PDF.')
  const parcel = { id, sha256, size, name: text('name').slice(0, 80) || 'PDF', courseID: findCourse(courses(store), text('tag'), text('subject')) }
  for (let tries = 1; ; tries++) {
    try {
      await keep(store, { sha256, size }, paper)
      return store.post(parcel)
    } catch (error) {
      if (tries === 3 || !(error instanceof HttpError) || !AGAIN.has(error.code)) throw error
    }
  }
}

async function keep(store: Store, blob: Blob, paper: Buffer) {
  const [missing] = store.missing([blob])
  if (!missing) return
  let { offset } = missing, isDone = false
  // Once at least: all of it can be there without having been checked.
  while (!isDone) ({ offset, done: isDone } = await store.receive(blob, offset, piece(paper.subarray(offset, offset + CHUNK)), () => {}, false))
}

async function* piece(bytes: Buffer) {
  yield bytes
}

/** Puts what is in the folder in line. Returns how many that was, and why others wait, if any do. */
export async function takeMail(store: Store, folder: string, log: (line: string) => void = () => {}): Promise<{ taken: number; waits: string }> {
  let taken = 0, waits = ''
  for (const name of (await readdir(folder)).filter(name => NOTE.test(name)).sort()) {
    const id = name.slice(0, -'.json'.length)
    try {
      await takeIn(store, folder, id)
      taken++
    } catch (error) {
      const code = error instanceof SyntaxError ? 'invalid' : (error as { code?: string }).code ?? 'unknown'
      // A later try may cure these: the iPad takes some, or room is made. A smaller one may still fit.
      if (code === 'too_many_waiting') return { taken, waits: code }
      if (code === 'full') {
        waits = code
        continue
      }
      if (!(error instanceof HttpError || error instanceof SyntaxError || code === 'ENOENT')) throw error
      log(`threw away one from email: ${code}`)
    }
    // The note first: without it the PDF is nothing.
    await rm(join(folder, name), { force: true })
    await rm(join(folder, `${id}.pdf`), { force: true })
  }
  return { taken, waits }
}

/** Looks in the folder every few seconds until it is stopped. */
export function watchMail(store: Store, folder: string, log: (line: string) => void, every = 5000): () => Promise<void> {
  if (!folder) return async () => {}
  let isStopped = false, problem = '', timer: NodeJS.Timeout | undefined
  const look = async () => {
    let now: string
    try {
      const { taken, waits } = await takeMail(store, folder, log)
      if (taken > 0) log(`took in ${taken} by email`)
      now = waits
    } catch (error) {
      now = (error as { code?: string }).code ?? 'unknown'
    }
    if (now && now !== problem) log(`email waits: ${now}`)
    problem = now
    if (!isStopped) timer = setTimeout(() => { running = look() }, every).unref()
  }
  let running = look()
  return async () => {
    isStopped = true
    clearTimeout(timer)
    await running
  }
}
