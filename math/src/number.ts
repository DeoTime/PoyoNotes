// Real numbers to about 75 decimal places, each with a bound on its error, so that two different values are never taken
// for the same one. A value is v / 2^256, give or take e / 2^256.
export type Real = { v: bigint; e: bigint }

/** There is clearly no real value: a square root of a negative number, say. */
export class Undefined extends Error {}
/** A value can't be settled: it is too large, too small, or too near the edge of where it is defined. */
export class Unsure extends Error {}

const P = 256n
export const ONE = 1n << P
// Beyond this, or this near zero, a real difference could be smaller than what is left out.
const LARGEST = 1n << (P + 112n)
const SMALLEST = 1n << (P - 128n)

const abs = (a: bigint) => (a < 0n ? -a : a)
const bits = (a: bigint) => { const s = a.toString(16); return (s.length - 1) * 4 + (32 - Math.clz32(parseInt(s[0], 16))) }
const times = (a: bigint, b: bigint) => (a * b) >> P
const over = (a: bigint, b: bigint) => (a << P) / b

/** Whether it may be zero, as far as its error tells. */
export const nearZero = (a: Real) => abs(a.v) <= a.e * 4n
const isZero = (a: Real) => a.v === 0n && a.e === 0n

function real(v: bigint, e: bigint): Real {
  if (abs(v) > LARGEST) throw new Unsure()
  return { v, e }
}

/** A value known not to be zero, which must not be so small that it could pass for it. */
function nonzero(a: Real): Real {
  if (abs(a.v) < SMALLEST) throw new Unsure()
  return a
}

export function ratio(n: bigint, d: bigint): Real {
  const v = over(n, d)
  return n === 0n || v * d === n << P ? real(v, 0n) : nonzero(real(v, 1n))
}

export const minus = (a: Real): Real => ({ v: -a.v, e: a.e })
export const plus = (a: Real, b: Real): Real => real(a.v + b.v, a.e + b.e)

export function product(a: Real, b: Real): Real {
  if (isZero(a) || isZero(b)) return { v: 0n, e: 0n }
  const whole = a.v * b.v, v = whole >> P
  const e = ((abs(a.v) * b.e + abs(b.v) * a.e + a.e * b.e) >> P) + (a.e || b.e || v << P !== whole ? 2n : 0n)
  const out = real(v, e)
  return nearZero(a) || nearZero(b) ? out : nonzero(out)
}

export function quotient(a: Real, b: Real): Real {
  if (isZero(b)) throw new Undefined()
  if (nearZero(b)) throw new Unsure()
  if (isZero(a)) return a
  const v = over(a.v, b.v), exact = !a.e && !b.e && v * b.v === a.v << P
  const out = real(v, exact ? 0n : over(a.e, abs(b.v) - b.e) + over(times(abs(v), b.e) + 1n, abs(b.v) - b.e) + 2n)
  return nearZero(a) ? out : nonzero(out)
}

export function wholePower(a: Real, n: number): Real {
  if (n < 0) return quotient({ v: ONE, e: 0n }, wholePower(a, -n))
  if (n === 0) {
    if (nearZero(a)) throw new Unsure()
    return { v: ONE, e: 0n }
  }
  let out: Real | undefined
  for (let square = a; ; square = product(square, square)) {
    if (n % 2) out = out ? product(out, square) : square
    n = Math.floor(n / 2)
    if (!n) return out!
  }
}

export function root(a: Real, index: number): Real {
  if (isZero(a)) return a
  if (index % 2 === 0 && a.v < -a.e * 4n) throw new Undefined()
  if (nearZero(a)) throw new Unsure()
  const n = BigInt(index), whole = abs(a.v) << (P * (n - 1n))
  let r = 1n << BigInt(Math.ceil(bits(whole) / index))
  for (;;) {
    const next = ((n - 1n) * r + whole / r ** (n - 1n)) / n
    if (next >= r) break
    r = next
  }
  const e = a.e || r ** n !== whole ? over(times(r, a.e) + 1n, abs(a.v) - a.e) + 2n : 0n
  return real(a.v < 0n ? -r : r, e)
}

/** Sums the terms until they vanish. */
function series(first: bigint, next: (term: bigint, i: bigint) => bigint, part: (term: bigint, i: bigint) => bigint): bigint {
  let sum = 0n
  for (let term = first, i = 0n; term !== 0n && term !== -1n && i < 400n; term = next(term, i), i++) sum += part(term, i)
  return sum
}
const odd = (z: bigint, sign: bigint) => { const s = times(z, z) * sign; return series(z, t => times(t, s), (t, i) => t / (2n * i + 1n)) }
const small = (n: bigint) => odd(ONE / n, -1n)

const PI = 4n * (4n * small(5n) - small(239n))
const LN2 = 2n * odd(ONE / 3n, 1n)
/** More than any of the sums below, or the two numbers above, are out by. */
const ROUGH = 1n << 12n
export const pi: Real = { v: PI, e: ROUGH }

const nearest = (a: bigint, b: bigint) => { const q = (2n * a + b) / (2n * b); return 2n * a + b < 0n && q * 2n * b !== 2n * a + b ? q - 1n : q }

export function exponential(a: Real): Real {
  if (isZero(a)) return { v: ONE, e: 0n }
  if (abs(a.v) > 2800n * ONE || a.e > ONE >> 8n) throw new Unsure()
  const k = nearest(a.v, LN2), r = a.v - k * LN2
  const sum = series(ONE, (t, i) => times(t, r) / (i + 1n), t => t)
  const v = k < 0n ? sum >> -k : sum << k
  return nonzero(real(v, times(v, 2n * (a.e + (abs(k) + 1n) * ROUGH)) + ROUGH))
}

export function logarithm(a: Real): Real {
  if (a.v < -a.e * 4n || isZero(a)) throw new Undefined()
  if (nearZero(a)) throw new Unsure()
  if (a.v === ONE && !a.e) return { v: 0n, e: 0n }
  let k = BigInt(bits(a.v)) - P - 1n
  let m = k < 0n ? a.v << -k : a.v >> k
  if (m > ONE + (ONE >> 1n)) { k++; m >>= 1n }
  const v = 2n * odd(over(m - ONE, m + ONE), 1n) + k * LN2
  return real(v, over(a.e, a.v - a.e) + (abs(k) + 1n) * ROUGH)
}

function turned(a: Real, quarter: bigint): Real {
  if (abs(a.v) > ONE << 40n) throw new Unsure()
  const half = PI / 2n, k = nearest(a.v, half), r = a.v - k * half, s = -times(r, r)
  const cosine = (((k + quarter) % 4n) + 4n) % 4n
  // sin(r + q·π/2) is sin, cos, −sin, −cos of r in turn.
  const v = cosine % 2n
    ? series(ONE, (t, i) => times(t, s) / ((2n * i + 1n) * (2n * i + 2n)), t => t)
    : series(r, (t, i) => times(t, s) / ((2n * i + 2n) * (2n * i + 3n)), t => t)
  return { v: cosine > 1n ? -v : v, e: a.e + (abs(k) + 1n) * ROUGH }
}
export const sine = (a: Real) => (isZero(a) ? a : turned(a, 0n))
export const cosine = (a: Real) => (isZero(a) ? { v: ONE, e: 0n } : turned(a, 1n))

export function arctangent(a: Real): Real {
  if (isZero(a)) return a
  const large = abs(a.v) > ONE
  let x = large ? over(ONE, a.v) : a.v
  for (let i = 0; i < 2; i++) {
    const r = root({ v: ONE + times(x, x), e: 0n }, 2).v
    x = over(x, ONE + r)
  }
  const v = 4n * odd(x, -1n)
  return { v: large ? (a.v < 0n ? -PI / 2n : PI / 2n) - v : v, e: a.e + ROUGH }
}

export function arcsine(a: Real): Real {
  if (abs(a.v) - a.e * 4n > ONE) throw new Undefined()
  if (abs(a.v) === ONE && !a.e) return { v: a.v < 0n ? -PI / 2n : PI / 2n, e: ROUGH }
  return arctangent(quotient(a, root(plus({ v: ONE, e: 0n }, minus(product(a, a))), 2)))
}
export const arccosine = (a: Real) => plus({ v: PI / 2n, e: ROUGH }, minus(arcsine(a)))

export function compare(a: Real, b: Real): 'same' | 'different' | 'unsure' {
  const gap = abs(a.v - b.v), error = (a.e + b.e) * 4n
  const size = [abs(a.v), abs(b.v), ONE].reduce((x, y) => (x > y ? x : y))
  if (error << 160n > size) return 'unsure'
  if (gap <= error) return 'same'
  return gap > error * 100n ? 'different' : 'unsure'
}
