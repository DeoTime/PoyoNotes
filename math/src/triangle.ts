// Finds what is missing from a triangle, and adds vectors up. Sides are named after the corners they stand opposite, as usual: a from A.
import { attempt } from './check.ts'
import { typed } from './graph.ts'
import { Unreadable, ending, parseValue, variables } from './latex.ts'
import { TooBig } from './poly.ts'

export type Triangle = { a: number; b: number; c: number; A: number; B: number; C: number; area: number; perimeter: number }
export type Triangles = {
  status: 'solved' | 'more' | 'impossible' | 'unread'
  reason: string
  /** The part that can't be read. */
  field: string | null
  /** Two when two sides and an angle that isn't between them fit two triangles. */
  triangles: Triangle[]
  /** How the first was worked out, a line of LaTeX for each part found. */
  steps: string[]
}

export type Vector = { x: number; y: number; size: number; /** From the x axis, anticlockwise. Null when it has no length. */ angle: number | null; /** Which of those given it is, counted from 0. */ at?: number }
export type Vectors = {
  status: 'solved' | 'more' | 'unread'
  reason: string
  /** Which vector can't be read, counted from 0. */
  at: number | null
  vectors: Vector[]
  sum: Vector | null
  /** Only for two of them. */
  dot: number | null
  between: number | null
  steps: string[]
}

const SIDES = ['a', 'b', 'c'] as const, ANGLES = ['A', 'B', 'C'] as const
const HALF = Math.PI
const MOST = 6

/** What a typed number comes to: 2.5, 5/2, sqrt(3) or pi/6. */
function read(source: unknown): number | undefined {
  const text = String(source ?? '').trim()
  if (!text) return undefined
  const node = parseValue(ending(typed(text.replace(/−/g, '-').replace(/^(-?\d*),(\d+)$/, '$1.$2').replace(/°\s*$/, ''))))
  if (variables(node).size) throw new Unreadable('Write a number, such as 2.5 or sqrt(3).')
  const found = attempt(node, new Map())
  if (typeof found === 'string') throw new Unreadable('It has no value.')
  const value = Number(found.v >> 128n) / 2 ** 128
  if (!Number.isFinite(value) || Math.abs(value) > 1e9) throw new Unreadable('It is too large.')
  return value
}

/** What an angle is multiplied by to be in radians. One written with a degree sign is in degrees whatever was chosen. */
const turning = (source: unknown, radians: boolean) => (radians && !/°\s*$/.test(String(source ?? '')) ? 1 : HALF / 180)

const near = (a: number, b: number) => Math.abs(a - b) <= 1e-9 * Math.max(1, Math.abs(a), Math.abs(b))
/** The last few figures are only rounding: 5, not 4.999999999999999. */
const tidy = (n: number) => Number(n.toPrecision(12)) + 0

/** "= 5" or "\approx 5.39". */
function equals(n: number, unit = ''): string {
  const places = Math.abs(n) >= 100 ? 1 : Math.abs(n) >= 1 ? 2 : 3, short = n && Math.abs(n) < 0.001 ? Number(n.toPrecision(2)) : Number(n.toFixed(places))
  return `${near(short, n) ? '=' : '\\approx '}${written(short)}${unit}`
}
function written(n: number): string {
  const [front, power] = String(n + 0).split('e')
  return power === undefined ? front : `${front}\\cdot 10^{${Number(power)}}`
}

// ---------------------------------------------------------------- Triangles

type Parts = { side: (number | undefined)[]; angle: (number | undefined)[] }

/** `given` holds a, b, c, A, B and C as they were typed, empty where they aren't known. */
export function solveTriangle(given: Record<string, unknown>, radians = false): Triangles {
  const reply = (status: Triangles['status'], reason: string, field: string | null = null): Triangles => ({ status, reason, field, triangles: [], steps: [] })
  const known: Parts = { side: [], angle: [] }, turn = radians ? 1 : HALF / 180
  for (const name of [...SIDES, ...ANGLES]) {
    let value: number | undefined
    try { value = read(given?.[name]) } catch (error) {
      if (error instanceof Unreadable || error instanceof TooBig) return reply('unread', error.message || 'It can’t be read.', name)
      throw error
    }
    if (value !== undefined && value <= 0) return reply('impossible', 'Every side and angle has to be more than zero.', name)
    const isSide = (SIDES as readonly string[]).includes(name), own = turning(given?.[name], radians)
    if (!isSide && value !== undefined && value * own >= HALF - 1e-12) return reply('impossible', `An angle has to be less than ${radians ? 'π' : '180°'}.`, name)
    if (isSide) known.side.push(value)
    else known.angle.push(value === undefined ? undefined : value * own)
  }
  const sides = known.side.filter(value => value !== undefined).length, angles = known.angle.filter(value => value !== undefined).length
  if (angles === 3 && !sides && Math.abs(total(known.angle) - HALF) > 0.01) return reply('impossible', `The angles have to add up to ${radians ? 'π' : '180°'}.`)
  if (sides + angles < 3) return reply('more', 'Fill in three parts, with at least one side.')
  if (!sides) return reply('more', 'The angles give its shape but not its size. Fill in a side too.')

  const steps: string[] = [], show = (angle: number) => equals(radians ? angle : angle / turn, radians ? '' : '^{\\circ}')
  const { found, reason } = work(known, steps, show)
  // Anything given beyond three parts has to agree with the rest, as closely as numbers that were rounded can.
  const fitting = found.filter(({ side, angle }) => side.every((value, i) => known.side[i] === undefined || Math.abs(value - known.side[i]!) <= 0.006 * known.side[i]!)
    && angle.every((value, i) => known.angle[i] === undefined || Math.abs(value - known.angle[i]!) <= 0.01))
  if (!fitting.length) return reply('impossible', reason || 'These parts don’t belong to one triangle.')
  return {
    status: 'solved', reason: '', field: null, steps: fitting[0] === found[0] ? steps : [],
    triangles: fitting.map(({ side: [a, b, c], angle }) => {
      const [A, B, C] = angle.map(value => tidy(value / turn)), area = a * b * Math.sin(angle[2]) / 2
      return { a: tidy(a), b: tidy(b), c: tidy(c), A, B, C, area: tidy(area), perimeter: tidy(a + b + c) }
    }),
  }
}

const total = (values: (number | undefined)[]) => values.reduce<number>((sum, value) => sum + (value ?? 0), 0)

type Whole = { side: number[]; angle: number[] }

function work({ side, angle }: Parts, steps: string[], show: (angle: number) => string): { found: Whole[]; reason: string } {
  const none = (reason: string) => ({ found: [], reason }), others = (i: number) => [0, 1, 2].filter(j => j !== i)
  const cosines = (sides: number[], i: number) => {
    const [j, k] = others(i), cos = (sides[j] ** 2 + sides[k] ** 2 - sides[i] ** 2) / (2 * sides[j] * sides[k])
    return Math.acos(Math.min(1, Math.max(-1, cos)))
  }
  const cosineLine = (i: number, value: number) => {
    const [j, k] = others(i)
    steps.push(`\\cos ${ANGLES[i]}=\\frac{${SIDES[j]}^{2}+${SIDES[k]}^{2}-${SIDES[i]}^{2}}{2${SIDES[j]}${SIDES[k]}},\\; ${ANGLES[i]}${show(value)}`)
  }
  const lastLine = (i: number, value: number) => {
    const [j, k] = others(i)
    steps.push(`${ANGLES[i]}=${show(HALF)[0] === '=' ? show(HALF).slice(1) : '\\pi'}-${ANGLES[j]}-${ANGLES[k]}${show(value)}`)
  }
  const sineLine = (i: number, from: number, value: number) =>
    steps.push(`${SIDES[i]}=\\frac{${SIDES[from]}\\sin ${ANGLES[i]}}{\\sin ${ANGLES[from]}}${equals(value)}`)

  const has = side.map(value => value !== undefined)
  if (has.every(Boolean)) {
    const sides = side as number[], longest = sides.indexOf(Math.max(...sides))
    if (total(sides) - 2 * sides[longest] <= 1e-9 * sides[longest]) return none('The longest side has to be shorter than the other two together.')
    const angles = sides.map((_, i) => cosines(sides, i)), [j, k] = others(longest)
    cosineLine(longest, angles[longest])
    cosineLine(j, angles[j])
    lastLine(k, angles[k])
    return { found: [{ side: sides, angle: angles }], reason: '' }
  }

  if (has.filter(Boolean).length === 2) {
    const missing = has.indexOf(false), [j, k] = others(missing)
    if (angle[missing] !== undefined) {
      const sides = side.slice() as number[], between = angle[missing]!
      sides[missing] = Math.sqrt(Math.max(0, sides[j] ** 2 + sides[k] ** 2 - 2 * sides[j] * sides[k] * Math.cos(between)))
      const angles = sides.map((_, i) => (i === missing ? between : cosines(sides, i)))
      steps.push(near(between, HALF / 2) ? `${SIDES[missing]}=\\sqrt{${SIDES[j]}^{2}+${SIDES[k]}^{2}}${equals(sides[missing])}`
        : `${SIDES[missing]}=\\sqrt{${SIDES[j]}^{2}+${SIDES[k]}^{2}-2${SIDES[j]}${SIDES[k]}\\cos ${ANGLES[missing]}}${equals(sides[missing])}`)
      cosineLine(j, angles[j])
      lastLine(k, angles[k])
      return { found: [{ side: sides, angle: angles }], reason: '' }
    }
    // Two sides and an angle that isn't between them, which may leave the third side two places to be.
    const at = angle[j] !== undefined ? j : k, other = at === j ? k : j
    const sine = side[other]! * Math.sin(angle[at]!) / side[at]!
    if (sine > 1 + 1e-9) return none(`Side ${SIDES[at]} is too short to reach.`)
    const first = sine > 1 - 1e-9 ? HALF / 2 : Math.asin(sine), found: Whole[] = []
    for (const second of near(first, HALF / 2) ? [first] : [first, HALF - first]) {
      const third = HALF - angle[at]! - second
      if (third <= 1e-9) continue
      const angles: number[] = [], sides = side.slice() as number[]
      angles[at] = angle[at]!
      angles[other] = second
      angles[missing] = third
      sides[missing] = side[at]! * Math.sin(third) / Math.sin(angle[at]!)
      if (!found.length) {
        steps.push(`\\sin ${ANGLES[other]}=\\frac{${SIDES[other]}\\sin ${ANGLES[at]}}{${SIDES[at]}},\\; ${ANGLES[other]}${show(second)}`)
        lastLine(missing, third)
        sineLine(missing, at, sides[missing])
      }
      found.push({ side: sides, angle: angles })
    }
    return { found, reason: found.length ? '' : `Side ${SIDES[at]} is too short for so wide an angle.` }
  }

  // One side, so at least two of the angles.
  const angles = angle.slice() as number[], missing = angle.indexOf(undefined)
  if (missing >= 0) {
    angles[missing] = HALF - total(angle)
    if (angles[missing] <= 1e-9) return none('Two of the angles are already too wide for a triangle.')
    lastLine(missing, angles[missing])
  } else if (Math.abs(total(angles) - HALF) > 0.01) return none('The angles don’t add up to half a turn.')
  const from = has.indexOf(true), sides = angles.map(value => side[from]! * Math.sin(value) / Math.sin(angles[from]))
  for (const i of others(from)) sineLine(i, from, sides[i])
  return { found: [{ side: sides, angle: angles }], reason: '' }
}

// ---------------------------------------------------------------- Vectors

/** Each is typed as its two parts, or as its length and its angle. */
export type Given = { isPolar?: unknown; first?: unknown; second?: unknown }

export function addVectors(given: Given[], radians = false): Vectors {
  const reply = (status: Vectors['status'], reason: string, at: number | null = null): Vectors =>
    ({ status, reason, at, vectors: [], sum: null, dot: null, between: null, steps: [] })
  if (given.length > MOST) return reply('unread', 'There are too many vectors.')
  const turn = radians ? 1 : HALF / 180, own: Vector[] = [], names: string[] = []
  const vector = (x: number, y: number): Vector => {
    const size = Math.hypot(x, y), least = 1e-12 * Math.max(1, size)
    ;[x, y] = [Math.abs(x) < least ? 0 : tidy(x), Math.abs(y) < least ? 0 : tidy(y)]
    const angle = Math.atan2(y, x)
    return { x, y, size: tidy(size), angle: size < 1e-12 ? null : tidy((angle < 0 ? angle + 2 * HALF : angle) / turn) }
  }
  for (const [index, one] of given.entries()) {
    try {
      const first = read(one?.first), second = read(one?.second)
      if (first === undefined && second === undefined) continue
      if (first === undefined || second === undefined) return reply('more', one?.isPolar ? 'Fill in its length and its angle.' : 'Fill in both of its parts.', index)
      if (one?.isPolar && first < 0) return reply('unread', 'A length can’t be less than zero.', index)
      const angle = second * turning(one?.second, radians)
      own.push({ ...(one?.isPolar ? vector(first * Math.cos(angle), first * Math.sin(angle)) : vector(first, second)), at: index })
      names.push(`\\vec{${'abcdef'[index]}}`)
    } catch (error) {
      if (error instanceof Unreadable || error instanceof TooBig) return reply('unread', error.message || 'It can’t be read.', index)
      throw error
    }
  }
  if (!own.length) return reply('more', 'Fill in a vector.')

  const sum = vector(own.reduce((all, { x }) => all + x, 0), own.reduce((all, { y }) => all + y, 0))
  const show = (angle: number) => equals(angle, radians ? '' : '^{\\circ}'), pair = ({ x, y }: Vector) => `(${short(x)},\\,${short(y)})`
  const isRough = [sum.x, sum.y].some(n => !near(Number(short(n)), n))
  const steps = [`\\vec{R}=${names.join('+')}${isRough ? '\\approx ' : '='}${pair(sum)}`, `|\\vec{R}|=\\sqrt{R_{x}^{2}+R_{y}^{2}}${equals(sum.size)}`]
  if (sum.angle !== null) steps.push(`\\theta ${show(sum.angle)}`)
  let dot: number | null = null, between: number | null = null
  if (own.length === 2) {
    const [a, b] = own
    dot = tidy(a.x * b.x + a.y * b.y)
    steps.push(`${names[0]}\\cdot ${names[1]}${equals(dot)}`)
    if (a.angle !== null && b.angle !== null) {
      between = tidy(Math.abs(Math.atan2(a.x * b.y - a.y * b.x, dot)) / turn)
      steps.push(`\\cos\\varphi=\\frac{${names[0]}\\cdot ${names[1]}}{|${names[0]}||${names[1]}|},\\; \\varphi ${show(between)}`)
    }
  }
  return { status: 'solved', reason: '', at: null, vectors: own, sum, dot, between, steps }
}

const short = (n: number) => (n && Math.abs(n) < 0.01 ? String(Number(n.toPrecision(2))) : String(Number(n.toFixed(2)) + 0))
