import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { createContext, runInContext } from 'node:vm'
import { OUTPUT, bundle } from '../build.ts'

test('the app has the current checker', () => {
  assert.equal(readFileSync(OUTPUT, 'utf8').replaceAll('\r\n', '\n'), bundle(), 'Run: node build.ts')
})

test('it runs with nothing but the language itself', () => {
  const context = createContext({})
  runInContext(bundle(), context)
  const run = (problem: string, answer: unknown) => JSON.parse(runInContext(`checkMath(${JSON.stringify(problem)}, ${JSON.stringify(JSON.stringify(answer))})`, context))
  const roots = (...latex: string[]) => ({ kind: 'solutions', solutions: latex.map(l => ({ variable: 'x', latex: l })) })
  assert.equal(run('x^2-5x+6=0', roots('2', '3')).status, 'checked')
  assert.equal(run('x^2-5x+6=0', roots('2')).status, 'mismatch')
  assert.equal(run('\\sin x=0', roots('0')).status, 'unchecked')
  assert.equal(JSON.parse(runInContext('checkMath("x=1", "not json")', context)).status, 'unchecked')
})

test('every function answers in JSON, whatever it is given', () => {
  const context = createContext({})
  runInContext(bundle(), context)
  const run = (name: string, ...given: unknown[]) => JSON.parse(runInContext(`${name}(${given.map(g => JSON.stringify(g)).join(', ')})`, context))
  const lines = (...latex: string[]) => run('checkLines', JSON.stringify(latex.map(l => ({ latex: l, words: '' })))).map((l: { status: string }) => l.status)
  assert.deepEqual(lines('x^2=4', 'x=2', 'x=-2'), ['start', 'follows', 'follows'])
  assert.deepEqual(lines('2x+3=7', '2x=10'), ['start', 'wrong'])
  assert.deepEqual(run('checkLines', '[{"latex":"x=1"},null,3]').length, 3)
  for (const bad of ['', 'null', '{}', '3']) assert.deepEqual(run('checkLines', bad), [])
  assert.equal(run('checkUnits', '5\\mathrm{m}+3\\mathrm{s}').status, 'wrong')
  assert.equal(run('checkUnits', 'x=5').status, 'none')
  assert.deepEqual(run('graphMath', 'y=ax^2+c'), { latex: 'y=ax^{2}+c', x: 'x', letters: ['a', 'c'], code: '$a x 2 ^ * $c +' })
  assert.equal(run('graphMath', 'y>x').side, '>')
  assert.match(run('graphMath', 'sinh(x)').reason, /draw/)
  assert.equal(run('deriveMath', 'y=x^2').latex, "y'=2x")
  assert.equal(run('chemMath', 'H2+O2->H2O').status, 'unbalanced')
  assert.equal(run('elementTable').length, 118)
  assert.equal(run('triangleMath', '{"a":"3","b":"4","C":"90"}', false).triangles[0].c, 5)
  assert.equal(run('vectorMath', '[{"first":"3","second":"4"}]', false).sum.size, 5)
  for (const bad of ['', 'null', '{}', '3', '[null]', '{"a":{}}']) {
    assert.notEqual(run('triangleMath', bad, false).status, 'solved')
    assert.notEqual(run('vectorMath', bad, false).status, 'solved')
  }
  for (const name of ['checkMath', 'checkLines', 'checkUnits', 'graphMath', 'deriveMath', 'chemMath', 'elementTable', 'triangleMath', 'vectorMath']) {
    assert.equal(typeof runInContext(`${name}()`, context), 'string')
    assert.equal(typeof runInContext(`this.${name}`, context), 'function')
  }
})
