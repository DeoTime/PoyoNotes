import assert from 'node:assert/strict'
import { test } from 'node:test'
// @ts-ignore: the viewer is plain JavaScript
import { build, parse, Unsupported } from '../web/math.js'
// @ts-ignore
import { addDays, answerRuns, cloth, Courses, dueText, filesOf, findIn, groupHomework, lengthText, mathRuns, reasonName, searchCopy, timeText } from '../web/text.js'

type Tree = [string, Record<string, string>, ...(Tree | string)[]]

/** The tree in short, without attributes: mfrac(mn:1 mi:x). */
function short(tree: Tree | string): string {
  if (typeof tree === 'string') return tree
  const [name, , ...children] = tree
  return children.length === 1 && typeof children[0] === 'string' ? `${name}:${children[0]}` : `${name}(${children.map(short).join(' ')})`
}
const set = (source: string) => ((parse(source) as Tree)[2] as Tree).slice(2).map(node => short(node as Tree)).join(' ')
const find = (tree: Tree | string, text: string): Tree | undefined => typeof tree === 'string' ? undefined
  : tree[2] === text ? tree : tree.slice(2).map(child => find(child as Tree, text)).find(found => found)

test('what the app writes is set', () => {
  for (const [source, wanted] of [
    ['x^2-5x+6=0', 'msup(mi:x mn:2) mo:− mn:5 mi:x mo:+ mn:6 mo:= mn:0'],
    ['x = \\frac{-b \\pm \\sqrt{b^{2}-4ac}}{2a}', 'mi:x mo:= mfrac(mrow(mo:− mi:b mo:± msqrt(mrow(msup(mi:b mn:2) mo:− mn:4 mi:a mi:c))) mrow(mn:2 mi:a))'],
    ['\\sqrt[3]{8}', 'mroot(mn:8 mn:3)'],
    ['x^23', 'msup(mi:x mn:2) mn:3'],
    ['x_1^2', 'msubsup(mi:x mn:1 mn:2)'],
    ['f\'(x)', 'msup(mi:f mo:′) mo:( mi:x mo:)'],
    ['\\left|x\\right|', 'mrow(mo:| mrow(mi:x) mo:|)'],
    ['\\sin 2x', 'mi:sin mspace() mn:2 mi:x'],
    ['\\ln(2x)', 'mi:ln mo:( mn:2 mi:x mo:)'],
    ['\\log_{b} x', 'msub(mi:log mi:b) mspace() mi:x'],
    ['90^{\\circ}', 'msup(mn:90 mo:∘)'],
    ['3.14', 'mn:3.14'],
    ['\\text{No real solutions}', 'mtext:No real solutions'],
    ['x = 2 \\quad\\text{or}\\quad x = 3', 'mi:x mo:= mn:2 mspace() mtext:or mspace() mi:x mo:= mn:3'],
    ['\\int_0^1 x\\,dx', 'msubsup(mo:∫ mn:0 mn:1) mi:x mspace() mi:d mi:x'],
    ['\\sum_{n=1}^{\\infty}', 'munderover(mo:∑ mrow(mi:n mo:= mn:1) mi:∞)'],
    ['\\lim_{x\\to 0}', 'munder(mo:lim mrow(mi:x mo:→ mn:0))'],
    ['\\binom{n}{k}', 'mrow(mo:( mfrac(mi:n mi:k) mo:))'],
    ['\\mathbb{R}', 'mi:ℝ'], ['\\mathbf{v}', 'mi:𝐯'], ['\\vec{v}', 'mover(mi:v mo:→)'],
    ['\\not=', 'mo:≠'], ['\\pi', 'mi:π'], ['{n \\choose k}', null],
  ] as [string, string | null][]) {
    if (wanted === null) assert.throws(() => parse(source), Unsupported)
    else assert.equal(set(source), wanted, source)
  }
})

test('a minus is a sign or a subtraction by what is beside it', () => {
  const minus = (source: string) => find(parse(source) as Tree, '−')![1]
  assert.equal(minus('a-b').form, 'infix')
  for (const source of ['-b', '(-b)', '2\\cdot -b', 'x=-b', '|-b|', '\\left(-b\\right)', '\\frac{-b}{2}', '\\begin{cases}-b\\end{cases}']) {
    assert.equal(minus(source).form, 'prefix', source)
    assert.equal(minus(source).rspace, '0', source)
  }
})

test('systems and matrices', () => {
  const tree = parse('\\begin{cases} x+y=1 \\\\ x-y=3 \\end{cases}') as Tree
  assert.equal(short(tree), 'math(mrow(mrow(mo:{ mtable(mtr(mtd(mi:x mo:+ mi:y mo:= mn:1)) mtr(mtd(mi:x mo:− mi:y mo:= mn:3))))))')
  assert.equal(set('\\begin{pmatrix}1&0\\\\0&1\\end{pmatrix}'), 'mrow(mo:( mtable(mtr(mtd(mn:1) mtd(mn:0)) mtr(mtd(mn:0) mtd(mn:1))) mo:))')
  assert.equal(set('\\begin{aligned} y &= x \\\\[4pt] &= 2 \\end{aligned}'), 'mtable(mtr(mtd(mi:y) mtd(mo:= mi:x)) mtr(mtd() mtd(mo:= mn:2)))')
})

test('what can’t be set is refused, not guessed', () => {
  for (const source of ['', ' ', '\\frac{1}', '\\foo', 'x^', 'x^2^3', '{x', 'x}', '\\left(x', '\\begin{cases}x', '\\begin{tikz}\\end{tikz}', '\\', '\\href{javascript:alert(1)}{x}',
    '\\text{$x$}', 'a & b', '#', '\\constructor', '\\toString', '\\sqrt[3', '\\not', '{'.repeat(500), '\\sqrt'.repeat(400), 'x'.repeat(5001)]) {
    assert.throws(() => parse(source), Unsupported, source.slice(0, 40))
  }
})

test('hostile text stays text', () => {
  const made: string[] = []
  const page = {
    createTextNode: (text: string) => ({ text }),
    createElementNS: (space: string, name: string) => {
      assert.equal(space, 'http://www.w3.org/1998/Math/MathML')
      made.push(name)
      return { setAttribute: (key: string) => assert.match(key, /^(display|alttext|class|form|stretchy|fence|symmetric|lspace|rspace|mathvariant)$/), append() {} }
    },
  }
  build(parse('\\text{<img src=x onerror=alert(1)>}<script>'), page)
  assert.deepEqual(new Set(made), new Set(['math', 'mrow', 'mtext', 'mo', 'mi']))
})

test('formulas among words', () => {
  assert.deepEqual(mathRuns('So $x = 2$, and'), [{ text: 'So ' }, { math: 'x = 2', display: false }, { text: ', and' }])
  assert.deepEqual(mathRuns('$$x$$'), [{ math: 'x', display: true }])
  assert.deepEqual(mathRuns('It cost $5 and $6'), [{ text: 'It cost $5 and $6' }])
  assert.deepEqual(mathRuns('\\$5 \\(x\\) \\[y\\]'), [{ text: '$5 ' }, { math: 'x', display: false }, { text: ' ' }, { math: 'y', display: true }])
  assert.deepEqual(mathRuns('$$ $$ $x\n$'), [{ text: '$$ $$ $x\n$' }])
  assert.deepEqual(answerRuns('x = \\frac{1}{2}'), [{ math: 'x = \\frac{1}{2}', display: true }])
  assert.deepEqual(answerRuns('no solution'), [{ text: 'no solution' }])
})

test('homework by when it is due', () => {
  const item = (title: string, due: string | null, doneAt: string | null = null) => ({ title, due, doneAt })
  const groups = groupHomework([item('later', '2027-01-20'), item('none', null), item('today', '2027-01-08'), item('b', '2027-01-07'), item('a', '2026-12-31'),
    item('week', '2027-01-14'), item('done', '2027-01-01', '2027-01-02T10:00:00Z')], '2027-01-08')
  assert.deepEqual(groups.map((group: any) => [group.name, group.items.map((item: any) => item.title).join()]),
    [['Overdue', 'a,b'], ['Today', 'today'], ['This Week', 'week'], ['Later', 'later'], ['No Date', 'none'], ['Done', 'done']])
  assert.equal(addDays('2027-02-27', 2), '2027-03-01')
  assert.equal(dueText('2027-01-08', '2027-01-08'), 'Due today')
  assert.equal(dueText('2027-01-09', '2027-01-08'), 'Due tomorrow')
  assert.match(dueText('2027-01-02', '2027-01-08'), /^Overdue since /)
  assert.equal(dueText(null, '2027-01-08'), 'No date')
})

test('courses, units and a loop', () => {
  const folder = (id: string, parentID: string | null, order = 0) => ({ id, name: id, color: 'moss', parentID, order })
  const courses = new Courses([folder('unit', 'maths'), folder('maths', null, 2), folder('physics', null, 1), folder('part', 'unit'), folder('lost', 'gone')])
  assert.deepEqual(courses.top.map((course: any) => course.id), ['lost', 'physics', 'maths'])
  assert.equal(courses.of('part').id, 'maths')
  assert.equal(courses.of('nothing'), null)
  assert.equal(courses.path('part'), 'maths › unit › part')
  assert.deepEqual(courses.inside('maths').map((unit: any) => unit.id), ['unit'])
  assert.ok(courses.holds('maths', 'part') && !courses.holds('physics', 'part'))
  const loop = new Courses([folder('a', 'b'), folder('b', 'a')])
  assert.ok(loop.of('a') && loop.path('a') && !loop.holds('c', 'a') && loop.top.length >= 0)
})

test('small words and colours', () => {
  assert.equal(cloth('cobalt'), '#2F4DA0')
  assert.equal(cloth('#abcdef'), '#abcdef')
  for (const odd of ['red;background:url(x)', 'constructor', undefined, null]) assert.equal(cloth(odd), '#56606B')
  assert.equal(reasonName('careless'), 'Careless')
  assert.equal(reasonName('brand new'), 'brand new')
  assert.equal(lengthText(61.5), '1:02')
  assert.equal(lengthText(3725), '1:02:05')
  assert.equal(timeText(new Date(1000), new Date(2000)), 'just now')
})

test('searching the copy on this computer', () => {
  const notebooks = [{ id: 'n', view: { title: 'Quadratics', pages: [{ id: 'p', number: 1, text: 'The parabole élégante opens up' }], recordings: [{ id: 'r', title: 'Talk', text: 'about parabolas' }], cards: [] } },
    { id: 'gone', view: { title: 'Parabolas', deletedAt: '2027-01-01T00:00:00Z', pages: [] } }]
  const library = { mistakes: [{ id: 'm', latex: 'x^2', answer: 'a parabola', notebookID: 'n' }], homework: [{ id: 'h', title: 'Read' }] }
  assert.deepEqual(searchCopy('parab', notebooks, library).map((found: any) => found.kind), ['page', 'recording', 'mistake'])
  assert.deepEqual(findIn('The parabole élégante', 'ELEG'), [{ text: 'The parabole ', hit: false }, { text: 'élégante', hit: true }])
  assert.equal(findIn('unstable', 'table'), null, 'only from the start of a word')
  assert.equal(findIn('one two', 'one three'), null)
  assert.equal(findIn('x', '"*'), null)
  assert.ok(findIn(`${'word '.repeat(200)}target ${'word '.repeat(200)}`, 'target').length <= 5)
  const files = filesOf([{ view: { pages: [{ image: { sha256: 'a' } }, { image: null }], cards: [{ front: { image: { sha256: 'b' } }, back: {} }] } }], { mistakes: [{ image: { sha256: 'a' } }] })
  assert.deepEqual([...files], ['a', 'b'])
})
