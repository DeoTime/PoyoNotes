import assert from 'node:assert/strict'
import { test } from 'node:test'
import { checkLines } from '../src/lines.ts'

/** Lines as "latex ## words". */
const lines = (...work: string[]) => work.map(line => { const [latex, words = ''] = line.split('##'); return { latex: latex.trim(), words: words.trim() } })
const SHORT = { s: 'start', f: 'follows', w: 'wrong', u: 'unchecked' }

/** Each row is a letter for every line, s(tart), f(ollows), w(rong) or u(nchecked), and the lines. */
function table(name: string, rows: [string, ...string[]][]) {
  test(name, () => {
    for (const [wanted, ...work] of rows) {
      const got = checkLines(lines(...work))
      assert.deepEqual(got.map(line => line.status), [...wanted].map(c => SHORT[c as keyof typeof SHORT]), `${work.join('  |  ')}\n${JSON.stringify(got, null, 1)}`)
    }
  })
}

table('steps that hold', [
  ['sfff', 'x^2-5x+6=0', '(x-2)(x-3)=0', 'x=2 \\text{ or } x=3', 'x=3, x=2'],
  ['sf', 'x^2=4', 'x=\\pm 2'],
  ['sf', 'x+1=x+6', '1=6'],
  ['sfff', '\\frac{x}{2}+\\frac{x}{3}=5', '3x+2x=30', '5x=30', 'x=6'],
  ['sf', 'x^2-4x+2=0', 'x=2\\pm\\sqrt{2}'],
  ['sfff', 'x^2-6x+7=0', '(x-3)^2=2', 'x-3=\\pm\\sqrt{2}', 'x=3\\pm\\sqrt{2}'],
  ['sff', 'x^2-5x+6=0', 'x=\\frac{5\\pm\\sqrt{25-24}}{2}', '=\\frac{5\\pm 1}{2}'],
  ['sf', '2(x+1)=2x+2', '0=0'],
  ['sf', 'x^2-5x+6=0', 'x_1=2, x_2=3'],
  ['sf', 'x^3=8', 'x=2'],
  ['sff', '1.5x+2.25=6', '1.5x=3.75', 'x=2.5'],
  ['s', '2x=4 \\Rightarrow x=2'],
  ['sf', '2x=4', '\\therefore x=2'],
  ['sf', '\\left|x-1\\right|=2', 'x=3 \\text{ or } x=-1'],
  ['sff', '2\\pi r=10', '\\pi r=5', 'r=\\frac{5}{\\pi}'],
])

table('steps that don’t', [
  ['swf', '2x+3=7', '2x=10', 'x=5'],
  ['swff', '2(x-3)=8', '2x-3=8', '2x=11', 'x=5.5'],
  ['sw', 'x^2=3x', 'x=3'],
  ['sfw', 'x^2-5x+6=0', '(x-2)(x-3)=0', 'x=-2, x=-3'],
  ['sw', '3(x+2)+4', '=3x+2+4'],
  ['sw', '3x=7', 'x=2.43'],
  ['sw', 'x=\\frac{10}{2}', '=6'],
  ['sw', 'x=\\frac{10}{2}', 'x=\\frac{10}{2}=6'],
  ['sw', '3+4\\cdot 2', '=7\\cdot 2'],
  ['w', '5+3=9'],
  ['sw', '2x+3=7', 'x+3=7-3=4'],
  ['sw', 'x^2-5x+6=0', 'x=2, x=3, x=5'],
  ['suw', '\\sqrt{x}=x-2', 'x=(x-2)^2', '(x-1)(x+4)=0'],
  ['sw', '\\log_{2}(x+3)=4', 'x=12'],
])

table('one case at a time', [
  ['sff', 'x^2=4', 'x=2', 'x=-2'],
  ['sw', 'x^2=4', 'x=2'],
  ['suu', 'x^2=4', 'x=2', '## since x > 0'],
  ['su', 'x^2=4', 'x=2 ## x is a length'],
  ['usu', '## Let x > 0 be the width', 'x^2=4', 'x=2'],
  ['suf', 'x^2=4', 'x=2', 'x=2 \\text{ or } x=-2'],
  ['sffff', 'x^2-5x+6=0', 'x-2=0', 'x=2', 'x-3=0', 'x=3'],
  ['sfffw', 'x^2-5x+6=0', 'x-2=0', 'x=2', 'x-3=0', 'x=-3'],
  // Both were found, and one was then ruled out.
  ['sfu', 'x^2=9', 'x=3 \\text{ or } x=-3', 'x=3'],
  // A length has no negative value.
  ['sfu', 'c^2=5^2+12^2', 'c^2=169', 'c=13'],
  ['sff', '2\\sin^2 x-\\sin x=0', '\\sin x=0', '\\sin x=\\frac{1}{2}'],
  ['suffff', '|x-4|=2x+1', 'x-4=2x+1', 'x=-5', 'x-4=-(2x+1)', '3x=3', 'x=1'],
])

table('values let in on the way', [
  ['su', '\\frac{x^2-1}{x-1}=0', 'x^2-1=0'],
  ['suf', '\\frac{x^2-1}{x-1}=0', 'x^2-1=0', 'x=-1'],
  // Right as a step, but not as an answer: the next line may rule it out.
  ['suu', '\\frac{x^2-1}{x-1}=0', 'x^2-1=0', 'x=1 \\text{ or } x=-1'],
  ['suffff', '\\sqrt{x}=x-2', 'x=(x-2)^2', 'x^2-5x+4=0', '(x-1)(x-4)=0', 'x=1, x=4', 'x=4'],
])

table('never called wrong', [
  ['su', '\\sqrt{x}=x-2', 'x=(x-2)^2'],
  ['sf', 'y=2x+3', '2x=y-3'],
  ['uu', '2x<4', 'x<2'],
  ['su', '3x=7', 'x=2.33'],
  ['su', '\\frac{2}{3}', '=0.66'],
  ['su', 'x^2=4', 'x=2,3'],
  ['su', 'x=2', 'y=3'],
  ['uu', '\\int x\\,dx', '=x^2'],
  ['su', 'x^2+3x', '2x+3'],
  ['su', '\\sqrt{x^2}', '=x'],
  ['su', '\\sin x=\\frac{1}{2}', 'x=30'],
  ['su', 'x^2=50', 'x=\\pm 7'],
  ['su', 'x+3=7', '=4'],
  ['suufff', 'x+y=5', 'x-y=1', '2x=6', 'x=3', 'x+2=5', '=5'],
  ['suu', 'y=x^2-4', '5=x^2-4', '0=x^2-4'],
  ['suuff', 'x^2=x+1', 'x^3=x\\cdot x^2', '=x(x+1)', '=x^2+x', '=x+x^2'],
  ['sfuf', '2x+3=7', 'x=2', 'x^2-9=0', 'x=\\pm 3'],
  ['suuf', '\\sqrt{x+2}=x', 'x=2, x=-1', '\\sqrt{-1+2}=-1', 'x=2'],
  ['su', 'x^2+1=0', 'x^2+2=0'],
])

table('equations that aren’t polynomials', [
  ['sf', '2\\sin x=1', '\\sin x=\\frac{1}{2}'],
  ['su', '2\\sin x=1', '\\sin x=2'],
  ['sfff', '4^{x}=8', '2^{2x}=2^{3}', '2x=3', 'x=\\frac{3}{2}'],
  ['sff', 'e^{2x}=5', '2x=\\ln 5', 'x=\\frac{\\ln 5}{2}'],
  ['sf', 'x+\\sqrt{x}=2', '2x+2\\sqrt{x}-4=0'],
])

table('what can’t be read', [
  ['suu', '2x+3=7', '2x>1', 'x=9'],
  ['suuf', '2x+3=7', '', '2x=10', 'x=5'],
  ['sfuu', '2x+3=7', '2x=4', '## now for the other one', 'x=9'],
  ['sf', '2x+3=7 ## subtract 3 from both sides', '2x=4'],
  ['sw', '2x+3=7 ## subtract 3 from both sides', '2x=10 ## then divide by 2'],
  ['su', '2x+3=7', '2x=10 ## suppose instead'],
])

table('a letter that is worked out more than once', [
  ['suu', 'A=5\\times4=20', 'A=\\frac12(3)(4)=6', 'A=20+6=26'],
  ['suf', 'A=5\\times4=20', 'A=\\frac12(3)(4)=6', 'A=6'],
  ['su', 'm=\\frac{5-1}{3-1}=2', 'm=\\frac{3-4}{3-1}=-\\frac12'],
  ['sfffu', '0=x^2-4x+3', '0=(x-1)(x-3)', 'x=1', 'x=3', 'x=\\frac{1+3}{2}=2'],
  ['suuu', 'x=0', 'y=2', 'x=1', 'y=5'],
  ['sfuuuu', '2x+1=7', 'x=3', 'x=0', 'y=2', 'x=1', 'y=5'],
  ['suu', 'x=3', 'x=5', 'x=-1'],
  // Still slips.
  ['sfw', '2x+1=7', 'x=3', 'x=5'],
  ['sffw', '2x+1=7', '2x=6', 'x=6/2', 'x=4'],
  ['sw', '2x+1=7', 'x=8/2'],
  ['sw', 'x=\\frac{10}{2}', 'x=6'],
  ['sw', 'x=\\frac{10}{2}', '=\\frac{12}{2}'],
  ['sfw', 'x^2-5x+6=0', 'x=\\frac{5\\pm 1}{2}', 'x=\\frac{5\\pm 3}{2}'],
])

table('several problems on a page', [
  ['sffuff', '2x+1=7', '2x=6', 'x=3', '3x=12', 'x=\\frac{12}{3}', 'x=4'],
  // A new equation isn't blamed for what was wrong, dropped or rounded before it.
  ['swfuf', '2x+3=7', '2x=10', 'x=5', '3x=12', 'x=4'],
  ['sffuf', 'x^2-5x+6=0', 'x=2', 'x=3', '3x=12', 'x=4'],
  ['sfuff', 'x=5.8\\times 8.9', 'x=51.62', 'x^2-x=0', 'x(x-1)=0', 'x=0, x=1'],
  ['sfffuuf', '0=x^2-4x+3', '0=(x-1)(x-3)', 'x=1', 'x=3', 'x=\\frac{1+3}{2}=2', '5x=20', 'x=4'],
  // What an earlier problem came to proves nothing about this one.
  ['sfuu', '2x=4', 'x=2', 'x^2-5x+6=0', 'x=2'],
  ['sfffu', 'x^2-5x+6=0', 'x=2', 'x=3', '2x=4', 'x=3'],
  ['sfufw', '2x+1=7', 'x=3', '3x=12', 'x=4', 'x=7'],
  // Nor is an angle held to what its letter was in an earlier problem.
  ['sfuuu', '2x+1=7', 'x=3', '\\cos x=\\frac{7^2+12^2-8^2}{2(7)(12)}', 'x=\\cos^{-1}(\\frac{43}{56})', 'x=40'],
  ['sfuuu', 'x^2+3=0', 'x^2=-3', '\\cos x=\\frac{9^2+6^2-12^2}{2(9)(6)}', 'x=\\cos^{-1}(-\\frac{1}{4})', 'x=104'],
])

table('what is never said to follow', [
  ['suff', 'x^2+11x+24=0', '(x+3)(x+3)=0', 'x=-3', 'x=-8'],
  ['su', 'x=-3', 'x=\\frac{0-3}{7-7}=-3'],
  ['su', '3x=10', 'x=3.4=\\frac{10}{3}'],
  ['u', '\\frac{1}{0}=\\frac{1}{0}'],
])

/** Each row is words that the reason for the last line has, and the lines. */
function reasons(name: string, status: string, rows: [string, ...string[]][]) {
  test(name, () => {
    for (const [wanted, ...work] of rows) {
      const got = checkLines(lines(...work)).at(-1)!
      assert.equal(got.status, status, `${work.join('  |  ')}: ${got.reason}`)
      assert.match(got.reason, new RegExp(wanted), work.join('  |  '))
    }
  })
}

reasons('a wrong answer isn’t a rounded one', 'wrong', [
  ['equal', '0.5\\times4=12'], ['equal', '3.5\\times2=9'], ['equal', '0.2(50)=100'], ['equal', '0.15\\times200=300'], ['equal', '0.5\\times1=1'], ['equal', '7\\times9=63.63'],
  ['equal', '3.5\\times2=10'], ['equal', '0.34\\times1000=400'], ['equal', '23\\times17=5\\times10^2'], ['equal', '1.6\\times10^{-19}\\times3=6\\times10^{-19}'],
  ['solutions', 'x=3.5\\times2', 'x=9'], ['solutions', 'A=1000(1.05)^{10}', 'A=5'], ['solutions', '15=0.2x', 'x=15/0.2', 'x=3'], ['solutions', 'x=\\sin^{-1}(0.5)', 'x=60'],
  ['solutions', 'x=3.2\\times4', 'x=13.8'],
])

reasons('rounded right', 'unchecked', [
  ...['1.3\\times1.5=2', '3.5\\times2.5=9', '1.2\\times1.3=1.6', '1.2\\times1.3=1.5', '45\\pi=141.37', '\\frac{2}{3}=0.66', '\\pi\\approx 3.14'].map((line): [string, string] => ['right once rounded', line]),
  ['right once rounded', 'V=45\\pi', 'V=141.37'], ['right once rounded', 'V=45\\pi', 'V=141'], ['right once rounded', 'V=45\\pi', 'V=141', 'V=141.4'],
  // To one digit.
  ['right once rounded', '3.2\\times10^8\\times1.67=5\\times10^8'], ['right once rounded', '1.6\\times10^{-19}\\times3=5\\times10^{-19}'], ['right once rounded', 'x=23\\times17', '=4\\times10^2'],
  ['right once rounded', '0.35x=12', 'x=34'], ['right once rounded', '3.9x=-2.6', 'x=-0.67'], ['one of the solutions, once rounded', 'x^2=50', 'x=7.07'],
])

reasons('only close', 'unchecked', [
  ['close to the line above', 'V=45\\pi', 'V=141.73'], ['close to the line above', 'x=\\frac{12}{5}', 'x=2.5'], ['close to the line above', '2.5x=10', 'x=3.9'], ['close to the line above', 'V=45\\pi', 'V=141.73', 'V=141.7'],
  ['close to the line above', 'A=1000(1.05)^{10}', 'A=1600'], ['close to the line above', '\\sqrt{2}', '=1.42'], ['sides are close', '45\\pi=141.73'], ['sides are close', '2.4\\times1=2'],
  ['sides are close', '0.34\\times1000=300'], ['close to the line above', 'x=7.16\\times51.6', 'x=400'],
])

table('angles', [
  ['su', 'x=\\sin^{-1}(0.6)', 'x=37'],
  ['su', 'x=\\tan^{-1}(\\frac{3}{4})', 'x=37'],
  ['suu', 'x=\\sin^{-1}(\\frac{1}{2})', 'x=30', 'x=150'],
  ['su', '\\tan x=\\frac{3}{4}', 'x=37'],
  // An equation whose solution isn't a whole number may be answered with one.
  ['su', '2^x=20', 'x=4'],
  ['sw', '2^x=20', 'x=5'],
])

test('it says which line, and what is missing', () => {
  const [, , third] = checkLines(lines('2x+3=7', '2x=10', '2x=4'))
  assert.deepEqual([third.status, third.from], ['follows', 0])
  assert.match(checkLines(lines('x^2=3x', 'x=3'))[1].reason, /x = 0/)
  assert.match(checkLines(lines('\\frac{x^2-1}{x-1}=0', 'x^2-1=0'))[1].reason, /x = 1/)
  assert.equal(checkLines(lines('2x+3=7', '2x=10'))[1].from, 0)
})

/** The same numbers every time, so a failure can be found again. */
function random(seed: number) {
  return (low: number, high: number) => {
    seed = (seed * 1103515245 + 12345) % 2147483648
    return low + Math.floor(seed / 2147483648 * (high - low + 1))
  }
}
const signed = (n: number) => (n < 0 ? `-${-n}` : `+${n}`)

test('made-up work, right and wrong', () => {
  const pick = random(7)
  for (let i = 0; i < 1500; i++) {
    const p = pick(-9, 9), q = pick(-9, 9), a = pick(1, 4), k = pick(-6, 6), m = pick(-9, 9)
    const square = `${a}x^2${signed(-a * (p + q))}x${signed(a * p * q)}=0`, factors = (p: number, q: number) => `${a}(x${signed(-p)})(x${signed(-q)})=0`
    const moved = `${a}x^2${signed(-a * (p + q) + k)}x${signed(a * p * q + m)}=${k}x${signed(m)}`
    const right = [[moved, square, factors(p, q), `x=${p}, x=${q}`], [square, factors(p, q), `x${signed(-p)}=0`, `x=${p}`, `x=${q}`], [`x=${p}, x=${q}`, factors(q, p), moved]]
    for (const work of right) assert.ok(checkLines(lines(...work)).slice(1).every(line => line.status === 'follows'), work.join(' | '))
    if (p === q) continue
    // One root's sign is wrong.
    const slip = [moved, square, factors(-p, q)], kept = -p === q || p === 0
    if (!kept) assert.equal(checkLines(lines(...slip))[2].status, 'wrong', slip.join(' | '))
    // One is left out, or doesn't belong.
    assert.equal(checkLines(lines(square, `x=${p}`))[1].status, 'wrong', `${square} | x=${p}`)
    const extra = [p, q].includes(k) ? undefined : [square, `x=${p}, x=${q}, x=${k}`]
    if (extra) assert.equal(checkLines(lines(...extra))[1].status, 'wrong', extra.join(' | '))
  }
})

test('there is an answer for every line, whatever it is', () => {
  const long = (s: string, n: number) => s.repeat(n)
  const hostile = ['', '=', '==', '\\', '{', '}}}', '^', '\\pm', '\\pm\\pm', long('(', 1900), long('x=', 400), long('x=1,', 300), long('\\text{ or }', 100), long('\\Rightarrow x=1', 60),
    '(x+1)^{16}(x-1)^{16}=0', 'x^8+x-999999999999999999999999=0', '\\frac{1}{0}=x', 'x=\\frac{1}{0}', '=\\frac{1}{0}', '__proto__', 'constructor=1', '\u0000', '😀', '9^{9^{9}}=x',
    '\\sqrt{-1}=x', '\\left|x\\right|=\\left|x\\right|', '#=1']
  for (let i = 0; i < hostile.length; i++) {
    const work = Array.from({ length: 30 }, (_, k) => hostile[(i + k * (i + 1)) % hostile.length])
    const start = performance.now(), got = checkLines(lines(...work))
    assert.equal(got.length, 30)
    assert.ok(got.every(line => line.status in { start: 1, follows: 1, wrong: 1, unchecked: 1 }))
    assert.ok(performance.now() - start < 2000)
  }
  const wide = Array.from({ length: 80 }, (_, k) => `x^8-${k + 1}x^7+3x^5-\\sqrt{2}x^2=${k}`)
  const start = performance.now()
  assert.equal(checkLines(lines(...wide)).length, 80)
  assert.equal(checkLines(lines(...wide.map(line => line.replace('\\sqrt{2}', '2')))).length, 80)
  assert.ok(performance.now() - start < 8000, `${performance.now() - start} ms`)
  assert.deepEqual(checkLines([]), [])
})
