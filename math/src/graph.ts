// Turns a function, as it is read from ink or typed, into the short program the app draws it with: "$a x 2 ^ * $c +" is ax² + c.
// Each word is a number, a letter or a sign that takes what it needs from those before it.
import { exact } from './check.ts'
import { type Node, Unreadable, ending, parseValue, variables } from './latex.ts'
import { Undefined } from './number.ts'
import { derive, write } from './derive.ts'
import { TooBig } from './poly.ts'

export type Graph = {
  /** What was read, as LaTeX. */
  latex: string
  /** The letter along the horizontal axis, which is always x in the code. */
  x: string
  /** The other letters, each of which needs a value. */
  letters: string[]
  code: string
  /** Which side of the curve an inequality means. */
  side?: '<' | '<=' | '>' | '>='
}

const MAX_LETTERS = 8
const MAX_CODE = 4000

// ---------------------------------------------------------------- Typed maths

/** Names as they are typed, the longest first, so that asin isn't a times sin. */
const NAMES: [string, string][] = [
  ['arcsin', '\\arcsin'], ['arccos', '\\arccos'], ['arctan', '\\arctan'], ['asin', '\\arcsin'], ['acos', '\\arccos'], ['atan', '\\arctan'],
  ['sqrt', '\\sqrt'], ['cbrt', '\\sqrt[3]'], ['sin', '\\sin'], ['cos', '\\cos'], ['tan', '\\tan'], ['sec', '\\sec'], ['csc', '\\csc'], ['cot', '\\cot'],
  ['exp', '\\exp'], ['log', '\\log'], ['ln', '\\ln'], ['abs', '\\abs'], ['theta', '\\theta'], ['pi', '\\pi'],
]
const NAME = new RegExp(NAMES.map(([name]) => name).join('|'), 'g')
const POWERS = new Map([...'⁰¹²³⁴⁵⁶⁷⁸⁹'].map((c, i) => [c, String(i)]))

/** Where the bracket opened at `at` is closed. */
function closing(text: string, at: number): number {
  const open = text[at], close = open === '(' ? ')' : open === '[' ? ']' : '}'
  for (let i = at, depth = 0; i < text.length; i++) {
    if (text[i] === open) depth++
    if (text[i] === close && --depth === 0) return i
  }
  throw new Unreadable('A bracket is missing or doesn’t match.')
}

/** sqrt(x), x^(1/3) and log(x), which the reader wants written as \sqrt{x}, x^{1/3} and \log_{10}(x). */
export function typed(source: string): string {
  if (source.length > 2000) throw new Unreadable('It is too long.')
  let text = source.replace(/\\left\s*(?=[([])|\\right\s*(?=[)\]])/g, '').replace(/\\operatorname\s*\{([a-z]+)\}/g, '\\$1')
    .replace(/π/g, '\\pi ').replace(/θ/g, '\\theta ').replace(/[⁰¹²³⁴⁵⁶⁷⁸⁹]+/g, run => `^{${[...run].map(c => POWERS.get(c)).join('')}}`)
    .replace(/√\s*(?=\()/g, '\\sqrt').replace(/√\s*(\d+|[A-Za-z])/g, '\\sqrt{$1}')
  // Commands are left alone, and names found inside runs of letters: xsin(x).
  text = text.replace(/\\[A-Za-z]+|\\.|[A-Za-z]+/g, run => {
    if (run.startsWith('\\')) return run
    if (/sinh|cosh|tanh/.test(run)) throw new Unreadable('It has a function this can’t draw.')
    return run.replace(NAME, name => `${NAMES.find(([known]) => known === name)![1]} `)
  })
  text = text.replace(/\\log(?![A-Za-z])(?!\s*_)/g, '\\log_{10}').replace(/(\\[A-Za-z]+)\s+(?=[(^_[])/g, '$1')

  for (let i = 0; i < text.length; i++) {
    const root = /^\\sqrt(\[\d+\])?\s*\(/.exec(text.slice(i, i + 16)), size = /^\\abs\s*\(/.exec(text.slice(i, i + 16))
    if (root || size) {
      const open = i + (root ?? size)![0].length - 1, close = closing(text, open), inside = text.slice(open + 1, close)
      text = `${text.slice(0, i)}${root ? `\\sqrt${root[1] ?? ''}{${inside}}` : `\\left|${inside}\\right|`}${text.slice(close + 1)}`
    } else if (text[i] === '^') {
      const rest = text.slice(i + 1), raised = /^\s*[-−]?\s*(\d+(\.\d+)?|\.\d+|\\pi(?![A-Za-z])|[A-Za-z])/.exec(rest)
      const gap = /^\s*/.exec(rest)![0].length
      if (rest[gap] === '(') {
        const close = closing(text, i + 1 + gap)
        text = `${text.slice(0, i)}^{${text.slice(i + 2 + gap, close)}}${text.slice(close + 1)}`
      } else if (raised) text = `${text.slice(0, i)}^{${raised[0].trim()}}${text.slice(i + 1 + raised[0].length)}`
    }
  }
  return text.replace(/ {2,}/g, ' ').trim()
}

/** <, > and all the ways to write that two sides may be equal as well, each as one command. */
const signs = (source: string) => source.replace(/\\not\s*(?=[<>=\\])/g, () => { throw new Unreadable('It has a sign this can’t draw.') })
  .replace(/<=|=<|≤|⩽|\\(?:leqslant|leqq|leq|le)(?![A-Za-z])/g, '\\le ').replace(/>=|=>|≥|⩾|\\(?:geqslant|geqq|geq|ge)(?![A-Za-z])/g, '\\ge ')
  .replace(/\\lt(?![A-Za-z])/g, '<').replace(/\\gt(?![A-Za-z])/g, '>')
const SIGN = /<|>|\\[lg]e(?![A-Za-z])/
const SIDES = new Map<string, NonNullable<Graph['side']>>([['<', '<'], ['>', '>'], ['\\le', '<='], ['\\ge', '>=']])
const TURNED = { '<': '>', '<=': '>=', '>': '<', '>=': '<=' } as const

// ---------------------------------------------------------------- What it is a graph of

const NAMED = /^(\\?[A-Za-z]+(?:_(?:\{[A-Za-z0-9]+\}|[A-Za-z0-9]))?)\s*('{0,3})\s*(?:\(\s*(\\?[A-Za-z]+)\s*\))?$/
/** The letters an axis is most likely to be, the likeliest first. */
const AXES = ['x', 't', '\\theta']

/** A letter alone, or the name of a function and its letter, as in f(x). Either may be marked as a derivative: y' or f'(x). */
function subject(side: string): { name: string; of?: string; isDerived: boolean } | undefined {
  const [, name, marks, of] = NAMED.exec(side.trim()) ?? []
  if (!name) return undefined
  try {
    const node = parseValue(name), letter = of === undefined ? undefined : parseValue(of)
    if (node.t !== 'var' || (letter && letter.t !== 'var')) return undefined
    return { name: node.name, of: letter?.name, isDerived: marks !== '' }
  } catch { return undefined }
}

/** What to draw, or why it can't be. */
export function graph(source: string): Graph | { reason: string } {
  return attempted(() => finished(read(source)))
}

/** The derivative, written so that it can be drawn in its turn: y = x² gives y' = 2x. `axis` is the letter to go by where the source doesn't say, as in y' = t. */
export function derivative(source: string, axis?: string): Graph | { reason: string } {
  return attempted(() => {
    const { body, x, name, side, isEquation } = read(source, axis)
    if (side || isEquation) throw new Unreadable('Only a function has a derivative. Write it as y = … first.')
    const marked = !name ? "y'" : name.includes('(') ? name.replace(/\s*\(/, "'(") : `${name}'`
    if (marked.includes("''''")) throw new Unreadable('It has been differentiated often enough.')
    return finished(read(`${marked}=${write(derive(body, x))}`, x))
  })
}

function attempted<T>(work: () => T): T | { reason: string } {
  try { return work() } catch (error) {
    if (error instanceof Unreadable) return { reason: error.message.replace('this can’t check', 'this can’t draw') }
    if (error instanceof TooBig || error instanceof Undefined) return { reason: 'It has no value anywhere.' }
    throw error
  }
}

type Reading = { latex: string; body: Node; x: string; letters: string[]; name?: string; side?: Graph['side']; isEquation: boolean }

function finished({ latex, body, x, letters, side }: Reading): Graph {
  const code = compile(body, x).join(' ')
  if (code.length > MAX_CODE) throw new Unreadable('It is too long.')
  return side ? { latex, x, letters, code, side } : { latex, x, letters, code }
}

/** Reads y = …, f(x) = … or an expression alone. Any other equation is drawn as its left side less its right, which is zero at its solutions. */
function read(source: string, axis?: string): Reading {
  const latex = ending(typed(signs(source))), sides = latex.split('='), sign = SIGN.exec(latex)
  if (!latex) throw new Unreadable('There is nothing here to draw.')
  if (sides.length > 2) throw new Unreadable('It has more than one equals sign.')
  let body: Node | undefined, x: string | undefined, name: string | undefined, side: Graph['side'], isEquation = false
  if (sign) {
    const left = latex.slice(0, sign.index), right = latex.slice(sign.index + sign[0].length)
    if (sides.length > 1 || SIGN.test(right)) throw new Unreadable('Draw one inequality at a time, as in y > 2x.')
    const isY = (text: string) => { const found = subject(text); return found?.name === 'y' && !found.of && !found.isDerived }
    if (!isY(left) && !isY(right)) throw new Unreadable('Solve it for y first, as in y > 2x.')
    side = SIDES.get(sign[0])!
    if (!isY(left)) side = TURNED[side]
    body = parseValue(isY(left) ? right : left)
  } else if (sides.length === 1) body = parseValue(latex)
  else {
    for (const [left, right] of [sides, [sides[1], sides[0]]]) {
      const found = subject(left)
      if (!found) continue
      const node = parseValue(right), names = variables(node)
      // x = 3 and x = 2x − 3 are equations to solve; x = 5t gives a height at each t.
      if (names.has(found.name) || (!found.of && !found.isDerived && AXES.includes(found.name) && !names.size)) continue
      body = node
      x = found.of
      name = left.trim()
      break
    }
    isEquation = !body
    body ??= { t: 'sub', a: parseValue(sides[0]), b: parseValue(sides[1]) }
  }
  x ??= axis

  const names = [...variables(body)]
  if (x !== 'y' && names.includes('y')) throw new Unreadable('Solve it for y first.')
  x ??= AXES.find(name => names.includes(name))
  // n² − 5n + 6 can only be meant as a function of n, but y = c is a line whose height can be changed.
  if (!x && names.length === 1 && body.t !== 'var') x = names[0]
  x ??= 'x'
  const letters = names.filter(name => name !== x)
  if (letters.length > MAX_LETTERS) throw new Unreadable('It has too many letters.')
  return { latex, body, x, letters, name, side, isEquation }
}

// ---------------------------------------------------------------- The program

const SIGNS = { add: '+', sub: '-', mul: '*', div: '/', pow: '^' } as const

/** A number that is a whole one over a power of ten, as every number in the LaTeX is. */
function plain(n: bigint, d: bigint): string {
  let places = 0
  for (; d > 1n && n % d !== 0n && places < 30; places++) n *= 10n
  const digits = (n / d).toString().padStart(places + 1, '0')
  return places ? `${digits.slice(0, -places)}.${digits.slice(-places)}` : digits
}

function compile(node: Node, x: string): string[] {
  switch (node.t) {
    case 'num': return [plain(node.n, node.d)]
    case 'const': return [node.name]
    case 'var': return [node.name === x ? 'x' : `$${node.name}`]
    case 'neg': return [...compile(node.a, x), 'neg']
    case 'fn': return [...compile(node.a, x), node.name]
    case 'root': return node.index === 2 ? [...compile(node.a, x), 'sqrt'] : [...compile(node.a, x), String(node.index), 'root']
    case 'pow': {
      if (node.a.t === 'const' && node.a.name === 'e') return [...compile(node.b, x), 'exp']
      const power = exact(node.b)
      if (!power || node.b.t === 'num') break
      // x^{1/3} has a value where x is below zero, and x^{2/6} is the same.
      let [a, b] = [power.n < 0n ? -power.n : power.n, power.d]
      while (b) [a, b] = [b, a % b]
      const p = power.n / a, q = power.d / a
      if (q === 1n || q % 2n === 0n) break
      const root = [...compile(node.a, x), String(p < 0n ? -p : p), String(q), 'rootq']
      return p < 0n ? ['1', ...root, '/'] : root
    }
  }
  return [...compile(node.a, x), ...compile(node.b, x), SIGNS[node.t]]
}
