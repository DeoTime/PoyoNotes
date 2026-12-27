// Differentiates a function, and writes a tree as LaTeX that `latex.ts` reads back as the same thing.
import { exact } from './check.ts'
import { type Node, Unreadable, variables } from './latex.ts'

const gcd = (a: bigint, b: bigint): bigint => (b ? gcd(b, a % b) : a < 0n ? -a : a)

/** Any fraction, below zero as well. `decimals` is kept by whatever was typed with a point, so that 4.9 doubled is 9.8. */
function num(n: bigint, d = 1n, decimals?: number): Node {
  const by = gcd(n, d) * (d < 0n ? -1n : 1n)
  return { t: 'num', n: n / by, d: d / by, decimals }
}
const ZERO = num(0n), ONE = num(1n), MINUS = num(-1n)
type Num = Extract<Node, { t: 'num' }>
const isNum = (node: Node): node is Num => node.t === 'num'
const is = (node: Node, n: bigint) => isNum(node) && node.n === n && node.d === 1n
const both = (a: Num, b: Num) => a.decimals || b.decimals ? 1 : undefined

/** A node as a number times the rest, so that numbers gather at the front. */
function split(node: Node): [Num, Node] {
  if (isNum(node)) return [node, ONE]
  if (node.t === 'neg') {
    const [by, rest] = split(node.a)
    return [num(-by.n, by.d, by.decimals) as Num, rest]
  }
  return node.t === 'mul' && isNum(node.a) ? [node.a, node.b] : [ONE as Num, node]
}

function add(a: Node, b: Node): Node {
  if (is(a, 0n)) return b
  if (is(b, 0n)) return a
  if (isNum(a) && isNum(b)) return num(a.n * b.d + b.n * a.d, a.d * b.d, both(a, b))
  const [by, rest] = split(b)
  return by.n < 0n ? { t: 'sub', a, b: mul(num(-by.n, by.d, by.decimals), rest) } : { t: 'add', a, b }
}
const minus = (node: Node) => mul(MINUS, node)

function mul(a: Node, b: Node): Node {
  if (is(a, 0n) || is(b, 0n)) return ZERO
  const [m, p] = split(a), [n, q] = split(b), by = num(m.n * n.n, m.d * n.d, both(m, n)) as Num
  const rest = is(p, 1n) ? q : is(q, 1n) ? p : p.t === 'div' ? div(mul(p.a, q), p.b) : q.t === 'div' ? div(mul(p, q.a), q.b) : { t: 'mul', a: p, b: q } as Node
  if (is(rest, 1n)) return by
  if (is(by, 1n)) return rest
  // What was made just now may begin with a number itself.
  const [k, last] = split(rest), front = num(by.n * k.n, by.d * k.d, both(by, k)) as Num
  if (is(last, 1n)) return front
  if (last.t === 'div' && !front.decimals && !is(front, -1n)) {
    const over = div(mul(num(front.n < 0n ? -front.n : front.n), last.a), mul(num(front.d), last.b))
    return front.n < 0n ? minus(over) : over
  }
  return is(front, 1n) ? last : { t: 'mul', a: front, b: last }
}

function div(a: Node, b: Node): Node {
  if (is(a, 0n)) return ZERO
  if (is(b, 1n)) return a
  if (isNum(b)) return mul(num(b.d, b.n, b.decimals), a)
  const [m, p] = split(a), [n, q] = split(b), by = num(m.n * n.d, m.d * n.n, both(m, n)) as Num
  if (by.n < 0n) return minus(div(minus(a), b))
  return by.decimals ? { t: 'div', a, b } : { t: 'div', a: is(p, 1n) ? num(by.n) : mul(num(by.n), p), b: mul(num(by.d), q) }
}

function pow(a: Node, b: Node): Node {
  if (is(b, 0n)) return ONE
  if (is(b, 1n)) return a
  if (isNum(b) && b.n < 0n) return div(ONE, pow(a, num(-b.n, b.d, b.decimals)))
  return { t: 'pow', a, b }
}
const fn = (name: Extract<Node, { t: 'fn' }>['name'], a: Node): Node => ({ t: 'fn', name, a })
const TWO = num(2n)

/** With the numbers in it gathered, so that x² · 3 comes out as 3x². */
function plain(node: Node): Node {
  switch (node.t) {
    case 'neg': return minus(plain(node.a))
    case 'add': return add(plain(node.a), plain(node.b))
    case 'sub': return add(plain(node.a), minus(plain(node.b)))
    case 'mul': return mul(plain(node.a), plain(node.b))
    case 'div': return is(node.b, 0n) ? node : div(plain(node.a), plain(node.b))
    case 'pow': return { ...node, a: plain(node.a), b: plain(node.b) }
    case 'root': case 'fn': return { ...node, a: plain(node.a) }
    default: return node
  }
}

export function derive(node: Node, x: string): Node {
  if (!variables(node).has(x)) return ZERO
  switch (node.t) {
    case 'num': case 'const': return ZERO
    case 'var': return ONE
    case 'neg': return minus(derive(node.a, x))
    case 'add': return add(derive(node.a, x), derive(node.b, x))
    case 'sub': return add(derive(node.a, x), minus(derive(node.b, x)))
    case 'mul': return add(mul(derive(node.a, x), plain(node.b)), mul(plain(node.a), derive(node.b, x)))
    case 'div': {
      const a = plain(node.a), b = plain(node.b), da = derive(node.a, x), db = derive(node.b, x)
      return is(db, 0n) ? div(da, b) : div(add(mul(da, b), minus(mul(a, db))), pow(b, TWO))
    }
    case 'pow': return power(node, x)
    case 'root': {
      const a = plain(node.a), root: Node = { t: 'root', index: node.index, a }
      return div(derive(node.a, x), mul(num(BigInt(node.index)), pow(root, num(BigInt(node.index - 1)))))
    }
    case 'fn': return mul(derive(node.a, x), outer(node.name, plain(node.a)))
  }
}

function power(node: Extract<Node, { t: 'pow' }>, x: string): Node {
  const a = plain(node.a), b = plain(node.b), by = exact(node.b)
  if (by) {
    const down = num(by.n - by.d, by.d, isNum(node.b) ? node.b.decimals : undefined)
    return mul(mul(num(by.n, by.d, isNum(node.b) ? node.b.decimals : undefined), pow(a, down)), derive(node.a, x))
  }
  if (!variables(node.b).has(x)) return mul(mul(b, pow(a, add(b, MINUS))), derive(node.a, x))
  const whole: Node = { t: 'pow', a, b }
  if (!variables(node.a).has(x)) return mul(derive(node.b, x), a.t === 'const' && a.name === 'e' ? whole : mul(fn('ln', a), whole))
  return mul(whole, add(mul(derive(node.b, x), fn('ln', a)), div(mul(b, derive(node.a, x)), a)))
}

/** The derivative of a named function at `a`. */
function outer(name: Extract<Node, { t: 'fn' }>['name'], a: Node): Node {
  const square = pow(a, TWO)
  switch (name) {
    case 'sin': return fn('cos', a)
    case 'cos': return minus(fn('sin', a))
    case 'tan': return pow(fn('sec', a), TWO)
    case 'sec': return mul(fn('sec', a), fn('tan', a))
    case 'csc': return minus(mul(fn('csc', a), fn('cot', a)))
    case 'cot': return minus(pow(fn('csc', a), TWO))
    case 'arcsin': return div(ONE, { t: 'root', index: 2, a: add(ONE, minus(square)) })
    case 'arccos': return minus(div(ONE, { t: 'root', index: 2, a: add(ONE, minus(square)) }))
    case 'arctan': return div(ONE, add(square, ONE))
    case 'ln': return div(ONE, a)
    case 'exp': return fn('exp', a)
    case 'abs': return div(a, fn('abs', a))
  }
}

// ---------------------------------------------------------------- Writing

/** How tightly each kind holds together: a sum least, one symbol most. */
function hold(node: Node): number {
  if (node.t === 'num') return node.n < 0n ? 1 : 4
  if (node.t === 'add' || node.t === 'sub' || node.t === 'neg') return 1
  return node.t === 'mul' ? 2 : node.t === 'pow' ? 3 : 4
}

export function write(node: Node): string {
  const latex = body(node)
  if (latex.length > 2000) throw new Unreadable('It is too long.')
  return latex
}

const within = (node: Node, least: number) => (hold(node) < least ? `(${body(node)})` : body(node))

function body(node: Node): string {
  switch (node.t) {
    case 'num': return number(node)
    case 'const': return node.name === 'pi' ? '\\pi ' : 'e'
    case 'var': return node.name.startsWith('\\') ? `${node.name} ` : node.name.replace(/_(\w+)$/, '_{$1}')
    case 'neg': return `-${within(node.a, 2)}`
    case 'add': return `${body(node.a)}+${within(node.b, 2)}`
    case 'sub': return `${body(node.a)}-${within(node.b, 2)}`
    case 'mul': {
      if (is(node.a, -1n)) return `-${within(node.b, 2)}`
      const left = isNum(node.a) ? body(node.a) : within(node.a, 2), right = within(node.b, 2)
      // Side by side these could be read as one number, a mixed fraction or a function of what is in the brackets.
      return `${left}${/^\d/.test(right) || right.startsWith('(') || /^\\frac/.test(right) || /\)$/.test(left) && /^[A-Za-z(]/.test(right) ? '\\cdot ' : ''}${right}`
    }
    case 'div': return `\\frac{${body(node.a)}}{${body(node.b)}}`
    case 'pow': return `${within(node.a, 4).startsWith('\\') && !/^\\(theta|pi) $/.test(body(node.a)) ? `(${body(node.a)})` : within(node.a, 4)}^{${body(node.b)}}`
    case 'root': return node.index === 2 ? `\\sqrt{${body(node.a)}}` : `\\sqrt[${node.index}]{${body(node.a)}}`
    case 'fn': return node.name === 'abs' ? `\\left|${body(node.a)}\\right|` : `\\${node.name}(${body(node.a)})`
  }
}

function number({ n, d, decimals }: Num): string {
  const sign = n < 0n ? '-' : '', size = n < 0n ? -n : n
  if (d === 1n) return sign + size
  if (decimals) {
    let places = 0, scaled = size
    for (; scaled % d && places < 24; places++) scaled *= 10n
    if (scaled % d === 0n) {
      const digits = String(scaled / d).padStart(places + 1, '0')
      return `${sign}${digits.slice(0, -places)}.${digits.slice(-places)}`
    }
  }
  return `${sign}\\frac{${size}}{${d}}`
}
