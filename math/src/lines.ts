// Goes through someone's work line by line and says which steps hold, from the LaTeX alone. A step is called wrong only when it is
// proved to be: whatever could be right for a reason that isn't on the page, or can't be read, is "unchecked".
import {
  MAX_ROOTS_DEGREE, MAY_BE_OTHERS, attempt, compareSides, exact, fraction, hasAngle, hasDecimal, inDegrees, locate, rounding, same, stretches,
  tryValue,
} from './check.ts'
import { type Node, Unreadable, ending, parseValue, variables } from './latex.ts'
import { type Real, Undefined, Unsure, compare, nearZero } from './number.ts'
import { type Poly, type Rational, TooBig, countRealRoots, countRootsBetween, degree, distinctRoots, gcd, isolate, multiply, signAt } from './poly.ts'

/** One line as it was read: its mathematics, and any words on it. A line that couldn't be read has neither. */
export type Line = { latex: string; words: string }
/** `from` is the line it was compared with, counted from 0. */
export type LineCheck = { status: 'start' | 'follows' | 'wrong' | 'unchecked'; reason: string; from: number | null }

const MAX_LINES = 60
const MAX_CASES = 8

// ---------------------------------------------------------------- Reading a line

type Equation = { left: Node; right: Node }
/** One statement. "x = 2 or x = 3" has two cases, each a row of sides with equals signs between them. */
type Step = {
  line: number
  cases: Node[][]
  /** Whether it starts with an equals sign, and so carries on from the line above. */
  continued: boolean
  /** Whether its words could change what it means, or it says "about equal". */
  hedged: boolean
  /** Whether it says "about equal". */
  about: boolean
  /** Why it couldn't be read. */
  unread?: string
  // What is worked out about it on the way.
  /** The line that the problem it belongs to starts at. */
  part?: number
  head?: Node
  last?: Node
  set?: Solutions
  renamed?: boolean
}

const ARROW = /\\(?:Rightarrow|Longrightarrow|implies|iff|Leftrightarrow|Longleftrightarrow|therefore|rightarrow|to|longrightarrow)(?![A-Za-z])|[⇒⟹⇔→∴]/y
const OR = /\\(?:text|textrm|mathrm)\s*\{\s*or\s*\}|\\(?:lor|vee)(?![A-Za-z])|\sor\s|∨/y
const COMMA = /\\(?:text|textrm|mathrm)\s*\{\s*and\s*\}|\\(?:land|wedge|quad|qquad)(?![A-Za-z])|\sand\s|[,;]/y
const EQUALS = /=/y
const ABOUT = /\\(?:approx|simeq|doteq)(?![A-Za-z])|[≈≃]/g

/** Cut wherever `mark` is found outside all brackets. */
function split(text: string, mark: RegExp): string[] {
  const parts: string[] = []
  let depth = 0, start = 0
  for (let i = 0; i < text.length;) {
    mark.lastIndex = i
    const found = depth === 0 ? mark.exec(text)?.[0].length : undefined
    if (found) {
      parts.push(text.slice(start, i))
      start = i += found
      continue
    }
    if ('{(['.includes(text[i])) depth++
    if ('})]'.includes(text[i])) depth--
    // \, is a space and \{ a bracket of its own kind.
    const command = text[i] === '\\' ? /^\\([A-Za-z]+|.?)/.exec(text.slice(i, i + 40))![0].length : 1
    if (text[i] === '\\' && '{}'.includes(text[i + 1] ?? ' ')) depth += text[i + 1] === '{' ? 1 : -1
    i += command
  }
  return [...parts, text.slice(start)]
}

/** Words that only say what is being done. Any others may be a reason the checker can't weigh, as in "x > 0". */
const PLAIN = new Set(('so then therefore thus hence and or now next we get gives add subtract multiply multiplied divide divided times plus minus by to from both '
  + 'each side sides expand factor factorise factorize simplify distribute collect like terms term common denominator lcd isolate solve the for of '
  + 'cross square root quadratic formula difference squares using use zero product property out equation answer solution solutions find factoring completing').split(' '))
const isPlain = (words: string) => (words.toLowerCase().match(/[^\s.,:;!'’()+\-−×÷*/=]+/g) ?? []).every(word => PLAIN.has(word) || /^(\d+[a-z]?|[a-z])$/.test(word))

function read(line: Line, number: number): Step[] {
  const blank = { line: number, cases: [], continued: false, hedged: false, about: false }
  const latex = ending(line.latex).replace(/^\s*(\\[,;: !]|\\q?quad(?![A-Za-z])|\s)+/, '').replace(/,\s*$/, '')
  if (latex.length > 2000) return [{ ...blank, unread: 'It is too long.' }]
  const parts = split(latex, ARROW).map(part => part.trim()).filter(part => part)
  if (!parts.length) return [{ ...blank, unread: 'There is nothing here to check.' }]
  return parts.map(part => {
    const text = part.replace(ABOUT, '=')
    const step: Step = { ...blank, about: text !== part, hedged: text !== part || !isPlain(line.words) }
    try {
      step.cases = casesOf(text)
      step.continued = step.cases[0].length > 1 && step.cases.every(sides => sides[0] === MISSING)
      if (step.continued) step.cases = step.cases.map(sides => sides.slice(1))
      if (step.cases.some(sides => sides.includes(MISSING))) throw new Unreadable('It has an equals sign with nothing beside it.')
    } catch (error) {
      if (!(error instanceof Unreadable)) throw error
      step.unread = error.message
      step.cases = []
    }
    return step
  })
}

const MISSING: Node = { t: 'var', name: '' }

function casesOf(text: string): Node[][] {
  let parts = split(text, OR)
  const several = parts.length > 1
  if (!several) {
    parts = split(text, COMMA).filter(part => part.trim())
    if (parts.length > 1 && parts.some(part => split(part, EQUALS).length !== 2)) throw new Unreadable('It has more than one thing on it.')
  }
  const signed = parts.flatMap(part => {
    const marks = part.match(/\\(pm|mp)(?![A-Za-z])|[±∓]/g) ?? []
    const [sign] = marks
    if (!sign) return [part]
    if (marks.length > 1 || /mp|∓/.test(sign)) throw new Unreadable('Its plus or minus signs can be read in more than one way.')
    return [part.replace(sign, '+'), part.replace(sign, '-')]
  })
  if (signed.length > MAX_CASES) throw new Unreadable('It has too many cases.')
  const cases = signed.map(part => {
    const sides = split(part, EQUALS)
    if (sides.length > 1 && !sides[sides.length - 1].trim()) sides.pop()
    if (sides.length > MAX_CASES) throw new Unreadable('It is too long.')
    return sides.map((side, i) => (i === 0 && !side.trim() && sides.length > 1 ? MISSING : parseValue(side)))
  })
  if (cases.length > 1) {
    if (cases.some(sides => sides.length < 2)) throw new Unreadable('One of its cases has no equals sign.')
    // "x = 2, y = 3" is both at once, and only "or" joins anything but the values of one letter.
    if (!several && parts.length > 1 && !cases.every(sides => sides[0].t === 'var' && !variables(sides[1]).size)) throw new Unreadable('It has more than one equation.')
  }
  return cases
}

// ---------------------------------------------------------------- Numbers

const number = (n: bigint, d = 1n): Node => (n < 0n ? { t: 'neg', a: number(-n, d) } : { t: 'num', n, d })
const minusOne = (node: Node): Node => ({ t: 'neg', a: node })
const less = (a: Node, b: Node): Node => ({ t: 'sub', a, b })
const toNumber = (a: Real) => Number(a.v) / 2 ** 256
const later = (a: Rational, b: Rational) => a.n * b.d > b.n * a.d

/** What a decimal's last digit is worth, for a value written as one decimal number. */
function lastDigit(node: Node): number | undefined {
  const half = rounding(node)
  return half && 2 * Number(half.n) / Number(half.d)
}

/** The power of ten in 3 × 10⁸, which says that it has one digit. */
function scaleOf(node: Node): number | undefined {
  if (node.t === 'neg') return scaleOf(node.a)
  if (node.t !== 'mul' || node.a.t !== 'num' || node.a.d !== 1n || node.b.t !== 'pow' || node.b.a.t !== 'num' || node.b.a.n !== 10n || node.b.a.d !== 1n) return undefined
  const power = exact(node.b.b)
  return power?.d === 1n ? 10 ** Number(power.n) : undefined
}

type Answer = 'yes' | 'no' | 'rounded' | 'close' | 'unsure'
/** The one that says most against a line comes last. */
const DOUBTS: Answer[] = ['yes', 'rounded', 'close', 'unsure', 'no']
const worse = (a: Answer, b: Answer) => (DOUBTS.indexOf(b) > DOUBTS.indexOf(a) ? b : a)

/** Whether it is one number as it is written, with nothing left to work out. */
const isBare = (node: Node): boolean => node.t === 'num' || (node.t === 'neg' && node.a.t === 'num')

/** Whether `to` may be the value rounded, or cut off, rather than wrong. It is "rounded" only if that gives every digit it has, and otherwise "close". */
function nearness(value: number, given: { isRational: boolean; hasDecimals: boolean; wholes: boolean }, to: Node): Answer {
  const at = attempt(to, new Map())
  if (typeof at === 'string') return 'unsure'
  const written = toNumber(at), gap = Math.abs(value - written), size = Math.abs(value), digit = lastDigit(to)
  const isWhole = !digit && exact(to)?.d === 1n
  // 1.95 may be given as 2, but 0.5 isn't 1. And 1628.9 may be given as 1600.
  const wholes = isWhole && (!given.isRational || (given.wholes && gap <= 0.6 * size))
  const scale = digit ? undefined : scaleOf(to)
  const zeros = scale ?? (isWhole && isBare(to) && (!given.isRational || given.wholes) ? 10 ** /0*$/.exec(String(Math.abs(written)))![0].length : 0)
  // 340 may be given as 300 and 96 as 100, but 7 isn't 10.
  const isShort = gap <= 0.500001 * Math.min(zeros, 10 ** Math.floor(Math.log10(size)))
  if (scale && isShort) return 'rounded'
  if (!(digit && gap <= digit * 1.000001) && !(wholes && gap <= 0.5) && !isShort
    && !((!given.isRational || given.hasDecimals || (hasDecimal(to) && !digit)) && gap <= 0.01 * size)) return 'no'
  const last = digit ?? (isWhole ? 1 : 0), isCut = written * value >= 0 && Math.abs(written) <= size && gap < last * 0.999999
  return (gap <= last * 0.500001 || isCut) && (digit || gap <= 0.05 * size) ? 'rounded' : 'close'
}

/** Whether `to` can stand for `from`. A value with decimals in it may be given as a whole number, unless `wholes` is false. */
export function equality(from: Node, to: Node, wholes = true): Answer {
  if (same(from, to)) return 'yes'
  const result = compareSides(from, to)
  if (result.status === 'checked') return 'yes'
  if (result.status === 'unchecked') return result.method === 'value' ? 'rounded' : 'unsure'
  const names = [...variables(to, variables(from))], decimals = hasDecimal(from) || hasDecimal(to)
  if (!names.length) {
    const near = (from: Node, to: Node): Answer => {
      const value = attempt(from, new Map()), hasDecimals = hasDecimal(from)
      return typeof value === 'string' ? 'unsure' : nearness(toNumber(value), { isRational: !!exact(from), hasDecimals, wholes: wholes && hasDecimals }, to)
    }
    const answer = near(from, to)
    // It may be rounded in degrees.
    return answer === 'no' && (hasAngle(from) || hasAngle(to)) && near(inDegrees(from), inDegrees(to)) !== 'no' ? 'unsure' : answer
  }
  if (names.length === 1 && !decimals && isRational(from) && isRational(to)) return 'no'
  // √(x²) is x for some x. Which ones are meant may not be written down.
  let close = decimals
  for (const at of stretches([from, to], names).groups.flat()) {
    const x = attempt(from, at), y = attempt(to, at)
    if (typeof x === 'string' || typeof y === 'string') continue
    if (compare(x, y) === 'same') return 'unsure'
    if (Math.abs(toNumber(x) - toNumber(y)) > 0.02 * Math.abs(toNumber(x))) close = false
  }
  return close ? 'close' : 'no'
}

/** The same, where the first of the two may be the rounded one: 0.33 and then 1/3. */
function eitherWay(from: Node, to: Node): Answer {
  const there = equality(from, to)
  // 7 × 9 is exact, so it isn't 63.6 rounded.
  if (there !== 'no' || !(hasDecimal(from) || isBare(from))) return there
  // 2 may be 1.3 × 1.5, but not 2.4.
  const back = equality(to, from, !isBare(to))
  return back === 'unsure' ? 'no' : back !== 'no' && !hasDecimal(from) ? 'close' : back === 'yes' ? 'rounded' : back
}

/** Whether it is another angle with the same sine, cosine or tangent, as 150° is after sin⁻¹(1/2). */
function isOtherAngle(from: Node, to: Node): boolean {
  if (from.t !== 'fn' || !from.name.startsWith('arc')) return false
  const value = attempt(from, new Map()), other = attempt(to, new Map())
  if (typeof value === 'string' || typeof other === 'string') return false
  const angle = toNumber(value), at = toNumber(other)
  return [[angle, Math.PI, 0.01], [angle * 180 / Math.PI, 180, 0.5]].some(([angle, half, room]) =>
    [angle, -angle].some(a => [-2, -1, 0, 1, 2].some(k => Math.abs(at - a - k * half) <= room)))
}

function isRational(node: Node): boolean {
  try { return !!fraction(node) } catch { return false }
}

// ---------------------------------------------------------------- What makes an equation true

/** The real solutions of one or more equations in one letter, as far as they can be known. */
type Solutions = {
  letter: string
  cases: Equation[]
  /** Whether each case is the letter and a value. */
  solved: boolean
  /** Set if the roots are those of this expression, not of the letter: sin x in 2 sin²x = sin x. */
  core?: Node
  /** A polynomial with exactly these real roots. */
  poly?: Poly
  /** The solutions themselves, as written if it is solved. */
  list?: Node[]
  /** True for every number but the roots of these. */
  all?: Poly[]
  /** Whether there is a decimal in it, so that its solutions may be given as whole numbers. */
  hasDecimals?: boolean
}
type Roots = Pick<Solutions, 'poly' | 'list' | 'all' | 'hasDecimals'>

/** The equation's terms with the letter and without it, where it is a·x + b. */
function linear(node: Node, letter: string): { a?: Node; b?: Node } | undefined {
  if (!variables(node).size) return { b: node }
  switch (node.t) {
    case 'var': return node.name === letter ? { a: number(1n) } : undefined
    case 'neg': {
      const inner = linear(node.a, letter)
      return inner && { a: inner.a && minusOne(inner.a), b: inner.b && minusOne(inner.b) }
    }
    case 'add': case 'sub': {
      const p = linear(node.a, letter), q = linear(node.b, letter), t = node.t
      if (!p || !q) return undefined
      const join = (x?: Node, y?: Node): Node | undefined => (x && y ? { t, a: x, b: y } : x ?? (y && t === 'sub' ? minusOne(y) : y))
      return { a: join(p.a, q.a), b: join(p.b, q.b) }
    }
    case 'mul': case 'div': {
      const t = node.t, right = !variables(node.b).size
      if (!right && (t === 'div' || variables(node.a).size)) return undefined
      const by = right ? node.b : node.a, inner = linear(right ? node.a : node.b, letter)
      const scale = (x?: Node): Node | undefined => x && { t, a: x, b: by }
      return inner && { a: scale(inner.a), b: scale(inner.b) }
    }
    default: return undefined
  }
}

/** Its square without the roots and bars, where that leaves a fraction of polynomials. It has the same value wherever the node has one. */
function squared(node: Node): Node | undefined {
  if (isRational(node)) return { t: 'pow', a: node, b: number(2n) }
  if (node.t === 'neg') return squared(node.a)
  if (node.t === 'root' && node.index === 2) return isRational(node.a) ? node.a : undefined
  if (node.t === 'fn' && node.name === 'abs') return squared(node.a)
  if (node.t === 'mul' || node.t === 'div') {
    const a = squared(node.a), b = squared(node.b)
    return a && b && { t: node.t, a, b }
  }
  return undefined
}

/** The one thing in the equation that isn't a polynomial, if the letter is nowhere else. */
function coreOf(nodes: Node[]): Node | undefined {
  let core: Node | undefined
  const look = (node: Node): boolean => {
    if (!variables(node).size) return true
    if (core && same(core, node)) return true
    if (node.t === 'neg') return look(node.a)
    if (node.t === 'add' || node.t === 'sub' || node.t === 'mul' || node.t === 'div') return look(node.a) && look(node.b)
    if (node.t === 'pow' && exact(node.b)?.d === 1n) return look(node.a)
    if (node.t === 'var' || core) return false
    core = node
    return true
  }
  return nodes.every(look) ? core : undefined
}
const CORE = '#'
function without(core: Node, node: Node): Node {
  if (same(core, node)) return { t: 'var', name: CORE }
  const out = { ...node }
  if ('a' in out) out.a = without(core, out.a)
  if ('b' in out) out.b = without(core, out.b)
  return out
}

/** The real roots of a polynomial, written out. */
function rootsOf(p: Poly): Node[] | undefined {
  const out: Node[] = [], factors: Poly[] = []
  const lead = p[p.length - 1] < 0n ? -p[p.length - 1] : p[p.length - 1]
  for (const { low, high } of isolate(p)) {
    const near = BigInt(Math.round((low + high) / 2 * Number(lead)))
    const n = [near, near - 1n, near + 1n].find(n => signAt(p, n, lead) === 0)
    if (n === undefined) continue
    factors.push([-n, lead])
    out.push(rational(n, lead))
  }
  const rest = distinctRoots(p, factors)
  if (countRealRoots(rest) === 0) return out
  if (degree(rest) !== 2) return undefined
  const [c, b, a] = rest, root: Node = { t: 'root', index: 2, a: number(b * b - 4n * a * c) }
  return [...out, ...(['add', 'sub'] as const).map((t): Node => ({ t: 'div', a: { t, a: number(-b), b: root }, b: number(2n * a) }))]
}
function rational(n: bigint, d: bigint): Node {
  let [a, b] = [n < 0n ? -n : n, d]
  while (b) [a, b] = [b, a % b]
  return a ? number(n / a, d / a) : number(0n)
}

const listOf = (s: Roots): Node[] | undefined => s.list ?? (s.poly && rootsOf(s.poly))

function solve({ left, right }: Equation, letter: string): Roots | undefined {
  const all = less(left, right), f = fraction(all)
  if (f) {
    if (!f.top.length) return { all: f.holes }
    const poly = distinctRoots(f.top, f.holes)
    return degree(poly) > MAX_ROOTS_DEGREE ? undefined : { poly }
  }
  const line = linear(all, letter)
  if (line?.a) {
    const by = attempt(line.a, new Map())
    if (typeof by === 'string' || nearZero(by)) return undefined
    return { list: [{ t: 'div', a: minusOne(line.b ?? number(0n)), b: line.a }] }
  }
  // Squaring both sides loses nothing, so what is left after trying each root is everything.
  const a = squared(left), b = squared(right), square = a && b && fraction(less(a, b))
  if (!square?.top.length) return undefined
  const poly = distinctRoots(square.top, square.holes), roots = degree(poly) > MAX_ROOTS_DEGREE ? undefined : rootsOf(poly)
  const fits = roots?.map(value => fit(left, right, letter, value))
  return fits?.every(f => f !== 'unsure') ? { list: roots!.filter((_, i) => fits[i] !== 'no') } : undefined
}

/** Whether a value makes it true: "only" if nothing else can. */
function fit(left: Node, right: Node, letter: string, value: Node): 'only' | 'yes' | 'no' | 'unsure' {
  if (typeof attempt(value, new Map()) === 'string') return 'unsure'
  const result = tryValue(left, right, letter, value)
  if (result.status === 'checked') return 'only'
  if (result.status === 'mismatch') return 'no'
  return result.reason === MAY_BE_OTHERS ? 'yes' : 'unsure'
}

/** Every solution of any of them. */
function together(parts: Roots[]): Roots {
  if (parts.length === 1) return parts[0]
  if (parts.some(part => part.all)) return {}
  try {
    if (parts.every(part => part.poly)) {
      const poly = distinctRoots(parts.reduce<Poly>((p, part) => multiply(p, distinctRoots(part.poly!, [p])), [1n]), [])
      if (degree(poly) <= MAX_ROOTS_DEGREE) return { poly }
    }
  } catch (error) { if (!(error instanceof TooBig)) throw error }
  const lists = parts.map(listOf)
  return lists.every(list => list) ? { list: lists.flatMap(list => list!) } : {}
}

function solutionsOf(cases: Equation[], letter: string): Solutions {
  const solved = cases.every(c => c.left.t === 'var' && !variables(c.right).size)
  const out: Solutions = { letter, cases, solved, hasDecimals: cases.some(c => hasDecimal(c.left) || hasDecimal(c.right)) }
  const known = (parts: (Roots | undefined)[]): parts is Roots[] => parts.every(part => part)
  const attemptAll = (cases: Equation[], letter: string) => cases.map(c => {
    try { return solve(c, letter) } catch (error) {
      if (error instanceof TooBig || error instanceof Undefined || error instanceof Unsure) return undefined
      throw error
    }
  })
  if (solved) {
    const list = cases.map(c => c.right)
    if (list.some(value => typeof attempt(value, new Map()) === 'string')) return out
    // A decimal or 4 × 10² may be rounded, so it is kept as it was written.
    if (list.some(value => hasDecimal(value) || scaleOf(value) !== undefined)) return { ...out, list }
    out.list = list
  }
  const parts = attemptAll(cases, letter)
  if (known(parts)) return { ...together(parts), ...out }
  const core = coreOf(cases.flatMap(c => [c.left, c.right]))
  if (!core) return out
  const inner = attemptAll(cases.map(c => ({ left: without(core, c.left), right: without(core, c.right) })), CORE)
  return known(inner) ? { ...out, core, ...together(inner) } : out
}

// ---------------------------------------------------------------- Comparing two

type Some = 'none' | 'some' | '?'
/** Which solutions of the first the second lacks, and which it has of its own. */
/** `close` is set as well where rounding alone doesn't explain what was written. */
type Relation = { lost: Some; gained: Some; rounded?: boolean; close?: boolean }

const EQUAL: Relation = { lost: 'none', gained: 'none' }
const UNKNOWN: Relation = { lost: '?', gained: '?' }
const flip = (r: Relation): Relation => ({ ...r, lost: r.gained, gained: r.lost })
const isKnown = (s: Roots) => !!(s.poly || s.list || s.all)
const isEqual = (r: Relation) => r.lost === 'none' && r.gained === 'none' && !r.rounded

function relate(a: Solutions, b: Solutions): Relation {
  try {
    if (a.cases.length === b.cases.length && a.cases.every((c, i) => same(c.left, b.cases[i].left) && same(c.right, b.cases[i].right))) return EQUAL
    if (a.core && b.core && same(a.core, b.core)) {
      // sin x = 2 and sin x = 3 have the same solutions, none, so only what is alike counts.
      const r = compareRoots(a, b), known = (s: Some): Some => (s === 'none' ? 'none' : '?')
      return { ...r, lost: known(r.lost), gained: known(r.gained) }
    }
    if (!a.core && !b.core && isKnown(a) && isKnown(b)) return compareRoots(a, b)
    if (!b.core && isKnown(b)) return byTrying(a, b)
    if (!a.core && isKnown(a)) return flip(byTrying(b, a))
    return a.cases.length === 1 && b.cases.length === 1 && isScaled(a.cases[0], b.cases[0]) ? EQUAL : UNKNOWN
  } catch (error) {
    if (error instanceof TooBig || error instanceof Undefined || error instanceof Unsure) return UNKNOWN
    throw error
  }
}

function compareRoots(a: Roots, b: Roots): Relation {
  if (a.all && b.all) {
    const holes = (list: Poly[]) => list.reduce<Poly>((p, hole) => multiply(p, distinctRoots(hole, [p])), [1n])
    return isEqual(comparePolys(holes(a.all), holes(b.all))) ? EQUAL : UNKNOWN
  }
  if (a.all) {
    const inHole = a.all.some(hole => !b.poly || countRealRoots(gcd(b.poly, distinctRoots(hole, []))) > 0)
    return { lost: 'some', gained: !inHole ? 'none' : b.poly ? 'some' : '?' }
  }
  if (b.all) return flip(compareRoots(b, a))
  // A value that was written down may be rounded, so it is tried as it is.
  if (a.poly && b.list && !a.list) return comparePolyAndList(a.poly, b.list, !!a.hasDecimals)
  if (a.list && b.poly && !b.list) return flip(comparePolyAndList(b.poly, a.list, !!b.hasDecimals))
  if (a.poly && b.poly) return comparePolys(a.poly, b.poly)
  if (a.list && b.list) return compareLists(a.list, b.list)
  return UNKNOWN
}

function comparePolys(p: Poly, q: Poly): Relation {
  const shared = gcd(p, q), count = countRealRoots(shared)
  const lost = countRealRoots(p) > count, gained = countRealRoots(q) > count
  // x² + 1 = 0 and x² + 2 = 0 both have no real solutions, but one isn't got from the other.
  if (!lost && !gained && degree(p) > degree(shared) && degree(q) > degree(shared)) return UNKNOWN
  return { lost: lost ? 'some' : 'none', gained: gained ? 'some' : 'none' }
}

function comparePolyAndList(p: Poly, list: Node[], wholes: boolean): Relation {
  const found: { low: Rational; high: Rational }[] = []
  let wrong = false, unsure = false, rounded = false, close = false
  for (const value of list) {
    let at = locate(p, value)
    if (at === 'wrong' && hasAngle(value) && locate(p, inDegrees(value)) !== 'wrong') at = 'unsure'
    if (at === 'wrong') {
      const lead = p[p.length - 1], size = lead < 0n ? -lead : lead
      const near = isolate(p).map(({ low, high }) => {
        const middle = (low + high) / 2, n = BigInt(Math.round(middle * Number(size))), isRational = signAt(p, n, size) === 0
        return nearness(isRational ? Number(n) / Number(size) : middle, { isRational, hasDecimals: false, wholes }, value)
      }).reduce((a, b) => (worse(a, b) === a ? b : a), 'no')
      if (near === 'no') wrong = true
      else unsure = true
      if (near === 'rounded' || near === 'close') rounded = true
      close ||= near === 'close'
    } else if (at === 'unsure') unsure = true
    else {
      const { low, high } = at
      rounded ||= at.rounded
      const again = found.some(r => {
        const from = later(r.low, low) ? r.low : low, to = later(r.high, high) ? high : r.high
        return !later(from, to) && countRootsBetween(p, from, to) > 0
      })
      if (!again) found.push({ low, high })
    }
  }
  return {
    lost: found.length === countRealRoots(p) ? 'none' : unsure ? '?' : 'some',
    gained: wrong ? 'some' : unsure && !rounded ? '?' : 'none',
    rounded, close,
  }
}

function compareLists(a: Node[], b: Node[]): Relation {
  const table = a.map(x => b.map((y): Answer => {
    const there = eitherWay(x, y)
    return there === 'no' && isOtherAngle(x, y) ? 'unsure' : there
  }))
  const both = [table, b.map((_, j) => table.map(row => row[j]))]
  const missing = (rows: Answer[][]): Some => (rows.some(row => row.every(x => x === 'no')) ? 'some'
    : rows.every(row => row.some(x => x === 'yes' || x === 'rounded' || x === 'close')) ? 'none' : '?')
  const has = (x: Answer, but: Answer[]) => both.flat().some(row => row.includes(x) && !row.some(y => but.includes(y)))
  const close = has('close', ['yes', 'rounded'])
  return { lost: missing(both[0]), gained: missing(both[1]), rounded: close || has('rounded', ['yes']), close }
}

/** Whether a solution may have been given as this whole number: 131° for cos⁻¹(−13/20). */
function mayBeWhole({ left, right }: Equation, letter: string, value: Node): boolean {
  const whole = exact(value)
  if (whole?.d !== 1n || hasDecimal(value)) return false
  const isAbove = (view: (node: Node) => Node, by: bigint): boolean | undefined => {
    const at = attempt(view(less(left, right)), new Map([[letter, attempt(number(2n * whole.n + by, 2n), new Map()) as Real]]))
    return typeof at === 'string' ? undefined : at.v > 0n
  }
  const crosses = (view: (node: Node) => Node) => { const a = isAbove(view, -1n), b = isAbove(view, 1n); return a !== undefined && b !== undefined && a !== b }
  if (!hasAngle(left) && !hasAngle(right)) return crosses(node => node)
  // Past one turn it is taken to be in degrees.
  return crosses(inDegrees) || (whole.n < 7n && whole.n > -7n && crosses(node => node))
}

/** The solutions of b put into a, whose own aren't known. */
function byTrying(a: Solutions, b: Solutions): Relation {
  const values = listOf(b)
  if (!values || b.all) return UNKNOWN
  const fits = values.map(value => {
    const each = a.cases.map(c => {
      const own = fit(c.left, c.right, a.letter, value)
      return own === 'no' && mayBeWhole(c, a.letter, value) ? 'unsure' : own
    })
    return each.find(f => f === 'only') ?? each.find(f => f === 'yes') ?? each.find(f => f === 'unsure') ?? 'no'
  })
  return {
    lost: a.cases.length === 1 && fits.includes('only') ? 'none' : '?',
    gained: fits.includes('no') ? 'some' : fits.includes('unsure') ? '?' : 'none',
  }
}

/** Whether the solutions of b are ones that solving a can let in: by squaring both sides, or by clearing a fraction. |x − 4| = 2x + 1 has the case x − 4 = 2x + 1. */
function letsIn(a: Solutions, b: Solutions): boolean {
  try {
    let all: Poly = [1n]
    for (const { left, right } of a.cases) {
      const p = isRational(left) && isRational(right) ? { left, right } : { left: squared(left), right: squared(right) }
      const f = p.left && p.right && fraction(less(p.left, p.right))
      if (f?.top.length) all = multiply(all, distinctRoots(f.top, [all]))
    }
    return compareRoots({ poly: all }, b).gained === 'none'
  } catch (error) {
    if (error instanceof TooBig || error instanceof Undefined || error instanceof Unsure) return true
    throw error
  }
}

/** Whether one equation is the other times a number, its sides moved about at will. */
function isScaled(a: Equation, b: Equation): boolean {
  const x = less(a.left, a.right), y = less(b.left, b.right)
  const names = [...variables(x)], others = variables(y)
  if (!names.length || names.length > 3 || names.length !== others.size || names.some(name => !others.has(name))) return false
  for (const at of stretches([x, y], names).groups.flat()) {
    const p = attempt(x, at), q = attempt(y, at)
    if (typeof p === 'string' || typeof q === 'string' || nearZero(p) || nearZero(q)) continue
    const by = asFraction(p.v, q.v)
    if (!by) return false
    const scaled: Node = { t: 'mul', a: by, b: y }
    return equality(x, scaled) === 'yes' && equality(scaled, x) === 'yes'
  }
  return false
}

/** The simple fraction that p/q must be, if it is one. */
function asFraction(p: bigint, q: bigint): Node | undefined {
  const sign = (p < 0n) !== (q < 0n) ? -1n : 1n
  let a = p < 0n ? -p : p, b = q < 0n ? -q : q
  const top = a, bottom = b
  let [n0, n1, d0, d1] = [0n, 1n, 1n, 0n]
  while (b) {
    const whole = a / b
    ;[n0, n1, d0, d1] = [n1, whole * n1 + n0, d1, whole * d1 + d0]
    if (d1 > 1000000n || n1 > 1000000n) return undefined
    const gap = top * d1 - n1 * bottom
    if ((gap < 0n ? -gap : gap) << 100n < bottom) return n1 ? number(sign * n1, d1) : undefined
    ;[a, b] = [b, a % b]
  }
  return undefined
}

// ---------------------------------------------------------------- Going through the lines

/** A number short enough to say. */
function spoken(letter: string, node: Node): string | undefined {
  const value = exact(node)
  if (!value || !/^[a-zA-Z]$/.test(letter) || value.d > 999n || value.n > 99999n || value.n < -99999n) return undefined
  return `${letter} = ${value.n < 0n ? '−' : ''}${value.n < 0n ? -value.n : value.n}${value.d === 1n ? '' : `/${value.d}`}`
}

/** Whether it divides by zero, say. */
const hasNoValue = (node: Node) => !variables(node).size && attempt(node, new Map()) === 'undefined'
const isLetter = (node?: Node) => node?.t === 'var'
const sameLetters = (a: Node, b: Node) => { const x = variables(a), y = variables(b); return x.size === y.size && [...x].every(name => y.has(name)) }

function decimals(node: Node, into = new Set<string>()): Set<string> {
  if (node.t === 'num' && node.decimals !== undefined) into.add(`${node.n}/${node.d}`)
  if ('a' in node) decimals(node.a, into)
  if ('b' in node) decimals(node.b, into)
  return into
}

class Work {
  readonly found: LineCheck[] = []
  private readonly steps: Step[]
  /** Letters with a relation to others, or everything, once something couldn't be read: a step may then have a reason that isn't seen. */
  private readonly tied = new Set<string>()
  private lostTrack = false
  /** A decimal that may be rounded has come in, so small differences prove nothing. */
  private loose = false
  /** Where the problem now being worked on starts. */
  private base = 0
  private readonly held: { step: number; from: number }[] = []
  private readonly known = new Map<number, Relation>()

  /** Whether something said before the first line may be a reason to leave a value out. */
  private readonly told: boolean

  constructor(steps: Step[], told: boolean) {
    this.steps = steps
    this.told = told
  }

  private say(status: LineCheck['status'], reason: string, from: number | null = null): LineCheck { return { status, reason, from } }
  private above(from: number, at: number) { return from === at - 1 ? 'the line above' : 'an earlier line' }

  run(): LineCheck[] {
    this.steps.forEach((step, i) => {
      this.found.push(this.look(step, i))
      if (i > this.base && this.found[i].status !== 'follows' && (step.about || step.cases.some(sides => sides.some(hasDecimal)))) this.loose = true
    })
    this.finish()
    return this.found
  }

  private look(step: Step, i: number): LineCheck {
    step.part = this.base
    if (step.unread !== undefined) {
      this.lostTrack = true
      return this.say('unchecked', step.unread)
    }
    if (step.continued) return this.carryOn(step, i)
    const single = step.cases.length === 1 ? step.cases[0] : undefined
    if (single) { step.last = single[single.length - 1]; if (single.length > 1) step.head = single[0] }
    if (single?.length === 1) return this.expression(step, i)
    if (step.cases.every(sides => sides.every(side => !variables(side).size))) return this.arithmetic(step, i)
    return this.equation(step, i)
  }

  /** A line with no equals sign. Nothing says it should equal the line above, so it is never called wrong. */
  private expression(step: Step, i: number): LineCheck {
    if (i === 0) return this.say('start', 'Taken as written.')
    for (let j = i - 1; j >= this.base; j--) {
      const from = this.steps[j].last
      if (from && equality(from, step.last!) === 'yes') return this.say('follows', `It is equal to ${this.above(j, i)}.`, j)
    }
    return this.say('unchecked', this.steps[i - 1].last ? 'It isn’t shown to equal the line above.' : 'There is nothing above to compare it with.')
  }

  /** Whether every equals sign between numbers holds: the worst of them decides. */
  private sums(sides: Node[]): Answer {
    let worst: Answer = sides.some(hasNoValue) ? 'unsure' : 'yes'
    for (let k = 1; k < sides.length; k++) {
      if (!variables(sides[k - 1]).size && !variables(sides[k]).size) worst = worse(worst, eitherWay(sides[k - 1], sides[k]))
    }
    return worst
  }

  private arithmetic(step: Step, i: number): LineCheck {
    const worst = step.cases.map(sides => this.sums(sides)).reduce(worse)
    const before = this.steps.slice(this.base, i).findLastIndex(s => s.set) + this.base
    const equation = before >= this.base ? this.steps[before].set : undefined
    if (worst === 'yes') {
      if (equation) return equation.all && !equation.core ? this.say('follows', 'It is true, as the line above always is.', before) : this.say('unchecked', 'It is true, but it says nothing about the line above.')
      return i === 0 ? this.say('start', 'Taken as written.') : this.lostTrack ? this.say('unchecked', 'It is true on its own.') : this.say('follows', 'It is true.')
    }
    if (worst !== 'no') return this.say('unchecked', worst === 'rounded' ? ROUNDED : worst === 'close' ? SIDES_CLOSE : 'Its value is too close to call.')
    if (equation) {
      if (!equation.core && step.cases.length === 1 && equation.poly && countRealRoots(equation.poly) === 0) {
        return this.say('follows', 'It can’t be true, so there are no real solutions.', before)
      }
      this.lostTrack = true
      return this.say('unchecked', 'It isn’t true. That is only right if it rules a value out.')
    }
    if (this.lostTrack || step.hedged || this.tied.size || step.cases.length > 1) return this.say('unchecked', 'It isn’t true on its own.')
    return this.say('wrong', 'The two sides aren’t equal.')
  }

  /** "= …" under a line: the end of that line and this must be equal. */
  private carryOn(step: Step, i: number): LineCheck {
    const above = this.steps[i - 1]
    const isValue = step.cases.every(sides => sides.every(side => !variables(side).size))
    if (above?.set?.solved && isValue) {
      const head: Node = { t: 'var', name: above.set.letter }
      step.cases = step.cases.map(sides => [head, ...sides])
      step.head = head
      if (step.cases.length === 1) step.last = step.cases[0][step.cases[0].length - 1]
      step.renamed = above.renamed
      const result = this.equation(step, i)
      // An equals sign ties it to the line above, whatever else isn't known.
      if (result.status === 'unchecked' && !step.hedged && this.crosses(i - 1, i)) return this.say('wrong', NOT_EQUAL, i - 1)
      return result
    }
    if (step.cases.length > 1) { this.lostTrack = true; return this.say('unchecked', 'It has more than one value.') }
    const [sides] = step.cases
    step.last = sides[sides.length - 1]
    if (!above?.last) return this.say(i ? 'unchecked' : 'start', i ? 'The line above couldn’t be read, so there is nothing to compare it with.' : 'Taken as written.')
    step.head = above.head
    const result = this.link(step, i, [above.last, ...sides])
    if (step.head) {
      const names = variables(step.last, variables(step.head))
      if (names.size === 1) step.set = solutionsOf([{ left: step.head, right: step.last }], [...names][0])
    }
    return result
  }

  private link(step: Step, i: number, sides: Node[]): LineCheck {
    const { head } = step
    // Written after 2x + 3 = 7, "= 4" more likely gives a value of x than says that 7 is 4.
    const plain = !head || (isLetter(head) && !sides.some(side => variables(side).has((head as { name: string }).name))) || !!this.steps[i - 1].set?.all
    let doubt = '', worst: Answer = 'yes'
    for (let k = 1; k < sides.length; k++) {
      const a = sides[k - 1], b = sides[k], there = eitherWay(a, b)
      if (there === 'yes') continue
      if (there !== 'no' || step.hedged || !plain || !sameLetters(a, b) || !this.isFree(a, i)) {
        if (worse(worst, there) === worst) continue
        worst = there
        doubt = there === 'rounded' ? ROUNDED : there === 'close' ? (k === 1 ? CLOSE : SIDES_CLOSE) : there === 'no' ? 'It isn’t equal to the line above, unless something else on the page explains it.' : 'It couldn’t be shown to equal the line above.'
        continue
      }
      if (k === 1 && sides.length === 2) {
        for (let j = i - 2; j >= this.base && this.steps[j + 1].continued; j--) {
          const earlier = this.steps[j].last
          if (earlier && equality(earlier, b) === 'yes') return this.say('follows', 'It is equal to an earlier line.', j)
        }
      }
      return this.say('wrong', k === 1 ? NOT_EQUAL : 'The two sides aren’t equal.', i - 1)
    }
    return doubt ? this.say('unchecked', doubt) : this.say('follows', 'It is equal to the line above.', i - 1)
  }

  /** Whether nothing so far says anything about its letters, so that it means the same for all their values. */
  private isFree(node: Node, i: number): boolean {
    const names = variables(node)
    if (!names.size) return true
    if (this.lostTrack) return false
    // The lines this one carries on from say only what the first letter stands for.
    let first = i
    while (first > 0 && this.steps[first].continued) first--
    return !this.steps.slice(0, first).some(s => !s.set?.all && s.cases.some(sides => sides.length > 1 && sides.some(side => [...variables(side)].some(name => names.has(name)))))
  }

  private equation(step: Step, i: number): LineCheck {
    // x_1 = 2, x_2 = 3 are values of x.
    const letters = [...new Set(this.steps.slice(this.base, i).flatMap(s => (s.set ? [s.set.letter] : [])))]
    const seen = new Set(this.steps.slice(this.base, i).flatMap(s => (s.renamed ? [] : s.cases.flatMap(sides => sides.flatMap(side => [...variables(side)])))))
    step.cases = step.cases.map(sides => {
      const [head] = sides, base = head.t === 'var' ? letters.find(name => head.name.startsWith(`${name}_`) && !seen.has(head.name)) : undefined
      if (!base || sides.slice(1).some(side => variables(side).size)) return sides
      step.renamed = true
      return [{ t: 'var', name: base }, ...sides.slice(1)]
    })

    const names = new Set<string>()
    for (const sides of step.cases) for (const side of sides) variables(side, names)
    const sums = step.cases.map(sides => this.sums(sides))
    const equations = step.cases.map(sides => this.oneEquation(sides))
    const isStart = i === 0
    if (sums.includes('no') && !step.hedged) {
      if (names.size === 1 && equations.every(e => e)) step.set = solutionsOf(equations as Equation[], [...names][0])
      return this.say('wrong', 'Two of its sides aren’t equal.')
    }
    if (sums.includes('rounded') || sums.includes('close')) this.loose = true
    if (equations.some(e => !e)) {
      for (const name of names) this.tied.add(name)
      return this.say(isStart ? 'start' : 'unchecked', isStart ? 'Taken as written.' : 'It holds more than one equation.')
    }
    if (names.size > 1) return this.formula(i, equations as Equation[], names)

    const [letter] = names, set = step.set = solutionsOf(equations as Equation[], letter)
    if (isStart) return this.say('start', 'Taken as written.')
    const rivals = this.rivals(i, letter)
    if (set.all && !rivals.some(j => this.steps[j].set!.all)) return this.identity(i)
    if (!rivals.length) {
      return this.steps.slice(0, i).every(s => s.unread !== undefined && !s.cases.length) && !this.lostTrack
        ? this.say('start', 'Taken as written.') : this.say('unchecked', 'There is nothing above to compare it with.')
    }
    const result = this.judge(step, i, rivals)
    if (result.status !== 'follows') return result
    if (step.cases.some(sides => sides.some(hasNoValue))) return this.say('unchecked', 'One of its sides has no value.')
    return sums.includes('close') ? this.say('unchecked', SIDES_CLOSE) : result
  }

  /** An equation in more than one letter: only moving its terms about, or scaling it, can be followed. */
  private formula(i: number, equations: Equation[], names: Set<string>): LineCheck {
    for (const name of names) this.tied.add(name)
    if (i === 0) return this.say('start', 'Taken as written.')
    if (equations.length === 1) {
      for (let j = i - 1; j >= this.base; j--) {
        const other = this.steps[j], before = other.head && other.last && other.cases.length === 1 ? { left: other.head, right: other.last } : undefined
        if (before && isScaledSafely(before, equations[0])) return this.say('follows', `It says the same as ${this.above(j, i)}.`, j)
      }
    }
    return this.say('unchecked', 'It has more than one letter.')
  }

  /** The one equation a = b = c comes to, if all but one of its equals signs always hold. */
  private oneEquation(sides: Node[]): Equation | undefined {
    if (sides.length === 2) return { left: sides[0], right: sides[1] }
    const open: number[] = []
    for (let k = 1; k < sides.length; k++) {
      const numbers = !variables(sides[k - 1]).size && !variables(sides[k]).size
      if (!numbers && equality(sides[k - 1], sides[k]) !== 'yes') open.push(k)
    }
    if (open.length > 1) return undefined
    const k = open[0] ?? 1
    // x = 10/2 = 5 goes on as x = 5.
    return { left: sides[k - 1], right: sides.slice(k).every(side => !variables(side).size) ? sides[sides.length - 1] : sides[k] }
  }

  private identity(i: number): LineCheck {
    const step = this.steps[i], above = this.steps[i - 1].last, [sides] = step.cases
    if (above && step.cases.length === 1 && !step.set!.core && sides.some(side => equality(above, side) === 'yes')) {
      return this.say('follows', 'It is equal to the line above.', i - 1)
    }
    return this.say('unchecked', 'It is true for every value, so it says nothing about the line above.')
  }

  /** Earlier equations in the same letter, the latest first, back to where its problem starts or to `start`. */
  private rivals(i: number, letter: string, start = this.steps[i].part!): number[] {
    const out: number[] = []
    for (let j = i - 1; j >= start; j--) if (this.steps[j].set?.letter === letter) out.push(j)
    return out
  }

  private relation(j: number, i: number): Relation {
    const key = j * 1000 + i
    let known = this.known.get(key)
    if (!known) {
      known = relate(this.steps[j].set!, this.steps[i].set!)
      this.known.set(key, known)
    }
    return known
  }

  /** Whether each of the two has a solution that the other lacks. */
  private crosses(j: number, i: number): boolean {
    const r = this.relation(j, i)
    return r.lost === 'some' && r.gained === 'some'
  }

  private judge(step: Step, i: number, rivals: number[]): LineCheck {
    const set = step.set!, latest = rivals[0], first = rivals[rivals.length - 1]
    const last = this.steps[latest].set!
    // Nothing goes back to an equation once it is solved but to start on another, or on the next case.
    const isBack = last.solved && !set.solved
    const equal = this.rivals(i, set.letter, 0).find(j => isEqual(this.relation(j, i)))
    if (equal !== undefined) {
      const isOwn = equal >= this.base
      // What an earlier problem came to says nothing about this one.
      if (!isOwn && !isBack && rivals.some(j => !this.steps[j].set!.solved)) return this.say('unchecked', 'It has the same solutions as an earlier line, but not as the line above.')
      if (isBack && (!isOwn || (this.steps[equal].set!.solved && !this.steps[first].set!.solved && this.isDone(rivals)))) this.base = step.part = i
      return this.say('follows', `It has the same solutions as ${this.above(equal, i)}.`, equal)
    }
    // The earliest line it goes with is the nearest to what was exact.
    const rounded = rivals.map(j => this.relation(j, i)).findLast(r => r.rounded && r.gained === 'none')
    if (rounded) {
      this.loose = true
      return this.say('unchecked', rounded.close ? CLOSE : rounded.lost === 'some' ? 'It is one of the solutions, once rounded.' : ROUNDED)
    }
    // What a line proved equal to it shows counts for a line whose own solutions aren't known.
    const alike = (j: number) => rivals.filter(k => k === j || isEqual(this.relation(Math.min(j, k), Math.max(j, k))))
    const isCase = (j: number) => letsIn(this.steps[j].set!, set)
    const startsAgain = () => {
      this.base = step.part = i
      return this.say('unchecked', 'It doesn’t go with the lines above, so it may be a new problem.')
    }
    if (isBack && rivals.every(j => alike(j).some(k => this.relation(k, i).gained === 'some')) && !rivals.some(isCase)) return startsAgain()
    if (rivals.every(j => alike(j).some(k => this.crosses(k, i))) && !rivals.some(isCase)) {
      if (last.solved && !step.continued && this.isOther(step, i, rivals)) return startsAgain()
      const before = new Set<string>()
      for (const s of this.steps.slice(this.base, i)) for (const sides of s.cases) for (const side of sides) decimals(side, before)
      const fresh = !set.solved && step.cases.some(sides => sides.some(side => [...decimals(side)].some(d => !before.has(d))))
      if (this.isCertain(step) && !this.loose && !fresh && !this.fitsEarlier(i)) return this.say('wrong', `It doesn’t have the same solutions as ${this.above(latest, i)}.`, latest)
      return this.say('unchecked', 'It doesn’t have the same solutions as the lines above, but something else on the page may explain it.')
    }
    const wider = rivals.find(j => { const r = this.relation(j, i); return r.gained === 'none' && r.lost !== 'none' })
    if (wider !== undefined) {
      this.held.push({ step: i, from: wider })
      return this.say('unchecked', this.relation(wider, i).lost === '?' ? MAY_FIT : 'It is only some of the solutions.', wider)
    }
    const narrower = rivals.find(j => { const r = this.relation(j, i); return r.gained === 'some' && (r.lost !== 'some' || isCase(j)) })
    if (narrower === undefined) {
      // An equation that nothing ties to those above is taken for a new problem once they are solved: cos x = 1/2 after x = 3, or after x² = −4.
      const isOver = isBack || (!set.solved && !last.core && !!last.poly && countRealRoots(last.poly) === 0)
      if (isOver && rivals.every(j => this.relation(j, i).gained === '?')) this.base = step.part = i
      return this.say('unchecked', 'It couldn’t be compared with the lines above.')
    }
    const extra = this.extra(narrower, i)
    return this.say('unchecked', extra ? `It lets in ${extra}, which doesn’t fit ${this.above(narrower, i)}.` : 'It lets in a value that doesn’t fit the line above.', narrower)
  }

  /** Whether a value after a value may be of something else that goes by the same letter: a second area or slope, or the next row of a table. */
  private isOther(step: Step, i: number, rivals: number[]): boolean {
    const { letter } = step.set!, values = rivals.map(j => this.steps[j].set!), [last] = values
    const isBareValue = (s: Solutions) => s.cases.every(c => isBare(c.right))
    if (this.steps.slice(rivals[0] + 1, i).some(s => s.set?.solved && s.set.letter !== letter)) return true
    // The first row of a table: x = 0 and then y = 5.
    const next = this.steps[i + 1]?.cases ?? []
    if (next.length && next.every(([head, ...rest]) => head.t === 'var' && head.name !== letter && rest.length && !rest.some(side => variables(side).size))) return true
    const onlyValues = values.every(s => s.solved)
    // Answers alone, with nothing they were worked out from.
    if (onlyValues && values.every(isBareValue) && isBareValue(step.set!)) return true
    if (step.cases.every(sides => sides.slice(1).every(isBare))) return false
    // (5 ± 3)/2 under (5 ± 1)/2 carries on with the same equation.
    return step.cases.length === 1 || onlyValues || isBareValue(last)
  }

  /** Whether it goes with a line of an earlier problem. Where a problem starts is only a guess. */
  private fitsEarlier(i: number): boolean {
    return this.rivals(i, this.steps[i].set!.letter, 0).some(j => j < this.base && !this.steps[j].set!.all && this.relation(j, i).gained === 'none')
  }

  /** Whether the values found so far are all the solutions of the equation the problem starts from. */
  private isDone(rivals: number[]): boolean {
    const sets = rivals.map(j => this.steps[j].set!), whole = sets[sets.length - 1]
    return isEqual(relate(whole, joined(whole.letter, sets.filter(s => s.solved))))
  }

  /** Whether a root that was left out may only be one that makes no sense, as a negative length does. x, y and z are letters for any number. */
  private mayBeALength(letter: string, dropped: Node): boolean {
    const at = attempt(dropped, new Map())
    return !/^[xyz]$/.test(letter) && (typeof at === 'string' || at.v <= 0n)
  }

  private isCertain(step: Step): boolean {
    return !step.hedged && !step.renamed && !this.lostTrack && !this.tied.has(step.set!.letter)
  }

  /** A solution of line i that line j hasn't. */
  private extra(j: number, i: number): string | undefined {
    const a = this.steps[j].set!, b = this.steps[i].set!
    if (b.core || b.all) return undefined
    const value = listOf(b)?.find(value => relate(a, { letter: b.letter, cases: [{ left: { t: 'var', name: b.letter }, right: value }], solved: true, list: [value] }).gained === 'some')
    return value && spoken(b.letter, value)
  }

  /** What can only be known once every line has been read. */
  private finish() {
    const reasons = this.told || this.lostTrack || this.tied.size > 0 || this.steps.some(s => s.hedged)
    const blamed = new Set<number>()
    for (const { step: i, from } of this.held) {
      const whole = this.steps[from].set!, step = this.steps[i]
      const parts: Solutions[] = []
      let back = false
      for (let j = from + 1; j < this.steps.length; j++) {
        const s = this.steps[j].set
        if (!s || s.letter !== whole.letter) continue
        const r = this.relation(from, j)
        if (isEqual(r)) back ||= j > i
        else if (r.gained === 'none') parts.push(s)
      }
      const union = joined(whole.letter, parts)
      const r = relate(whole, union)
      if (isEqual(r)) {
        this.found[i] = isFactor(step.set!, whole) ? this.say('follows', `It is one of the cases of ${this.above(from, i)}.`, from) : this.say('unchecked', 'It is only some of the solutions.', from)
        continue
      }
      if (r.lost !== 'some' || r.rounded || back) {
        if (back) this.found[i] = this.say('unchecked', 'It leaves out a solution, which comes back further down.', from)
        continue
      }
      const dropped = this.dropped(whole, union), name = dropped && spoken(whole.letter, dropped)
      const isExtra = dropped !== undefined && this.fitsFirst(dropped, i) === false
      const reason = `It leaves out ${name ?? 'a solution'}${isExtra ? ', which doesn’t fit the first line' : ''}.`
      const certain = !reasons && !this.loose && !step.renamed && !whole.solved && !blamed.has(from) && dropped !== undefined && !this.mayBeALength(whole.letter, dropped) && this.fitsFirst(dropped, i) === true
      if (certain) { this.found[i] = this.say('wrong', reason, from); blamed.add(from) }
      else this.found[i] = this.say('unchecked', blamed.has(from) ? 'It is only some of the solutions.' : reason, from)
    }

    // An answer that doesn't fit the problem is wrong, unless it is one that squaring or clearing a fraction lets in: it may be tried next.
    const i = this.steps.length - 1, step = this.steps[i]
    if (!step?.set?.solved || this.steps.some((s, j) => s.part === step.part && this.found[j].status === 'wrong') || !this.isCertain(step) || this.loose) return
    const first = this.rivals(i, step.set.letter).pop()
    if (first === undefined || this.steps[first].hedged || this.relation(first, i).gained !== 'some') return
    const start = this.steps[first].set!, reason = `${this.extra(first, i) ?? 'A solution'} doesn’t fit the first line.`
    const slip = this.found[i].status === 'unchecked' && !this.fitsEarlier(i) && step.set.list?.some(value => start.cases.every(c => isNeverLetIn(c, start.letter, value)))
    this.found[i] = this.say(slip ? 'wrong' : 'unchecked', reason, first)
  }

  /** A solution of `whole` that `part` lacks. */
  private dropped(whole: Solutions, part: Solutions): Node | undefined {
    if (whole.core || whole.all) return undefined
    return listOf(whole)?.find(value => {
      const one: Solutions = { letter: whole.letter, cases: [{ left: { t: 'var', name: whole.letter }, right: value }], solved: true, list: [value] }
      return relate(part, one).gained === 'some'
    })
  }

  /** Whether a value that was left out fits the line the work started from, so that leaving it out isn't the right thing to do. */
  private fitsFirst(value: Node, i: number): boolean | undefined {
    const letter = this.steps[i].set!.letter, first = this.rivals(i, letter).pop()
    if (first === undefined) return undefined
    const one: Solutions = { letter, cases: [{ left: { t: 'var', name: letter }, right: value }], solved: true, list: [value] }
    const { gained } = relate(this.steps[first].set!, one)
    return gained === '?' ? undefined : gained === 'none'
  }
}

/** Whether a value that doesn't fit can't have come from solving the equation properly either. */
function isNeverLetIn({ left, right }: Equation, letter: string, value: Node): boolean {
  if (fit(left, right, letter, value) !== 'no') return false
  const at = new Map([[letter, attempt(value, new Map())]]) as Map<string, Real>
  // Where it has no value at all, what it was multiplied by, or a log, is to blame.
  if (typeof attempt(left, at) === 'string' || typeof attempt(right, at) === 'string') return false
  const has = (node: Node): boolean => node.t === 'root' || (node.t === 'fn' && !['ln', 'exp'].includes(node.name)) || ('a' in node && has(node.a)) || ('b' in node && has(node.b))
  if (!has(left) && !has(right)) return true
  const a = squared(left), b = squared(right)
  return !!a && !!b && fit(a, b, letter, value) === 'no'
}

const ROUNDED = 'It is right once rounded.'
const CLOSE = 'It is close to the line above, but not equal. Check the rounding.'
const SIDES_CLOSE = 'The two sides are close, but not equal. Check the rounding.'
const NOT_EQUAL = 'It isn’t equal to the line above.'
const MAY_FIT = 'It fits the line above, but there could be other solutions.'

/** Whether it can be one of the factors of the other: (x + 3)² = 0 isn't a case of (x + 3)(x + 8) = 0. */
function isFactor(part: Solutions, whole: Solutions): boolean {
  if (part.solved || part.cases.length > 1 || whole.cases.length > 1) return true
  try {
    const [p, q] = [part, whole].map(({ cases: [c] }) => fraction(less(c.left, c.right))?.top)
    return !p?.length || !q?.length || degree(gcd(p, q)) === degree(p)
  } catch (error) {
    if (error instanceof TooBig || error instanceof Undefined) return true
    throw error
  }
}

/** The solutions of any of them, as one. */
function joined(letter: string, parts: Solutions[]): Solutions {
  return { letter, cases: parts.flatMap(s => s.cases), solved: false, ...(parts.length && parts.every(s => s.core) ? { core: parts[0].core } : {}), ...unionOf(parts) }
}

function unionOf(parts: Solutions[]): Roots {
  try { return parts.length && parts.every(isKnown) ? together(parts.map(({ poly, list, all }) => ({ poly, list, all }))) : {} } catch { return {} }
}

function isScaledSafely(a: Equation, b: Equation): boolean {
  try { return isScaled(a, b) } catch { return false }
}

/** Checks each line against those above it. There are as many answers as lines, in the same order. */
export function checkLines(lines: Line[]): LineCheck[] {
  const steps: Step[] = []
  let started = false, spokenFor = false
  lines.slice(0, MAX_LINES).forEach((line, number) => {
    if (line.latex.trim()) {
      steps.push(...read(line, number))
      started = true
    } else if (!/\p{L}/u.test(line.words) || /^unreadable$/i.test(line.words.trim())) {
      // Something is there that couldn't be read.
      steps.push(...read({ latex: '', words: '' }, number))
      started = true
    } else if (!isPlain(line.words)) {
      // Between the lines it may bring in something new; before them it only says what the problem is.
      if (started) steps.push(...read({ latex: '', words: '' }, number))
      else spokenFor = true
    }
  })
  const work = new Work(steps, spokenFor), checks = work.run()
  return lines.map((line, number): LineCheck => {
    const own = steps.flatMap((step, i) => (step.line === number ? [checks[i]] : []))
    if (!own.length) return { status: 'unchecked', reason: number < MAX_LINES ? 'Words aren’t checked.' : 'There are too many lines.', from: null }
    if (!line.latex.trim()) return { status: 'unchecked', reason: /\p{L}/u.test(line.words) ? 'Words aren’t checked.' : 'It couldn’t be read.', from: null }
    const worst = own.find(c => c.status === 'wrong') ?? own.find(c => c.status === 'unchecked') ?? own[0]
    const from = worst.from === null ? null : steps[worst.from].line
    return { ...worst, from: from === number ? null : from }
  })
}
