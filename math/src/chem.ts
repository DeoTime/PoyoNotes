// Reads a chemical formula or a reaction, typed or in LaTeX, and balances it exactly: atoms and charge, in whole numbers.
// Whatever could be read in two ways throws Unreadable, so nothing is called unbalanced because it was misread.
import { BY_SYMBOL } from './elements.ts'
import { Unreadable } from './latex.ts'

export type Substance = {
  /** Without its coefficient. */
  latex: string
  /** 0 before the arrow, 1 after it. */
  side: number
  /** As it was written: "2", or "1/2". */
  coefficient: string
  /** What it takes to balance. Null when there is no single answer. */
  needed: string | null
  /** In g/mol. Null for an electron. */
  mass: number | null
  /** Whether an element in it has no standard weight, so that the mass is only about right. */
  isAbout: boolean
  atoms: { symbol: string; count: number; share: number }[]
}

export type Chemistry = {
  status: 'formula' | 'balanced' | 'unbalanced' | 'impossible' | 'many' | 'unread'
  reason: string
  latex: string
  /** The reaction in the smallest whole numbers. */
  balanced: string | null
  substances: Substance[]
  /** What there is of each element on either side, and of charge, which has no symbol. */
  counts: { symbol: string; left: string; right: string; agrees: boolean }[]
}

const unread = (reason: string): Chemistry => ({ status: 'unread', reason, latex: '', balanced: null, substances: [], counts: [] })

// ---------------------------------------------------------------- Exact fractions

type Fraction = { n: bigint; d: bigint }

function gcd(a: bigint, b: bigint): bigint {
  a = a < 0n ? -a : a
  b = b < 0n ? -b : b
  while (b) [a, b] = [b, a % b]
  return a
}
function over(n: bigint, d: bigint): Fraction {
  const by = gcd(n, d) || 1n
  return d < 0n ? { n: -n / by, d: -d / by } : { n: n / by, d: d / by }
}
const NONE: Fraction = { n: 0n, d: 1n }
const whole = (n: number): Fraction => ({ n: BigInt(n), d: 1n })
const add = (a: Fraction, b: Fraction) => over(a.n * b.d + b.n * a.d, a.d * b.d)
const times = (a: Fraction, b: Fraction) => over(a.n * b.n, a.d * b.d)
const same = (a: Fraction, b: Fraction) => a.n === b.n && a.d === b.d
const show = (a: Fraction) => (a.d === 1n ? String(a.n) : `${a.n}/${a.d}`)

// ---------------------------------------------------------------- Reading

type Part = { symbol: string; count: number } | { inside: Part[]; open: string; count: number }
type Species = {
  coefficient: Fraction
  /** A formula, and any that are joined to it with a dot, such as the water of a hydrate. */
  chunks: { times: number; parts: Part[] }[]
  charge: number
  state: string
  isElectron: boolean
}

const LONGEST = 1000
const MOST = 16
const GROUP = '\\{(?:[^{}]|\\{[^{}]*\\})*\\}'
const SUB = new Map([...'₀₁₂₃₄₅₆₇₈₉'].map((c, i) => [c, String(i)]))
const RAISED = new Map([...'⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻'].map((c, i) => [c, '0123456789+-'[i]]))

/** Typed signs and LaTeX brought to one plain way of writing: H_{2}, SO_{4}^{2-}, -> and <->. */
function plain(source: string): string {
  if (source.length > LONGEST) throw new Unreadable('It is too long.')
  if (/\\\\|\n/.test(source.trim())) throw new Unreadable('It has more than one line. Circle one reaction at a time.')
  let text = source.replace(/\$/g, '')
    .replace(/[₀-₉]+/g, run => `_{${[...run].map(c => SUB.get(c)).join('')}}`)
    .replace(/[⁰¹²³⁴-⁹⁺⁻]+/g, run => `^{${[...run].map(c => RAISED.get(c)).join('')}}`)
    .replace(/[−–—]/g, '-').replace(/＋/g, '+').replace(/[·•⋅∙]/g, '*').replace(/[↑↓]/g, ' ')
    .replace(/[→⟶➝➔⇒]/g, ' -> ').replace(/[⇌⇄⇋↔⟷⇆]/g, ' <-> ')
  // What is written over an arrow, such as heat, takes no part.
  text = text.replace(new RegExp(`\\\\xrightarrow\\s*(?:\\[[^\\]]*\\])?\\s*${GROUP}`, 'g'), ' -> ')
    .replace(new RegExp(`\\\\xrightleftharpoons\\s*(?:\\[[^\\]]*\\])?\\s*${GROUP}`, 'g'), ' <-> ')
    .replace(new RegExp(`\\\\(?:overset|stackrel|underset)\\s*${GROUP}\\s*\\{?\\s*(?=\\\\(?:long)?right)`, 'g'), ' ')
    .replace(/\\(?:rightleftharpoons|leftrightharpoons|rightleftarrows|leftrightarrows|(?:long)?leftrightarrow)(?![A-Za-z])/g, ' <-> ')
    .replace(/\\(?:(?:long)?rightarrow|to|(?:Long)?[Rr]ightarrow|implies)(?![A-Za-z])/g, ' -> ')
    .replace(/\\(?:uparrow|downarrow|left|right|displaystyle|limits)(?![A-Za-z])/g, ' ')
    .replace(/\\(?:cdot|bullet)(?![A-Za-z])/g, '*').replace(/\\ell(?![A-Za-z])/g, 'l')
    .replace(/\\[dt]?frac\s*\{\s*(\d+)\s*\}\s*\{\s*(\d+)\s*\}/g, ' $1/$2 ').replace(/\\[dt]?frac\s*(\d)\s*(\d)/g, ' $1/$2 ')
    .replace(/\\(?:mathrm|mathsf|mathbf|mathit|mathnormal|text|textrm|textsf|operatorname|rm|ce)(?![A-Za-z])\s*/g, '')
    .replace(/\\(?:quad|qquad)(?![A-Za-z])|\\[,;:! ]|~/g, ' ')
  if (text.includes('\\')) throw new Unreadable(`It has something this can’t read as chemistry: ${/\\(?:[A-Za-z]+|.?)/.exec(text)![0]}`)
  return text
}

/** (III) says how iron is charged, and isn't three atoms of iodine. */
const ROMAN = /^\(\s*(?:I{1,3}|IV|VI{0,3}|IX|X)\s*\)/
const STATE = /^\(\s*(s|l|g|aq)\s*\)/

class Reader {
  text: string
  at = 0
  constructor(text: string) { this.text = text }

  get rest(): string { return this.text.slice(this.at) }

  /** Braces only group, as spaces only separate. */
  skip(): boolean {
    const from = this.at
    while (/[\s{}]/.test(this.text[this.at] ?? '')) this.at++
    return /\s/.test(this.text.slice(from, this.at))
  }

  take(pattern: RegExp): RegExpExecArray | undefined {
    const found = pattern.exec(this.rest)
    if (!found || found.index) return undefined
    this.at += found[0].length
    return found
  }

  /** What stands after _ or ^, in braces or not. */
  raised(bare: RegExp): string {
    this.take(/^\s*/)
    const group = this.take(/^\{([^{}]*)\}/)
    if (group) return group[1].replace(/\s/g, '')
    return this.take(bare)?.[0] ?? ''
  }

  side(): Species[] {
    const found: Species[] = []
    for (;;) {
      found.push(this.species())
      if (found.length > MOST) throw new Unreadable('It has too many substances.')
      this.skip()
      if (this.at >= this.text.length) return found
      if (!this.take(/^\+/)) throw new Unreadable(`“${this.rest.trim().slice(0, 12)}” can’t be read there.`)
    }
  }

  species(): Species {
    this.skip()
    const number = this.take(/^(\d+)\s*\/\s*(\d+)/), decimal = number ? undefined : this.take(/^(\d+)(?:\.(\d+))?/)
    let coefficient = whole(1)
    if (number) {
      if (!Number(number[2])) throw new Unreadable('A number is divided by zero.')
      coefficient = over(BigInt(number[1]), BigInt(number[2]))
    } else if (decimal) coefficient = over(BigInt(decimal[1] + (decimal[2] ?? '')), 10n ** BigInt(decimal[2]?.length ?? 0))
    if (!coefficient.n) throw new Unreadable('A substance has nothing of it.')
    if (coefficient.n > 100000n || coefficient.d > 100000n) throw new Unreadable('A number in it is too large.')
    if (number || decimal) this.take(/^\s*\*/)
    this.skip()
    const species: Species = { coefficient, chunks: [{ times: 1, parts: [] }], charge: 0, state: '', isElectron: false }
    if (this.take(/^e(?![a-z])/)) species.isElectron = true
    this.formula(species)
    if (species.isElectron) {
      if (species.charge !== -1) throw new Unreadable('Write an electron as e^-.')
    } else if (species.chunks.some(chunk => !chunk.parts.length)) throw new Unreadable('A substance is missing.')
    return species
  }

  private formula(species: Species) {
    // Whether the last number was typed on the line: in Fe3+ it could count atoms or charge.
    let isLoose = false, isCharged = false
    for (;;) {
      const from = this.at, isApart = this.skip()
      const parts = species.chunks[species.chunks.length - 1].parts, next = this.text[this.at]
      if (next === undefined) return
      const state = this.take(STATE) ?? this.take(/^_\s*\{?\s*\(\s*(s|l|g|aq)\s*\)\s*\}?/)
      if (state) {
        species.state = state[1]
        this.skip()
        return
      }
      if (next === '+' || next === '-') {
        const after = this.rest.slice(1).replace(/^[\s{}]+/, ''), ends = !after || after[0] === '+' || STATE.test(after)
        if (next === '+' && (isCharged || !ends)) return
        if (next === '-' && !ends) throw new Unreadable('Write formulas without bonds, and a charge with ^, as in Cl^-.')
        if (isApart || isCharged) throw new Unreadable('Something is missing beside a sign.')
        if (isLoose) throw new Unreadable('Write a charge with ^, as in Fe^3+ or SO4^2-.')
        this.at++
        species.charge = next === '+' ? 1 : -1
        isCharged = true
        continue
      }
      if (next === '^') {
        this.at++
        const text = this.raised(/^(?:\d*[+-]|[+-]\d*)/), found = /^(\d*)([+-])$|^([+-])(\d+)$/.exec(text)
        if (isCharged || (!found && !/^(\++|-+)$/.test(text))) throw new Unreadable('A charge can’t be read. Write it as in SO4^2-.')
        const size = found ? Number(found[1] || found[4] || 1) : text.length
        if (!species.isElectron && !parts.length) throw new Unreadable('Reactions of nuclei can’t be balanced here.')
        if (size > 20 || !size) throw new Unreadable('A charge can’t be read.')
        species.charge = text.includes('+') ? size : -size
        isCharged = true
        continue
      }
      if (next === '_') {
        // SO^{2-}_{4}, with the charge first.
        const last = parts[parts.length - 1]
        if (!last || last.count !== 1 || !isCharged) throw new Unreadable('A small number can’t be read.')
        last.count = this.count().count
        continue
      }
      if (isCharged || species.isElectron) {
        this.at = from
        throw new Unreadable('A plus sign or an arrow is missing after a charge.')
      }
      if (next === '*') {
        this.at++
        this.skip()
        const many = Number(this.take(/^\d+/)?.[0] ?? 1)
        if (!parts.length || !many || many > 1000) throw new Unreadable('What stands after the dot can’t be read.')
        species.chunks.push({ times: many, parts: [] })
        continue
      }
      isLoose = this.part(parts, 0)
    }
  }

  /** An element or a bracket with its number. Whether the number was typed on the line. */
  private part(into: Part[], depth: number): boolean {
    if (depth > 6) throw new Unreadable('It has too many brackets.')
    if (ROMAN.test(this.rest)) throw new Unreadable('Leave out the Roman numeral, and give the charge as in Fe^3+.')
    const open = this.take(/^[([]/)?.[0]
    if (open) {
      const inside: Part[] = [], close = open === '(' ? ')' : ']'
      for (;;) {
        this.skip()
        if (this.text[this.at] === close) break
        if (this.at >= this.text.length) throw new Unreadable('A bracket is missing or doesn’t match.')
        this.part(inside, depth + 1)
      }
      this.at++
      if (!inside.length) throw new Unreadable('A bracket has nothing in it.')
      const { count, isLoose } = this.count()
      into.push({ inside, open, count })
      return isLoose
    }
    const rest = this.rest, two = /^[A-Z][a-z]/.exec(rest)?.[0], one = /^[A-Z]/.exec(rest)?.[0]
    const symbol = two && BY_SYMBOL.has(two) ? two : one && BY_SYMBOL.has(one) ? one : undefined
    if (!symbol) {
      if (/^[a-z]/.test(rest)) throw new Unreadable('Elements begin with a capital letter, as in NaCl.')
      if (/^\d/.test(rest)) throw new Unreadable('A number stands where a formula can’t have one.')
      if (/^[)\]]/.test(rest)) throw new Unreadable('A bracket is missing or doesn’t match.')
      throw new Unreadable(one ? `There is no element ${two ?? one}.` : `“${rest.slice(0, 1)}” can’t be read in a formula.`)
    }
    this.at += symbol.length
    const { count, isLoose } = this.count()
    into.push({ symbol, count })
    return isLoose
  }

  private count(): { count: number; isLoose: boolean } {
    this.take(/^[{}]+(?=_)/)
    let text: string | undefined, isLoose = false
    if (!/^_\s*\{?\s*\(/.test(this.rest) && this.take(/^_/)) {
      text = this.raised(/^\d+/)
      if (!/^\d+$/.test(text)) throw new Unreadable('A small number can’t be read.')
    } else {
      text = this.take(/^\d+/)?.[0]
      isLoose = text !== undefined
    }
    const count = Number(text ?? 1)
    if (!count || count > 10000) throw new Unreadable('A small number is out of range.')
    return { count, isLoose }
  }
}

function read(source: string): { sides: Species[][]; arrow: string } {
  let text = plain(source)
  if (!/[^\s{}]/.test(text)) throw new Unreadable('There is nothing here to read.')
  text = text.replace(/\^\s*-->/g, '^- ->')
  // Cl--> could be a chloride ion or chlorine.
  if (/[A-Za-z0-9)\]]-->/.test(text)) throw new Unreadable('Leave a space before the arrow.')
  const arrows = [...text.matchAll(/<-+>|<=+>|-+>|=+>/g)]
  if (/<-|<=(?!=*>)/.test(text.replace(/<-+>|<=+>/g, ''))) throw new Unreadable('Write the reaction from left to right.')
  if (!arrows.length) {
    const equals = [...text.matchAll(/=/g)]
    if (equals.length > 1) throw new Unreadable('It has more than one arrow.')
    arrows.push(...equals)
  } else if (/=/.test(text.replace(/<-+>|<=+>|-+>|=+>/g, ''))) throw new Unreadable('Write formulas without bonds, as in C2H4.')
  if (arrows.length > 1) throw new Unreadable('It has more than one arrow.')
  if (!arrows.length) return { sides: [new Reader(text).side()], arrow: '' }
  const [arrow] = arrows, sides = [text.slice(0, arrow.index), text.slice(arrow.index + arrow[0].length)]
  if (sides.some(side => !/[^\s{}]/.test(side))) throw new Unreadable('One side of the arrow is empty.')
  return { sides: sides.map(side => new Reader(side).side()), arrow: arrow[0].startsWith('<') ? '\\rightleftharpoons ' : '\\rightarrow ' }
}

// ---------------------------------------------------------------- Counting and writing

function count(parts: Part[], by: number, into: Map<string, number>) {
  for (const part of parts) {
    if ('symbol' in part) into.set(part.symbol, (into.get(part.symbol) ?? 0) + part.count * by)
    else count(part.inside, part.count * by, into)
  }
}

function atoms(species: Species): Map<string, number> {
  const found = new Map<string, number>()
  for (const chunk of species.chunks) count(chunk.parts, chunk.times, found)
  return found
}

function write(parts: Part[]): string {
  return parts.map(part => ('symbol' in part ? part.symbol : `${part.open}${write(part.inside)}${part.open === '(' ? ')' : ']'}`)
    + (part.count === 1 ? '' : `_{${part.count}}`)).join('')
}

function latexOf(species: Species): string {
  const size = Math.abs(species.charge), sign = species.charge > 0 ? '+' : '-'
  const charge = size ? `^{${size > 1 ? size : ''}${sign}}` : '', state = species.state ? `\\,(${species.state})` : ''
  const body = species.isElectron ? 'e' : species.chunks.map(chunk => (chunk.times > 1 ? chunk.times : '') + write(chunk.parts)).join('\\cdot ')
  return `\\mathrm{${body}${charge}${state}}`
}

function numbered(species: Species, by: Fraction): string {
  const number = by.d !== 1n ? `\\frac{${by.n}}{${by.d}}` : by.n === 1n ? '' : String(by.n)
  return number + latexOf(species)
}

function describe(species: Species, side: number, needed: Fraction | undefined): Substance {
  const found = [...atoms(species)], weight = (symbol: string) => BY_SYMBOL.get(symbol)!.weight
  const mass = found.reduce((sum, [symbol, n]) => sum + weight(symbol) * n, 0)
  return {
    latex: latexOf(species), side, coefficient: show(species.coefficient), needed: needed ? show(needed) : null,
    mass: species.isElectron ? null : Number(mass.toFixed(3)), isAbout: found.some(([symbol]) => BY_SYMBOL.get(symbol)!.isMassNumber),
    atoms: found.map(([symbol, n]) => ({ symbol, count: n, share: Number((weight(symbol) * n / mass * 100).toFixed(2)) })),
  }
}

// ---------------------------------------------------------------- Balancing

/** Every way to balance is a mix of these: the numbers that take each row to nothing. */
function solutions(rows: Fraction[][], width: number): Fraction[][] {
  const left = rows.map(row => [...row]), pivots: number[] = []
  let top = 0
  for (let column = 0; column < width && top < left.length; column++) {
    const at = left.findIndex((row, index) => index >= top && row[column].n !== 0n)
    if (at < 0) continue
    ;[left[top], left[at]] = [left[at], left[top]]
    const by = over(left[top][column].d, left[top][column].n)
    left[top] = left[top].map(value => times(value, by))
    for (let row = 0; row < left.length; row++) {
      const lead = left[row][column]
      if (row === top || !lead.n) continue
      left[row] = left[row].map((value, index) => add(value, times({ n: -lead.n, d: lead.d }, left[top][index])))
    }
    pivots.push(column)
    top++
  }
  const free = Array.from({ length: width }, (_, column) => column).filter(column => !pivots.includes(column))
  return free.map(column => {
    const found = Array.from({ length: width }, () => NONE)
    found[column] = whole(1)
    pivots.forEach((pivot, row) => { found[pivot] = { n: -left[row][column].n, d: left[row][column].d } })
    return found
  })
}

/** The same in the smallest whole numbers, or nothing when some would be zero or on the other side. */
function smallest(values: Fraction[]): Fraction[] | undefined {
  const down = values.reduce((all, { d }) => all / gcd(all, d) * d, 1n), numbers = values.map(({ n, d }) => n * (down / d))
  const by = numbers.reduce((all, n) => gcd(all, n), 0n) || 1n, sign = numbers[0] < 0n ? -1n : 1n, small = numbers.map(n => n / by * sign)
  return small.every(n => n > 0n) ? small.map(n => ({ n, d: 1n })) : undefined
}

const list = (words: string[]) => (words.length > 1 ? `${words.slice(0, -1).join(', ')} and ${words[words.length - 1]}` : words[0])

/** What a formula weighs, or whether a reaction balances and what would balance it. */
export function chemistry(source: string): Chemistry {
  try { return work(source) } catch (error) {
    if (error instanceof Unreadable) return unread(error.message)
    throw error
  }
}

function work(source: string): Chemistry {
  const { sides, arrow } = read(source)
  if (sides.length === 1) {
    const latex = sides[0].map(species => numbered(species, species.coefficient)).join('+')
    return { status: 'formula', reason: '', latex, balanced: null, substances: sides[0].map(species => describe(species, 0, undefined)), counts: [] }
  }

  const all = sides.flatMap((side, index) => side.map(species => ({ species, side: index, atoms: atoms(species) })))
  const symbols = [...new Set(all.flatMap(({ atoms }) => [...atoms.keys()]))]
  const amounts = [...symbols.map(symbol => ({ symbol, of: all.map(({ atoms }) => atoms.get(symbol) ?? 0) }))]
  if (all.some(({ species }) => species.charge)) amounts.push({ symbol: '', of: all.map(({ species }) => species.charge) })

  const counts = amounts.map(({ symbol, of }) => {
    const [left, right] = [0, 1].map(side => all.reduce((sum, { species, side: own }, index) => (own === side ? add(sum, times(species.coefficient, whole(of[index]))) : sum), NONE))
    return { symbol, left: show(left), right: show(right), agrees: same(left, right) }
  })
  const isBalanced = counts.every(({ agrees }) => agrees)
  const ways = solutions(amounts.map(({ of }) => of.map((n, index) => whole(all[index].side ? -n : n))), all.length)
  const needed = ways.length === 1 ? smallest(ways[0]) : undefined
  const line = (by: (index: number) => Fraction) => [0, 1].map(side => all.flatMap(({ species, side: own }, index) => (own === side ? [numbered(species, by(index))] : [])).join('+')).join(arrow)
  const reply = (status: Chemistry['status'], reason: string): Chemistry => ({
    status, reason, latex: line(index => all[index].species.coefficient), balanced: needed ? line(index => needed[index]) : null,
    substances: all.map(({ species, side }, index) => describe(species, side, needed?.[index])), counts,
  })

  if (isBalanced) {
    const isSimplest = !needed || needed.every((n, index) => same(n, all[index].species.coefficient))
    return reply('balanced', isSimplest ? '' : 'It balances, but not in the smallest whole numbers.')
  }
  if (needed) return reply('unbalanced', '')
  if (ways.length > 1) return reply('many', 'It can be balanced in more than one way, so it has no single answer. It may be two reactions written as one.')
  const alone = symbols.filter(symbol => [0, 1].some(side => all.every(item => item.side !== side || !item.atoms.has(symbol))))
  if (alone.length) return reply('impossible', `${list(alone)} ${alone.length > 1 ? 'are' : 'is'} only on one side of the arrow.`)
  return reply('impossible', 'No numbers can balance it. Check the formulas, and whether a substance is missing.')
}
