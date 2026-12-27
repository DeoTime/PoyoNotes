// The lists: notebooks, homework, wrong questions, flashcards and what a search finds. Each is drawn again when the copy changes.
import { ask } from './copy.js'
import { chip, chooser, empty, formula, h, icon, picture, snippet, written } from './parts.js'
import { cloth, counted, dayKey, dueText, fromDay, groupHomework, reasonName, searchCopy, timeText } from './text.js'

const today = () => dayKey(new Date())
export const notebookLink = (id, page) => `#/notebook/${id}${page ? `/${page}` : ''}`
const heading = (title, ...rest) => h('header', { class: 'heading' }, h('h1', { tabindex: '-1' }, title), ...rest)

/** What each list was last set to, so that coming back to it finds it as it was. */
const chosen = { sort: 'recent', homework: '', wrong: { course: '', reason: '' }, cards: { deck: '', shuffle: 0, at: null }, shown: new Set() }

/** The course of a notebook, wrong question or piece of homework. */
export function courseOf(app, { courseID, notebookID }) {
  return app.courses.of(courseID ?? app.copy.notebooks.get(notebookID)?.view.courseID)
}

const courseChip = course => course ? chip(course.name, cloth(course.color)) : null
const byCourse = (app, items) => {
  const groups = new Map(app.courses.top.map(course => [course.id, []]))
  groups.set('none', [])
  for (const item of items) (groups.get(courseOf(app, item)?.id) ?? groups.get('none')).push(item)
  return Array.from(groups, ([id, items]) => ({ id, course: app.courses.all.get(id) ?? null, items })).filter(({ items }) => items.length > 0)
}

/** "All Courses" and those that have something in this list. */
function courseChooser(app, items, value, onchoose) {
  const groups = byCourse(app, items)
  if (groups.length < 2 && !value) return null
  return chooser('Course', [['', 'All Courses'], ...groups.map(({ id, course }) => [id, course?.name ?? 'No Course'])], value, onchoose)
}

// MARK: Notebooks

function cover(app, { id, view }) {
  const folder = app.courses.all.get(view.courseID), course = app.courses.of(view.courseID)
  const pages = (view.pages ?? []).length, date = new Date(view.modifiedAt ?? NaN)
  return h('li', {}, h('a', { class: 'book', href: notebookLink(id) },
    h('span', { class: 'cover', cloth: cloth((folder ?? course)?.color) }, h('span', { class: 'label' }, h('span', { class: 'label-title' }, view.title || 'Untitled'), h('span', { class: 'meta' }, folder?.name ?? 'No course'))),
    h('span', { class: 'book-foot' }, counted(pages, 'page', 'pages'), Number.isNaN(date.getTime()) ? null : ` · ${timeText(date)}`)))
}

function shelf(app, notebooks) {
  const sorted = notebooks.slice().sort((a, b) => chosen.sort === 'title' ? (a.view.title ?? '').localeCompare(b.view.title ?? '', undefined, { numeric: true })
    : String(b.view.modifiedAt ?? '').localeCompare(String(a.view.modifiedAt ?? '')))
  return h('ul', { class: 'shelf' }, sorted.map(notebook => cover(app, notebook)))
}

/** Goes to the page for sending PDFs, set to this course. */
const sendLink = (app, id = '') => h('a', { class: 'button', href: '#/send', onclick: () => { app.sending.course = id } }, icon('send'), 'Send PDFs')

const sorter = app => chooser('Sort', [['recent', 'Last Changed'], ['title', 'Title']], chosen.sort, value => { chosen.sort = value; app.draw() })

function nothingYet(app) {
  if (!app.copy.isRead) return h('p', { class: 'waiting', role: 'status' }, app.copy.online ? 'Fetching your notebooks…' : 'The server can’t be reached. This computer has no copy yet.')
  return empty('books', 'No notebooks yet', 'Turn on Server in the iPad app’s settings. What it sends appears here by itself.')
}

export function library(app) {
  const notebooks = app.copy.live
  if (notebooks.length === 0) return h('div', {}, heading('All Notebooks', app.copy.isRead && h('div', { class: 'heading-tools' }, sendLink(app))), nothingYet(app))
  const open = (app.copy.library?.homework ?? []).filter(item => !item.doneAt && item.due)
  const soon = groupHomework(open, today()).filter(({ name }) => name !== 'Later').flatMap(({ items }) => items)
  return h('div', {}, heading('All Notebooks', h('div', { class: 'heading-tools' }, sendLink(app), sorter(app))),
    soon.length > 0 && h('section', { class: 'plate soon', 'aria-label': 'Homework due soon' },
      h('h2', {}, 'Due Soon'), h('ul', { class: 'rows' }, soon.slice(0, 4).map(item => homeworkRow(app, item))),
      h('a', { class: 'row-link', href: '#/homework' }, soon.length > 4 ? `All Homework (${soon.length - 4} more due soon)` : 'All Homework', icon('next'))),
    shelf(app, notebooks))
}

export function course(app, id) {
  const folder = app.courses.all.get(id)
  if (!folder) return h('div', {}, heading('This course is gone'), h('p', {}, h('a', { href: '#/' }, 'All Notebooks')))
  const units = app.courses.inside(id), inside = item => app.courses.holds(id, item)
  const own = app.copy.live.filter(({ view }) => view.courseID === id)
  const homework = (app.copy.library?.homework ?? []).filter(item => !item.doneAt && inside(item.courseID))
  const wrong = (app.copy.library?.mistakes ?? []).filter(item => inside(item.courseID ?? app.copy.notebooks.get(item.notebookID)?.view.courseID))
  const parent = app.courses.path(folder.parentID)
  return h('div', {}, h('div', { class: 'band', cloth: cloth(folder.color), 'aria-hidden': 'true' }),
    parent && h('p', { class: 'meta' }, h('a', { href: `#/course/${folder.parentID}` }, parent)),
    heading(folder.name, h('div', { class: 'heading-tools' }, wrong.length > 0 && app.courses.of(id)?.id === id
      && h('a', { class: 'button', href: '#/wrong', onclick: () => { chosen.wrong = { course: id, reason: '' } } }, `Wrong Questions (${wrong.length})`), sendLink(app, id), sorter(app))),
    homework.length > 0 && h('section', { class: 'plate soon', 'aria-label': 'Homework' }, h('h2', {}, 'Homework'),
      h('ul', { class: 'rows' }, groupHomework(homework, today()).flatMap(({ items }) => items).map(item => homeworkRow(app, item)))),
    own.length > 0 && shelf(app, own),
    own.length === 0 && units.length === 0 && empty('books', 'Nothing here yet', 'Notebooks moved into this folder on the iPad appear here.'),
    units.map(unit => {
      const notebooks = app.copy.live.filter(({ view }) => app.courses.holds(unit.id, view.courseID))
      return h('section', { class: 'unit' }, h('h2', {}, h('a', { href: `#/course/${unit.id}` }, unit.name)),
        notebooks.length > 0 ? shelf(app, notebooks) : h('p', { class: 'quiet' }, 'No notebooks in here yet.'))
    }))
}

// MARK: Homework

function homeworkRow(app, item) {
  const late = !item.doneAt && item.due && item.due < today()
  const link = item.notebookID && app.copy.notebooks.has(item.notebookID)
  return h('li', { class: 'row' },
    // A mark and not a box: nothing can be ticked off here.
    h('span', { class: 'state', role: 'img', 'aria-label': item.doneAt ? 'Done' : 'Not done' }, item.doneAt && icon('done')),
    h('span', { class: 'row-main' }, h('span', { class: 'row-title' }, item.title), h('span', { class: `row-note${late ? ' late' : ''}` }, item.doneAt ? `Done ${timeText(new Date(item.doneAt))}` : dueText(item.due, today()))),
    courseChip(courseOf(app, item)), link && h('a', { class: 'button small', href: notebookLink(item.notebookID, item.pageID) }, 'Open Page'))
}

export function homework(app) {
  const all = app.copy.library?.homework ?? []
  const shown = chosen.homework ? all.filter(item => (courseOf(app, item)?.id ?? 'none') === chosen.homework) : all
  const groups = groupHomework(shown, today())
  return h('div', {}, heading('Homework', h('div', { class: 'heading-tools' }, courseChooser(app, all, chosen.homework, value => { chosen.homework = value; app.draw() }))),
    groups.length === 0 ? empty('list', 'No homework', 'Homework added on the iPad appears here by the day it is due.')
      : groups.map(({ name, items }) => {
        const list = h('ul', { class: 'rows' }, items.map(item => homeworkRow(app, item)))
        if (name !== 'Done') return h('section', { class: 'plate' }, h('h2', { class: name === 'Overdue' ? 'late' : null }, name, h('span', { class: 'count' }, items.length)), list)
        return h('details', { class: 'plate' }, h('summary', {}, name, h('span', { class: 'count' }, items.length)), list)
      }),
    all.length > 0 && h('p', { class: 'quiet' }, 'Tick homework off on the iPad.'))
}

// MARK: Wrong questions

function wrongRow(app, item) {
  const isShown = chosen.shown.has(item.id), answer = h('div', { class: 'answer', id: `answer-${item.id}`, hidden: !isShown }, item.answer?.trim() ? written(item.answer) : h('span', { class: 'quiet' }, 'No answer kept yet'))
  const say = shown => shown ? 'Hide Answer' : 'Show Answer'
  const button = h('button', {
    type: 'button', class: 'button small', 'aria-expanded': String(isShown), 'aria-controls': answer.id, 'data-key': `show-${item.id}`,
    onclick: () => {
      const shown = answer.hidden
      answer.hidden = !shown
      if (shown) chosen.shown.add(item.id)
      else chosen.shown.delete(item.id)
      button.setAttribute('aria-expanded', String(shown))
      button.textContent = say(shown)
    },
  }, say(isShown))
  const kept = item.createdAt ? `Kept ${timeText(new Date(item.createdAt))}` : null
  const due = item.due ? item.due <= today() ? 'to retry now' : `retry ${fromDay(item.due).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })}` : null
  return h('li', { class: 'plate wrong' },
    h('div', { class: 'question' }, item.image && picture(item.image, item.latex ? 'The question, as it is on the page' : 'The question'), item.latex && formula(item.latex)),
    h('div', { class: 'wrong-foot' }, h('span', { class: 'tag' }, reasonName(item.reason)), h('span', { class: 'row-note' }, [kept, due].filter(part => part).join(' · ')),
      h('span', { class: 'wrong-buttons' }, item.notebookID && app.copy.notebooks.has(item.notebookID) && h('a', { class: 'button small', href: notebookLink(item.notebookID, item.pageID) }, 'Open Page'), button)),
    answer)
}

export function wrong(app) {
  const all = app.copy.library?.mistakes ?? [], { course, reason } = chosen.wrong
  const inCourse = course ? all.filter(item => (courseOf(app, item)?.id ?? 'none') === course) : all
  const shown = reason ? inCourse.filter(item => (item.reason || 'none') === reason) : inCourse
  const counts = new Map()
  for (const item of inCourse) counts.set(item.reason || 'none', (counts.get(item.reason || 'none') ?? 0) + 1)
  if (reason && !counts.has(reason)) counts.set(reason, 0)
  const choose = value => { chosen.wrong.reason = value; app.draw() }
  const pick = (value, name, count) => h('button', { type: 'button', class: 'tag', 'aria-pressed': String(reason === value), 'data-key': `reason-${value}`, onclick: () => choose(value) }, `${name} `, h('span', { class: 'count' }, count))
  return h('div', {}, heading('Wrong Questions', h('div', { class: 'heading-tools' }, courseChooser(app, all, course, value => { chosen.wrong = { course: value, reason: '' }; app.draw() }))),
    all.length === 0 ? empty('cross', 'No wrong questions', 'Circle a question on the iPad and choose Wrong Question to keep it here.') : [
      h('div', { class: 'tags', role: 'group', 'aria-label': 'Why it was wrong' }, pick('', 'All', inCourse.length),
        Array.from(counts).sort((a, b) => b[1] - a[1]).map(([value, count]) => pick(value, reasonName(value === 'none' ? null : value), count))),
      byCourse(app, shown).map(({ course, items }) => h('section', {}, h('h2', { class: 'group' }, course ? courseChip(course) : 'No Course', h('span', { class: 'count' }, items.length)),
        h('ul', { class: 'wrongs' }, items.slice().sort((a, b) => String(b.createdAt ?? '').localeCompare(String(a.createdAt ?? ''))).map(item => wrongRow(app, item))))),
    ])
}

// MARK: Flashcards

/** The same order for the same number, so that a change from the iPad doesn't shuffle the cards in hand. */
function shuffled(cards, seed) {
  if (!seed) return cards
  const place = ({ card }) => { let value = seed; for (const character of card.id) value = Math.imul(value ^ character.charCodeAt(0), 16777619); return value >>> 0 }
  return cards.slice().sort((a, b) => place(a) - place(b))
}

const face = (side, name) => h('div', { class: 'face', 'data-side': name }, h('span', { class: 'meta' }, name),
  side?.image && picture(side.image, `${name} picture`), side?.text?.trim() ? h('div', { class: 'face-text' }, written(side.text)) : !side?.image && h('span', { class: 'quiet' }, 'Nothing on this side'))

export function cards(app) {
  const decks = app.copy.live.filter(({ view }) => (view.cards ?? []).length > 0).sort((a, b) => (a.view.title ?? '').localeCompare(b.view.title ?? ''))
  if (decks.length === 0) return h('div', {}, heading('Flashcards'), empty('cards', 'No flashcards', 'Cards made on the iPad appear here to look through.'))
  const state = chosen.cards
  if (state.deck && !decks.some(({ id }) => id === state.deck)) state.deck = ''
  const all = shuffled(decks.filter(({ id }) => !state.deck || id === state.deck).flatMap(({ id, view }) => view.cards.map(card => ({ card, id, title: view.title }))), state.shuffle)
  let at = Math.max(0, all.findIndex(({ card }) => card.id === state.at)), isTurned = false
  const place = h('p', { class: 'place', role: 'status' }), stage = h('div', { class: 'stage' })
  const show = () => {
    const { card, id, title } = all[at]
    state.at = card.id
    place.textContent = `Card ${at + 1} of ${all.length}`
    stage.replaceChildren(
      h('button', { type: 'button', class: 'card', 'data-key': 'card', 'aria-label': isTurned ? 'Back of the card. Turn it over' : 'Front of the card. Turn it over', onclick: turn }, isTurned ? face(card.back, 'Back') : face(card.front, 'Front')),
      h('p', { class: 'quiet' }, title, card.pageID && [' · ', h('a', { href: notebookLink(id, card.pageID) }, 'Open its page')]))
  }
  const turn = () => {
    isTurned = !isTurned
    show()
    stage.querySelector('.card').focus()
    app.say(isTurned ? 'Back' : 'Front')
  }
  const go = step => { at = (at + step + all.length) % all.length; isTurned = false; show() }
  show()
  const view = h('div', {}, heading('Flashcards', h('div', { class: 'heading-tools' },
    chooser('Notebook', [['', 'All Notebooks'], ...decks.map(({ id, view }) => [id, `${view.title} (${view.cards.length})`])], state.deck, value => { Object.assign(state, { deck: value, at: null }); app.draw() }),
    h('button', { type: 'button', class: 'button', 'aria-pressed': String(state.shuffle > 0), 'data-key': 'shuffle', onclick: () => { Object.assign(state, { shuffle: state.shuffle ? 0 : Date.now() | 1, at: null }); app.draw() } }, 'Shuffle'))),
  stage, h('div', { class: 'deck-buttons' }, h('button', { type: 'button', class: 'button', 'data-key': 'previous', onclick: () => go(-1) }, icon('back'), 'Previous'), place,
    h('button', { type: 'button', class: 'button', 'data-key': 'next', onclick: () => go(1) }, 'Next', icon('next'))),
  h('p', { class: 'quiet center' }, 'Space turns a card over, the arrow keys move between them. Study and grade them on the iPad.'))
  view.keys = event => {
    if (event.key === 'ArrowRight') go(1)
    else if (event.key === 'ArrowLeft') go(-1)
    else if (event.key === ' ' && !event.target.closest('button, a, select')) turn()
    else return false
    return true
  }
  return view
}

// MARK: Search

const KINDS = { notebook: 'Notebooks', page: 'Pages', recording: 'Recordings', mistake: 'Wrong Questions', homework: 'Homework' }

function result(app, found) {
  const notebook = app.copy.notebooks.get(found.notebookID), title = notebook?.view.title || 'Untitled'
  const row = (href, name, note, body, course) => h('li', {}, h('a', { class: 'row found', href }, h('span', { class: 'row-main' }, h('span', { class: 'row-title' }, name), note && h('span', { class: 'row-note' }, note), body), courseChip(course)))
  const course = app.courses.of(notebook?.view.courseID)
  if (found.kind === 'mistake') {
    const item = app.copy.library?.mistakes?.find(item => item.id === found.id)
    return item && row(item.notebookID && notebook ? notebookLink(item.notebookID, item.pageID) : '#/wrong', item.latex ? formula(item.latex, false) : 'Question', reasonName(item.reason), snippet(found.snippet), courseOf(app, item))
  }
  if (found.kind === 'homework') {
    const item = app.copy.library?.homework?.find(item => item.id === found.id)
    return item && row(item.notebookID && notebook ? notebookLink(item.notebookID, item.pageID) : '#/homework', snippet(found.snippet), item.doneAt ? 'Done' : dueText(item.due, today()), null, courseOf(app, item))
  }
  if (!notebook) return null
  if (found.kind === 'notebook') return row(notebookLink(found.id), snippet(found.snippet), counted((notebook.view.pages ?? []).length, 'page', 'pages'), null, course)
  if (found.kind === 'recording') return row(`${notebookLink(notebook.id)}?recording=${found.id}`, notebook.view.recordings?.find(recording => recording.id === found.id)?.title || 'Recording', title, snippet(found.snippet), course)
  return row(notebookLink(notebook.id, found.id), title, `Page ${found.number}`, snippet(found.snippet), course)
}

export function search(app, query) {
  const place = h('div', { 'aria-busy': 'true' })
  const view = h('div', {}, heading('Search'), place)
  const show = (results, note) => {
    // Another search or view has taken its place meanwhile.
    if (!view.isConnected) return
    const groups = Object.entries(KINDS).map(([kind, name]) => ({ name, rows: results.filter(found => found.kind === kind).map(found => result(app, found)).filter(row => row) })).filter(({ rows }) => rows.length > 0)
    const count = groups.reduce((sum, { rows }) => sum + rows.length, 0)
    place.removeAttribute('aria-busy')
    place.replaceChildren(...groups.length === 0 ? [empty('search', 'Nothing found', `No notes have “${query}” in them. Handwriting is found once the iPad has read it.`)]
      : groups.map(({ name, rows }) => h('section', { class: 'plate' }, h('h2', {}, name, h('span', { class: 'count' }, rows.length)), h('ul', { class: 'rows' }, rows))),
    note ? h('p', { class: 'quiet' }, note) : '')
    app.say(counted(count, 'result', 'results'))
  }
  const local = note => queueMicrotask(() => show(searchCopy(query, app.copy.live, app.copy.library), note))
  if (!query.trim()) place.replaceChildren(h('p', { class: 'quiet' }, 'Type in the search field. Page text, recordings, wrong questions and homework are looked through.'))
  else if (!app.copy.online) local('Offline: these are from the copy on this computer.')
  else ask('POST', '/viewer/search', { query: query.slice(0, 500) }).then(({ body }) => show(body.results), () => local('The server couldn’t be reached. These are from the copy on this computer.'))
  return view
}
