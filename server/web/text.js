// What the viewer works out from the notes without touching the page, so that it can be tested by itself.

/** Splits text into words and the formulas in it, by the rules of the app's text boxes (MathRun in PageMath.swift). */
export function mathRuns(text) {
  const parts = []
  let words = '', at = 0
  const closing = (mark, from, inLine) => {
    for (let i = from; i < text.length; i++) {
      if (inLine && text[i] === '\n') return -1
      if (text[i] === '\\' && mark[0] !== '\\') { i++; continue }
      if (text.startsWith(mark, i)) return i
    }
    return -1
  }
  const add = (source, display, next) => {
    if (words) parts.push({ text: words })
    words = ''
    parts.push({ math: source, display })
    at = next
  }
  while (at < text.length) {
    const two = text.slice(at, at + 2)
    if (two === '\\$') { words += '$'; at += 2; continue }
    if (two === '\\(' || two === '\\[' || two === '$$') {
      const end = closing(two === '\\(' ? '\\)' : two === '\\[' ? '\\]' : '$$', at + 2, two === '\\(')
      const source = end < 0 ? '' : text.slice(at + 2, end)
      if (source.trim()) { add(source, two !== '\\(', end + 2); continue }
      words += two
      at += 2
      continue
    }
    if (text[at] === '$' && at + 1 < text.length && !/\s/.test(text[at + 1])) {
      let end = closing('$', at + 1, true)
      // A price is no formula: the closing sign has no space before it and no digit after.
      while (end >= 0 && (/\s/.test(text[end - 1]) || /\d/.test(text[end + 1] ?? ''))) end = closing('$', end + 1, true)
      if (end > at + 1 && text.slice(at + 1, end).trim()) { add(text.slice(at + 1, end), false, end + 1); continue }
    }
    words += text[at++]
  }
  if (words) parts.push({ text: words })
  return parts
}

/** An answer may be text with formulas in it, or only a formula without its dollar signs. */
export function answerRuns(text) {
  const runs = mathRuns(text)
  return runs.every(run => run.math === undefined) && /\\[A-Za-z]|[\^_]/.test(text) ? [{ math: text.trim(), display: true }] : runs
}

/** A day as the app writes it, in this computer's own time zone. */
export const dayKey = date => [date.getFullYear(), date.getMonth() + 1, date.getDate()].map(part => String(part).padStart(2, '0')).join('-')
export const fromDay = day => new Date(`${day}T12:00:00`)

export function addDays(day, count) {
  const date = fromDay(day)
  date.setDate(date.getDate() + count)
  return dayKey(date)
}

const GROUPS = ['Overdue', 'Today', 'This Week', 'Later', 'No Date', 'Done']

/** Homework in the order it is due, under the headings the app has. This week is the coming seven days. */
export function groupHomework(homework, today) {
  const week = addDays(today, 6)
  const group = item => item.doneAt ? 'Done' : !item.due ? 'No Date' : item.due < today ? 'Overdue' : item.due === today ? 'Today' : item.due <= week ? 'This Week' : 'Later'
  const items = new Map(GROUPS.map(name => [name, []]))
  for (const item of homework) items.get(group(item)).push(item)
  for (const [name, list] of items) {
    list.sort((a, b) => name === 'Done' ? String(b.doneAt).localeCompare(String(a.doneAt)) : String(a.due ?? '').localeCompare(String(b.due ?? '')) || a.title.localeCompare(b.title))
  }
  return Array.from(items, ([name, items]) => ({ name, items })).filter(({ items }) => items.length > 0)
}

export function dueText(due, today) {
  if (!due) return 'No date'
  const days = Math.round((fromDay(due) - fromDay(today)) / 86_400_000)
  if (days === 0) return 'Due today'
  if (days === 1) return 'Due tomorrow'
  if (days === -1) return 'Overdue since yesterday'
  const written = fromDay(due).toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric', ...due.slice(0, 4) === today.slice(0, 4) ? {} : { year: 'numeric' } })
  return days < 0 ? `Overdue since ${written}` : `Due ${written}`
}

/** When something happened, as the app says it: a time today, a day otherwise. */
export function timeText(date, now = new Date()) {
  const seconds = (now - date) / 1000
  if (seconds < 60) return 'just now'
  if (dayKey(date) === dayKey(now)) return date.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })
  if (dayKey(date) === addDays(dayKey(now), -1)) return `yesterday, ${date.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })}`
  return date.toLocaleDateString(undefined, { month: 'short', day: 'numeric', ...date.getFullYear() === now.getFullYear() ? {} : { year: 'numeric' } })
}

export function lengthText(seconds) {
  const whole = Math.round(seconds), minutes = Math.floor(whole / 60) % 60, hours = Math.floor(whole / 3600)
  const two = value => String(value).padStart(2, '0')
  return hours > 0 ? `${hours}:${two(minutes)}:${two(whole % 60)}` : `${minutes}:${two(whole % 60)}`
}

export const counted = (count, one, other) => `${count.toLocaleString()} ${count === 1 ? one : other}`

// MARK: Courses

/** The folders as the app has them: a course is one at the top, a unit is any inside it. */
export class Courses {
  constructor(folders = []) {
    this.all = new Map(folders.map(folder => [folder.id, folder]))
    this.sorted = folders.slice().sort((a, b) => (a.order ?? 0) - (b.order ?? 0) || a.name.localeCompare(b.name))
  }

  /** The course that a folder is or is in. A loop in what was sent ends where it began. */
  of(id) {
    const seen = new Set()
    let folder = this.all.get(id)
    while (folder && this.all.has(folder.parentID) && !seen.has(folder.id)) {
      seen.add(folder.id)
      folder = this.all.get(folder.parentID)
    }
    return folder ?? null
  }

  get top() {
    return this.sorted.filter(folder => this.of(folder.id) === folder)
  }

  inside(id) {
    return this.sorted.filter(folder => folder.parentID === id && folder.id !== id && this.of(folder.id) !== folder)
  }

  /** "Calculus › Limits" */
  path(id) {
    const names = [], seen = new Set()
    for (let folder = this.all.get(id); folder && !seen.has(folder.id); folder = this.all.get(folder.parentID)) {
      seen.add(folder.id)
      names.unshift(folder.name)
    }
    return names.join(' › ')
  }

  holds(id, folder) {
    const seen = new Set()
    for (let at = this.all.get(folder); at && !seen.has(at.id); at = this.all.get(at.parentID)) {
      if (at.id === id) return true
      seen.add(at.id)
    }
    return false
  }
}

const CLOTHS = {
  oxblood: '#6E2A2A', tomato: '#C9452F', mustard: '#D6A02A', moss: '#3D5A40', jade: '#2F7D6B', cobalt: '#2F4DA0', navy: '#1E2A45', plum: '#5A2F52', slate: '#56606B',
  rose: '#C98A86', oat: '#CDBF9F',
}
export const cloth = name => Object.hasOwn(CLOTHS, name ?? '') ? CLOTHS[name] : /^#[0-9a-f]{6}$/i.test(name ?? '') ? name : CLOTHS.slate

const REASONS = { concept: 'Concept', method: 'Method', careless: 'Careless', misread: 'Misread', unfinished: 'Unfinished' }
/** A reason this version doesn't know is shown as it came. */
export const reasonName = reason => !reason ? 'No Reason' : Object.hasOwn(REASONS, reason) ? REASONS[reason] : reason

// MARK: Searching without the server

const fold = text => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()

/** Finds every word of the query at the start of a word, as the server does, and gives the words round the first. */
export function findIn(text, query) {
  const terms = fold(query).match(/[\p{L}\p{N}]+/gu) ?? []
  if (terms.length === 0 || !text) return null
  // Folded letter by letter, so that places in it are places in the text.
  const letters = Array.from(text), folded = letters.map(letter => fold(letter) || ' ')
  const starts = []
  let flat = ''
  folded.forEach(part => { starts.push(flat.length); flat += part })
  const spots = []
  for (const term of terms) {
    let found = false
    for (let at = flat.indexOf(term); at >= 0; at = flat.indexOf(term, at + 1)) {
      if (at > 0 && /[\p{L}\p{N}]/u.test(flat[at - 1])) continue
      let end = at + term.length
      while (end < flat.length && /[\p{L}\p{N}]/u.test(flat[end])) end++
      spots.push([at, end])
      found = true
    }
    if (!found) return null
  }
  spots.sort((a, b) => a[0] - b[0])
  const place = at => { let i = starts.findIndex(start => start >= at); return i < 0 ? letters.length : i }
  let from = Math.max(0, place(spots[0][0]) - 40), to = Math.min(letters.length, from + 160)
  while (from > 0 && !/\s/.test(letters[from - 1])) from--
  while (to < letters.length && !/\s/.test(letters[to])) to++
  const snippet = from > 0 ? [{ text: '…', hit: false }] : []
  let at = from
  for (const [start, end] of spots) {
    const first = place(start), last = place(end)
    if (first < at || last > to) continue
    if (first > at) snippet.push({ text: letters.slice(at, first).join(''), hit: false })
    snippet.push({ text: letters.slice(first, last).join(''), hit: true })
    at = last
  }
  if (at < to) snippet.push({ text: letters.slice(at, to).join(''), hit: false })
  if (to < letters.length) snippet.push({ text: '…', hit: false })
  return snippet
}

/** The server's search, done over the copy on this computer. */
export function searchCopy(query, notebooks, library) {
  const results = []
  const look = (kind, id, notebookID, number, ...texts) => {
    const snippet = findIn(texts.filter(text => text).join('\n'), query)
    if (snippet) results.push({ kind, id, notebookID, number, snippet })
  }
  const live = notebooks.filter(({ view }) => !view.deletedAt)
  for (const { id, view } of live) look('notebook', id, id, null, view.title, (view.tags ?? []).join(' '))
  for (const { id, view } of live) for (const page of view.pages ?? []) look('page', page.id, id, page.number, page.bookmark, (page.tags ?? []).join(' '), page.text)
  for (const { id, view } of live) for (const recording of view.recordings ?? []) look('recording', recording.id, id, null, recording.title, recording.text)
  for (const mistake of library?.mistakes ?? []) look('mistake', mistake.id, mistake.notebookID ?? null, null, mistake.latex, mistake.answer, mistake.reason)
  for (const homework of library?.homework ?? []) look('homework', homework.id, homework.notebookID ?? null, null, homework.title)
  return results
}

/** Every file that the copy on this computer should hold. */
export function filesOf(notebooks, library) {
  const files = new Set()
  const add = image => { if (image?.sha256) files.add(image.sha256) }
  for (const { view } of notebooks) {
    for (const page of view.pages ?? []) add(page.image)
    for (const card of view.cards ?? []) { add(card.front?.image); add(card.back?.image) }
  }
  for (const mistake of library?.mistakes ?? []) add(mistake.image)
  return files
}
