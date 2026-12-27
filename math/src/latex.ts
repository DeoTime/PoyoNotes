// Reads a small, whitelisted part of LaTeX into a plain tree. Nothing here runs the text it is given.
// Anything it doesn't know, or that could be read in two ways, throws Unreadable: the checker then says "couldn't check".

export type Fn = 'sin' | 'cos' | 'tan' | 'sec' | 'csc' | 'cot' | 'arcsin' | 'arccos' | 'arctan' | 'ln' | 'exp' | 'abs'

export type Node =
  | { t: 'num'; n: bigint; d: bigint; decimals?: number }
  | { t: 'const'; name: 'pi' | 'e' }
  | { t: 'var'; name: string }
  | { t: 'neg'; a: Node }
  | { t: 'add' | 'sub' | 'mul' | 'div' | 'pow'; a: Node; b: Node }
  | { t: 'root'; index: number; a: Node }
  | { t: 'fn'; name: Fn; a: Node }

export type Problem = { kind: 'equation'; left: Node; right: Node } | { kind: 'expression'; value: Node }

export class Unreadable extends Error {}

export const LIMITS = { length: 2000, nodes: 300, depth: 40, digits: 24 }

type Token = { k: 'num' | 'letter' | 'cmd' | 'sym' | 'pipe'; s: string }

const SPACES = new Set([',', ';', ':', '!', ' ', 'displaystyle', 'textstyle', 'thinspace', 'medspace'])
const FRACTIONS = new Set(['frac', 'dfrac', 'tfrac', 'cfrac'])
const FUNCTIONS = new Map<string, Fn>(Object.entries({
  sin: 'sin', cos: 'cos', tan: 'tan', sec: 'sec', csc: 'csc', cot: 'cot',
  arcsin: 'arcsin', arccos: 'arccos', arctan: 'arctan', ln: 'ln', exp: 'exp',
}))
const INVERSE = new Map<Fn, Fn>([['sin', 'arcsin'], ['cos', 'arccos'], ['tan', 'arctan']])
const GREEK = new Set([
  'alpha', 'beta', 'gamma', 'delta', 'epsilon', 'varepsilon', 'theta', 'lambda', 'mu', 'rho', 'sigma', 'tau', 'phi', 'varphi', 'omega',
])
// f(x) is usually a function's value rather than a product, i the imaginary unit, and d may be part of a derivative.
const FUNCTION_NAMES = /^[fghA-Z]$/
const RESERVED = new Set(['i'])
const CLOSERS = new Map([['(', ')'], ['[', ']'], ['\\{', '\\}']])
// Letters run together that are a function's name or a unit, not a product.
const WORDS = /sin|cos|tan|sec|csc|cot|ln|log|exp|sqrt|abs|min|max|lim|mod|gcd|lcm|nCr|nPr|arc|tg|sen/i
const UNITS = new Set(['km', 'cm', 'mm', 'nm', 'kg', 'mg', 'mL', 'kL', 'ms', 'hr', 'kJ', 'kW', 'kPa', 'Pa', 'Hz', 'mol', 'ft', 'lb', 'kmh', 'mph',
  'ml', 'cl', 'kN', 'kV', 'mA', 'mV', 'mW', 'MW', 'MJ', 'kB', 'MB', 'GB', 'Wh', 'kWh', 'kHz', 'MHz', 'GHz', 'MPa', 'kcal', 'eV'])

function tokenize(source: string): Token[] {
  if (source.length > LIMITS.length) throw new Unreadable('It is too long.')
  const out: Token[] = []
  let i = 0
  while (i < source.length) {
    const c = source[i]
    if (/\s/.test(c)) { i++; continue }
    const number = /^(\d+(\.\d+)?|\.\d+)/.exec(source.slice(i, i + LIMITS.digits + 3))
    if (number) {
      if (number[0].length > LIMITS.digits) throw new Unreadable('A number is too long.')
      out.push({ k: 'num', s: number[0] })
      i += number[0].length
      if (/^[eE][+-]?\d/.test(source.slice(i, i + 3))) throw new Unreadable('It has a number in E notation.')
      if (/^\s*[CP]\s*_/.test(source.slice(i, i + 8))) throw new Unreadable('It counts combinations or permutations.')
      continue
    }
    if (c === '\\') {
      const name = /^[A-Za-z]+/.exec(source.slice(i + 1, i + 40))?.[0] ?? source[i + 1] ?? ''
      i += 1 + name.length
      if (name === '') throw new Unreadable('It ends in a backslash.')
      if (SPACES.has(name)) continue
      if (name === 'left' || name === 'right') {
        const rest = /^\s*(\\[{}|]|\\[lr]vert(?![A-Za-z])|[()[\]|])/.exec(source.slice(i, i + 12))
        if (!rest) throw new Unreadable('It has a bracket this can’t read.')
        i += rest[0].length
        const mark = rest[1]
        if (mark === '|' || mark.endsWith('vert')) out.push({ k: 'sym', s: name === 'left' ? 'abs(' : ')abs' })
        else if (mark === '\\|') throw new Unreadable('It has a bracket this can’t read.')
        else out.push({ k: 'sym', s: mark })
        continue
      }
      if (name === '{' || name === '}') out.push({ k: 'sym', s: '\\' + name })
      else if (name === 'lvert') out.push({ k: 'sym', s: 'abs(' })
      else if (name === 'rvert') out.push({ k: 'sym', s: ')abs' })
      else if (name === 'cdot' || name === 'times') out.push({ k: 'sym', s: '*' })
      else if (name === 'div') out.push({ k: 'sym', s: '/' })
      else out.push({ k: 'cmd', s: name })
      continue
    }
    if (/[A-Za-z]/.test(c)) {
      const run = /^[A-Za-z]+/.exec(source.slice(i))![0]
      if (WORDS.test(run)) throw new Unreadable('It has a function’s name written as letters.')
      if (UNITS.has(run)) throw new Unreadable('It has units.')
      for (const letter of run) out.push({ k: 'letter', s: letter })
      i += run.length
      continue
    }
    i++
    if (c === '\u2009' || c === '\u200b') continue
    else if (c === '|') out.push({ k: 'pipe', s: c })
    else if ('+-*/^_=(){}[]'.includes(c)) out.push({ k: 'sym', s: c })
    else if (c === '−') out.push({ k: 'sym', s: '-' })
    else if (c === '×' || c === '·') out.push({ k: 'sym', s: '*' })
    else throw new Unreadable(`It has “${c}”, which this can’t check.`)
  }
  return out
}

function gcd(a: bigint, b: bigint): bigint {
  while (b) [a, b] = [b, a % b]
  return a < 0n ? -a : a
}

function numberNode(text: string): Node {
  const [whole, part = ''] = text.split('.')
  const n = BigInt((whole || '0') + part), d = 10n ** BigInt(part.length), g = gcd(n, d)
  return { t: 'num', n: n / g, d: d / g, ...(text.includes('.') ? { decimals: part.length } : {}) }
}

class Parser {
  private at = 0
  private count = 0
  private depth = 0
  private readonly tokens: Token[]
  constructor(tokens: Token[]) {
    // |a|b|c| can be read in two ways, so only one pair of plain bars is taken.
    if (tokens.filter(t => t.k === 'pipe').length > 2) throw new Unreadable('Its absolute value bars can be read in two ways.')
    this.tokens = tokens
  }

  private get now(): Token | undefined { return this.tokens[this.at] }
  private is(s: string): boolean { return this.now?.k === 'sym' && this.now.s === s }
  private take(s: string): boolean {
    if (!this.is(s)) return false
    this.at++
    return true
  }
  private expect(s: string) { if (!this.take(s)) throw new Unreadable('A bracket is missing or doesn’t match.') }
  private make<N extends Node>(node: N): N {
    if (++this.count > LIMITS.nodes) throw new Unreadable('It is too long.')
    return node
  }

  whole(): Node {
    const node = this.sum()
    if (this.now) throw new Unreadable('Part of it can’t be read.')
    return node
  }

  private sum(): Node {
    if (++this.depth > LIMITS.depth) throw new Unreadable('It is nested too deeply.')
    let node: Node
    if (this.take('-')) node = this.make({ t: 'neg', a: this.product() })
    else { this.take('+'); node = this.product() }
    for (;;) {
      const t = this.is('+') ? 'add' : this.is('-') ? 'sub' : undefined
      if (!t) break
      this.at++
      node = this.make({ t, a: node, b: this.product() })
    }
    this.depth--
    return node
  }

  private product(): Node {
    let node = this.run()
    let slashed = false
    for (;;) {
      if (this.is('*')) {
        // a/b·c is read left to right everywhere, unlike a/bc.
        this.at++
        slashed = false
        node = this.make({ t: 'mul', a: node, b: this.signedRun() })
      } else if (this.is('/')) {
        if (slashed) throw new Unreadable('It divides twice in a row, which can be read in two ways.')
        slashed = true
        this.at++
        const start = this.at
        const below = this.power()
        if (this.startsAtom()) throw new Unreadable('What is under the slash can be read in two ways. Use a fraction or brackets.')
        if (this.tokens[start]?.k === 'cmd' && this.bareCall) throw new Unreadable('What is under the slash can be read in two ways.')
        node = this.make({ t: 'div', a: node, b: below })
      } else return node
    }
  }

  private signedRun(): Node {
    if (this.take('-')) return this.make({ t: 'neg', a: this.run() })
    if (this.is('+')) throw new Unreadable('It has two signs in a row.')
    return this.run()
  }

  /** Factors written side by side: 2x(x+1). */
  private run(): Node {
    let previous = this.at
    let node = this.power()
    let bare = this.bareCall
    while (this.startsAtom()) {
      const before = this.tokens[previous], next = this.now!
      if (next.k === 'num') throw new Unreadable('It has two numbers side by side.')
      if (bare && !isCall(next)) throw new Unreadable('What the function applies to can be read in two ways.')
      if (before.k === 'num' && this.at - previous === 1 && next.k === 'cmd' && FRACTIONS.has(next.s) && this.isPlainFraction()) {
        throw new Unreadable('It could be a mixed number or a product.')
      }
      if (next.k === 'letter' && /[CP]/.test(next.s) && this.tokens[this.at + 1]?.s === '_') throw new Unreadable('It counts combinations or permutations.')
      if (next.k === 'sym' && (next.s === '(' || next.s === '[')) {
        const inside = this.at + (this.tokens[this.at + 1]?.s === '-' ? 2 : 1)
        const single = CLOSERS.get(next.s) === this.tokens[inside + 1]?.s
        // (f+g)(2) is a value too.
        if (single && this.tokens.slice(previous, this.at).some(t => t.k === 'letter' && /[fgh]/.test(t.s))) throw new Unreadable('It uses a named function.')
        // f(x), f^{-1}(x), P(A), y(0): a value, not a product.
        const named = before.k === 'letter' || (before.k === 'cmd' && GREEK.has(before.s))
        if (named && (FUNCTION_NAMES.test(before.s) || single)) throw new Unreadable('It uses a named function.')
      }
      if (this.bracketedCall && next.k === 'sym') throw new Unreadable('What the function applies to can be read in two ways.')
      previous = this.at
      const factor = this.power()
      bare = this.bareCall
      node = this.make({ t: 'mul', a: node, b: factor })
    }
    // \ln 2·3 may be a log of six. \sin x·\cos x can only be a product.
    const after = this.tokens[this.at + 1]
    if (bare && (this.is('/') || (this.is('*') && !(after && isCall(after))))) throw new Unreadable('What the function applies to can be read in two ways.')
    return node
  }

  /** Whether \frac{1}{2}, with only whole numbers, is next. */
  private isPlainFraction(): boolean {
    const t = this.tokens.slice(this.at + 1, this.at + 7)
    if (t[0]?.k === 'num') return true
    return t.length === 6 && [0, 3].every(i => t[i].s === '{' && t[i + 1].k === 'num' && t[i + 2].s === '}')
  }

  private startsAtom(): boolean {
    const t = this.now
    if (!t) return false
    if (t.k === 'num' || t.k === 'letter') return true
    if (t.k === 'pipe') return !this.inBars
    if (t.k === 'sym') return CLOSERS.has(t.s) || t.s === 'abs(' || t.s === '{'
    return true
  }

  private inBars = false
  /** Whether the last factor read was a function with no brackets, like \sin 2x. */
  private bareCall = false
  /** Whether the last factor read was a function with brackets, like \ln(x). */
  private bracketedCall = false

  private power(): Node {
    this.bareCall = false
    this.bracketedCall = false
    if (this.now && isCall(this.now)) return this.call()
    const first = this.now, base = this.atom()
    // A function inside brackets says nothing about what comes after them.
    this.bareCall = false
    this.bracketedCall = false
    if (!this.take('^')) return base
    if (first?.k === 'cmd' && FRACTIONS.has(first.s)) throw new Unreadable('The power could be of the whole fraction or only of its top.')
    if (first?.k === 'num') {
      const raised = this.tokens[this.at + (this.is('{') ? 1 : 0)]
      if (/^[oO]$/.test(raised?.s ?? '') || (raised?.s === '0' && (this.inTrig || Number(first.s) > 10))) throw new Unreadable('It could be a degree sign.')
    }
    const exponent = this.script()
    if (this.is('^')) throw new Unreadable('It has two powers in a row.')
    this.bareCall = false
    this.bracketedCall = false
    return this.make({ t: 'pow', a: base, b: exponent })
  }

  /** What follows ^: braces, or one digit, letter or \pi. LaTeX gives x^23 the power 2, which is hardly ever meant. */
  private script(): Node {
    if (this.take('{')) {
      const node = this.sum()
      this.expect('}')
      return node
    }
    const t = this.now
    if (t?.k === 'num' && t.s.length === 1) { this.at++; return this.make(numberNode(t.s)) }
    if (t?.k === 'letter') return this.letter(false)
    if (t?.k === 'cmd' && t.s === 'pi') { this.at++; return this.make({ t: 'const', name: 'pi' }) }
    if (t?.k === 'cmd' && GREEK.has(t.s)) { this.at++; return this.make({ t: 'var', name: '\\' + t.s }) }
    throw new Unreadable('A power needs braces.')
  }

  private call(): Node {
    const name = this.now!.s
    this.at++
    let fn: Fn = FUNCTIONS.get(name) ?? 'ln', base: Node | undefined
    if (name === 'log') {
      if (!this.take('_')) throw new Unreadable('The log has no base.')
      base = this.script()
    }
    let raised: Node | undefined
    if (this.take('^')) {
      raised = this.script()
      if (raised.t === 'neg' && raised.a.t === 'num' && raised.a.n === 1n && raised.a.d === 1n && INVERSE.has(fn) && !base) {
        fn = INVERSE.get(fn)!
        raised = undefined
      } else if (raised.t !== 'num' || raised.d !== 1n || raised.n < 1n) throw new Unreadable('A function has a power this can’t read.')
    }
    let argument: Node
    const outer = this.inTrig, degrees = TRIG.has(fn) ? this.degrees() : undefined
    this.inTrig = outer || TRIG.has(fn)
    const bracketed = degrees ? degrees.bracketed
      : (this.now?.k === 'sym' && (CLOSERS.has(this.now.s) || this.now.s === 'abs(')) || (this.now?.k === 'pipe' && !this.inBars)
    if (degrees) argument = degrees.angle
    else if (bracketed) {
      argument = this.atom()
      if (this.is('^')) throw new Unreadable('A power after a function’s brackets can be read in two ways.')
    } else {
      // \sin{2}x looks exactly like \sin 2x, so braces round an argument count for nothing.
      const braced = this.take('{')
      argument = this.bareArgument()
      if (braced) this.expect('}')
    }
    this.inTrig = outer
    this.bareCall = !bracketed
    this.bracketedCall = bracketed
    let node: Node = this.make({ t: 'fn', name: fn, a: argument })
    if (base) node = this.make({ t: 'div', a: node, b: this.make({ t: 'fn', name: 'ln', a: base }) })
    return raised ? this.make({ t: 'pow', a: node, b: raised }) : node
  }

  private inTrig = false

  /** The angle in \sin 30^\circ or \sin(30^{\circ}). With a letter anywhere, it can't be known which unit its value is in. */
  private degrees(): { angle: Node; bracketed: boolean } | undefined {
    let at = this.at
    const next = (s: string) => this.tokens[at]?.s === s && ++at > 0
    const bracketed = next('('), number = this.tokens[at]
    if (number?.k !== 'num') return undefined
    at++
    if (!next('^')) return undefined
    const braced = next('{')
    if (!next('circ') || (braced && !next('}')) || (bracketed && !next(')'))) return undefined
    if (this.tokens.some(t => t.k === 'letter' || GREEK.has(t.s))) throw new Unreadable('It mixes degrees and letters.')
    this.at = at
    const turn = this.make({ t: 'div', a: this.make({ t: 'const', name: 'pi' }), b: this.make(numberNode('180')) })
    return { angle: this.make({ t: 'mul', a: this.make(numberNode(number.s)), b: turn }), bracketed }
  }

  /** What \sin applies to without brackets: one thing, or a number and \pi before one letter, as in \sin 2\pi x. */
  private bareArgument(): Node {
    const starts = (t?: Token) => !!t && (t.k === 'num' || t.k === 'letter' || (t.k === 'cmd' && !isCall(t)))
    if (!starts(this.now)) throw new Unreadable('A function has nothing to apply to.')
    let start = this.at, node = this.power()
    while (starts(this.now)) {
      const last = this.tokens[start], next = this.now!
      const factor = this.at - start === 1 && (last.k === 'num' || last.s === 'pi')
      const letter = (next.k === 'letter' && next.s !== 'e') || (next.k === 'cmd' && (GREEK.has(next.s) || next.s === 'pi'))
      if (!factor || !letter || last.s === next.s) throw new Unreadable('What the function applies to can be read in two ways.')
      start = this.at
      node = this.make({ t: 'mul', a: node, b: this.power() })
    }
    return node
  }

  private atom(): Node {
    const t = this.now
    if (!t) throw new Unreadable('It ends too soon.')
    if (t.k === 'num') { this.at++; return this.make(numberNode(t.s)) }
    if (t.k === 'letter') return this.letter(true)
    if (t.k === 'pipe') {
      if (this.inBars) throw new Unreadable('Its absolute value bars don’t match.')
      this.at++
      this.inBars = true
      const node = this.sum()
      if (this.now?.k !== 'pipe') throw new Unreadable('Its absolute value bars don’t match.')
      this.at++
      this.inBars = false
      return this.make({ t: 'fn', name: 'abs', a: node })
    }
    if (t.k === 'sym') {
      this.at++
      if (t.s === 'abs(') {
        const node = this.sum()
        this.expect(')abs')
        return this.make({ t: 'fn', name: 'abs', a: node })
      }
      if (t.s === '{') throw new Unreadable('It has braces that don’t show on the page.')
      const closer = CLOSERS.get(t.s)
      if (closer) {
        const node = this.sum()
        this.expect(closer)
        return node
      }
      throw new Unreadable('A sign or bracket is out of place.')
    }
    this.at++
    if (FRACTIONS.has(t.s)) {
      // \frac12 is a half.
      const digits = this.now
      if (digits?.k === 'num' && /^\d\d$/.test(digits.s)) {
        this.at++
        return this.make({ t: 'div', a: this.make(numberNode(digits.s[0])), b: this.make(numberNode(digits.s[1])) })
      }
      return this.make({ t: 'div', a: this.braces(), b: this.braces() })
    }
    if (t.s === 'sqrt') {
      let index = 2
      if (this.take('[')) {
        const n = this.now
        if (n?.k !== 'num' || !/^([2-9]|10)$/.test(n.s)) throw new Unreadable('It has a root this can’t read.')
        index = Number(n.s)
        this.at++
        this.expect(']')
      }
      return this.make({ t: 'root', index, a: this.braces() })
    }
    if (t.s === 'pi') return this.make({ t: 'const', name: 'pi' })
    if (GREEK.has(t.s)) return this.make({ t: 'var', name: '\\' + t.s + this.subscript() })
    throw new Unreadable(`It has \\${t.s}, which this can’t check.`)
  }

  /** What is in braces, or the one digit or letter that LaTeX takes without them. */
  private braces(): Node {
    const t = this.now
    if (t?.k === 'num' && t.s.length === 1) { this.at++; return this.make(numberNode(t.s)) }
    if (t?.k === 'letter') return this.letter(false)
    this.expect('{')
    const node = this.sum()
    this.expect('}')
    return node
  }

  private letter(subscripts: boolean): Node {
    const name = this.now!.s
    this.at++
    if (RESERVED.has(name)) throw new Unreadable(`It uses ${name}, which can mean more than one thing.`)
    const script = subscripts ? this.subscript() : ''
    if (name === 'd' && !script) {
      // d on its own is a letter like any other; before something else it may be part of a derivative.
      let next = this.at
      if (this.tokens[next]?.s === '^') next += this.tokens[next + 1]?.s === '{' ? 4 : 2
      const after = this.tokens[next]
      if (after && (after.k === 'letter' || after.k === 'cmd' || after.s === '(')) throw new Unreadable('Its d can mean more than one thing.')
    }
    if (name === 'e' && !script) return this.make({ t: 'const', name: 'e' })
    return this.make({ t: 'var', name: name + script })
  }

  private subscript(): string {
    if (!this.take('_')) return ''
    const plain = (t?: Token) => t && (t.k === 'letter' || (t.k === 'num' && /^\d+$/.test(t.s)))
    if (!this.take('{')) {
      const t = this.now
      if (!plain(t) || t!.s.length !== 1) throw new Unreadable('A subscript needs braces.')
      this.at++
      return '_' + t!.s
    }
    let name = ''
    while (plain(this.now)) name += this.tokens[this.at++].s
    this.expect('}')
    if (!name) throw new Unreadable('A subscript is empty.')
    return '_' + name
  }
}

const TRIG = new Set<Fn>(['sin', 'cos', 'tan', 'sec', 'csc', 'cot'])
/** Without the full stop or space a line may end in. */
export const ending = (source: string) => source.replace(/(\\q?quad|\\[ ,;]|\s)+$/, '').replace(/([^.])\.$/, '$1')
const isCall = (t: Token) => t.k === 'cmd' && (FUNCTIONS.has(t.s) || t.s === 'log')

export function parseValue(source: string): Node {
  return new Parser(tokenize(ending(source))).whole()
}

/** One equation, or an expression to work out. "3+4=" counts as an expression. */
export function parseProblem(source: string): Problem {
  const tokens = tokenize(ending(source).replace(/=\s*\?$/, '='))
  const equals = tokens.flatMap((t, i) => (t.k === 'sym' && t.s === '=' ? [i] : []))
  if (equals.length > 1) throw new Unreadable('It has more than one equals sign.')
  if (!equals.length) return { kind: 'expression', value: new Parser(tokens).whole() }
  const left = new Parser(tokens.slice(0, equals[0])).whole()
  if (equals[0] === tokens.length - 1) return { kind: 'expression', value: left }
  return { kind: 'equation', left, right: new Parser(tokens.slice(equals[0] + 1)).whole() }
}

export function variables(node: Node, into = new Set<string>()): Set<string> {
  if (node.t === 'var') into.add(node.name)
  if ('a' in node) variables(node.a, into)
  if ('b' in node) variables(node.b, into)
  return into
}
