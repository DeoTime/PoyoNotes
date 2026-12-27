// The periodic table, for the app to show and for `chem.ts` to weigh formulas with.
// Weights are the abridged standard atomic weights. An element without one has the mass number of its longest-lived known isotope.

export type Kind = 'alkali' | 'alkaline' | 'transition' | 'post' | 'metalloid' | 'nonmetal' | 'halogen' | 'noble' | 'lanthanide' | 'actinide' | 'unknown'

export type Element = {
  number: number
  symbol: string
  name: string
  weight: number
  /** Whether `weight` is only a mass number. */
  isMassNumber: boolean
  kind: Kind
  period: number
  /** Null for the two rows that stand under the table. */
  group: number | null
  /** On Pauling's scale. Null where there is no value that is generally agreed on. */
  electronegativity: number | null
  /** As [Ar] 3d6 4s2. */
  configuration: string
}

/** Symbol, name, weight, or mass number in brackets, and electronegativity. */
const ROWS = `H Hydrogen 1.008 2.20|He Helium 4.0026|Li Lithium 6.94 0.98|Be Beryllium 9.0122 1.57|B Boron 10.81 2.04|C Carbon 12.011 2.55
N Nitrogen 14.007 3.04|O Oxygen 15.999 3.44|F Fluorine 18.998 3.98|Ne Neon 20.180|Na Sodium 22.990 0.93|Mg Magnesium 24.305 1.31
Al Aluminium 26.982 1.61|Si Silicon 28.085 1.90|P Phosphorus 30.974 2.19|S Sulfur 32.06 2.58|Cl Chlorine 35.45 3.16|Ar Argon 39.95
K Potassium 39.098 0.82|Ca Calcium 40.078 1.00|Sc Scandium 44.956 1.36|Ti Titanium 47.867 1.54|V Vanadium 50.942 1.63|Cr Chromium 51.996 1.66
Mn Manganese 54.938 1.55|Fe Iron 55.845 1.83|Co Cobalt 58.933 1.88|Ni Nickel 58.693 1.91|Cu Copper 63.546 1.90|Zn Zinc 65.38 1.65
Ga Gallium 69.723 1.81|Ge Germanium 72.630 2.01|As Arsenic 74.922 2.18|Se Selenium 78.971 2.55|Br Bromine 79.904 2.96|Kr Krypton 83.798 3.00
Rb Rubidium 85.468 0.82|Sr Strontium 87.62 0.95|Y Yttrium 88.906 1.22|Zr Zirconium 91.224 1.33|Nb Niobium 92.906 1.6|Mo Molybdenum 95.95 2.16
Tc Technetium [97] 1.9|Ru Ruthenium 101.07 2.2|Rh Rhodium 102.91 2.28|Pd Palladium 106.42 2.20|Ag Silver 107.87 1.93|Cd Cadmium 112.41 1.69
In Indium 114.82 1.78|Sn Tin 118.71 1.96|Sb Antimony 121.76 2.05|Te Tellurium 127.60 2.1|I Iodine 126.90 2.66|Xe Xenon 131.29 2.6
Cs Caesium 132.91 0.79|Ba Barium 137.33 0.89|La Lanthanum 138.91 1.10|Ce Cerium 140.12 1.12|Pr Praseodymium 140.91 1.13|Nd Neodymium 144.24 1.14
Pm Promethium [145]|Sm Samarium 150.36 1.17|Eu Europium 151.96|Gd Gadolinium 157.25 1.20|Tb Terbium 158.93|Dy Dysprosium 162.50 1.22
Ho Holmium 164.93 1.23|Er Erbium 167.26 1.24|Tm Thulium 168.93 1.25|Yb Ytterbium 173.05|Lu Lutetium 174.97 1.27|Hf Hafnium 178.49 1.3
Ta Tantalum 180.95 1.5|W Tungsten 183.84 2.36|Re Rhenium 186.21 1.9|Os Osmium 190.23 2.2|Ir Iridium 192.22 2.20|Pt Platinum 195.08 2.28
Au Gold 196.97 2.54|Hg Mercury 200.59 2.00|Tl Thallium 204.38 1.62|Pb Lead 207.2 2.33|Bi Bismuth 208.98 2.02|Po Polonium [209] 2.0
At Astatine [210] 2.2|Rn Radon [222]|Fr Francium [223]|Ra Radium [226] 0.9|Ac Actinium [227] 1.1|Th Thorium 232.04 1.3
Pa Protactinium 231.04 1.5|U Uranium 238.03 1.38|Np Neptunium [237]|Pu Plutonium [244]|Am Americium [243]|Cm Curium [247]
Bk Berkelium [247]|Cf Californium [251]|Es Einsteinium [252]|Fm Fermium [257]|Md Mendelevium [258]|No Nobelium [259]
Lr Lawrencium [262]|Rf Rutherfordium [267]|Db Dubnium [268]|Sg Seaborgium [269]|Bh Bohrium [270]|Hs Hassium [269]
Mt Meitnerium [277]|Ds Darmstadtium [281]|Rg Roentgenium [282]|Cn Copernicium [285]|Nh Nihonium [286]|Fl Flerovium [290]
Mc Moscovium [290]|Lv Livermorium [293]|Ts Tennessine [294]|Og Oganesson [294]`

const NOBLE = [2, 10, 18, 36, 54, 86, 118]

function kindOf(n: number): Kind {
  if (n >= 57 && n <= 71) return 'lanthanide'
  if (n >= 89 && n <= 103) return 'actinide'
  // Too little of them has ever been made to say.
  if (n >= 109) return 'unknown'
  if ([1, 6, 7, 8, 15, 16, 34].includes(n)) return 'nonmetal'
  if ([5, 14, 32, 33, 51, 52].includes(n)) return 'metalloid'
  if ([9, 17, 35, 53, 85].includes(n)) return 'halogen'
  if (NOBLE.includes(n)) return 'noble'
  if ([3, 11, 19, 37, 55, 87].includes(n)) return 'alkali'
  if ([4, 12, 20, 38, 56, 88].includes(n)) return 'alkaline'
  if ([13, 31, 49, 50, 81, 82, 83, 84].includes(n)) return 'post'
  return 'transition'
}

function place(n: number): { period: number; group: number | null } {
  const period = NOBLE.findIndex(last => n <= last) + 1, before = period > 1 ? NOBLE[period - 2] : 0, after = NOBLE[period - 1] - n
  if ((n >= 57 && n <= 71) || (n >= 89 && n <= 103)) return { period, group: null }
  // The first two columns count from the left, all others from the noble gas at the right.
  return { period, group: n - before <= 2 && n !== 2 ? n - before : 18 - after }
}

/** Those whose electrons don't fill up in the usual order. */
const ODD = new Map(Object.entries({
  Cr: '3d5 4s1', Cu: '3d10 4s1', Nb: '4d4 5s1', Mo: '4d5 5s1', Ru: '4d7 5s1', Rh: '4d8 5s1', Pd: '4d10', Ag: '4d10 5s1', La: '5d1 6s2', Ce: '4f1 5d1 6s2',
  Gd: '4f7 5d1 6s2', Pt: '4f14 5d9 6s1', Au: '4f14 5d10 6s1', Ac: '6d1 7s2', Th: '6d2 7s2', Pa: '5f2 6d1 7s2', U: '5f3 6d1 7s2', Np: '5f4 6d1 7s2',
  Cm: '5f7 6d1 7s2', Lr: '5f14 7s2 7p1',
}))
/** The shells after each noble gas, in the order they fill. */
const FILL: [string, number][][] = [
  [['1s', 2]], [['2s', 2], ['2p', 6]], [['3s', 2], ['3p', 6]], [['4s', 2], ['3d', 10], ['4p', 6]], [['5s', 2], ['4d', 10], ['5p', 6]],
  [['6s', 2], ['4f', 14], ['5d', 10], ['6p', 6]], [['7s', 2], ['5f', 14], ['6d', 10], ['7p', 6]],
]

function configurationOf(n: number, symbol: string, symbols: string[]): string {
  const period = NOBLE.findIndex(last => n <= last) + 1, core = period > 1 ? NOBLE[period - 2] : 0
  let left = n - core
  const shells = FILL[period - 1].flatMap(([shell, most]): string[] => {
    const held = Math.min(left, most)
    left -= held
    return held ? [`${shell}${held}`] : []
  })
  // Written by shell, 3d before 4s, though 4s fills first.
  const own = ODD.get(symbol) ?? shells.sort((a, b) => Number(a[0]) - Number(b[0]) || 'spdf'.indexOf(a[1]) - 'spdf'.indexOf(b[1])).join(' ')
  return core ? `[${symbols[core - 1]}] ${own}` : own
}

export const ELEMENTS: Element[] = (() => {
  const rows = ROWS.split(/[|\n]/).map(row => row.split(' ')), symbols = rows.map(row => row[0])
  return rows.map(([symbol, name, weight, electronegativity], index) => ({
    number: index + 1, symbol, name, weight: Number(weight.replace(/[[\]]/g, '')), isMassNumber: weight.startsWith('['), kind: kindOf(index + 1), ...place(index + 1),
    electronegativity: electronegativity ? Number(electronegativity) : null, configuration: configurationOf(index + 1, symbol, symbols),
  }))
})()

export const BY_SYMBOL = new Map(ELEMENTS.map(element => [element.symbol, element]))
