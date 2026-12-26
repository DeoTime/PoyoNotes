// Exact polynomials in one variable with whole-number coefficients, lowest power first. [] is zero.
export type Poly = bigint[]

export class TooBig extends Error {}

const MAX_DEGREE = 16
const MAX_BITS = 400

const abs = (a: bigint) => (a < 0n ? -a : a)
function gcdInt(a: bigint, b: bigint): bigint {
  a = abs(a); b = abs(b)
  while (b) [a, b] = [b, a % b]
  return a
}

function trim(p: Poly): Poly {
  let n = p.length
  while (n && p[n - 1] === 0n) n--
  return p.slice(0, n)
}

function guard(p: Poly): Poly {
  const out = trim(p)
  if (out.length - 1 > MAX_DEGREE || out.some(c => c.toString(16).length * 4 > MAX_BITS)) throw new TooBig()
  return out
}

export const degree = (p: Poly) => p.length - 1

export function add(a: Poly, b: Poly): Poly {
  return guard(Array.from({ length: Math.max(a.length, b.length) }, (_, i) => (a[i] ?? 0n) + (b[i] ?? 0n)))
}
export const negate = (a: Poly): Poly => a.map(c => -c)

export function multiply(a: Poly, b: Poly): Poly {
  if (!a.length || !b.length) return []
  if (a.length + b.length - 2 > MAX_DEGREE) throw new TooBig()
  const out: Poly = Array(a.length + b.length - 1).fill(0n)
  a.forEach((x, i) => b.forEach((y, j) => { out[i + j] += x * y }))
  return guard(out)
}

/** Divided by the positive number all its coefficients share, so signs stay as they are. */
function primitive(p: Poly): Poly {
  const g = p.reduce(gcdInt, 0n)
  return g > 1n ? p.map(c => c / g) : p
}

/** The remainder of a by b, times a positive number. */
function remainder(a: Poly, b: Poly): Poly {
  let r = trim(a)
  const lead = b[b.length - 1], size = abs(lead), sign = lead < 0n ? -1n : 1n
  while (r.length >= b.length) {
    const top = r[r.length - 1] * sign, shift = r.length - b.length
    r = r.map((c, i) => c * size - (i >= shift ? top * b[i - shift] : 0n))
    r = primitive(trim(r))
  }
  return r
}

export function gcd(a: Poly, b: Poly): Poly {
  a = primitive(trim(a)); b = primitive(trim(b))
  while (b.length) [a, b] = [b, remainder(a, b)]
  return a
}

/** a / b, times a number other than zero, where b divides a. */
function quotient(a: Poly, b: Poly): Poly {
  let r = trim(a)
  const lead = b[b.length - 1]
  let out: Poly = Array(Math.max(0, r.length - b.length + 1)).fill(0n)
  while (r.length >= b.length) {
    const top = r[r.length - 1], shift = r.length - b.length
    out = out.map(c => c * lead)
    out[shift] += top
    r = trim(r.map((c, i) => c * lead - (i >= shift ? top * b[i - shift] : 0n)))
  }
  return primitive(trim(out))
}

const derivative = (p: Poly): Poly => trim(p.slice(1).map((c, i) => c * BigInt(i + 1)))

/** Each root of p once, without those that are also roots of one of `without`. */
export function distinctRoots(p: Poly, without: Poly[]): Poly {
  let out = primitive(trim(p))
  if (degree(out) > 0) {
    const shared = gcd(out, derivative(out))
    if (degree(shared) > 0) out = quotient(out, shared)
  }
  for (const w of without) {
    const shared = gcd(out, w)
    if (degree(shared) > 0) out = quotient(out, shared)
  }
  return out
}

const chains = new WeakMap<Poly, Poly[]>()

function sturm(p: Poly): Poly[] {
  const known = chains.get(p)
  if (known) return known
  const chain = [p, primitive(derivative(p))]
  while (degree(chain[chain.length - 1]) > 0) {
    const next = negate(remainder(chain[chain.length - 2], chain[chain.length - 1]))
    if (!next.length) break
    chain.push(next)
  }
  chains.set(p, chain)
  return chain
}

/** Between which numbers each real root of p lies, each range no wider than 2^-20. p must have no repeated roots. */
export function isolate(p: Poly): { low: number; high: number }[] {
  if (degree(p) < 1) return []
  const lead = abs(p[p.length - 1])
  let bound = 1n
  while (p.slice(0, -1).some(c => abs(c) >= lead * (bound - 1n))) {
    bound *= 2n
    if (bound > 1n << 20n) throw new TooBig()
  }
  const scale = 1n << 20n, out: { low: number; high: number }[] = []
  const split = (low: bigint, high: bigint) => {
    // A root exactly at low belongs to the stretch before it.
    const count = countRootsBetween(p, { n: low, d: scale }, { n: high, d: scale }) - (signAt(p, low, scale) === 0 ? 1 : 0)
    if (!count) return
    // Roots too close to tell apart are each given the same range, so that none goes missing.
    if (high - low <= 1n) { for (let i = 0; i < count; i++) out.push({ low: Number(low) / 2 ** 20, high: Number(high) / 2 ** 20 }); return }
    const middle = (low + high) >> 1n
    split(low, middle)
    split(middle, high)
  }
  split(-bound * scale, bound * scale)
  return out
}

/** The sign of p at n/d, where d > 0. */
export function signAt(p: Poly, n: bigint, d: bigint): number {
  let value = 0n, scale = 1n
  for (let i = p.length - 1; i >= 0; i--) {
    value = value * n + p[i] * scale
    scale *= d
  }
  return value > 0n ? 1 : value < 0n ? -1 : 0
}

function changes(signs: number[]): number {
  const s = signs.filter(x => x !== 0)
  return s.filter((x, i) => i > 0 && x !== s[i - 1]).length
}

/** How many real roots p has. It must have no repeated ones: see distinctRoots. */
export function countRealRoots(p: Poly): number {
  if (degree(p) < 1) return 0
  const chain = sturm(p)
  const top = (q: Poly) => (q[q.length - 1] > 0n ? 1 : -1)
  return changes(chain.map(q => (degree(q) % 2 ? -top(q) : top(q)))) - changes(chain.map(top))
}

export type Rational = { n: bigint; d: bigint }

/** How many real roots p has from low to high, both included. It must have no repeated ones. */
export function countRootsBetween(p: Poly, low: Rational, high: Rational): number {
  if (degree(p) < 1) return 0
  const chain = sturm(p)
  const at = (x: Rational) => changes(chain.map(q => signAt(q, x.n, x.d)))
  // Sturm counts the roots in (low, high].
  return at(low) - at(high) + (signAt(p, low.n, low.d) === 0 ? 1 : 0)
}
