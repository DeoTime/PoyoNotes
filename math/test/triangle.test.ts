import assert from 'node:assert/strict'
import { test } from 'node:test'
import { addVectors, solveTriangle } from '../src/triangle.ts'

const PARTS = ['a', 'b', 'c', 'A', 'B', 'C'] as const
const close = (got: number, wanted: number, why: string, by = 1e-6) => assert.ok(Math.abs(got - wanted) <= by * Math.max(1, Math.abs(wanted)), `${why}: ${got}, not ${wanted}`)

test('triangles are solved', () => {
  const rows: [Record<string, string>, number[][]][] = [
    [{ a: '3', b: '4', c: '5' }, [[3, 4, 5, 36.8699, 53.1301, 90]]],
    [{ a: '3', b: '4', C: '90' }, [[3, 4, 5, 36.8699, 53.1301, 90]]],
    [{ a: '5', b: '7', C: '60°' }, [[5, 7, 6.244998, 43.8979, 76.1021, 60]]],
    [{ c: '10', A: '30', B: '60' }, [[5, 8.660254, 10, 30, 60, 90]]],
    [{ a: '1', b: '2', A: '30' }, [[1, 2, 1.7320508, 30, 90, 60]]],
    [{ a: '6', b: '8', A: '40' }, [[6, 8, 9.2197534, 40, 58.98696, 81.01304], [6, 8, 3.0369576, 40, 121.01304, 18.98696]]],
    [{ a: '8', b: '6', A: '40' }, [[8, 6, 11.6052371, 40, 28.8219, 111.1781]]],
    [{ a: 'sqrt(2)', b: '1', c: '1' }, [[1.4142136, 1, 1, 90, 45, 45]]],
    [{ a: '2,5', B: '60', C: '60' }, [[2.5, 2.5, 2.5, 60, 60, 60]]],
    // A rounded fourth part agrees, and picks one of two.
    [{ a: '3', b: '4', c: '5', C: '90', A: '36.9' }, [[3, 4, 5, 36.8699, 53.1301, 90]]],
    [{ a: '6', b: '8', A: '40', B: '121' }, [[6, 8, 3.0369576, 40, 121.01304, 18.98696]]],
  ]
  for (const [given, wanted] of rows) {
    const got = solveTriangle(given), why = JSON.stringify(given)
    assert.equal(got.status, 'solved', `${why}: ${got.reason}`)
    assert.equal(got.triangles.length, wanted.length, why)
    got.triangles.forEach((triangle, i) => PARTS.forEach((part, j) => close(triangle[part], wanted[i][j], `${part} of ${why}`, 1e-5)))
  }
  const right = solveTriangle({ a: '3', b: '4', C: '90' })
  assert.deepEqual([right.triangles[0].area, right.triangles[0].perimeter], [6, 12])
  assert.equal(right.steps[0], 'c=\\sqrt{a^{2}+b^{2}}=5')
  assert.equal(right.steps[2], 'B=180^{\\circ}-A-C\\approx 53.13^{\\circ}')
  close(solveTriangle({ a: '1', b: '1', C: 'pi/2' }, true).triangles[0].A, Math.PI / 4, 'in radians')
  assert.equal(solveTriangle({ a: '1', B: 'pi/4', C: 'pi/2' }, true).steps[0], 'A=\\pi-B-C\\approx 0.785')
})

test('what isn’t a triangle says why', () => {
  const rows: [Record<string, string>, string, RegExp][] = [
    [{ a: '1', b: '2', c: '3' }, 'impossible', /longest/], [{ a: '1', b: '3', A: '40' }, 'impossible', /too short/], [{ a: '2', b: '3', A: '120' }, 'impossible', /too short/],
    [{ a: '5', A: '100', B: '90' }, 'impossible', /too wide/], [{ a: '3', b: '4', c: '5', C: '80' }, 'impossible', /belong/], [{ A: '60', B: '60', C: '70' }, 'impossible', /180/],
    [{ A: '60', B: '60', C: '60' }, 'more', /size/], [{ a: '3', b: '4' }, 'more', /three/], [{}, 'more', /three/], [{ a: '-1' }, 'impossible', /zero/], [{ A: '180' }, 'impossible', /180/],
    [{ a: 'x' }, 'unread', /number/], [{ b: '1/0' }, 'unread', /./], [{ c: '((' }, 'unread', /./],
  ]
  for (const [given, status, why] of rows) {
    const got = solveTriangle(given)
    assert.equal(got.status, status, `${JSON.stringify(given)}: ${JSON.stringify(got)}`)
    assert.match(got.reason, why)
  }
  assert.equal(solveTriangle({ a: '3', b: 'x' }).field, 'b')
})

test('any three parts give back the triangle they came from', () => {
  for (const [a, b, C] of [[3, 4, 90], [5, 9, 20], [7, 2, 130], [6, 6, 60], [12, 5, 75], [1, 40, 1]]) {
    const whole = solveTriangle({ a: String(a), b: String(b), C: String(C) }).triangles[0]
    for (let bits = 0; bits < 64; bits++) {
      const used = PARTS.filter((_, i) => bits & (1 << i))
      if (used.length < 3 || !used.some(part => part === part.toLowerCase())) continue
      const got = solveTriangle(Object.fromEntries(used.map(part => [part, String(whole[part])])))
      assert.equal(got.status, 'solved', `${a} ${b} ${C} from ${used}: ${got.reason}`)
      assert.ok(got.triangles.some(found => PARTS.every(part => Math.abs(found[part] - whole[part]) < 0.02 * Math.max(1, whole[part]))), `${a} ${b} ${C} from ${used}: ${JSON.stringify(got.triangles)}`)
    }
  }
})

test('vectors are added', () => {
  const two = addVectors([{ first: '3', second: '4' }, { first: '4', second: '-3' }])
  assert.deepEqual([two.sum!.x, two.sum!.y, two.dot, two.between], [7, 1, 0, 90])
  close(two.sum!.size, Math.sqrt(50), 'length')
  assert.equal(two.steps[0], '\\vec{R}=\\vec{a}+\\vec{b}=(7,\\,1)')
  const pulls = addVectors([{ isPolar: true, first: '10', second: '0' }, { isPolar: true, first: '10', second: '120' }])
  assert.deepEqual([pulls.sum!.size, pulls.sum!.angle, pulls.between], [10, 60, 120])
  const less = addVectors([{ first: '2', second: '2' }, { first: '-2', second: '-2' }])
  assert.deepEqual([less.sum!.size, less.sum!.angle], [0, null])
  assert.equal(less.steps[0], '\\vec{R}=\\vec{a}+\\vec{b}=(0,\\,0)')
  assert.equal(addVectors([{ first: '0', second: '-2' }]).sum!.angle, 270)
  assert.equal(addVectors([{}, { first: '1', second: '1' }]).steps[0], '\\vec{R}=\\vec{b}=(1,\\,1)')
  assert.deepEqual([addVectors([]).status, addVectors([{ first: '1' }]).at, addVectors([{ first: 'q', second: '1' }]).status], ['more', 0, 'unread'])
  assert.equal(addVectors([{ isPolar: true, first: '-1', second: '1' }]).status, 'unread')
  assert.deepEqual(addVectors([{ first: '1', second: '0' }, {}, { first: '0', second: '2' }]).vectors.map(({ at }) => at), [0, 2])
})

test('a degree sign is believed in radians too', () => {
  for (const second of ['30°', 'pi/6', 'π/6']) {
    const { sum } = addVectors([{ isPolar: true, first: '10', second }], true)
    assert.deepEqual([sum!.x, sum!.y], [Number((5 * Math.sqrt(3)).toPrecision(12)), 5], second)
  }
  const [right] = solveTriangle({ a: '3', b: '4', C: '90°' }, true).triangles
  assert.equal(right.c, 5)
  close(right.C, Math.PI / 2, 'in radians')
  assert.equal(solveTriangle({ a: '3', b: '4', C: '180°' }, true).status, 'impossible')
})
