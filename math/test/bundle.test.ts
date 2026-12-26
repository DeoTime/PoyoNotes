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
