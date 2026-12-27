import assert from 'node:assert/strict'
import { test } from 'node:test'
import { chemistry } from '../src/chem.ts'
import { ELEMENTS } from '../src/elements.ts'

/** Whole numbers from 0 up to but not including `n`, the same ones every time. */
function random(seed: number): (n: number) => number {
  return n => {
    seed = (seed + 0x6d2b79f5) | 0
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return Math.floor(((t ^ (t >>> 14)) >>> 0) / 4294967296 * n)
  }
}

const needed = (source: string) => chemistry(source).substances.map(substance => substance.needed).join(' ')

test('the table is whole', () => {
  assert.equal(ELEMENTS.length, 118)
  assert.equal(new Set(ELEMENTS.map(e => e.symbol)).size, 118)
  const at = (symbol: string) => ELEMENTS.find(e => e.symbol === symbol)!
  const places: [string, number, number, number | null][] = [
    ['H', 1, 1, 1], ['He', 2, 1, 18], ['Li', 3, 2, 1], ['Be', 4, 2, 2], ['B', 5, 2, 13], ['Ne', 10, 2, 18], ['Sc', 21, 4, 3], ['Fe', 26, 4, 8], ['Zn', 30, 4, 12], ['Br', 35, 4, 17],
    ['Ag', 47, 5, 11], ['La', 57, 6, null], ['Lu', 71, 6, null], ['Hf', 72, 6, 4], ['Au', 79, 6, 11], ['U', 92, 7, null], ['Rf', 104, 7, 4], ['Og', 118, 7, 18],
  ]
  for (const [symbol, number, period, group] of places) assert.deepEqual([at(symbol).number, at(symbol).period, at(symbol).group], [number, period, group], symbol)
  // No two stand in one place.
  const taken = ELEMENTS.filter(e => e.group).map(e => `${e.period} ${e.group}`)
  assert.equal(new Set(taken).size, taken.length)
  for (const e of ELEMENTS) assert.ok(e.weight > 0 && (e.electronegativity === null || (e.electronegativity > 0.6 && e.electronegativity < 4)), e.symbol)
  // The mass grows with the number, but for the few pairs that are known not to.
  const falls = ELEMENTS.slice(1, 92).filter((e, i) => e.weight < ELEMENTS[i].weight).map(e => e.symbol)
  assert.deepEqual(falls, ['K', 'Ni', 'I', 'Pa'])
})

test('electrons add up', () => {
  const rows: [string, string][] = [['H', '1s1'], ['O', '[He] 2s2 2p4'], ['Fe', '[Ar] 3d6 4s2'], ['Cr', '[Ar] 3d5 4s1'], ['Br', '[Ar] 3d10 4s2 4p5'], ['Pb', '[Xe] 4f14 5d10 6s2 6p2'], ['Eu', '[Xe] 4f7 6s2']]
  for (const [symbol, wanted] of rows) assert.equal(ELEMENTS.find(e => e.symbol === symbol)!.configuration, wanted)
  for (const e of ELEMENTS) {
    const core = /^\[(\w+)\]/.exec(e.configuration), inner = core ? ELEMENTS.find(other => other.symbol === core[1])!.number : 0
    const outer = [...e.configuration.matchAll(/\d[spdf](\d+)/g)].reduce((sum, [, n]) => sum + Number(n), 0)
    assert.equal(inner + outer, e.number, e.symbol)
  }
})

test('reactions are balanced', () => {
  const rows: [string, string][] = [
    ['H2 + O2 -> H2O', '2 1 2'],
    ['Fe + O2 → Fe2O3', '4 3 2'],
    ['C3H8 + O2 = CO2 + H2O', '1 5 3 4'],
    ['\\mathrm{Al}+\\mathrm{O_{2}}\\rightarrow\\mathrm{Al_{2}O_{3}}', '4 3 2'],
    ['KMnO4 + HCl -> KCl + MnCl2 + H2O + Cl2', '2 16 2 2 8 5'],
    ['K4[Fe(CN)6] + H2SO4 + H2O -> K2SO4 + FeSO4 + (NH4)2SO4 + CO', '1 6 6 2 1 3 6'],
    ['Ca(OH)2 + H3PO4 -> Ca3(PO4)2 + H2O', '3 2 1 6'],
    ['CuSO4·5H2O -> CuSO4 + H2O', '1 1 5'],
    ['Cu^{2+} + Al -> Cu + Al^{3+}', '3 2 3 2'],
    ['MnO4^- + Fe^2+ + H^+ -> Mn^2+ + Fe^3+ + H2O', '1 5 8 1 5 4'],
    ['MnO_4^{-}+8H^{+}+e^{-}\\rightarrow Mn^{2+}+H_2O', '1 8 5 1 4'],
    ['Cr2O7^2- + H+ + e- -> Cr^3+ + H2O', '1 14 6 2 7'],
    ['Na+ + Cl- -> NaCl', '1 1 1'],
    ['N2(g) + H2(g) ⇌ NH3(g)', '1 3 2'],
    ['CaCO3 \\xrightarrow{\\Delta} CaO + CO2', '1 1 1'],
    ['CaCO3 \\overset{heat}{\\rightarrow} CaO + CO2', '1 1 1'],
    ['P4O10+H2O->H3PO4', '1 6 4'],
    ['H₂ + O₂ → H₂O', '2 1 2'],
    ['SO₄²⁻ + Ba²⁺ → BaSO₄', '1 1 1'],
    ['CO + NO -> CO2 + N2', '2 2 2 1'],
    ['Co + HCl -> CoCl2 + H2', '1 2 1 1'],
  ]
  for (const [source, wanted] of rows) {
    const got = chemistry(source)
    assert.equal(needed(source), wanted, `${source}: ${JSON.stringify(got)}`)
    // What it gives back is read the same way, and balances.
    const again = chemistry(got.balanced!)
    assert.deepEqual([again.status, again.reason, again.latex], ['balanced', '', got.balanced], source)
    assert.equal(chemistry(got.latex).latex, got.latex, source)
  }
})

test('what is balanced is said to be', () => {
  for (const source of ['2H2 + O2 -> 2H2O', '2H_2+O_2\\rightarrow2H_2O', 'C + O2 -> CO2', '2 Na + Cl2 -> 2 NaCl', 'H+ + OH- -> H2O', '2H^{+}(aq)+2e^{-}\\rightarrow H_2(g)']) {
    assert.deepEqual([chemistry(source).status, chemistry(source).reason], ['balanced', ''], source)
  }
  for (const source of ['4H2 + 2O2 -> 4H2O', 'H2 + 1/2O2 -> H2O', 'H2 + \\frac{1}{2}O2 -> H2O', 'H2 + 0.5 O2 -> H2O']) {
    const got = chemistry(source)
    assert.equal(got.status, 'balanced', source)
    assert.match(got.reason, /smallest/)
    assert.equal(got.balanced, '2\\mathrm{H_{2}}+\\mathrm{O_{2}}\\rightarrow 2\\mathrm{H_{2}O}')
  }
  // Two answers fit this, and it is one of them.
  assert.equal(chemistry('2KMnO4 + 5H2O2 + 3H2SO4 -> K2SO4 + 2MnSO4 + 8H2O + 5O2').status, 'balanced')
})

test('what isn’t shows where', () => {
  const water = chemistry('H2 + O2 -> H2O')
  assert.equal(water.status, 'unbalanced')
  assert.deepEqual(water.counts, [{ symbol: 'H', left: '2', right: '2', agrees: true }, { symbol: 'O', left: '2', right: '1', agrees: false }])
  // The atoms agree and the charge doesn't.
  const copper = chemistry('Cu^2+ + Al -> Cu + Al^3+')
  assert.deepEqual([copper.status, copper.counts.filter(row => !row.agrees)], ['unbalanced', [{ symbol: '', left: '2', right: '3', agrees: false }]])
})

test('what can’t be balanced says why', () => {
  assert.deepEqual([chemistry('H2 + O2 -> NaCl').status, chemistry('H2 + O2 -> H2O + N2').reason], ['impossible', 'N is only on one side of the arrow.'])
  assert.equal(chemistry('H2O -> H2O2').status, 'impossible')
  assert.equal(chemistry('Fe^2+ -> Fe^3+').status, 'impossible')
  assert.equal(chemistry('KMnO4 + H2O2 + H2SO4 -> K2SO4 + MnSO4 + H2O + O2').status, 'many')
  assert.equal(chemistry('KMnO4 + H2O2 + H2SO4 -> K2SO4 + MnSO4 + H2O + O2').balanced, null)
})

test('formulas are weighed', () => {
  const rows: [string, number][] = [
    ['H2O', 18.015], ['NaCl', 58.44], ['C6H12O6', 180.156], ['Ca(OH)2', 74.092], ['CuSO4*5H2O', 249.677], ['H_2SO_4', 98.072], ['\\mathrm{NH_{4}^{+}}', 18.039], ['[Fe(CN)6]^4-', 211.953], ['CO', 28.01], ['Co', 58.933],
  ]
  for (const [source, mass] of rows) {
    const got = chemistry(source)
    assert.equal(got.status, 'formula', `${source}: ${got.reason}`)
    assert.ok(Math.abs(got.substances[0].mass! - mass) < 0.002, `${source}: ${got.substances[0].mass}`)
    assert.ok(Math.abs(got.substances[0].atoms.reduce((sum, atom) => sum + atom.share, 0) - 100) < 0.05, source)
  }
  assert.deepEqual(chemistry('H2O').substances[0].atoms, [{ symbol: 'H', count: 2, share: 11.19 }, { symbol: 'O', count: 1, share: 88.81 }])
  assert.equal(chemistry('Tc2O7').substances[0].isAbout, true)
  assert.equal(chemistry('e^-').substances[0].mass, null)
})

test('what could be misread isn’t guessed at', () => {
  const rows: [string, RegExp][] = [
    ['Fe3+ + e- -> Fe2+', /\^/], ['SO42- + Ba^2+ -> BaSO4', /\^/], ['h2 + o2 -> h2o', /capital/], ['H2 + O2', /^$/], ['H2 + O2 ->', /empty/], ['', /nothing/], ['H2 + -> H2O', /missing|sign/],
    ['A -> B -> C', /arrow/], ['CH2=CH2 + H2 -> C2H6', /bonds/], ['CH3-CH3', /bonds/], ['Fe(III)Cl3', /Roman/], ['Xx + O2 -> XxO2', /element/], ['Ca(OH2 -> CaO', /bracket/], ['CaOH)2', /bracket/],
    ['^{14}_{6}C -> ^{14}_{7}N + e^-', /nuclei|charge/], ['\\int x', /chemistry/], ['Cl--> Cl2', /space/], ['0H2 -> H2', /nothing/], ['H2O <- H2', /left to right/], ['Na^+Cl^- -> NaCl', /missing/], ['C_nH_{2n} -> C', /number/],
    ['2H2+O2\\\\2H2O', /line/], ['H2+O2 -> 1/0H2O', /zero/], ['H0 -> H', /range/], ['H'.repeat(1200), /long/],
  ]
  for (const [source, why] of rows) {
    const got = chemistry(source)
    if (source !== 'H2 + O2') assert.equal(got.status, 'unread', `${source}: ${JSON.stringify(got)}`)
    assert.match(got.reason, why, source)
  }
})

test('nothing makes it throw', () => {
  const pick = random(5)
  const bits = ['H', 'O', 'Na', 'Cl', 'Fe', '2', '3', '(', ')', '[', ']', '_', '^', '{', '}', '+', '-', ' ', '->', '=', 'e', '*', '\\mathrm{', '\\rightarrow', '(aq)', '/', '.', '<->', 'x']
  for (let i = 0; i < 20000; i++) {
    const source = Array.from({ length: 1 + pick(14) }, () => bits[pick(bits.length)]).join(''), got = chemistry(source)
    if (got.status === 'unread') assert.ok(got.reason, source)
    else assert.equal(chemistry(got.latex).latex, got.latex, source)
  }
})

test('balancing holds for made-up reactions', () => {
  const pick = random(9)
  const symbols = ['H', 'C', 'O']
  let balanced = 0
  for (let i = 0; i < 3000; i++) {
    const make = () => symbols.filter(() => pick(5) < 2).map(symbol => symbol + (1 + pick(4))).join('') || 'O2'
    const side = () => Array.from({ length: 1 + pick(3) }, make).join(' + ')
    const got = chemistry(`${side()} -> ${side()}`)
    if (!got.balanced) continue
    const again = chemistry(got.balanced)
    assert.equal(again.status, 'balanced')
    assert.ok(again.counts.every(row => row.left === row.right))
    balanced++
  }
  assert.ok(balanced > 50, `only ${balanced}`)
})
