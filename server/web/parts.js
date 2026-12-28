// The small pieces that every view is made of. Text always goes in as text, never as markup.
import { build, parse } from './math.js'
import { answerRuns } from './text.js'

/** An element with its properties, listeners (onclick…), data and children. */
export function h(tag, properties = {}, ...children) {
  const element = document.createElement(tag)
  for (const [key, value] of Object.entries(properties ?? {})) {
    if (value === undefined || value === null || value === false) continue
    if (key.startsWith('on')) element.addEventListener(key.slice(2), value)
    else if (key === 'cloth') element.style.setProperty('--cloth', value)
    else element.setAttribute(key, value === true ? '' : value)
  }
  element.append(...children.flat(Infinity).filter(child => child !== null && child !== undefined && child !== false))
  return element
}

const SHAPES = {
  search: 'M9 4a5 5 0 1 0 0 10A5 5 0 0 0 9 4m3.6 8.6L17 17', menu: 'M3 5h14M3 10h14M3 15h14', close: 'M5 5l10 10M15 5L5 15', minus: 'M4 10h12', plus: 'M4 10h12M10 4v12',
  back: 'M12 4l-6 6 6 6', next: 'M8 4l6 6-6 6', books: 'M4 3v14M4 3h4v14H4M8 5h4v12H8M12.5 5.5l3.4-.8L18 16.2l-3.4.8z', list: 'M3 5l1.5 1.5L7 4M3 12l1.5 1.5L7 11M10 5.5h7M10 12.5h7',
  cross: 'M4 3h12v14H4zM7.5 7.5l5 5M12.5 7.5l-5 5', cards: 'M3 7h11v9H3zM6 7V4h11v9h-3', panel: 'M3 4h14v12H3zM12 4v12', mark: 'M6 3h8v14l-4-3.5L6 17z',
  done: 'M4 10.5l4 4 8-9', send: 'M10 13V3M6 7l4-4 4 4M3 12v5h14v-5', download: 'M10 3v10M6 9l4 4 4-4M3 12v5h14v-5', sync: 'M16 9a6.2 6.2 0 0 0-11-2.6M4 11a6.2 6.2 0 0 0 11 2.6M5 3v3.6h3.6M15 17v-3.6h-3.6', sound: 'M3 8v4M6.5 5v10M10 3v14M13.5 6v8M17 8.5v3', help: 'M7.5 7.5a2.5 2.5 0 1 1 3.5 2.3c-.7.3-1 .8-1 1.7M10 14.5v.5', fit: 'M3 7V3h4M17 7V3h-4M3 13v4h4M17 13v4h-4',
}

export function icon(name) {
  const space = 'http://www.w3.org/2000/svg'
  const svg = document.createElementNS(space, 'svg'), path = document.createElementNS(space, 'path')
  for (const [key, value] of Object.entries({ viewBox: '0 0 20 20', class: 'icon', 'aria-hidden': 'true' })) svg.setAttribute(key, value)
  path.setAttribute('d', SHAPES[name])
  svg.append(path)
  return svg
}

export const iconButton = (name, label, onclick, more = {}) => h('button', { type: 'button', class: 'bar-icon', title: label, 'aria-label': label, onclick, ...more }, icon(name))

/** A formula, or its source where it can't be set. */
export function formula(source, display = true) {
  try {
    return build(parse(source, display))
  } catch {
    return h('code', { class: 'source', title: 'Shown as it was written' }, source)
  }
}

/** Text with formulas in it. */
export function written(text) {
  return answerRuns(text).map(run => run.math === undefined ? h('span', { class: 'words' }, run.text) : formula(run.math, run.display))
}

export const snippet = parts => h('span', { class: 'snippet' }, parts.map(({ text, hit }) => hit ? h('mark', {}, text) : text))

/** A picture from the notes, which may not have been sent or saved yet. */
export function picture(image, alt, { width, height } = {}) {
  const gone = () => h('div', { class: 'no-picture', role: 'img', 'aria-label': alt }, 'This picture isn’t on this computer yet.')
  if (!/^[0-9a-f]{64}$/.test(image?.sha256 ?? '')) return gone()
  const element = h('img', { src: `/v1/blobs/${image.sha256}`, alt, loading: 'lazy', decoding: 'async', width, height,
    // Dragged, it would count as a file dropped on the page.
    draggable: 'false' })
  element.addEventListener('error', () => element.replaceWith(gone()))
  return element
}

export const empty = (shape, title, line) => h('div', { class: 'empty plate' }, h('span', { class: 'empty-symbol' }, icon(shape)), h('h2', {}, title), h('p', {}, line))

export const chip = (folder, color) => h('span', { class: 'chip', cloth: color }, folder)

export function chooser(label, options, value, onchoose) {
  const select = h('select', { 'aria-label': label, 'data-key': `choose-${label}`, onchange: () => onchoose(select.value) }, options.map(([key, name]) => h('option', { value: key, selected: key === value }, name)))
  return h('label', { class: 'chooser' }, h('span', {}, label), select)
}

/** A dialog that Escape and Cancel close. Gives whether the main button was pressed. */
export function question(title, text, action, look = 'destructive') {
  return new Promise(resolve => {
    const dialog = h('dialog', { class: 'notice', 'aria-labelledby': 'notice-title' },
      h('h2', { id: 'notice-title' }, title), h('p', {}, text),
      h('div', { class: 'notice-buttons' }, h('button', { type: 'button', class: 'button', onclick: () => dialog.close() }, 'Cancel'),
        h('button', { type: 'button', class: `button ${look}`, onclick: () => dialog.close('yes') }, action)))
    dialog.addEventListener('close', () => { dialog.remove(); resolve(dialog.returnValue === 'yes') })
    document.body.append(dialog)
    dialog.showModal()
  })
}
