// An open notebook: every page in one long column, with zoom, a way to any page, and what was said and marked beside it.
import { formula, h, icon, iconButton, picture, question } from './parts.js'
import { fetchPictures, fileName, makePDF, save } from './pdf.js'
import { cloth, counted, lengthText } from './text.js'
import { notebookLink } from './views.js'

const STEPS = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]
/** Points to CSS pixels, so that 100% is the size of the paper. */
const POINT = 96 / 72
const WIDEST = 980
const GAP = 24

/** Kept from one notebook to the next. 0 fits the window. */
let zoom = 0
let isPanelOpen = false
const textShown = new Set()

/** How much of a PDF is made, from 0 to 1, or null. It goes on while the notebook is drawn again or another is opened. */
let made = null
let downloadButton = null

function showMade(part) {
  made = part
  if (!downloadButton) return
  downloadButton.setAttribute('aria-disabled', String(made !== null))
  downloadButton.replaceChildren(made === null ? icon('download') : `${Math.floor(made * 100)}%`)
}

async function download(app, title, pages) {
  if (made !== null) return
  showMade(0)
  app.say('Making the PDF')
  try {
    const pictures = await fetchPictures(pages, done => showMade(done / pages.length)).catch(() => null)
    if (!pictures) return void question('The PDF couldn’t be made', 'Not every page is saved on this computer, and the server couldn’t be reached. Try again when this computer is online.', 'OK', 'primary')
    const missing = pictures.filter(picture => !picture).length
    if (missing === pages.length) return void question('There is nothing to download yet', 'The iPad hasn’t sent the pictures of these pages. Open the app on it and wait a moment.', 'OK', 'primary')
    if (missing > 0 && !await question(`${counted(missing, 'page isn’t', 'pages aren’t')} here yet`, 'The iPad hasn’t sent everything. What is missing would be blank in the PDF.', 'Download Anyway', 'primary')) return
    save(makePDF(title, pages.map((page, index) => ({ width: page.width || 612, height: page.height || 792, picture: pictures[index] }))), fileName(title))
    app.say(`${title} was downloaded as a PDF`)
  } finally {
    showMade(null)
  }
}

export function reader(app, id, start, recording) {
  const notebook = app.copy.notebooks.get(id)
  if (!notebook || notebook.view.deletedAt) {
    return h('div', {}, h('header', { class: 'heading' }, h('h1', { tabindex: '-1' }, app.copy.isRead ? 'This notebook isn’t here' : 'Fetching this notebook…')),
      h('p', {}, app.copy.isRead ? 'It was deleted or locked on the iPad. ' : '', h('a', { href: '#/' }, 'All Notebooks')))
  }
  const { view } = notebook, pages = (view.pages ?? []).slice().sort((a, b) => (a.number ?? 0) - (b.number ?? 0))
  const recordings = view.recordings ?? [], marks = pages.filter(page => page.bookmark)
  let at = Math.max(0, pages.findIndex(page => page.id === start))

  const desk = h('div', { class: 'desk', tabindex: '0', role: 'region', 'aria-label': 'Pages' })
  const sheets = pages.map((page, index) => sheet(page, index))
  desk.append(...sheets.length > 0 ? sheets : [h('p', { class: 'waiting' }, 'This notebook has no pages yet.')])

  function sheet(page, index) {
    const width = page.width || 612, height = page.height || 792, name = `Page ${index + 1}${page.bookmark ? `, ${page.bookmark}` : ''}`
    const paper = h('div', { class: 'paper' }, picture(page.image, name))
    paper.style.aspectRatio = `${width} / ${height}`
    const words = page.text?.trim() && h('div', { class: 'page-text', id: `text-${page.id}`, hidden: !textShown.has(page.id) }, page.text)
    const button = words && h('button', {
      type: 'button', class: 'quiet-button', 'aria-expanded': String(!words.hidden), 'aria-controls': words.id,
      onclick: () => {
        words.hidden = !words.hidden
        if (words.hidden) textShown.delete(page.id)
        else textShown.add(page.id)
        button.setAttribute('aria-expanded', String(!words.hidden))
        button.textContent = words.hidden ? 'Show Text' : 'Hide Text'
      },
    }, words.hidden ? 'Show Text' : 'Hide Text')
    return h('section', { class: 'sheet', 'aria-label': name }, paper, h('div', { class: 'sheet-foot' }, h('span', {}, String(index + 1), page.bookmark && ` · ${page.bookmark}`), button), words)
  }

  // MARK: Zoom and place

  const scaleOf = page => {
    const natural = (page.width || 612) * POINT
    return zoom || Math.min(1.6, Math.max(120, Math.min(WIDEST, desk.clientWidth - (desk.clientWidth < 600 ? 0 : 2 * GAP))) / natural)
  }
  function lay() {
    sheets.forEach((element, index) => { element.style.width = `${Math.round((pages[index].width || 612) * POINT * scaleOf(pages[index]))}px` })
    percent.textContent = pages.length > 0 ? `${Math.round(scaleOf(pages[at]) * 100)}%` : ''
    fit.setAttribute('aria-pressed', String(zoom === 0))
  }
  /** Changes the size and keeps the same part of the same page in the middle. */
  function resize(value) {
    if (pages.length === 0) return
    if (isGliding) {
      zoom = value
      lay()
      return go(at, true)
    }
    const middle = desk.clientHeight / 2, side = (desk.scrollLeft + desk.clientWidth / 2) / desk.scrollWidth
    const box = sheets[at].firstChild.getBoundingClientRect(), part = (desk.getBoundingClientRect().top + middle - box.top) / box.height
    zoom = value
    lay()
    const moved = sheets[at].firstChild.getBoundingClientRect()
    desk.scrollTop += moved.top + part * moved.height - desk.getBoundingClientRect().top - middle
    desk.scrollLeft = side * desk.scrollWidth - desk.clientWidth / 2
  }
  const step = way => {
    const now = pages.length > 0 ? scaleOf(pages[at]) : 1
    resize(way > 0 ? STEPS.find(value => value > now + 0.01) ?? STEPS.at(-1) : STEPS.findLast(value => value < now - 0.01) ?? STEPS[0])
  }

  /** True on the way to a page that was asked for: it counts from then on, not the pages that pass by. */
  let isGliding = false
  const topOf = index => Math.max(0, Math.min(sheets[index].offsetTop - 12, desk.scrollHeight - desk.clientHeight))

  function go(index, isQuick = false) {
    if (pages.length === 0) return
    const to = Math.min(pages.length - 1, Math.max(0, index))
    const isCalm = isQuick || Math.abs(to - at) > 3 || matchMedia('(prefers-reduced-motion: reduce)').matches
    see(to)
    isGliding = false
    if (Math.abs(desk.scrollTop - topOf(to)) < 1) return
    isGliding = !isCalm
    desk.scrollTo({ top: topOf(to), behavior: isCalm ? 'instant' : 'smooth' })
  }
  function see(index) {
    at = index
    if (document.activeElement !== number) number.value = String(at + 1)
    // Reloading or coming back opens the same page. Another entry for each page would bury the way back.
    history.replaceState(null, '', notebookLink(id, pages[at].id))
  }
  function look() {
    if (isGliding) return
    const middle = desk.scrollTop + desk.clientHeight / 3
    let low = 0, high = sheets.length - 1
    while (low < high) {
      const half = (low + high + 1) >> 1
      if (sheets[half].offsetTop <= middle) low = half
      else high = half - 1
    }
    if (low !== at) see(low)
  }

  // MARK: The bar and the panel

  const course = app.courses.all.get(view.courseID)
  const number = h('input', {
    type: 'text', inputmode: 'numeric', class: 'page-number', 'aria-label': 'Page', value: String(at + 1), size: '3', autocomplete: 'off',
    onfocus: () => number.select(),
    onkeydown: event => {
      if (event.key === 'Enter') { go((parseInt(number.value, 10) || at + 1) - 1, true); desk.focus() }
      if (event.key === 'Escape') { event.stopPropagation(); desk.focus() }
    },
    onblur: () => { number.value = String(at + 1) },
  })
  const percent = h('span', { class: 'percent', 'aria-live': 'polite' })
  const fit = iconButton('fit', 'Fit the window (0)', () => resize(0), { 'aria-pressed': 'true' })
  const panel = h('aside', { class: 'panel', id: 'panel', 'aria-label': 'Contents', hidden: !isPanelOpen && !recording }, contents())
  const panelButton = panel.childElementCount > 0 && iconButton('panel', 'Bookmarks and recordings (B)', togglePanel, { 'aria-expanded': String(!panel.hidden), 'aria-controls': 'panel' })

  function togglePanel() {
    if (!panelButton) return
    panel.hidden = !panel.hidden
    isPanelOpen = !panel.hidden
    panelButton.setAttribute('aria-expanded', String(isPanelOpen))
    resize(zoom)
  }

  function contents() {
    return [
      marks.length > 0 && h('section', {}, h('h2', {}, icon('mark'), 'Bookmarks'), h('ul', { class: 'contents' }, marks.map(page => h('li', {},
        h('a', { href: notebookLink(id, page.id), onclick: event => { event.preventDefault(); go(pages.indexOf(page)) } }, h('span', {}, page.bookmark), h('span', { class: 'dots' }), h('span', {}, String(pages.indexOf(page) + 1))))))),
      recordings.length > 0 && h('section', {}, h('h2', {}, icon('sound'), 'Recordings'), recordings.map(item => h('details', { open: item.id === recording },
        h('summary', {}, h('span', {}, item.title || 'Recording'), h('span', { class: 'meta' }, lengthText(item.duration ?? 0))),
        h('p', { class: item.text?.trim() ? 'transcript' : 'quiet' }, item.text?.trim() || 'Not written down yet.'))), h('p', { class: 'quiet' }, 'Listen to them on the iPad.')),
    ].filter(part => part)
  }

  downloadButton = pages.length > 0 ? iconButton('download', 'Download as a PDF', () => download(app, view.title || 'Untitled', pages), { 'data-key': 'download' }) : null
  showMade(made)
  const bar = h('header', { class: 'bar' },
    h('a', { class: 'bar-icon', href: course ? `#/course/${course.id}` : '#/', title: 'Back (Esc)', 'aria-label': course ? `Back to ${course.name}` : 'Back to All Notebooks' }, icon('back')),
    h('div', { class: 'bar-title' }, course && h('span', { class: 'spine', cloth: cloth(course.color) }), h('h1', { tabindex: '-1', title: view.title }, view.title || 'Untitled')),
    pages.length > 0 && h('div', { class: 'group plate' }, iconButton('back', 'Previous page (←)', () => go(at - 1)), number, h('span', { class: 'of' }, `of ${pages.length}`), iconButton('next', 'Next page (→)', () => go(at + 1))),
    pages.length > 0 && h('div', { class: 'group plate zoom' }, iconButton('minus', 'Smaller (−)', () => step(-1)), percent, iconButton('plus', 'Larger (+)', () => step(1)), fit), downloadButton, panelButton)
  const element = h('div', { class: 'reader' }, bar, h('div', { class: 'reader-body' }, desk, panel))

  // MARK: Living on the page

  desk.addEventListener('scroll', () => { frame ??= requestAnimationFrame(() => { frame = null; look() }) }, { passive: true })
  desk.addEventListener('scrollend', () => { isGliding = false })
  desk.addEventListener('pointerdown', () => { isGliding = false })
  desk.addEventListener('wheel', event => {
    isGliding = false
    if (!event.ctrlKey) return
    event.preventDefault()
    if (pages.length > 0) resize(Math.min(4, Math.max(0.25, scaleOf(pages[at]) * Math.exp(-event.deltaY / 400))))
  }, { passive: false })
  let frame = null, width = 0
  const watcher = new ResizeObserver(() => {
    if (desk.clientWidth === width) return
    const isFirst = width === 0
    width = desk.clientWidth
    if (isFirst) {
      lay()
      go(at, true)
      if (recording) panel.querySelector('details[open]')?.scrollIntoView({ block: 'nearest' })
    } else if (zoom === 0) resize(0)
  })
  watcher.observe(desk)

  element.isReader = true
  element.close = () => watcher.disconnect()
  element.focusFirst = () => desk.focus({ preventScroll: true })
  element.keys = event => {
    const { key } = event
    if (key === 'ArrowRight' || key === 'n') go(at + 1)
    else if (key === 'ArrowLeft' || key === 'p') go(at - 1)
    else if (key === 'Home') go(0, true)
    else if (key === 'End') go(pages.length - 1, true)
    else if (key === '+' || key === '=') step(1)
    else if (key === '-') step(-1)
    else if (key === '0') resize(0)
    else if (key === 'b') togglePanel()
    else if (key === 'g') number.focus()
    else if (key === 'Escape') location.hash = course ? `#/course/${course.id}` : '#/'
    else return false
    return true
  }
  /** Where it is now, so that a change from the iPad draws it again in place. */
  element.keep = () => {
    const box = pages.length > 0 ? sheets[at].getBoundingClientRect() : null, page = pages[at]?.id
    const part = box ? (desk.getBoundingClientRect().top - box.top) / box.height : 0, side = desk.scrollLeft, rev = notebook.rev
    return next => {
      if (!next.place) return
      next.place(page, part, side, rev)
    }
  }
  element.place = (page, part, side) => {
    const index = pages.findIndex(other => other.id === page)
    if (index < 0) return
    width = desk.clientWidth
    at = index
    lay()
    desk.scrollTop = sheets[index].offsetTop + part * sheets[index].offsetHeight
    desk.scrollLeft = side
    see(index)
  }
  element.rev = notebook.rev
  return element
}
