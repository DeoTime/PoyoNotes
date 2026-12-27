import assert from 'node:assert/strict'
import { test } from 'node:test'
import { attempt } from '../src/check.ts'
import { graph } from '../src/graph.ts'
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
  for (const source of ['x^2+y^2=1', 'y>x', 'y=1/2x', 'g(x)=f(x)+1', 'y=x=2', 'y=xy', '', 'sinh(x)', '(x', 'y=\\frac{1}{0', 'x^', '\\int x', 'abcdhkmnpx', long('x+', 1200)]) {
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
