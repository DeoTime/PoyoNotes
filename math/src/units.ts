// Whether the units in a line agree. Units are what stands inside \mathrm{} or \text{}, written as \mathrm{m/s^{2}}.
// A line is called wrong only when two things that should be the same kind both carry units, and the units differ.
import { attempt, exact, hasAngle, hasDecimal } from './check.ts'
import { type Node, Unreadable, ending, parseValue, variables } from './latex.ts'

export type UnitCheck = { status: 'ok' | 'wrong' | 'none' | 'unread'; reason: string }

/** Powers of m, kg, s, A, K, mol and cd. */
type Size = number[]
type Unit = { size: Size; factor: number; name: string }

const PLAIN: Size = [0, 0, 0, 0, 0, 0, 0]
const unit = (factor: number, m = 0, kg = 0, s = 0, a = 0, k = 0, mol = 0, cd = 0): [number, Size] => [factor, [m, kg, s, a, k, mol, cd]]

/** Read whole before anything is taken for a prefix: min is not a milli-inch, nor cd a hundredth of a day. */
const WHOLE = new Map(Object.entries({
  min: unit(60, 0, 0, 1), h: unit(3600, 0, 0, 1), hr: unit(3600, 0, 0, 1), hrs: unit(3600, 0, 0, 1), d: unit(86400, 0, 0, 1), t: unit(1000, 0, 1),
  ha: unit(10000, 2), L: unit(0.001, 3), l: unit(0.001, 3), mi: unit(1609.344, 1), in: unit(0.0254, 1), ft: unit(0.3048, 1), yd: unit(0.9144, 1),
  lb: unit(0.45359237, 0, 1), mph: unit(0.44704, 1, 0, -1), cd: unit(1, 0, 0, 0, 0, 0, 0, 1), mol: unit(1, 0, 0, 0, 0, 0, 1), rad: unit(1), Pa: unit(1, -1, 1, -2),
}))
const BASE = new Map(Object.entries({
  m: unit(1, 1), g: unit(0.001, 0, 1), s: unit(1, 0, 0, 1), A: unit(1, 0, 0, 0, 1), K: unit(1, 0, 0, 0, 0, 1), mol: unit(1, 0, 0, 0, 0, 0, 1),
  N: unit(1, 1, 1, -2), J: unit(1, 2, 1, -2), W: unit(1, 2, 1, -3), Wh: unit(3600, 2, 1, -2), Pa: unit(1, -1, 1, -2), Hz: unit(1, 0, 0, -1),
  C: unit(1, 0, 0, 1, 1), V: unit(1, 2, 1, -3, -1), 'Ω': unit(1, 2, 1, -3, -2), F: unit(1, -2, -1, 4, 2), L: unit(0.001, 3), l: unit(0.001, 3),
  eV: unit(1.602176634e-19, 2, 1, -2), bar: unit(100000, -1, 1, -2), cal: unit(4.184, 2, 1, -2),
}))
const PREFIXES = new Map(Object.entries({ p: 1e-12, n: 1e-9, 'µ': 1e-6, 'μ': 1e-6, u: 1e-6, m: 1e-3, c: 0.01, d: 0.1, k: 1e3, M: 1e6, G: 1e9, T: 1e12 }))

const times = (a: Size, b: Size, by = 1): Size => a.map((n, i) => n + b[i] * by)
const alike = (a: Size, b: Size) => a.every((n, i) => Math.abs(n - b[i]) < 1e-9)

function symbol(name: string): [number, Size] | undefined {
  const known = WHOLE.get(name) ?? BASE.get(name)
  if (known) return known
  const prefix = PREFIXES.get(name[0]), base = BASE.get(name.slice(1))
  return prefix && base ? [prefix * base[0], base[1]] : undefined
}

/** What is inside \mathrm{}: kg·m/s^{2}, J/(kg·K). Undefined if it isn't units, or could be read in two ways. */
function readUnit(source: string): Unit | undefined {
  const text = source.replace(/\\(mu|Omega)(?![A-Za-z])\s*/g, (_, name) => (name === 'mu' ? 'µ' : 'Ω')).replace(/\\(cdot|times)(?![A-Za-z])|⋅|\*/g, '·')
    .replace(/\\[,;: ]|~|\s/g, ' ').replace(/\s*([·/()^])\s*/g, '$1').trim()
  let at = 0
  const take = (s: string) => text[at] === s && ++at > 0
  const product = (nested: boolean): Unit | undefined => {
    let out: Unit | undefined, below = false
    for (;;) {
      let next: Unit | undefined
      if (take('(')) {
        next = product(true)
        if (!next || !take(')')) return undefined
      } else if (!out && text.startsWith('1/', at)) {
        at++
        next = { size: PLAIN, factor: 1, name: '' }
      } else {
        const name = /^[A-Za-zµμΩ]+/.exec(text.slice(at))?.[0], found = name ? symbol(name) : undefined
        if (!found) return undefined
        at += name!.length
        next = { size: found[1], factor: found[0], name: name! }
      }
      const raised = /^\^(?:(\d)|\{([-−]?\d{1,2})\})|^[²³]/.exec(text.slice(at))
      if (raised) {
        at += raised[0].length
        const power = raised[0] === '²' ? 2 : raised[0] === '³' ? 3 : Number(raised[1] ?? raised[2].replace('−', '-'))
        next = { ...next, size: next.size.map(n => n * power), factor: next.factor ** power }
      }
      const by: number = below ? -1 : 1
      out = out ? { size: times(out.size, next.size, by), factor: out.factor * next.factor ** by, name: '' } : next
      if (at === text.length || (nested && text[at] === ')')) return out
      if (take('/')) below = true
      // J/kg·K could mean either of two things.
      else if (!below && (take('·') || take(' '))) continue
      else return undefined
    }
  }
  const out = product(false)
  return out && at === text.length ? { ...out, name: text } : undefined
}

/** Stands after an equals sign that says "about equal". */
const ABOUT = '≈'
const MARK = '\\omega_{u'

/** The line with each unit as a letter of its own, and those units. "none" if what looked like units is words or a name. */
function mark(source: string): { text: string; units: Unit[] } | 'none' | undefined {
  const units: Unit[] = []
  let unknown = false, amount = false
  let text = ''
  for (let i = 0; i < source.length;) {
    const open = /^\\(?:mathrm|text|textrm|operatorname)\s*\{/.exec(source.slice(i, i + 24))
    if (!open) { text += source[i++]; continue }
    let end = i + open[0].length, depth = 1
    for (; end < source.length && depth; end++) depth += source[end] === '{' ? 1 : source[end] === '}' ? -1 : 0
    const found = depth ? undefined : readUnit(source.slice(i + open[0].length, end - 1))
    // v_{\mathrm{N}} is a name, and \mathrm{d}x part of an integral.
    if (!found || /[_^]\s*\{?\s*$/.test(text) || /^\s*[A-Za-z]/.test(source.slice(end))) {
      unknown = true
      amount ||= open[0].startsWith('\\mathrm') && /\d(\\[,;: ]|~|\s)*$/.test(text)
    } else {
      text += `${MARK}${units.length}}`
      units.push(found)
    }
    i = end
  }
  return !unknown ? { text, units } : units.length || amount ? undefined : 'none'
}

const ONE_UNIT = String.raw`\\omega_\{u\d+\}(?:\^(?:\d|\{-?\d+\}))?`, GAP = String.raw`(?:\\[,;: ]|~|\s)*`
const NUMBER = String.raw`(?:\d+(?:\.\d+)?|\\[dt]?frac\{\d+\}\{\d+\})`
/** 100 m / 5 s: a number and its unit are one thing, so the unit goes under the slash with it. */
const QUANTITY = new RegExp(String.raw`(?<![\d.^_])(\d+(?:\.\d+)?)${GAP}(${ONE_UNIT})(${GAP}(?:\\cdot${GAP}|·${GAP})?${ONE_UNIT})?`, 'g')

/** 1 h 30 min: a number and its unit, and then more of them. */
const MIXED = new RegExp(String.raw`(?<![\d.^_])${NUMBER}${GAP}${ONE_UNIT}(?:${GAP}${NUMBER}${GAP}${ONE_UNIT})+`, 'g')

/** The line with the parts of 1 h 30 min added together, where they measure the same thing in different units. */
function joinMixed(text: string, units: Unit[]): string {
  const part = new RegExp(`${NUMBER}${GAP}${ONE_UNIT}`, 'g')
  return text.replace(MIXED, all => {
    // 60 km/h 1 h 30 min is a speed times one time, so each run of parts is joined on its own.
    const runs: { unit: Unit; power: string; parts: string[] }[] = []
    for (const [piece] of all.matchAll(part)) {
      const [, index, power] = /\\omega_\{u(\d+)\}(.*)$/s.exec(piece)!, unit = units[Number(index)], run = runs[runs.length - 1]
      if (run && run.power === power && alike(run.unit.size, unit.size) && run.unit.factor !== unit.factor) run.parts.push(piece)
      else runs.push({ unit, power, parts: [piece] })
    }
    return runs.map(({ parts }) => (parts.length > 1 ? `(${parts.join('+')})` : parts[0])).join('')
  })
}

function group(text: string): string {
  return text.replace(QUANTITY, (all, _number, _unit, more: string | undefined, at: number) => {
    const before = text.slice(0, at).trimEnd()
    // In "1/2 m" the metre isn't under the slash, and in "6 J / 2 kg·K" it can't be told.
    if (before.endsWith('/') && (more || !/[})]\s*\/$/.test(before))) throw new Unreadable('What is under the slash can be read in two ways.')
    return `(${all})`
  })
}

/** What a part of the line measures. "open" has a letter in it whose units aren't known. */
type Kind = { size: Size; carries: boolean; open: boolean }

class Judge {
  wrong = ''
  /** Set when one side has units and the other none. */
  bare = false
  private readonly units: Unit[]
  constructor(units: Unit[]) { this.units = units }

  /** Two things that are added, or said to be equal. */
  match(a: Kind, b: Kind, how: string): Kind {
    if (a.open || b.open) return { ...(a.open ? b : a), open: a.open && b.open }
    if (a.carries && b.carries) { if (!alike(a.size, b.size)) this.wrong ||= how }
    else if (a.carries !== b.carries && !alike((a.carries ? a : b).size, PLAIN)) this.bare = true
    return a.carries ? a : b
  }

  kind(node: Node): Kind {
    switch (node.t) {
      case 'num': case 'const': return { size: PLAIN, carries: false, open: false }
      case 'var': {
        const own = this.units[unitIndex(node.name)]
        return own ? { size: own.size, carries: true, open: false } : { size: PLAIN, carries: false, open: true }
      }
      case 'neg': return this.kind(node.a)
      case 'add': case 'sub': {
        const a = this.kind(node.a), b = this.kind(node.b)
        // Nothing is nothing in any unit.
        if (isZero(node.a)) return b
        if (isZero(node.b)) return a
        return this.match(a, b, node.t === 'add' ? 'It adds units that don’t match.' : 'It subtracts units that don’t match.')
      }
      case 'mul': case 'div': {
        const a = this.kind(node.a), b = this.kind(node.b)
        return { size: times(a.size, b.size, node.t === 'div' ? -1 : 1), carries: a.carries || b.carries, open: a.open || b.open }
      }
      case 'root': { const a = this.kind(node.a); return { ...a, size: a.size.map(n => n / node.index) } }
      case 'pow': {
        const a = this.kind(node.a), b = this.kind(node.b), power = exact(node.b)
        if (b.carries) throw new Unreadable('It has a power with units.')
        if (!power && a.carries) throw new Unreadable('It has units to a power this can’t read.')
        return power ? { ...a, size: a.size.map(n => n * Number(power.n) / Number(power.d)) } : { size: PLAIN, carries: false, open: a.open || b.open }
      }
      case 'fn': {
        const a = this.kind(node.a)
        if (node.name === 'abs') return a
        if (!alike(a.size, PLAIN)) throw new Unreadable('It takes a function of something with units.')
        return { size: PLAIN, carries: false, open: a.open }
      }
    }
  }
}

const unitIndex = (name: string) => Number(/^\\omega_u(\d+)$/.exec(name)?.[1] ?? NaN)
function isZero(node: Node): boolean {
  if (node.t === 'mul') return isZero(node.a) || isZero(node.b)
  return node.t === 'num' && node.n === 0n
}

/** Its value in the base units, if it has no letters. */
function inBase(node: Node, units: Unit[]): number | undefined {
  if ([...variables(node)].some(name => !units[unitIndex(name)])) return undefined
  const work = (n: Node): number => {
    switch (n.t) {
      case 'num': return Number(n.n) / Number(n.d)
      case 'var': return units[unitIndex(n.name)].factor
      case 'neg': return -work(n.a)
      case 'add': return work(n.a) + work(n.b)
      case 'sub': return work(n.a) - work(n.b)
      case 'mul': return work(n.a) * work(n.b)
      case 'div': return work(n.a) / work(n.b)
      case 'root': return work(n.a) ** (1 / n.index)
      case 'pow': return work(n.a) ** work(n.b)
      default: {
        const value = attempt(n, new Map())
        return typeof value === 'string' ? NaN : Number(value.v) / 2 ** 256
      }
    }
  }
  const value = work(node)
  return Number.isFinite(value) ? value : undefined
}

function unitsIn(node: Node, units: Unit[]): string {
  return [...variables(node)].map(name => units[unitIndex(name)]?.name ?? '').sort().join(' ')
}

/** What the last digit of a side written as one number and a unit, or the last such part of 5 ft 6 in, is worth in the base units. */
function lastDigit(side: Node, units: Unit[], zeros: boolean): number | undefined {
  if (side.t === 'neg') return lastDigit(side.a, units, zeros)
  if (side.t === 'add') return lastDigit(side.b, units, zeros)
  // 1.6 × 10³ m has nothing but powers and units after its number.
  const isScale = (node: Node): boolean => node.t === 'var' || (node.t === 'pow' && (isScale(node.a) || (node.a.t === 'num' && node.a.n === 10n && node.a.d === 1n)))
    || ((node.t === 'mul' || node.t === 'div') && isScale(node.a) && isScale(node.b))
  let first = side
  while ((first.t === 'mul' || first.t === 'div') && isScale(first.b)) first = first.a
  if (first === side || first.t !== 'num' || first.n === 0n) return undefined
  const value = inBase(side, units), digit = first.decimals ? 10 ** -first.decimals : zeros ? 10 ** /0*$/.exec(String(first.n))![0].length : 1
  return value === undefined ? undefined : Math.abs(value) * digit * Number(first.d) / Number(first.n)
}

/** Whether `y` may be `x` rounded to the digits it was written with, though it is further off than a careful answer would be. */
function isRough(x: number, y: number, side: Node, units: Unit[], about: boolean): boolean {
  const gap = Math.abs(x - y), size = Math.abs(x), last = lastDigit(side, units, false) ?? 0, zeros = lastDigit(side, units, true) ?? 0
  if (gap <= 0.500001 * last) return true
  // 62.1 mi may be given as 60 mi, and 32.2 km as 30 km. But 2 h is 120 min exactly, not 100.
  const amount = size / last, isWhole = Math.abs(amount - Math.round(amount)) < 1e-9 * amount
  if (last && !isWhole && gap <= 0.500001 * Math.min(zeros, last * 10 ** Math.floor(Math.log10(amount)))) return true
  return (gap <= 0.500001 * zeros && gap <= (about ? 0.34 : 0.05) * size) || (about && gap <= 0.1 * size)
}

/** Whether the units in a line agree. "none" if it has none. */
export function checkUnits(latex: string): UnitCheck {
  const joined = check(latex, true)
  if (joined.status !== 'wrong') return joined
  // 2 m 50 cm may also be a product, so it is wrong only if it is wrong as that too.
  const apart = check(latex, false)
  return apart.status === 'wrong' ? joined : apart.status === 'ok' ? { status: 'unread', reason: 'It has two units side by side.' } : apart
}

function check(latex: string, joins: boolean): UnitCheck {
  const none: UnitCheck = { status: 'none', reason: '' }
  const unread = (reason: string): UnitCheck => ({ status: 'unread', reason })
  if (!/\\(mathrm|text|textrm|operatorname)\s*\{/.test(latex)) return none
  try {
    if (latex.length > 2000) return unread('It is too long.')
    const marked = mark(ending(latex).replaceAll('~', ' ').replace(/\\(?:approx|simeq|doteq)(?![A-Za-z])|[≈≃]/g, `=${ABOUT}`))
    if (marked === 'none') return none
    if (!marked) return unread('It has units this can’t read.')
    const { units } = marked, sides = group(joins ? joinMixed(marked.text, units) : marked.text).split('=').map(side => side.trim())
    if (sides.length > 8) return unread('It is too long.')
    if (sides.length > 1 && !sides[0]) sides.shift()
    if (sides.length > 1 && !sides[sides.length - 1]) sides.pop()
    const about = sides.map(side => side.startsWith(ABOUT))
    const nodes = sides.map(side => parseValue(side.replace(ABOUT, ''))), judge = new Judge(units), kinds = nodes.map(node => judge.kind(node))
    let open = false
    for (let i = 0; i < kinds.length; i++) {
      // A letter alone takes whatever units it is given.
      if (kinds[i].open) { open ||= nodes[i].t !== 'var'; continue }
      for (let j = i + 1; j < kinds.length; j++) {
        if (!kinds[j].open && !isZero(nodes[i]) && !isZero(nodes[j])) judge.match(kinds[i], kinds[j], 'The two sides have units that don’t match.')
      }
    }
    if (judge.wrong) return { status: 'wrong', reason: judge.wrong }
    let rough = false
    for (let i = 1; i < nodes.length; i++) {
      const a = nodes[i - 1], b = nodes[i], x = inBase(a, units), y = inBase(b, units)
      if (hasAngle(a) || hasAngle(b) || x === undefined || y === undefined || !kinds[i - 1].carries || !kinds[i].carries || unitsIn(a, units) === unitsIn(b, units)) continue
      // Room for rounding: 1 mi is 1.6 km.
      if (Math.abs(x - y) > (hasDecimal(a) || hasDecimal(b) ? 0.05 : 0.02) * Math.max(Math.abs(x), Math.abs(y))) {
        if (!isRough(x, y, b, units, about[i])) return { status: 'wrong', reason: 'The units are of one kind, but they aren’t converted right.' }
        rough = true
      }
    }
    if (rough) return unread('It is only roughly equal.')
    if (judge.bare) return unread('Units are left out on one side.')
    return open ? unread('It has letters whose units aren’t known.') : { status: 'ok', reason: 'The units agree.' }
  } catch (error) {
    if (error instanceof Unreadable) return unread(error.message)
    throw error
  }
}
