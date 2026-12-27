// Decides whether an answer is right, from the LaTeX the user confirmed and the answer alone. It asks no model and runs no text.
import { type Fn, type Node, type Problem, Unreadable, parseProblem, parseValue, variables } from './latex.ts'
import {
  ONE, type Real, Undefined, Unsure, arccosine, arcsine, arctangent, compare, cosine, exponential, logarithm, minus, nearZero, pi, plus,
  product, quotient, ratio, root, sine, wholePower,
} from './number.ts'
import {
  type Poly, type Rational, TooBig, add, countRealRoots, countRootsBetween, degree, distinctRoots, isolate, multiply, negate, signAt,
} from './poly.ts'

export type Answer =
  | { kind: 'solutions'; solutions: { variable: string; latex: string }[] }
  | { kind: 'expression'; latex: string }
  | { kind: 'none' }
  | { kind: 'all_reals' }

export type Check = {
  status: 'checked' | 'unchecked' | 'mismatch'
  method: 'roots' | 'substitution' | 'value' | 'equivalent' | 'none'
  reason: string
}

const checked = (method: Check['method'], reason: string): Check => ({ status: 'checked', method, reason })
const unchecked = (reason: string, method: Check['method'] = 'none'): Check => ({ status: 'unchecked', method, reason })
const mismatch = (method: Check['method'], reason: string): Check => ({ status: 'mismatch', method, reason })

export const MAX_ROOTS_DEGREE = 8
const MAX_SOLUTIONS = 12

// ---------------------------------------------------------------- Values

const WHOLE: Real = { v: ONE, e: 0n }

function evaluate(node: Node, at: Map<string, Real>): Real {
  switch (node.t) {
    case 'num': return ratio(node.n, node.d)
    case 'const': return node.name === 'pi' ? pi : exponential(WHOLE)
    case 'var': {
      const value = at.get(node.name)
      if (!value) throw new Unsure()
      return value
    }
    case 'neg': return minus(evaluate(node.a, at))
    case 'add': return plus(evaluate(node.a, at), evaluate(node.b, at))
    case 'sub': return plus(evaluate(node.a, at), minus(evaluate(node.b, at)))
    case 'mul': return product(evaluate(node.a, at), evaluate(node.b, at))
    case 'div': return quotient(evaluate(node.a, at), evaluate(node.b, at))
    case 'root': return root(evaluate(node.a, at), node.index)
    case 'pow': {
      const power = exact(node.b)
      if (node.a.t === 'const' && node.a.name === 'e') return exponential(evaluate(node.b, at))
      const base = evaluate(node.a, at)
      if (power && power.n % power.d === 0n) {
        const n = power.n / power.d
        if (n > 400n || n < -400n) throw new Unsure()
        return wholePower(base, Number(n))
      }
      // A negative number to a fractional power has more than one meaning, so it settles nothing.
      if (base.v <= 0n || nearZero(base)) throw new Unsure()
      return exponential(product(evaluate(node.b, at), logarithm(base)))
    }
    case 'fn': return call(node.name, evaluate(node.a, at))
  }
}

function call(name: Fn, a: Real): Real {
  switch (name) {
    case 'sin': return sine(a)
    case 'cos': return cosine(a)
    case 'tan': return quotient(sine(a), cosine(a))
    case 'cot': return quotient(cosine(a), sine(a))
    case 'sec': return quotient(WHOLE, cosine(a))
    case 'csc': return quotient(WHOLE, sine(a))
    case 'arcsin': return arcsine(a)
    case 'arccos': return arccosine(a)
    case 'arctan': return arctangent(a)
    case 'ln': return logarithm(a)
    case 'exp': return exponential(a)
    case 'abs': return a.v < 0n ? minus(a) : a
  }
}

/** Its value, or why it has none. */
export function attempt(node: Node, at: Map<string, Real>): Real | 'undefined' | 'unsure' {
  try { return evaluate(node, at) } catch (error) {
    if (error instanceof Undefined) return 'undefined'
    if (error instanceof Unsure) return 'unsure'
    throw error
  }
}

// ---------------------------------------------------------------- Exact fractions of polynomials

/** top / bottom, defined where no polynomial in `holes` is zero. */
export type Fraction = { top: Poly; bottom: Poly; holes: Poly[] }

/** The node as a fraction of polynomials, or undefined where it isn't one. */
export function fraction(node: Node): Fraction | undefined {
  switch (node.t) {
    case 'num': return { top: node.n === 0n ? [] : [node.n], bottom: [node.d], holes: [] }
    case 'var': return { top: [0n, 1n], bottom: [1n], holes: [] }
    case 'neg': { const a = fraction(node.a); return a && { ...a, top: negate(a.top) } }
    case 'add': case 'sub': case 'mul': case 'div': {
      const a = fraction(node.a), b = fraction(node.b)
      if (!a || !b) return undefined
      const holes = [...a.holes, ...b.holes]
      if (node.t === 'mul') return { top: multiply(a.top, b.top), bottom: multiply(a.bottom, b.bottom), holes }
      if (node.t === 'div') {
        if (!b.top.length) throw new Undefined()
        if (degree(b.top) > 0) holes.push(b.top)
        return { top: multiply(a.top, b.bottom), bottom: multiply(a.bottom, b.top), holes }
      }
      const right = multiply(b.top, a.bottom)
      return { top: add(multiply(a.top, b.bottom), node.t === 'add' ? right : negate(right)), bottom: multiply(a.bottom, b.bottom), holes }
    }
    case 'pow': {
      const power = exact(node.b), a = fraction(node.a)
      if (!a || !power || power.n % power.d !== 0n || power.n === 0n) return undefined
      const n = power.n / power.d, size = n < 0n ? -n : n
      // A number may have a large power, as in 2^{50}, as long as it stays short.
      const long = [...a.top, ...a.bottom].reduce((most, c) => Math.max(most, c.toString(16).length * 4), 0)
      if (size > (degree(a.top) > 0 || degree(a.bottom) > 0 ? 16n : BigInt(Math.floor(380 / long)))) return undefined
      if (n < 0n && !a.top.length) throw new Undefined()
      let top: Poly = [1n], bottom: Poly = [1n]
      for (let i = size; i > 0n; i--) { top = multiply(top, a.top); bottom = multiply(bottom, a.bottom) }
      if (n > 0n) return { top, bottom, holes: a.holes }
      return { top: bottom, bottom: top, holes: degree(a.top) > 0 ? [...a.holes, a.top] : a.holes }
    }
    default: return undefined
  }
}

/** An exact value, if the node is made of whole numbers and + − × ÷ alone. */
export function exact(node: Node): Rational | undefined {
  if (variables(node).size) return undefined
  const f = fraction(node)
  if (!f) return undefined
  const n = f.top[0] ?? 0n, d = f.bottom[0]
  return d < 0n ? { n: -n, d: -d } : { n, d }
}

const equal = (a: Rational, b: Rational) => a.n * b.d === b.n * a.d

/** For an answer written as one decimal number, half of its last digit: how far rounding may have moved it. */
export function rounding(node: Node): Rational | undefined {
  const inner = node.t === 'neg' ? node.a : node
  return inner.t === 'num' && inner.decimals ? { n: 1n, d: 2n * 10n ** BigInt(inner.decimals) } : undefined
}

/** Whether a decimal number is anywhere in it, so that it may be rounded. */
export function hasDecimal(node: Node): boolean {
  return (node.t === 'num' && node.decimals !== undefined) || ('a' in node && hasDecimal(node.a)) || ('b' in node && hasDecimal(node.b))
}

const sum = (a: Rational, b: Rational): Rational => ({ n: a.n * b.d + b.n * a.d, d: a.d * b.d })
const difference = (a: Rational, b: Rational): Rational => sum(a, { n: -b.n, d: b.d })

// ---------------------------------------------------------------- The checks

/** What a check came to, or that it couldn't be made. Nothing is called wrong that would be right in degrees. */
function tried(angles: boolean, run: (view: View) => Check): Check {
  try {
    const first = run(node => node)
    if (first.status !== 'mismatch' || !angles) return first
    return run(inDegrees).status === 'mismatch' ? first : unchecked(DEGREES)
  } catch (error) {
    if (error instanceof TooBig || error instanceof Undefined || error instanceof Unsure || error instanceof Unreadable) return unchecked('')
    throw error
  }
}

/** Whether one expression can stand for the other, for the steps of someone's work. */
export function compareSides(from: Node, to: Node): Check {
  return tried(hasAngle(from) || hasAngle(to), view => compareExpressions(view(from), view(to)))
}

/** Whether a value fits an equation in one letter, tried by putting it in. */
export function tryValue(left: Node, right: Node, name: string, value: Node): Check {
  return tried([left, right, value].some(hasAngle), view =>
    checkSubstitution({ kind: 'equation', left: view(left), right: view(right) }, name, { kind: 'solutions', solutions: [] }, [view(value)]))
}

export function check(problemLatex: string, answer: Answer): Check {
  // The answer comes from outside, so nothing about its shape is taken on trust.
  if (typeof problemLatex !== 'string' || !isAnswer(answer)) return unchecked('The answer isn’t in a form this can read.')
  try {
    const problem = parseProblem(problemLatex)
    const first = judge(problem, answer, node => node)
    const angles = problem.kind === 'equation' ? hasAngle(problem.left) || hasAngle(problem.right) : hasAngle(problem.value)
    if (first.status !== 'mismatch' || !angles) return first
    // Nothing is called wrong that would be right in degrees.
    return judge(problem, answer, inDegrees).status === 'mismatch' ? first : unchecked(DEGREES)
  } catch (error) {
    if (error instanceof Unreadable) return unchecked(error.message)
    if (error instanceof TooBig) return unchecked('Its numbers or powers are too large to check.')
    if (error instanceof Undefined) return unchecked('It has no value: something is divided by zero.')
    if (error instanceof Unsure) return unchecked('Its value is too close to call.')
    throw error
  }
}

type View = (node: Node) => Node

function judge(problem: Problem, answer: Answer, view: View): Check {
  return problem.kind === 'equation'
    ? checkEquation({ kind: 'equation', left: view(problem.left), right: view(problem.right) }, answer, view)
    : checkExpression(view(problem.value), answer, view)
}

function isAnswer(answer: Answer): boolean {
  switch (answer?.kind) {
    case 'none': case 'all_reals': return true
    case 'expression': return typeof answer.latex === 'string'
    case 'solutions': return Array.isArray(answer.solutions) && answer.solutions.every(s => typeof s?.variable === 'string' && typeof s.latex === 'string')
    default: return false
  }
}

const TRIG = new Set<Fn>(['sin', 'cos', 'tan', 'sec', 'csc', 'cot'])
const INVERSE_TRIG = new Set<Fn>(['arcsin', 'arccos', 'arctan'])

/** The same, with its angles in degrees. \sin 30 says radians, but often means degrees. */
export function inDegrees(node: Node): Node {
  const turn: Node = { t: 'div', a: { t: 'const', name: 'pi' }, b: { t: 'num', n: 180n, d: 1n } }
  const out = { ...node }
  if ('a' in out) out.a = inDegrees(out.a)
  if ('b' in out) out.b = inDegrees(out.b)
  if (out.t === 'fn' && TRIG.has(out.name)) return { ...out, a: { t: 'mul', a: out.a, b: turn } }
  if (out.t === 'fn' && INVERSE_TRIG.has(out.name)) return { t: 'div', a: out, b: turn }
  return out
}
export function hasAngle(node: Node): boolean {
  return (node.t === 'fn' && (TRIG.has(node.name) || INVERSE_TRIG.has(node.name))) || ('a' in node && hasAngle(node.a)) || ('b' in node && hasAngle(node.b))
}
const DEGREES = 'Its angles could be in degrees or radians.'

function checkEquation(problem: Extract<Problem, { kind: 'equation' }>, answer: Answer, view: View): Check {
  if (answer.kind === 'expression') return unchecked('The answer isn’t a list of solutions.')
  const names = variables(problem.right, variables(problem.left))
  if (names.size === 0) return unchecked('It has no unknown to solve for.')
  if (names.size > 1) return unchecked('It has more than one letter.')
  const [name] = names

  const values: Node[] = []
  if (answer.kind === 'solutions') {
    if (!answer.solutions.length || answer.solutions.length > MAX_SOLUTIONS) return unchecked('The answer has no solutions listed, or too many.')
    for (const solution of answer.solutions) {
      const variable = parseValue(solution.variable)
      if (variable.t !== 'var' || variable.name !== name) return unchecked('The answer is for a different letter.')
      const value = view(parseValue(solution.latex))
      if (variables(value).size) return unchecked('The answer still has a letter in it.')
      values.push(value)
    }
  }

  const f = fraction({ t: 'sub', a: problem.left, b: problem.right })
  return f ? checkRoots(f, answer, values) : checkSubstitution(problem, name, answer, values)
}

/** An equation of polynomials or their fractions: every real root is known exactly, so none can be missed. */
function checkRoots(f: Fraction, answer: Answer, values: Node[]): Check {
  if (!f.top.length) {
    const defined = f.holes.every(hole => countRealRoots(distinctRoots(hole, [])) === 0)
    if (!defined) return unchecked('It is true everywhere it is defined, but it isn’t defined everywhere.')
    return answer.kind === 'all_reals' ? checked('roots', 'It is true for every real number.') : mismatch('roots', 'It is true for every real number.')
  }
  const roots = distinctRoots(f.top, f.holes)
  if (degree(roots) > MAX_ROOTS_DEGREE) return unchecked('Its powers are too large to check.')
  const total = countRealRoots(roots)
  if (answer.kind === 'none') {
    return total === 0 ? checked('roots', 'It has no real solutions.') : mismatch('roots', `It has ${plural(total)}.`)
  }
  if (answer.kind === 'all_reals') return mismatch('roots', `It has ${total ? plural(total) : 'no real solutions'}.`)

  // Each answer must sit on a root, and no two on the same one.
  const found: { low: Rational; high: Rational }[] = []
  let rounded = false
  for (const value of values) {
    const range = locate(roots, value)
    if (range === 'wrong') return mismatch('roots', 'A solution doesn’t fit the equation.')
    if (range === 'unsure') return unchecked('A solution is too close to call.')
    rounded ||= range.rounded
    const again = found.some(r => countRootsBetween(roots, larger(r.low, range.low), smaller(r.high, range.high)) > 0
      && !before(smaller(r.high, range.high), larger(r.low, range.low)))
    if (!again) found.push(range)
  }
  if (found.length < total) return mismatch('roots', `It has ${plural(total)}, but the answer gives ${found.length}.`)
  if (rounded) return unchecked('The solutions fit once rounded, so they aren’t exact.', 'roots')
  return checked('roots', total === 1 ? 'It fits, and there are no other real solutions.' : `All ${total} real solutions are there, and they fit.`)
}

const plural = (n: number) => (n === 1 ? '1 real solution' : `${n} real solutions`)
const before = (a: Rational, b: Rational) => a.n * b.d < b.n * a.d
const larger = (a: Rational, b: Rational) => (before(a, b) ? b : a)
const smaller = (a: Rational, b: Rational) => (before(a, b) ? a : b)

/** A range around the value that holds exactly one root. */
export function locate(roots: Poly, value: Node): { low: Rational; high: Rational; rounded: boolean } | 'wrong' | 'unsure' {
  const rational = exact(value)
  if (rational) {
    if (signAt(roots, rational.n, rational.d) === 0) return { low: rational, high: rational, rounded: false }
    const slack = rounding(value)
    // A decimal inside a longer answer may be rounded too, but by how much isn't known.
    if (!slack) return hasDecimal(value) ? 'unsure' : 'wrong'
    const low = difference(rational, slack), high = sum(rational, slack), count = countRootsBetween(roots, low, high)
    return count === 0 ? 'wrong' : count === 1 ? { low, high, rounded: true } : 'unsure'
  }
  if (hasDecimal(value)) return 'unsure'
  const at = attempt(value, new Map())
  if (at === 'undefined') return 'wrong'
  if (at === 'unsure' || at.e << 100n > ONE) return 'unsure'
  const near = (width: bigint) => ({ low: { n: at.v - width, d: ONE }, high: { n: at.v + width, d: ONE } })
  const { low, high } = near(at.e * 4n + 1n)
  const count = countRootsBetween(roots, low, high)
  if (count === 1) return { low, high, rounded: false }
  if (count > 1) return 'unsure'
  const wide = near((at.e + 1n) * 400n)
  return countRootsBetween(roots, wide.low, wide.high) === 0 ? 'wrong' : 'unsure'
}

export const MAY_BE_OTHERS = 'The solutions fit, but there could be others.'

/** Any other equation in one letter: the values can be tried, but others can't be ruled out. */
function checkSubstitution(problem: Extract<Problem, { kind: 'equation' }>, name: string, answer: Answer, values: Node[]): Check {
  if (answer.kind !== 'solutions') return unchecked('This kind of equation can’t be checked without values to try.')
  const wrong = (reason: string) => mismatch('substitution', reason)
  let unsure = false
  for (const value of values) {
    const point = attempt(value, new Map())
    if (point === 'undefined') return wrong('One of the solutions has no real value.')
    if (point === 'unsure') { unsure = true; continue }
    const at = new Map([[name, point]]), left = attempt(problem.left, at), right = attempt(problem.right, at)
    if (left === 'undefined' || right === 'undefined') {
      if (hasDecimal(value)) { unsure = true; continue }
      return wrong('The equation has no value at one of the solutions.')
    }
    const result = left === 'unsure' || right === 'unsure' ? 'unsure' : compare(left, right)
    if (result === 'different' && !hasDecimal(value)) return wrong('A solution doesn’t fit the equation.')
    if (result !== 'same') unsure = true
  }
  if (unsure) return unchecked('A solution is rounded or too close to call.', 'substitution')
  const alone = (a: Node, b: Node) => !variables(b).size && isOneToOne(a)
  return alone(problem.left, problem.right) || alone(problem.right, problem.left)
    ? checked('substitution', 'It fits, and there can’t be any other real solutions.')
    : unchecked(MAY_BE_OTHERS, 'substitution')
}

/** Whether it surely takes each value once at most as its letter changes, as \ln(2x+1) does. */
function isOneToOne(node: Node): boolean {
  const steady = (n: Node) => { const v = variables(n).size ? 'unsure' : attempt(n, new Map()); return typeof v === 'string' || nearZero(v) ? undefined : v }
  switch (node.t) {
    case 'var': return true
    case 'neg': case 'root': return isOneToOne(node.a)
    case 'add': case 'sub':
      if (!variables(node.a).size) return isOneToOne(node.b)
      return !variables(node.b).size && isOneToOne(node.a)
    case 'mul': case 'div':
      return (!!steady(node.a) && isOneToOne(node.b)) || (!!steady(node.b) && isOneToOne(node.a))
    case 'pow': {
      const power = exact(node.b)
      if (power) return power.d === 1n && power.n % 2n !== 0n && isOneToOne(node.a)
      const base = steady(node.a)
      return !!base && base.v > 0n && compare(base, WHOLE) === 'different' && isOneToOne(node.b)
    }
    case 'fn': return ['ln', 'exp', 'arcsin', 'arccos', 'arctan'].includes(node.name) && isOneToOne(node.a)
    default: return false
  }
}

// ---------------------------------------------------------------- Whether two expressions are equal

/** Moved off round numbers, by a different irrational amount for each letter, so that no pattern such as \sin(100\pi x) is zero at all of them. */
const OFFSETS = [2n, 3n, 5n].map(n => root({ v: n * ONE, e: 0n }, 2).v / 7919n)
const point = (v: number, letter = 0): Real => ({ v: BigInt(Math.round(v * 2 ** 32)) * (ONE >> 32n) + OFFSETS[letter], e: 0n })
const SIZES = [0.37, 1.23, 2.71, 0.083, 4.19, 7.93, 0.61, 1.87, 3.41, 12.7, 0.93]
const BEYOND = [0.37, 1.9, 7.3, 31, 211], WITHIN = [0.13, 0.29, 0.47, 0.61, 0.83]

/** Whether it is above zero for every value of its letters. */
function isPositive(node: Node): boolean {
  switch (node.t) {
    case 'num': return node.n > 0n
    case 'const': return true
    case 'add': case 'mul': case 'div': return isPositive(node.a) && isPositive(node.b)
    case 'root': return isPositive(node.a)
    case 'pow': return isPositive(node.a)
    case 'fn': return node.name === 'exp'
    default: return false
  }
}

/** Everything in it whose sign, or poles, can change how it behaves: what is inside |…|, a root, a log or an inverse. */
function turns(node: Node, into: Node[] = []): Node[] {
  const one: Node = { t: 'num', n: 1n, d: 1n }
  const mark = (inner: Node) => { if (variables(inner).size && !isPositive(inner)) into.push(inner) }
  if (node.t === 'root') mark(node.a)
  if (node.t === 'pow') { const power = exact(node.b); if (!power || power.n % power.d !== 0n) mark(node.a) }
  if (node.t === 'fn') {
    if (node.name === 'abs' || node.name === 'ln' || node.name === 'arctan') mark(node.a)
    if (node.name === 'arcsin' || node.name === 'arccos') { mark({ t: 'sub', a: node.a, b: one }); mark({ t: 'add', a: node.a, b: one }) }
  }
  if ('a' in node) turns(node.a, into)
  if ('b' in node) turns(node.b, into)
  return into
}

/** Everything it has no value at the zeros of: what it divides by, and the insides of logs. Leaves out what is never zero. */
function gaps(node: Node, into: Node[] = []): Node[] {
  const mark = (inner: Node) => {
    if (inner.t === 'root' || inner.t === 'neg' || (inner.t === 'fn' && inner.name === 'abs')) return mark(inner.a)
    if (inner.t === 'mul') { mark(inner.a); mark(inner.b); return }
    if (inner.t === 'pow' && exact(inner.b)) return mark(inner.a)
    const names = variables(inner)
    if (!names.size || isPositive(inner)) return
    const f = names.size === 1 ? fraction(inner) : undefined
    if (!f || countRealRoots(distinctRoots(f.top, [])) > 0) into.push(inner)
  }
  if (node.t === 'div') mark(node.b)
  if (node.t === 'pow') { const power = exact(node.b); if (power && power.n < 0n) mark(node.a) }
  if (node.t === 'fn') {
    if (node.name === 'ln') mark(node.a)
    if (node.name === 'tan' || node.name === 'sec') mark({ t: 'fn', name: 'cos', a: node.a })
    if (node.name === 'cot' || node.name === 'csc') mark({ t: 'fn', name: 'sin', a: node.a })
  }
  if ('a' in node) gaps(node.a, into)
  if ('b' in node) gaps(node.b, into)
  return into
}

/** Whether the answer may have no value somewhere that the problem does: single points, which no sample would land on. */
function addsGaps(ofAnswer: Node[], ofProblem: Node[], names: string[]): boolean {
  if (names.length > 1) {
    const known = new Set(ofProblem.flatMap(node => [...variables(node)]))
    return ofAnswer.some(node => ![...variables(node)].some(name => known.has(name)))
  }
  const known = ofProblem.map(fraction)
  return ofAnswer.some(node => {
    const f = fraction(node)
    return f ? countRealRoots(distinctRoots(f.top, known.flatMap(k => (k ? [k.top] : [])))) > 0 : !known.some(k => !k)
  })
}

/** Numbers and letters multiplied together, which change sign only where a letter does. */
function isMonomial(node: Node): boolean {
  switch (node.t) {
    case 'num': return node.n !== 0n
    case 'const': case 'var': return true
    case 'neg': return isMonomial(node.a)
    case 'mul': case 'div': return isMonomial(node.a) && isMonomial(node.b)
    case 'pow': return isMonomial(node.a) && !!exact(node.b)
    default: return false
  }
}

/** Groups of points to compare at, one for each stretch on which both sides behave in one way. `all` is false if some may be missing. */
export function stretches(sides: Node[], names: string[]): { groups: Map<string, Real>[][]; all: boolean } {
  const marks = sides.flatMap(side => turns(side))
  if (names.length === 1) {
    const at = (v: number) => new Map([[names[0], point(v)]])
    const plain = [SIZES, SIZES.map(v => -v)].map(group => group.map(at))
    if (!marks.length) return { groups: [plain.flat()], all: true }
    let edges: Poly = [1n]
    for (const mark of marks) {
      const f = fraction(mark)
      if (!f) return { groups: plain, all: false }
      for (const p of [f.top, ...f.holes]) if (p.length) edges = multiply(edges, distinctRoots(p, [edges]))
    }
    const found = isolate(distinctRoots(edges, [])).sort((a, b) => a.low - b.low)
    if (!found.length) return { groups: [plain.flat()], all: true }
    const last = found[found.length - 1].high, first = found[0].low
    const groups = [BEYOND.map(v => at(first - v)), BEYOND.map(v => at(last + v))]
    let all = true
    for (let i = 1; i < found.length; i++) {
      const low = found[i - 1].high, wide = found[i].low - low
      if (wide < 0.01) all = false
      else groups.push(WITHIN.map(v => at(low + v * (wide - 0.001))))
    }
    return { groups, all }
  }
  const groups = Array.from({ length: 2 ** names.length }, (_, signs) => Array.from({ length: 5 }, (_, i) =>
    new Map(names.map((name, j) => [name, point(SIZES[(i * (j + 1) + j * 4 + signs) % SIZES.length] * (signs >> j & 1 ? -1 : 1), j)] as const))))
  return { groups, all: marks.every(isMonomial) }
}

function checkExpression(problem: Node, answer: Answer, view: View): Check {
  if (answer.kind !== 'expression') return unchecked('The answer isn’t an expression.')
  return compareExpressions(problem, view(parseValue(answer.latex)))
}

function compareExpressions(problem: Node, value: Node): Check {
  if (same(problem, value)) return unchecked('The answer is the same as the problem.')
  const names = [...variables(value, variables(problem))]
  if (!names.length) return checkValue(problem, value)
  if (names.length > 3) return unchecked('It has too many letters.')
  const known = variables(problem)
  if (names.some(name => !known.has(name))) return unchecked('The answer has a letter the problem doesn’t.')
  const wrong = () => {
    // a_{10} may be a term of a sequence, whose rule isn't in what was written.
    if (!variables(value).size && [...known].some(name => name.includes('_'))) return unchecked('It may be a term of a sequence.')
    if (hasDecimal(value)) return unchecked('The answer has a decimal, which may be rounded.')
    return mismatch('equivalent', 'The answer isn’t equal to what you wrote.')
  }
  const right = (everywhere: boolean) => checked('equivalent', everywhere
    ? 'It is equal to what you wrote. That doesn’t mean it is fully simplified.'
    : 'It is equal wherever what you wrote has a value. That doesn’t mean it is fully simplified.')

  const a = names.length === 1 ? fraction(problem) : undefined, b = a && fraction(value)
  if (a && b) {
    if (add(multiply(a.top, b.bottom), negate(multiply(b.top, a.bottom))).length) return wrong()
    const missing = (of: Fraction, not: Fraction) => of.holes.some(hole => countRealRoots(distinctRoots(hole, not.holes)) > 0)
    return missing(b, a) ? unchecked('The answer has no value in some places where what you wrote does.') : right(!missing(a, b))
  }

  const { groups, all } = stretches([problem, value], names)
  const differs = () => groups.flat().some(at => {
    const x = attempt(problem, at), y = attempt(value, at)
    return typeof x !== 'string' && typeof y !== 'string' && compare(x, y) === 'different'
  })
  const ofProblem = gaps(problem), ofAnswer = gaps(value)
  if (addsGaps(ofAnswer, ofProblem, names)) return differs() ? wrong() : unchecked('The answer has no value in some places where what you wrote does.')
  let everywhere = !ofProblem.length, settled = all, agreed = 0
  for (const group of groups) {
    let same = 0, neither = 0, extra = 0
    for (const at of group) {
      const x = attempt(problem, at), y = attempt(value, at)
      if (x === 'unsure' || y === 'unsure') continue
      if (x === 'undefined') { if (y === 'undefined') neither++; else extra++; continue }
      if (y === 'undefined') return unchecked('The answer has no value in some places where what you wrote does.')
      const result = compare(x, y)
      if (result === 'different') return wrong()
      if (result === 'same') same++
    }
    if (extra) everywhere = false
    agreed += same
    if (same < 3 && neither + extra < 3) settled = false
  }
  if (!agreed) return unchecked('There weren’t enough values to compare.')
  return settled ? right(everywhere) : unchecked('It is equal at every value tried, but it may not be everywhere.', 'equivalent')
}

function checkValue(problem: Node, value: Node): Check {
  const a = exact(problem), b = exact(value)
  const slack = rounding(value)
  const wrong = mismatch('value', 'The value is wrong.')
  const right = checked('value', isPlain(value) ? 'The value is exactly right.' : 'The value is right. That doesn’t mean it is fully simplified.')
  if (a && b) {
    if (equal(a, b)) return right
    if (slack && !before(sum(b, slack), a) && !before(a, difference(b, slack))) return unchecked('The value is right once rounded.', 'value')
    return hasDecimal(value) && !slack ? unchecked('The answer has a decimal, which may be rounded.') : wrong
  }
  const x = evaluate(problem, new Map()), y = attempt(value, new Map())
  if (y === 'undefined') return wrong
  if (y === 'unsure') throw new Unsure()
  if (slack && b) {
    if (compare(x, y) === 'same') return right
    const gap = x.v > y.v ? x.v - y.v : y.v - x.v, half = ratio(slack.n, slack.d).v
    if (gap <= half + x.e * 4n) return unchecked('The value is right once rounded.', 'value')
    return wrong
  }
  if (hasDecimal(value)) return unchecked('The answer has a decimal, which may be rounded.')
  const result = compare(x, y)
  if (result === 'unsure') return unchecked('The value is too close to call.')
  return result === 'same' ? right : wrong
}

/** One number, or a fraction of two in lowest terms. */
function isPlain(node: Node): boolean {
  if (node.t === 'neg') return isPlain(node.a)
  if (node.t === 'num') return true
  if (node.t !== 'div' || node.a.t !== 'num' || node.b.t !== 'num' || node.a.d !== 1n || node.b.d !== 1n) return false
  let [a, b] = [node.a.n, node.b.n]
  while (b) [a, b] = [b, a % b]
  return a === 1n && node.b.n !== 1n
}

export function same(a: Node, b: Node): boolean {
  if (a.t !== b.t) return false
  switch (a.t) {
    case 'num': return b.t === 'num' && a.n === b.n && a.d === b.d
    case 'const': case 'var': return (b.t === 'const' || b.t === 'var') && a.name === b.name
    case 'fn': return b.t === 'fn' && a.name === b.name && same(a.a, b.a)
    case 'root': return b.t === 'root' && a.index === b.index && same(a.a, b.a)
    case 'neg': return b.t === 'neg' && same(a.a, b.a)
    default: return 'b' in b && same(a.a, b.a) && same(a.b, b.b)
  }
}
