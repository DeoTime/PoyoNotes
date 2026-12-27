// Sets the LaTeX that the app writes, as MathML, which browsers draw by themselves. It knows what the app's own typesetter
// (OwlLuna/Canvas/PageMath.swift) knows. Anything else throws, and is then shown as it was typed rather than set wrongly.
// The result is a plain tree, [name, attributes, ...children], so that no text ever passes through markup.

export class Unsupported extends Error {}

const LONGEST = 5000
const DEEPEST = 60

const words = text => text.trim().split(/\s+/)
const pairs = text => Object.fromEntries(words(text).map(pair => [pair.slice(0, pair.indexOf(':')), pair.slice(pair.indexOf(':') + 1)]))

const SYMBOLS = {
  open: pairs('{:{ lbrace:{ langle:⟨ lfloor:⌊ lceil:⌈ lvert:| lVert:‖ lbrack:['),
  close: pairs('}:} rbrace:} rangle:⟩ rfloor:⌋ rceil:⌉ rvert:| rVert:‖ rbrack:]'),
  rel: pairs(`leq:≤ le:≤ geq:≥ ge:≥ neq:≠ ne:≠ equiv:≡ approx:≈ sim:∼ simeq:≃ cong:≅ propto:∝ ll:≪ gg:≫ subset:⊂ supset:⊃ subseteq:⊆ supseteq:⊇
    nsubseteq:⊈ sqsubseteq:⊑ sqsupseteq:⊒ in:∈ ni:∋ notin:∉ to:→ rightarrow:→ leftarrow:← gets:← leftrightarrow:↔ Rightarrow:⇒ Leftarrow:⇐
    Leftrightarrow:⇔ implies:⟹ impliedby:⟸ iff:⟺ mapsto:↦ longrightarrow:⟶ longleftarrow:⟵ longleftrightarrow:⟷ Longrightarrow:⟹ Longleftarrow:⟸
    Longleftrightarrow:⟺ longmapsto:⟼ hookrightarrow:↪ rightleftharpoons:⇌ uparrow:↑ downarrow:↓ nearrow:↗ searrow:↘ nwarrow:↖ swarrow:↙ perp:⊥
    parallel:∥ mid:∣ nmid:∤ vdash:⊢ models:⊨ prec:≺ succ:≻ preceq:⪯ succeq:⪰ asymp:≍ doteq:≐ leqslant:⩽ geqslant:⩾ nleq:≰ ngeq:≱ lt:< gt:>
    coloneqq:≔ triangleq:≜ therefore:∴ because:∵`),
  bin: pairs(`pm:± mp:∓ times:× div:÷ cdot:⋅ ast:∗ star:⋆ circ:∘ bullet:∙ cup:∪ cap:∩ wedge:∧ land:∧ vee:∨ lor:∨ oplus:⊕ ominus:⊖ otimes:⊗ oslash:⊘
    odot:⊙ setminus:∖ sqcup:⊔ sqcap:⊓ uplus:⊎ dagger:† ddagger:‡ amalg:⨿ wr:≀ diamond:⋄ triangleleft:◃ triangleright:▹ circledast:⊛`),
  ord: pairs(`backslash:\\ %:% $:$ #:# &:& _:_ vert:| |:‖ Vert:‖ infty:∞ partial:∂ nabla:∇ forall:∀ exists:∃ nexists:∄ emptyset:∅ varnothing:∅ neg:¬ lnot:¬
    angle:∠ measuredangle:∡ triangle:△ hbar:ℏ hslash:ℏ ell:ℓ wp:℘ Re:ℜ Im:ℑ aleph:ℵ beth:ℶ prime:′ top:⊤ bot:⊥ degree:° ldots:… cdots:⋯ dots:… dotsc:…
    dotsb:⋯ vdots:⋮ ddots:⋱ checkmark:✓ clubsuit:♣ diamondsuit:♢ heartsuit:♡ spadesuit:♠ flat:♭ natural:♮ sharp:♯ square:□ Box:□ blacksquare:■
    imath:ı jmath:ȷ complement:∁ mho:℧ surd:√`),
  punct: pairs('colon::'),
}
const KINDS = new Map(Object.entries(SYMBOLS).flatMap(([kind, all]) => Object.values(all).map(symbol => [symbol, kind])).reverse())
const TYPED = {
  '+': 'bin', '-': 'bin', '*': 'bin', '=': 'rel', '<': 'rel', '>': 'rel', ':': 'rel', ',': 'punct', ';': 'punct',
  '(': 'open', '[': 'open', ')': 'close', ']': 'close', '!': 'close', '?': 'close', '.': 'ord', '/': 'ord', '|': 'bar', '@': 'ord', '"': 'ord',
}
const GREEK = pairs(`alpha:α beta:β gamma:γ delta:δ epsilon:ϵ varepsilon:ε zeta:ζ eta:η theta:θ vartheta:ϑ iota:ι kappa:κ varkappa:ϰ lambda:λ mu:μ nu:ν xi:ξ
  omicron:ο pi:π varpi:ϖ rho:ρ varrho:ϱ sigma:σ varsigma:ς tau:τ upsilon:υ phi:ϕ varphi:φ chi:χ psi:ψ omega:ω Gamma:Γ Delta:Δ Theta:Θ Lambda:Λ Xi:Ξ Pi:Π
  Sigma:Σ Upsilon:Υ Phi:Φ Psi:Ψ Omega:Ω`)
const LARGE = pairs(`sum:∑ prod:∏ coprod:∐ int:∫ iint:∬ iiint:∭ oint:∮ oiint:∯ bigcup:⋃ bigcap:⋂ bigvee:⋁ bigwedge:⋀ bigoplus:⨁ bigotimes:⨂ bigodot:⨀
  biguplus:⨄ bigsqcup:⨆`)
const INTEGRALS = new Set('∫∬∭∮∯')
/** Each named function, and those that take their limits underneath. */
const FUNCTIONS = new Set(words('sin cos tan cot sec csc arcsin arccos arctan sinh cosh tanh coth log ln lg exp arg deg dim hom ker'))
const LIMITED = new Map([...words('lim max min sup inf det gcd Pr').map(name => [name, name]), ['liminf', 'lim inf'], ['limsup', 'lim sup']])
const ACCENTS = pairs('hat:^ check:ˇ tilde:~ acute:´ grave:` dot:˙ ddot:¨ dddot:⃛ breve:˘ bar:¯ vec:→ mathring:˚ widehat:^ widetilde:~ widecheck:ˇ')
const SPACES = {
  ',': 3, ':': 4, '>': 4, ';': 5, '!': -3, ' ': 6, quad: 18, qquad: 36, enspace: 9, thinspace: 3, medspace: 4, thickspace: 5,
  negthinspace: -3, negmedspace: -4, negthickspace: -5, space: 6, nobreakspace: 6,
}
const STYLES = { displaystyle: [true, 0], textstyle: [false, 0], scriptstyle: [false, 1], scriptscriptstyle: [false, 2] }
const BIG = { big: 1.2, Big: 1.8, bigg: 2.4, Bigg: 3 }
const BIG_ENDS = { '': 'ord', l: 'open', r: 'close', m: 'rel' }
const FENCES = {
  ...pairs('{:{ }:} lbrace:{ rbrace:} langle:⟨ rangle:⟩ lfloor:⌊ rfloor:⌋ lceil:⌈ rceil:⌉ |:‖ vert:| Vert:‖ lvert:| rvert:| lVert:‖ rVert:‖ backslash:\\ uparrow:↑'),
  ...pairs('downarrow:↓ updownarrow:↕ Uparrow:⇑ Downarrow:⇓ lbrack:[ rbrack:] llbracket:⟦ rrbracket:⟧'),
}
const NEGATED = pairs('=:≠ <:≮ >:≯ ∈:∉ ≡:≢ ⊂:⊄ ⊃:⊅ ⊆:⊈ ⊇:⊉ ∼:≁ ≈:≉ ≤:≰ ≥:≱ ∣:∤ ∥:∦ ∃:∄ ≅:≇ ≃:≄ →:↛ ←:↚ ⇒:⇏ ⇔:⇎ ↔:↮ ∋:∌ ≺:⊀ ≻:⊁')
const TEXTS = new Set(words('text textrm textnormal textup mbox hbox textbf textit textsf texttt'))
const OVER = { overbrace: '⏞', overrightarrow: '→', overleftarrow: '←', overleftrightarrow: '↔', overline: '‾' }
const UNDER = { underbrace: '⏟', underline: '_' }

/** Where the letters of \mathbf and the like start in Unicode: A, a, 0, Α and α. */
const ALPHABETS = {
  mathnormal: null, mathrm: 'roman', mathup: 'roman', mathit: [0x1d434, 0x1d44e, 0, 0x1d6e2, 0x1d6fc], mathbf: [0x1d400, 0x1d41a, 0x1d7ce, 0x1d6a8, 0x1d6c2],
  boldsymbol: [0x1d468, 0x1d482, 0x1d7ce, 0x1d71c, 0x1d736], bm: [0x1d468, 0x1d482, 0x1d7ce, 0x1d71c, 0x1d736], mathbfit: [0x1d468, 0x1d482, 0x1d7ce, 0x1d71c, 0x1d736],
  mathbb: [0x1d538, 0x1d552, 0x1d7d8], mathcal: [0x1d49c, 0x1d4b6], mathscr: [0x1d49c, 0x1d4b6], mathfrak: [0x1d504, 0x1d51e],
  mathsf: [0x1d5a0, 0x1d5ba, 0x1d7e2], mathtt: [0x1d670, 0x1d68a, 0x1d7f6],
}
/** Letters that Unicode had before it had the alphabets, and left out of them. */
const HOLES = new Map(Object.entries({
  0x1d455: 'ℎ', 0x1d53a: 'ℂ', 0x1d53f: 'ℍ', 0x1d545: 'ℕ', 0x1d547: 'ℙ', 0x1d548: 'ℚ', 0x1d549: 'ℝ', 0x1d551: 'ℤ', 0x1d49d: 'ℬ', 0x1d4a0: 'ℰ', 0x1d4a1: 'ℱ',
  0x1d4a3: 'ℋ', 0x1d4a4: 'ℐ', 0x1d4a7: 'ℒ', 0x1d4a8: 'ℳ', 0x1d4ad: 'ℛ', 0x1d4ba: 'ℯ', 0x1d4bc: 'ℊ', 0x1d4c4: 'ℴ', 0x1d506: 'ℭ', 0x1d50b: 'ℌ', 0x1d50c: 'ℑ',
  0x1d515: 'ℜ', 0x1d51d: 'ℨ',
}).map(([code, letter]) => [Number(code), letter]))

function letter(character, alphabet) {
  if (!Array.isArray(alphabet)) return character
  const code = character.codePointAt(0)
  const starts = [[0x41, 26], [0x61, 26], [0x30, 10], [0x391, 25], [0x3b1, 25]]
  const range = starts.findIndex(([start, count]) => code >= start && code < start + count)
  if (range < 0 || !alphabet[range]) return character
  const mapped = alphabet[range] + code - starts[range][0]
  return HOLES.get(mapped) ?? String.fromCodePoint(mapped)
}

const isLetter = character => /^[A-Za-z]$/.test(character)
const own = (table, name) => Object.hasOwn(table, name) ? table[name] : undefined
const row = nodes => nodes.length === 1 ? nodes[0] : ['mrow', {}, ...nodes]
const mu = amount => `${+(amount / 18).toFixed(4)}em`
const fence = (symbol, form) => ['mo', { fence: 'true', form, stretchy: 'true', symmetric: 'true' }, symbol]

/** Environments: brackets, how the columns stand, and whether they come in pairs round a relation. */
const TABLES = {
  matrix: {}, array: {}, smallmatrix: { small: true }, pmatrix: { left: '(', right: ')' }, bmatrix: { left: '[', right: ']' }, Bmatrix: { left: '{', right: '}' },
  vmatrix: { left: '|', right: '|' }, Vmatrix: { left: '‖', right: '‖' }, cases: { left: '{', columns: 'l' }, dcases: { left: '{', columns: 'l', display: true },
  rcases: { right: '}', columns: 'l' }, gathered: { display: true }, gather: { display: true }, 'gather*': { display: true },
  ...Object.fromEntries(words('aligned align align* split alignat alignat* alignedat eqnarray eqnarray*').map(name => [name, { columns: 'rl', display: true, paired: true }])),
}

class Parser {
  constructor(source) {
    this.characters = Array.from(source)
    this.at = 0
    this.depth = 0
  }

  get current() { return this.characters[this.at] }

  skipSpaces() { while (this.at < this.characters.length && /\s/.test(this.current)) this.at++ }

  peekCommand() {
    if (this.current !== '\\' || this.at + 1 >= this.characters.length) return null
    let end = this.at + 1
    if (!isLetter(this.characters[end])) return this.characters[end]
    while (end < this.characters.length && isLetter(this.characters[end])) end++
    return this.characters.slice(this.at + 1, end).join('')
  }

  readCommand() {
    const name = this.peekCommand()
    if (name === null) throw new Unsupported('A command was expected.')
    this.at += 1 + Array.from(name).length
    return name
  }

  expect(character) {
    this.skipSpaces()
    if (this.current !== character) throw new Unsupported(`${character} was expected.`)
    this.at++
  }

  /** The atoms up to a closing brace, a cell's end or `stop`. An atom is a node, what it is among its neighbours, and how its scripts go. */
  atoms(alphabet, stop) {
    if (++this.depth > DEEPEST) throw new Unsupported('It is nested too deeply.')
    const atoms = []
    for (;;) {
      this.skipSpaces()
      const character = this.current
      if (character === undefined || character === '}' || character === '&' || character === stop) break
      const name = this.peekCommand()
      if (name === 'right' || name === 'end' || name === '\\' || name === 'cr') break
      if (name === 'middle') {
        this.readCommand()
        atoms.push({ kind: 'rel', node: fence(this.delimiter(), 'infix') })
      } else if (character === '^' || character === '_') {
        this.at++
        this.attach(atoms, character === '^' ? 'sup' : 'sub', this.argument(alphabet))
      } else if (character === '\'') {
        let primes = ''
        while (this.current === '\'') { primes += '′'; this.at++ }
        this.attach(atoms, 'sup', ['mo', { lspace: '0', rspace: '0' }, primes], true)
      } else if (name !== null && own(STYLES, name)) {
        this.readCommand()
        const [display, level] = STYLES[name]
        atoms.push({ kind: 'ord', node: ['mstyle', { displaystyle: String(display), scriptlevel: String(level) }, ...this.list(alphabet, stop)] })
      } else {
        atoms.push(this.atom(alphabet))
      }
    }
    this.depth--
    return atoms
  }

  attach(atoms, side, script, prime = false) {
    let base = atoms.at(-1)
    if (!base || base.kind === 'space') atoms.push(base = { kind: 'ord', node: ['mrow', {}] })
    if (base[side]) {
      if (side === 'sub' || !base.prime) throw new Unsupported('Two scripts are in one place.')
      script = ['mrow', {}, base.sup, script]
    }
    base[side] = script
    base.prime = prime && side === 'sup'
  }

  list(alphabet, stop) { return arrange(this.atoms(alphabet, stop)) }

  argument(alphabet) {
    this.skipSpaces()
    const character = this.current
    if (character === undefined || '}&^_'.includes(character)) throw new Unsupported('Something is missing.')
    if (character !== '{') return row(arrange([this.atom(alphabet, true)]))
    this.at++
    const nodes = this.list(alphabet)
    this.expect('}')
    return row(nodes)
  }

  /** `single` is an argument without braces, which is one digit and not a whole number. */
  atom(alphabet, single = false) {
    const character = this.current
    if (character === '{') return { kind: 'ord', node: this.argument(alphabet) }
    if (character === '\\') return this.command(alphabet)
    if (/[0-9]/.test(character)) {
      let number = character
      this.at++
      while (!single && this.current !== undefined && (/[0-9]/.test(this.current) || (this.current === '.' && /[0-9]/.test(this.characters[this.at + 1] ?? '') && !number.includes('.')))) {
        number += this.characters[this.at++]
      }
      return { kind: 'ord', node: ['mn', {}, Array.from(number, digit => letter(digit, alphabet)).join('')] }
    }
    this.at++
    if (character === '~') return { kind: 'space', node: ['mspace', { width: mu(6) }] }
    if ('#%$'.includes(character)) throw new Unsupported(`${character} doesn’t belong in a formula.`)
    if (own(TYPED, character)) return this.symbol(character === '-' ? '−' : character === '*' ? '∗' : character, TYPED[character])
    if (Object.values(LARGE).includes(character)) return this.large(character)
    if (/[\p{L}\p{N}\p{M}]/u.test(character)) return this.name(character, alphabet)
    return this.symbol(character, KINDS.get(character) ?? 'ord')
  }

  name(character, alphabet) {
    const mapped = letter(character, alphabet)
    // A browser slants a single letter by itself. Roman ones and capital Greek stay upright.
    const upright = alphabet === 'roman' || (alphabet === null && /[Α-Ω]/.test(character))
    return { kind: 'ord', node: ['mi', upright || mapped !== character ? { mathvariant: 'normal' } : {}, mapped] }
  }

  symbol(symbol, kind) {
    if (kind === 'ord') return /^[/.@"…⋯⋮⋱|‖\\]$/.test(symbol) ? { kind, node: ['mo', { lspace: '0', rspace: '0', stretchy: 'false' }, symbol] } : { kind, node: ['mi', { mathvariant: 'normal' }, symbol] }
    return { kind, symbol, node: ['mo', { stretchy: 'false' }, symbol] }
  }

  large(symbol) {
    const integral = INTEGRALS.has(symbol)
    return { kind: 'op', node: ['mo', {}, symbol], limits: this.limits(integral ? 'side' : 'auto') }
  }

  limits(usual) {
    this.skipSpaces()
    const name = this.peekCommand()
    if (name !== 'limits' && name !== 'nolimits') return usual
    this.readCommand()
    return name === 'limits' ? 'always' : 'side'
  }

  command(alphabet) {
    const name = this.readCommand()
    if (own(SPACES, name) !== undefined) return { kind: 'space', node: ['mspace', { width: mu(SPACES[name]) }] }
    for (const kind of Object.keys(SYMBOLS)) if (own(SYMBOLS[kind], name)) return this.symbol(SYMBOLS[kind][name], kind)
    if (own(GREEK, name)) return this.name(GREEK[name], alphabet)
    if (own(LARGE, name)) return this.large(LARGE[name])
    if (FUNCTIONS.has(name)) return { kind: 'fn', node: ['mi', {}, name], limits: this.limits('side') }
    if (LIMITED.has(name)) return { kind: 'fn', node: ['mo', { movablelimits: 'true', form: 'prefix', lspace: '0', rspace: '0' }, LIMITED.get(name)], limits: this.limits('auto') }
    if (Object.hasOwn(ALPHABETS, name)) return { kind: 'ord', node: this.argument(ALPHABETS[name]) }
    if (own(ACCENTS, name)) {
      return { kind: 'ord', node: ['mover', { accent: 'true' }, this.argument(alphabet), ['mo', { stretchy: String(name.startsWith('wide')) }, ACCENTS[name]]] }
    }
    if (own(OVER, name)) {
      return { kind: 'ord', limits: name === 'overbrace' ? 'always' : undefined, node: ['mover', { accent: 'true' }, this.argument(alphabet), ['mo', { stretchy: 'true' }, OVER[name]]] }
    }
    if (own(UNDER, name)) {
      return { kind: 'ord', limits: name === 'underbrace' ? 'always' : undefined, node: ['munder', { accentunder: 'true' }, this.argument(alphabet), ['mo', { stretchy: 'true' }, UNDER[name]]] }
    }
    const big = /^(big|Big|bigg|Bigg)([lrm]?)$/.exec(name)
    if (big) {
      const size = `${BIG[big[1]]}em`, kind = BIG_ENDS[big[2]]
      return { kind, node: ['mo', { stretchy: 'true', symmetric: 'true', minsize: size, maxsize: size, lspace: '0', rspace: '0' }, this.delimiter()] }
    }
    if (TEXTS.has(name)) {
      const look = name === 'textbf' ? { class: 'bold' } : name === 'textit' ? { class: 'slanted' } : {}
      return { kind: 'ord', node: ['mtext', look, this.rawText()] }
    }
    switch (name) {
      case 'frac': case 'dfrac': case 'tfrac': case 'cfrac': {
        const fraction = ['mfrac', {}, this.argument(alphabet), this.argument(alphabet)]
        return { kind: 'ord', node: name === 'frac' ? fraction : ['mstyle', { displaystyle: String(name !== 'tfrac'), scriptlevel: '0' }, fraction] }
      }
      case 'binom': case 'dbinom': case 'tbinom': {
        const stack = ['mrow', {}, fence('(', 'prefix'), ['mfrac', { linethickness: '0' }, this.argument(alphabet), this.argument(alphabet)], fence(')', 'postfix')]
        return { kind: 'ord', node: name === 'binom' ? stack : ['mstyle', { displaystyle: String(name === 'dbinom'), scriptlevel: '0' }, stack] }
      }
      case 'sqrt': {
        this.skipSpaces()
        if (this.current !== '[') return { kind: 'ord', node: ['msqrt', {}, this.argument(alphabet)] }
        this.at++
        const degree = row(this.list(alphabet, ']'))
        this.expect(']')
        return { kind: 'ord', node: ['mroot', {}, this.argument(alphabet), degree] }
      }
      case 'left': {
        const left = this.delimiter(), body = this.list(alphabet)
        if (this.readCommand() !== 'right') throw new Unsupported('\\right is missing.')
        const right = this.delimiter()
        return { kind: 'ord', node: ['mrow', {}, ...left ? [fence(left, 'prefix')] : [], ['mrow', {}, ...body], ...right ? [fence(right, 'postfix')] : []] }
      }
      case 'operatorname': {
        const starred = this.current === '*'
        if (starred) this.at++
        const text = this.rawText()
        return { kind: 'fn', node: ['mo', { form: 'prefix', lspace: '0', rspace: '0', ...starred ? { movablelimits: 'true' } : {} }, text], limits: this.limits(starred ? 'auto' : 'side') }
      }
      case 'overset': case 'stackrel': case 'underset': {
        const script = this.argument(alphabet), base = this.argument(alphabet)
        return { kind: base[0] === 'mo' ? 'rel' : 'ord', node: [name === 'underset' ? 'munder' : 'mover', {}, base, script] }
      }
      case 'boxed': return { kind: 'ord', node: ['mrow', { class: 'boxed' }, this.argument(alphabet)] }
      case 'begin': return { kind: 'ord', node: this.environment(alphabet) }
      case 'not': {
        this.skipSpaces()
        if (this.current === undefined) throw new Unsupported('Something is missing.')
        const { kind, symbol } = this.atom(alphabet)
        if (symbol === undefined) throw new Unsupported('That can’t be crossed out.')
        return this.symbol(own(NEGATED, symbol) ?? `${symbol}\u0338`, kind)
      }
      case 'bmod': return { kind: 'bin', symbol: 'mod', node: ['mo', { lspace: mu(4), rspace: mu(4) }, 'mod'] }
      case 'pmod': return { kind: 'ord', node: ['mrow', {}, ['mspace', { width: mu(8) }], fence('(', 'prefix'), ['mi', {}, 'mod'], ['mspace', { width: mu(6) }], this.argument(alphabet), fence(')', 'postfix')] }
      default: throw new Unsupported(`\\${name} isn’t known here.`)
    }
  }

  delimiter() {
    this.skipSpaces()
    if (this.current === '\\') {
      const symbol = own(FENCES, this.readCommand())
      if (!symbol) throw new Unsupported('That is no bracket.')
      return symbol
    }
    const character = this.characters[this.at++]
    if (character !== undefined && '()[]|/'.includes(character)) return character
    if (character === '.') return ''
    if (character === '<') return '⟨'
    if (character === '>') return '⟩'
    throw new Unsupported('That is no bracket.')
  }

  rawText() {
    this.expect('{')
    let text = '', depth = 0
    while (this.at < this.characters.length) {
      const character = this.characters[this.at++]
      if (character === '}' && depth-- === 0) return text.replace(/^ | $/g, '\u00a0')
      if (character === '{') depth++
      else if (character === '\\') {
        const next = this.characters[this.at++]
        if (next === undefined || isLetter(next)) throw new Unsupported('Text can’t hold commands.')
        text += next === '\\' ? ' ' : next
      } else if (character === '$') throw new Unsupported('A formula inside text isn’t known here.')
      else if (character !== '}') text += character === '~' ? '\u00a0' : /\s/.test(character) ? ' ' : character
    }
    throw new Unsupported('A brace is missing.')
  }

  environment(alphabet) {
    const name = this.rawText(), table = own(TABLES, name)
    if (!table) throw new Unsupported(`${name} isn’t known here.`)
    let columns = table.columns ?? 'c'
    if (name === 'array') columns = this.rawText().replace(/[^lcr]/g, '') || 'c'
    if (name.startsWith('alignat')) this.rawText()
    const rows = []
    let cells = []
    for (;;) {
      cells.push(this.list(alphabet))
      this.skipSpaces()
      if (this.current === '&') { this.at++; continue }
      const command = this.readCommand()
      if (command === '\\' || command === 'cr') {
        rows.push(cells)
        cells = []
        this.skipSpaces()
        if (this.current === '[') {
          while (this.current !== undefined && this.current !== ']') this.at++
          this.expect(']')
        }
        continue
      }
      if (command !== 'end' || this.rawText() !== name) throw new Unsupported('\\end is missing.')
      if (cells.length > 1 || cells[0].length > 0) rows.push(cells)
      break
    }
    if (rows.length === 0) throw new Unsupported('It is empty.')
    const body = ['mtable', { class: [table.paired ? 'paired' : '', table.small ? 'small' : ''].join(' ').trim(), ...table.display ? { displaystyle: 'true' } : {} },
      ...rows.map(cells => ['mtr', {}, ...cells.map((cell, index) => ['mtd', { class: `at-${columns[index % columns.length]}` }, ...cell])])]
    if (!table.left && !table.right) return body
    return ['mrow', {}, ...table.left ? [fence(table.left, 'prefix')] : [], body, ...table.right ? [fence(table.right, 'postfix')] : []]
  }
}

/** Puts scripts on, and gives each sign the spacing it has from what stands beside it: a minus after a bracket is a sign, not a subtraction. */
function arrange(atoms) {
  const nodes = []
  let before = null, bars = 0
  atoms.forEach((atom, index) => {
    if (atom.kind === 'space') return void nodes.push(atom.node)
    let { kind, node } = atom
    const after = atoms.slice(index + 1).find(other => other.kind !== 'space')
    const starts = before === null || ['bin', 'rel', 'open', 'punct', 'op', 'fn'].includes(before)
    if (node[0] === 'mo') {
      const attributes = { ...node[1] }
      if (kind === 'bar') {
        // Bars typed as themselves: the first opens, the next closes.
        kind = bars++ % 2 === 0 ? 'open' : 'close'
        if (!after && atoms.length === 1) kind = 'ord'
      }
      if (kind === 'bin' && !('lspace' in attributes)) {
        const alone = !after && before === null
        const sign = starts || !after || ['rel', 'punct', 'close'].includes(after.kind)
        if (alone || sign) Object.assign(attributes, { form: 'prefix', lspace: '0', rspace: '0' })
        else attributes.form = 'infix'
        if (sign) kind = 'ord'
      } else if (kind === 'rel') {
        if (atoms.length === 1 || !after) Object.assign(attributes, { form: 'infix', ...atoms.length === 1 ? { lspace: '0', rspace: '0' } : {} })
        else attributes.form ??= 'infix'
      } else if (kind === 'open' || kind === 'close') {
        attributes.form = kind === 'open' ? 'prefix' : 'postfix'
        Object.assign(attributes, { lspace: '0', rspace: '0' })
      }
      node = ['mo', attributes, ...node.slice(2)]
    }
    // A function stands a little away from a letter or number, but not from its bracket.
    if (kind === 'fn' && before !== null && !['bin', 'rel', 'open', 'punct', 'op', 'fn'].includes(before)) nodes.push(['mspace', { width: mu(3) }])
    nodes.push(scripted(node, atom))
    if (kind === 'fn' && after && ['ord', 'fn', 'op', 'bar'].includes(after.kind) && !isFenced(after.node)) nodes.push(['mspace', { width: mu(3) }])
    before = kind
  })
  return nodes
}

const isFenced = node => node[0] === 'mrow' && node[2]?.[0] === 'mo' && node[2][1].fence === 'true'

function scripted(node, { sub, sup, limits }) {
  if (!sub && !sup) return node
  if (limits === 'always' || limits === 'auto') {
    // "auto" puts them beside the sign in a line of text, and above and below in a formula on its own line.
    const base = limits === 'always' && node[0] === 'mo' ? ['mo', { ...node[1], movablelimits: 'false' }, ...node.slice(2)] : node
    return sub && sup ? ['munderover', {}, base, sub, sup] : sub ? ['munder', {}, base, sub] : ['mover', {}, base, sup]
  }
  return sub && sup ? ['msubsup', {}, node, sub, sup] : sub ? ['msub', {}, node, sub] : ['msup', {}, node, sup]
}

/** The tree for a formula, or a thrown Unsupported. */
export function parse(source, display = false) {
  if (typeof source !== 'string' || source.length > LONGEST) throw new Unsupported('It is too long.')
  const parser = new Parser(source)
  const nodes = parser.list(null)
  if (parser.at < parser.characters.length || nodes.length === 0) throw new Unsupported('It has something left over.')
  return ['math', { display: display ? 'block' : 'inline', alttext: source }, ['mrow', {}, ...nodes]]
}

/** The tree as elements. Text goes in as text. */
export function build(tree, page = document) {
  if (typeof tree === 'string') return page.createTextNode(tree)
  const [name, attributes, ...children] = tree
  const element = page.createElementNS('http://www.w3.org/1998/Math/MathML', name)
  for (const [key, value] of Object.entries(attributes)) if (value !== '') element.setAttribute(key, value)
  element.append(...children.map(child => build(child, page)))
  return element
}
