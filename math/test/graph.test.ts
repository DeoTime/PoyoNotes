import assert from 'node:assert/strict'
import { test } from 'node:test'
import { attempt } from '../src/check.ts'
import { derivative, graph } from '../src/graph.ts'
import { parseValue } from '../src/latex.ts'
import { ONE } from '../src/number.ts'

const drawn = (source: string) => {
  const got = graph(source)
  assert.ok('code' in got, `${source}: ${JSON.stringify(got)}`)
  return got
}

test('what is read becomes a program', () => {
  const rows: [string, string, string?, string[]?][] = [
    ['y=ax^2+bx+c', '$a x 2 ^ * $b x * + $c +', 'x', ['a', 'b', 'c']],
    ['f(x)=\\frac{1}{x-2}', '1 x 2 - /'],
    ['f\\left(x\\right)=2x', '2 x *'],
    ['sin(x)', 'x sin'], ['xsin(x)', 'x x sin *'], ['sin 2x', '2 x * sin'], ['asin(x)', 'x arcsin'], ['\\sin^{-1}(x)', 'x arcsin'],
    ['sqrt(x-1)', 'x 1 - sqrt'], ['√(x-1)', 'x 1 - sqrt'], ['cbrt(x)', 'x 3 root'], ['\\sqrt[3]{x}', 'x 3 root'],
    ['x^(1/3)', 'x 1 3 rootq'], ['x^{2/3}', 'x 2 3 rootq'], ['x^{\\frac{2}{6}}', 'x 1 3 rootq'], ['x^{-2/3}', '1 x 2 3 rootq /'], ['x^{\\frac{1}{2}}', 'x 1 2 / ^'],
    ['x^12', 'x 12 ^'], ['x^-1', 'x 1 neg ^'], ['x²', 'x 2 ^'], ['0.05x', '0.05 x *'],
    ['log(x)', 'x ln 10 ln /'], ['log_2(x)', 'x ln 2 ln /'], ['e^(2x)', '2 x * exp'],
    ['abs(x)-2', 'x abs 2 -'], ['y=|x-1|', 'x 1 - abs'], ['cos(pi x)', 'pi x * cos'],
    ['h=-5t^2+20t', '5 x 2 ^ * neg 20 x * +', 't'],
    ['P=100e^{rt}', '100 $r x * exp *', 't', ['r']],
    ['r=2\\theta', '2 x *', '\\theta'],
    ['x=5t+2', '5 x * 2 +', 't'],
    ['2x+1=y', '2 x * 1 +'],
    ['x^2-5x+6=0', 'x 2 ^ 5 x * - 6 + 0 -'],
    ['x=3', 'x 3 -'], ['y=3', '3'], ['y=c', '$c', 'x', ['c']],
    ['n^2-5n+6', 'x 2 ^ 5 x * - 6 +', 'n'],
    ['v_0t', '$v_0 x *', 't', ['v_0']],
  ]
  for (const [source, code, x = 'x', letters = []] of rows) {
    const got = drawn(source)
    assert.deepEqual([got.code, got.x, got.letters], [code, x, letters], source)
    // The LaTeX it gives back says the same, so it can be edited later.
    assert.deepEqual(drawn(got.latex), got, source)
  }
})

test('what can’t be drawn says why', () => {
  for (const source of ['x^2+y^2=1', 'y>x>1', 'x^2>4', 'x>3', 'f(x)<2', '1<y<2', 'y>xy', 'y>', 'y\\ne x', 'y=x>2', "y'=y", 'y=1/2x', 'g(x)=f(x)+1', 'y=x=2', 'y=xy', '', 'sinh(x)', '(x', 'y=\\frac{1}{0', 'x^', '\\int x', 'abcdhkmnpx', long('x+', 1200)]) {
    const got = graph(source)
    assert.ok('reason' in got && got.reason.length > 5, `${source}: ${JSON.stringify(got)}`)
    assert.doesNotMatch(got.reason, /check/)
  }
})
const long = (s: string, n: number) => s.repeat(n)

/** The app's evaluator, in few words. */
function run(code: string, x: number, letters: Record<string, number>): number {
  const stack: number[] = [], pop = () => { assert.ok(stack.length, code); return stack.pop()! }
  const one: Record<string, (a: number) => number> = {
    neg: a => -a, abs: Math.abs, sqrt: Math.sqrt, sin: Math.sin, cos: Math.cos, tan: Math.tan, sec: a => 1 / Math.cos(a), csc: a => 1 / Math.sin(a), cot: a => 1 / Math.tan(a),
    arcsin: Math.asin, arccos: Math.acos, arctan: Math.atan, ln: Math.log, exp: Math.exp,
  }
  const two: Record<string, (a: number, b: number) => number> = {
    '+': (a, b) => a + b, '-': (a, b) => a - b, '*': (a, b) => a * b, '/': (a, b) => a / b, '^': (a, b) => a ** b,
    root: (a, n) => (a < 0 && n % 2 ? -((-a) ** (1 / n)) : a ** (1 / n)),
  }
  for (const word of code.split(' ')) {
    if (word === 'x') stack.push(x)
    else if (word === 'pi') stack.push(Math.PI)
    else if (word === 'e') stack.push(Math.E)
    else if (word.startsWith('$')) stack.push(letters[word.slice(1)])
    else if (word in one) stack.push(one[word](pop()))
    else if (word === 'rootq') { const q = pop(), p = pop(), a = pop(), r = Math.abs(a) ** (p / q); stack.push(a < 0 && p % 2 ? -r : r) }
    else if (word in two) { const b = pop(); stack.push(two[word](pop(), b)) }
    else { assert.match(word, /^\d+(\.\d+)?$/, code); stack.push(Number(word)) }
  }
  assert.equal(stack.length, 1, code)
  return stack[0]
}

test('the program gives the values the checker works out', () => {
  let seed = 11
  const pick = (n: number) => { seed = (seed * 1103515245 + 12345) % 2147483648; return Math.floor(seed / 2147483648 * n) }
  const make = (depth: number): string => {
    if (!depth) return ['x', 'x', 'a', String(1 + pick(12)), `${pick(9)}.${1 + pick(9)}`, '\\pi', 'e'][pick(7)]
    const a = make(depth - 1), b = make(pick(depth))
    return [
      () => `(${a})+(${b})`, () => `(${a})-(${b})`, () => `(${a})\\cdot(${b})`, () => `\\frac{${a}}{${b}}`, () => `(${a})^{${pick(4)}}`, () => `(${a})^{-${1 + pick(3)}}`,
      () => `\\sqrt{${a}}`, () => `\\sqrt[3]{${a}}`, () => `(${a})^{\\frac{${1 + pick(4)}}{${2 + pick(4)}}}`, () => `-(${a})`, () => `\\left|${a}\\right|`, () => `e^{${a}}`, () => `2^{${b}}`,
      () => `\\${['sin', 'cos', 'tan', 'sec', 'csc', 'cot', 'arcsin', 'arccos', 'arctan', 'ln'][pick(10)]}(${a})`,
    ][pick(14)]()
  }
  let compared = 0
  for (let i = 0; i < 4000; i++) {
    const source = make(1 + pick(4))
    let node
    try { node = parseValue(source) } catch { continue }
    const { code, x, letters } = drawn(source)
    for (const [n, m] of [[7, 3], [-13, 5], [29, -11]]) {
      const real = (v: number) => ({ v: BigInt(v) * ONE / 8n, e: 0n })
      const at = new Map([['x', real(n)], ['a', real(m)]]), exact = attempt(node, at)
      if (typeof exact === 'string') continue
      const wanted = Number(exact.v >> 128n) / 2 ** 128
      const got = run(code, (x === 'a' ? m : n) / 8, Object.fromEntries(letters.map(name => [name, (name === 'a' ? m : n) / 8])))
      if (Math.abs(wanted) > 1e12 || Math.abs(wanted) < 1e-9) continue
      assert.ok(Math.abs(got - wanted) <= 1e-6 * Math.abs(wanted) + 1e-9, `${source} at ${n}/8, ${m}/8: ${code} gives ${got}, not ${wanted}`)
      compared++
    }
  }
  assert.ok(compared > 3000, `only ${compared}`)
})

test('an inequality says which side it means', () => {
  const rows: [string, string, string][] = [
    ['y>x', '>', 'x'], ['y<2x+1', '<', '2 x * 1 +'], ['y<=x^2', '<=', 'x 2 ^'], ['y≥x', '>=', 'x'], ['y\\leq x', '<=', 'x'], ['y\\geqslant 3', '>=', '3'],
    ['x>y', '<', 'x'], ['x^2\\le y', '>=', 'x 2 ^'], ['y\\lt ax', '<', '$a x *'],
  ]
  for (const [source, side, code] of rows) {
    const got = drawn(source)
    assert.deepEqual([got.side, got.code], [side, code], source)
    assert.deepEqual(drawn(got.latex), got, source)
  }
  assert.ok(!('side' in drawn('y=x')))
})

test('derivatives are written as anyone would', () => {
  const rows: [string, string][] = [
    ['y=x^2', "y'=2x"], ['y=ax^2+bx+c', "y'=2ax+b"], ['f(x)=x^3-3x', "f'(x)=3x^{2}-3"], ['h=-4.9t^2+20t', "h'=-9.8t+20"], ['y=5', "y'=0"], ['sin(2x)', "y'=2\\cos(2x)"],
    ['y=\\frac{1}{x}', "y'=-\\frac{1}{x^{2}}"], ['y=sqrt(x)', "y'=\\frac{1}{2\\sqrt{x}}"], ['y=x^(1/3)', "y'=\\frac{1}{3x^{\\frac{2}{3}}}"], ['y=ln(x)', "y'=\\frac{1}{x}"],
    ['y=e^(3x)', "y'=3e^{3x}"], ["f'(x)=2x", "f''(x)=2"], ['y=xsin(x)', "y'=\\sin(x)+x\\cos(x)"], ['y=cos(x)', "y'=-\\sin(x)"],
  ]
  for (const [source, wanted] of rows) {
    const got = derivative(source)
    assert.ok('code' in got, `${source}: ${JSON.stringify(got)}`)
    assert.equal(got.latex, wanted, source)
    assert.deepEqual(drawn(got.latex).code, got.code, source)
  }
  for (const source of ['x^2=4', 'y>x', '', "f'''(x)=x"]) assert.ok('reason' in derivative(source), source)
})

test('a derivative keeps to the axis of its function', () => {
  const chain = (source: string) => {
    const first = derivative(source)
    assert.ok('code' in first, source)
    const second = derivative(first.latex, first.x)
    assert.ok('code' in second, source)
    return [first.x, first.code, second.x, second.code]
  }
  assert.deepEqual(chain('y=tx'), ['x', '$t', 'x', '0'])
  assert.deepEqual(chain('y=n^2/2'), ['n', 'x', 'n', '1'])
})

/** Whole numbers from 0 up to but not including `n`, the same ones every time. */
function random(seed: number): (n: number) => number {
  return n => {
    seed = (seed + 0x6d2b79f5) | 0
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return Math.floor(((t ^ (t >>> 14)) >>> 0) / 4294967296 * n)
  }
}

test('a derivative is the slope of its function', () => {
  const pick = random(3)
  const make = (depth: number): string => {
    if (!depth) return ['x', 'x', 'x', 'a', String(1 + pick(9)), `${pick(4)}.${1 + pick(9)}`, '\\pi', 'v_0'][pick(8)]
    const a = make(depth - 1), b = make(pick(depth))
    return [
      () => `(${a})+(${b})`, () => `(${a})-(${b})`, () => `(${a})\\cdot(${b})`, () => `\\frac{${a}}{${b}}`, () => `(${a})^{${pick(5)}}`, () => `(${a})^{-${1 + pick(3)}}`,
      () => `\\sqrt{${a}}`, () => `\\sqrt[3]{${a}}`, () => `(${a})^{\\frac{${1 + pick(4)}}{${2 + pick(4)}}}`, () => `-(${a})`, () => `\\left|${a}\\right|`, () => `e^{${a}}`, () => `2^{${b}}`,
      () => `(${a})^{${b}}`, () => `\\${['sin', 'cos', 'tan', 'sec', 'csc', 'cot', 'arcsin', 'arccos', 'arctan', 'ln'][pick(10)]}(${a})`,
    ][pick(15)]()
  }
  let compared = 0
  const refused: string[] = []
  for (let i = 0; i < 6000; i++) {
    const source = `f(x)=${make(1 + pick(3))}`, whole = graph(source)
    if (!('code' in whole)) continue
    const slope = derivative(source)
    if (!('code' in slope)) { refused.push(`${source}: ${slope.reason}`); continue }
    const letters = { a: 1.3, v_0: 0.7 }
    for (const x of [0.37, 1.21, -0.83, 2.9]) {
      const f = (by: number) => run(whole.code, x + by, letters), h = 1e-4
      const [near, far] = [(f(h) - f(-h)) / (2 * h), (f(2 * h) - f(-2 * h)) / (4 * h)], got = run(slope.code, x, letters)
      // Only where the slope can be measured well enough to compare.
      if (![near, far, got].every(Number.isFinite) || Math.abs(near) > 1e5 || Math.abs(near - far) > 1e-5 * (1 + Math.abs(near)) || Math.abs(f(0)) > 1e5) continue
      assert.ok(Math.abs(got - near) <= 1e-3 * (1 + Math.abs(near)), `${source} at ${x}: ${slope.latex} gives ${got}, not ${near}`)
      compared++
    }
  }
  assert.ok(compared > 5000 && refused.length < 60, `${compared} compared, ${refused.length} refused: ${refused.slice(0, 12).join('\n')}`)
})
