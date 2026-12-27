// Fills a server with made-up notes: node tools/fake-ipad.ts <address> <pairing code>
// With --live it then goes on writing, a line every few seconds, to watch the viewer keep up.
import { randomUUID } from 'node:crypto'
import { blob, file, image, IPad, type File, type Reply } from './ipad.ts'
import { drawPage } from './pictures.ts'

type Page = { id: string; lines: string[]; text: string; bookmark?: string }

/** A day of this computer's calendar, which near midnight isn't the one in Greenwich. */
const day = (offset: number) => {
  const date = new Date()
  date.setDate(date.getDate() + offset)
  return [date.getFullYear(), date.getMonth() + 1, date.getDate()].map(part => String(part).padStart(2, '0')).join('-')
}
const ago = (days: number) => new Date(Date.now() - days * 86_400_000).toISOString()
const page = (text: string, lines: string[], bookmark?: string): Page => ({ id: randomUUID(), text, lines, bookmark })

function ok(reply: Reply): any {
  if (reply.status !== 200) throw new Error(`The server said ${reply.status}: ${JSON.stringify(reply.body)}`)
  return reply.body
}

export async function fill(ipad: IPad, say: (line: string) => void = () => {}) {
  const [calculus, limits, derivatives, functions, physics] = Array.from({ length: 5 }, () => randomUUID())
  const courses = [
    { id: calculus, name: 'Calculus', color: 'cobalt', parentID: null, order: 0 }, { id: limits, name: 'Limits', color: 'jade', parentID: calculus, order: 0 },
    { id: derivatives, name: 'Derivatives', color: 'plum', parentID: calculus, order: 1 }, { id: functions, name: 'Advanced Functions', color: 'moss', parentID: null, order: 1 },
    { id: physics, name: 'Physics', color: 'oxblood', parentID: null, order: 2 },
  ]
  const card = (pageID: string, front: string, back: string, due = 0, picture?: File) => ({
    id: randomUUID(), pageID, front: { text: front, image: picture ? image(picture) : null }, back: { text: back, image: null }, due: day(due), interval: 3, ease: 2.5, reviews: 2, lapses: 0,
  })
  const quadratics = [
    page('Solve x^2 - 5x + 6 = 0 by factoring: (x-2)(x-3) = 0, so x = 2 or x = 3', ['1.  x^2 - 5x + 6 = 0', '(x - 2)(x - 3) = 0', 'x = 2   x = 3'], 'Factoring'),
    page('The quadratic formula. The discriminant tells how many roots there are.', ['2x^2 + 3x - 5 = 0', 'd = 9 + 40 = 49', 'x = (-3 + 7)/4 = 1', 'x = (-3 - 7)/4 = -2.5'], 'The formula'),
    page('Completing the square gives the vertex of a parabola.', ['y = x^2 - 6x + 11', 'y = (x - 3)^2 + 2', '(3, 2)']),
    page('Practice: sums of roots.', ['a + b = 5', 'a b = 6', '2 + 3 = 5', '2(3) = 6']),
  ]
  const notebooks = [
    { id: randomUUID(), title: 'Quadratics', courseID: functions, days: 0, pages: quadratics, cards: [card(quadratics[1].id, 'State the quadratic formula.', '$$x = \\frac{-b \\pm \\sqrt{b^{2}-4ac}}{2a}$$'),
      card(quadratics[2].id, 'What is the vertex of $y = (x-3)^{2}+2$?', '$(3, 2)$', 2), card(quadratics[0].id, 'When does $ax^{2}+bx+c=0$ have no real root?', 'When $b^{2}-4ac < 0$', 5)],
      recordings: [{ id: randomUUID(), title: 'Lesson on the discriminant', duration: 754, text: 'Today we look at the discriminant. If it is positive there are two real roots, if it is zero there is one, and if it is negative the parabola never meets the axis.' }] },
    { id: randomUUID(), title: 'Limits and Continuity', courseID: limits, days: 1, pages: [page('A limit from both sides', ['(x^2 - 1)/(x - 1)', '= x + 1', '= 2']), page('Limits at infinity', ['3x^2/(x^2 + 1)', '= 3'])], cards: [], recordings: [] },
    { id: randomUUID(), title: 'Rates of Change', courseID: derivatives, days: 3, pages: [page('The derivative of a square is twice the number', ['y = x^2', 'dy/dx = 2x'])], cards: [], recordings: [] },
    { id: randomUUID(), title: 'Motion in One Dimension', courseID: physics, days: 6, pages: [page('Displacement under constant acceleration', ['d = s t + a t^2/2', 'a = 9.8', 'd = 4.9 t^2']), page('Braking distance of a bicycle', ['s = 8', 'd = s^2/(2a)'])], cards: [], recordings: [] },
    { id: randomUUID(), title: 'Rough Work', courseID: null, days: 12, pages: [page('', ['12 + 7 = 19', '√(16) = 4'])], cards: [], recordings: [] },
  ]

  const send = async (path: string, make: () => { doc: unknown; files: File[] }, rev: number | null = null): Promise<number> => {
    const { doc, files } = make()
    await ipad.upload(files)
    return ok(await ipad.put(path, doc, rev)).rev
  }
  const view = (notebook: typeof notebooks[number]) => () => {
    const pictures = notebook.pages.map(page => file(drawPage(page.lines)))
    return { files: pictures, doc: {
      title: notebook.title, createdAt: ago(40), modifiedAt: ago(notebook.days), deletedAt: null, courseID: notebook.courseID, tags: [],
      pages: notebook.pages.map((page, index) => ({ id: page.id, number: index + 1, width: 612, height: 792, bookmark: page.bookmark ?? null, day: null, tags: [], text: page.text, image: image(pictures[index]) })),
      recordings: notebook.recordings, cards: notebook.cards,
    } }
  }
  let first = 0
  for (const notebook of notebooks) {
    const rev = await send(`/v1/notebooks/${notebook.id}/view`, view(notebook))
    if (notebook === notebooks[0]) first = rev
    const manifest = file(JSON.stringify({ id: notebook.id, title: notebook.title }))
    await send(`/v1/notebooks/${notebook.id}/backup`, () => ({ files: [manifest], doc: { schemaVersion: 2, modifiedAt: ago(notebook.days), files: { 'manifest.json': blob(manifest) } } }))
    say(`Sent ${notebook.title}`)
  }

  const clip = file(drawPage(['x^2 - 9 = 0'], { width: 620, height: 260 }))
  const mistake = (courseID: string, reason: string | null, latex: string, answer: string, days: number, due: number, more = {}) => ({
    id: randomUUID(), courseID, notebookID: null, pageID: null, latex, answer, reason, createdAt: ago(days), due: day(due), image: null, ...more,
  })
  const homework = (title: string, courseID: string | null, due: string | null, doneAt: string | null = null, more = {}) => ({ id: randomUUID(), courseID, title, due, doneAt, notebookID: null, pageID: null, ...more })
  const folders = file(JSON.stringify({ folders: courses.length }))
  await send('/v1/library', () => ({ files: [clip, folders], doc: {
    courses, files: { 'folders.json': blob(folders) },
    homework: [homework('p. 84 #1-9, factoring', functions, day(0), null, { notebookID: notebooks[0].id, pageID: quadratics[0].id }), homework('Limits worksheet', limits, day(1)), homework('Lab report on motion', physics, day(-2)),
      homework('Unit test review', functions, day(5)), homework('Read chapter 4', calculus, day(16)), homework('Bring a graphing calculator', null, null), homework('p. 71 #2-8', functions, day(-6), ago(7))],
    mistakes: [
      mistake(functions, 'careless', 'x^{2}-9=0', '$$x = -3 \\quad\\text{or}\\quad x = 3$$', 1, 0, { notebookID: notebooks[0].id, pageID: quadratics[0].id, image: image(clip) }),
      mistake(functions, 'method', '\\frac{x+1}{x-2} \\geq 0', '$x \\leq -1$ or $x > 2$', 3, 2),
      mistake(functions, 'concept', '\\begin{cases} x+y=5 \\\\ 2x-y=1 \\end{cases}', '$$\\begin{cases} x=2 \\\\ y=3 \\end{cases}$$', 8, -1),
      mistake(limits, 'concept', '\\lim_{x\\to 0} \\frac{\\sin 3x}{x}', '$$3$$', 2, 1), mistake(derivatives, 'careless', '\\frac{d}{dx}\\left(x^{3}\\ln(x)\\right)', '$$= 3x^{2}\\ln(x)+x^{2}$$', 5, 4),
      mistake(calculus, null, '\\int_{0}^{1} \\sqrt[3]{x}\\,dx', '', 9, 3),
    ],
  } }))
  say('Sent the courses, homework and wrong questions')

  let rev = first
  return {
    notebooks, quadratics,
    /** Writes one more line on the first page, as a pen would. */
    async write(line: string) {
      quadratics[0].lines.push(line)
      quadratics[0].text += `\n${line}`
      rev = await send(`/v1/notebooks/${notebooks[0].id}/view`, view(notebooks[0]), rev)
    },
  }
}

if (import.meta.main) {
  const [address, code] = process.argv.slice(2)
  if (!address || !code) {
    console.error('node tools/fake-ipad.ts <address> <pairing code> [--live]')
    process.exit(1)
  }
  const ipad = new IPad(address.replace(/\/$/, ''), randomUUID(), 'Sample iPad')
  ok(await ipad.pair(code))
  const isEmpty = ok(await ipad.ask('GET', '/v1/hello')).rev === 0
  // Made-up homework among somebody's own would be hard to tell apart.
  if (isEmpty) await sample(ipad)
  else {
    console.error('This server has notes already. Samples only go into an empty one, such as one with a DATA_DIR of its own.')
    process.exitCode = 1
  }
}

async function sample(ipad: IPad) {
  const notes = await fill(ipad, console.log)
  for (let i = 1; process.argv.includes('--live') && i <= 8; i++) {
    await new Promise(resolve => setTimeout(resolve, 5000))
    await notes.write(`${i} + ${i} = ${2 * i}`)
    console.log(`Wrote line ${i}`)
  }
}
