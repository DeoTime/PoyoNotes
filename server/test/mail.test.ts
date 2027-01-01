import assert from 'node:assert/strict'
import { createHash, randomUUID } from 'node:crypto'
import { mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test, type TestContext } from 'node:test'
import type { Config } from '../src/config.ts'
import { findCourse, takeMail, watchMail } from '../src/mail.ts'
import { checkLibrary } from '../src/shape.ts'
import { Store } from '../src/store.ts'

const ids = Object.fromEntries(['chem', 'organic', 'math', 'functions', 'bio', 'chemUnit', 'mathUnit', 'art'].map(name => [name, randomUUID()]))
const COURSES = [
  { id: ids.chem, parentID: null, name: 'Chemistry' }, { id: ids.organic, parentID: null, name: 'Organic Chemistry' },
  { id: ids.math, parentID: null, name: 'Maths' }, { id: ids.functions, parentID: null, name: 'Advanced Functions (MHF4U)' },
  { id: ids.bio, parentID: null, name: 'Biologie générale' }, { id: ids.art, parentID: null, name: '美术' },
  { id: ids.chemUnit, parentID: ids.chem, name: 'Unit 1' }, { id: ids.mathUnit, parentID: ids.math, name: 'Unit 1' },
]

test('a tag finds its course', () => {
  const found = (tag: string, subject = '') => findCourse(COURSES, tag, subject)
  assert.equal(found('chemistry'), ids.chem)
  assert.equal(found('chem'), ids.chem, 'the start of a name goes before the start of a word in one')
  assert.equal(found('organic'), ids.organic)
  assert.equal(found('organic-chemistry'), ids.organic)
  assert.equal(found('functions'), ids.functions)
  assert.equal(found('mhf4u'), ids.functions)
  assert.equal(found('generale'), ids.bio)
  assert.equal(found('chem-unit1'), null, 'a short name only stands for a whole one')
  assert.equal(found('chemistry-unit1'), ids.chemUnit)
  assert.equal(found('unit1'), null, 'two have one')
  assert.equal(found('c'), null)
  assert.equal(found('notes'), null)
  assert.equal(found(''), null)
  assert.equal(findCourse([], 'chem', 'Chemistry'), null)
})

test('the subject finds it when the tag doesn’t', () => {
  const found = (subject: string, tag = 'notes') => findCourse(COURSES, tag, subject)
  assert.equal(found('Chem'), ids.chem)
  assert.equal(found('Chemistry worksheet 4'), ids.chem)
  assert.equal(found('Worksheet 4: organic chemistry'), ids.organic, 'the longest name')
  assert.equal(found('美术'), ids.art)
  assert.equal(found('Biochemistry'), null, 'whole words only')
  assert.equal(found('Chemistry and maths'), null, 'it could be either')
  assert.equal(found('Maths', 'chem'), ids.chem, 'the tag goes first')
})

test('a subject that names a course and a unit', () => {
  const only = COURSES.filter(course => course.id !== ids.mathUnit), none = (subject: string, courses = COURSES) => findCourse(courses, 'notes', subject)
  for (const subject of ['Maths unit 1 homework', 'Maths Unit 1', 'Unit 1 maths']) {
    assert.equal(none(subject, only), ids.math, 'the other course’s unit isn’t meant')
    assert.equal(none(subject), ids.mathUnit)
  }
  assert.equal(none('Unit 1 homework'), null, 'two have one')
  assert.equal(none('Unit 1 homework', only), ids.chemUnit)
  const history = { id: randomUUID(), name: '美术史' }
  assert.equal(none('美术作业'), ids.art, 'no spaces between words')
  assert.equal(none('美术史作业', [...COURSES, history]), history.id)
  const a = { id: 'a', parentID: 'b', name: 'Loop' }, b = { id: 'b', parentID: 'a', name: 'Ring' }
  assert.equal(findCourse([a, b], '', 'loop one'), 'a', 'folders in a ring don’t hang it')
})

test('units in one course, and a unit whose course is gone', () => {
  const top = randomUUID(), unit = randomUUID()
  assert.equal(findCourse([{ id: top, name: 'Physics' }, { id: unit, parentID: top, name: 'Physics Labs' }], 'phys', ''), top, 'the course before its units')
  assert.equal(findCourse([{ id: unit, parentID: randomUUID(), name: 'Labs' }], 'labs', ''), unit)
})

function setUp(t: TestContext, options: Partial<Config> = {}) {
  const data = mkdtempSync(join(tmpdir(), 'notes-')), folder = mkdtempSync(join(tmpdir(), 'mail-'))
  const store = new Store({ host: '', port: 0, data, name: 'Test', limit: 1e9, reserve: 0, behindWorker: false, install: '', asked: '', mail: folder, ...options })
  t.after(() => {
    store.close()
    for (const each of [data, folder]) rmSync(each, { recursive: true, force: true, maxRetries: 5 })
  })
  const device = { id: randomUUID(), name: 'iPad', kind: 'ipad' as const }
  store.pair(store.makeCode(), device)
  store.commit('library', 'library', checkLibrary({ courses: COURSES.map(course => ({ ...course })) }), { none: true }, device)
  const leave = (more: Record<string, unknown> = {}, paper = Buffer.from(`%PDF-1.7 ${randomUUID()}`)) => {
    const id = randomUUID()
    writeFileSync(join(folder, `${id}.pdf`), paper)
    writeFileSync(join(folder, `${id}.json`), JSON.stringify({ name: 'Lab 4', tag: 'chem', subject: '', sha256: createHash('sha256').update(paper).digest('hex'), size: paper.length, ...more }))
    return id
  }
  return { store, folder, device, leave, data }
}

test('a PDF that came by email goes to the iPad', async t => {
  const { store, folder, device, leave } = setUp(t)
  const id = leave(), large = leave({ name: '  Two\nlines ', tag: 'nothing' }, Buffer.concat([Buffer.from('%PDF-1.7 '), Buffer.alloc(9 * 1024 * 1024, 3)]))
  assert.deepEqual(await takeMail(store, folder), { taken: 2, waits: '' })
  assert.deepEqual(readdirSync(folder), [])
  const got = new Map(store.take(device.id).map(parcel => [parcel.id, parcel]))
  assert.deepEqual([got.get(id)?.name, got.get(id)?.courseID], ['Lab 4', ids.chem])
  assert.deepEqual([got.get(large)?.name, got.get(large)?.courseID], ['Two lines', null])
  assert.equal(store.blob(got.get(large)!.sha256).size, 9 * 1024 * 1024 + 9)
})

test('one left twice comes in once', async t => {
  const { store, folder, device, leave } = setUp(t)
  const paper = Buffer.from('%PDF-1.7 same'), id = leave({}, paper)
  await takeMail(store, folder)
  const again = leave({}, paper)
  for (const kind of ['pdf', 'json']) {
    const { renameSync } = await import('node:fs')
    renameSync(join(folder, `${again}.${kind}`), join(folder, `${id}.${kind}`))
  }
  await takeMail(store, folder)
  assert.equal(store.take(device.id).length, 1)
  assert.deepEqual(readdirSync(folder), [])
})

test('what isn’t right is thrown away and holds nothing up', async t => {
  const { store, folder, device, leave } = setUp(t)
  leave({}, Buffer.from('no pdf'))
  leave({ size: 3 })
  leave({ sha256: 'f'.repeat(64) })
  leave({ sha256: '../../etc' })
  rmSync(join(folder, `${leave()}.pdf`))
  writeFileSync(join(folder, `${randomUUID()}.json`), '{')
  writeFileSync(join(folder, `${randomUUID()}.json`), 'null')
  writeFileSync(join(folder, `.${randomUUID()}.pdf.new`), 'half of one')
  const good = leave(), lines: string[] = []
  await takeMail(store, folder, line => lines.push(line))
  assert.equal(lines.length, 7)
  assert.deepEqual(store.take(device.id).map(parcel => parcel.id), [good])
  assert.equal(readdirSync(folder).length, 1, 'what is still being written stays')
})

test('with too many waiting, or no room, it waits', async t => {
  const { store, folder, device, leave } = setUp(t)
  for (let index = 0; index < 51; index++) leave()
  assert.deepEqual(await takeMail(store, folder), { taken: 50, waits: 'too_many_waiting' })
  assert.equal(readdirSync(folder).length, 2)
  store.finish(store.take(device.id)[0].id, null, device.id)
  assert.deepEqual(await takeMail(store, folder), { taken: 1, waits: '' })
  const small = setUp(t, { limit: 1_000_000 })
  small.leave({}, Buffer.concat([Buffer.from('%PDF-1.7 '), Buffer.alloc(900_000)]))
  for (let index = 0; index < 3; index++) small.leave()
  assert.deepEqual(await takeMail(small.store, small.folder), { taken: 3, waits: 'full' }, 'smaller ones still fit')
  assert.equal(readdirSync(small.folder).length, 2)
})

test('what the server had begun to keep is picked up', async t => {
  for (const begun of [(paper: Buffer) => paper, (paper: Buffer) => paper.subarray(0, 5_000_000), (paper: Buffer) => Buffer.alloc(paper.length, 1), () => Buffer.alloc(4_000_000, 1)]) {
    const { store, folder, device, leave, data } = setUp(t), paper = Buffer.concat([Buffer.from('%PDF-1.7 '), Buffer.alloc(6_000_000, 2)])
    const id = leave({}, paper)
    writeFileSync(join(data, 'partial', createHash('sha256').update(paper).digest('hex')), begun(paper))
    assert.deepEqual(await takeMail(store, folder), { taken: 1, waits: '' })
    assert.deepEqual(store.take(device.id).map(parcel => parcel.id), [id])
  }
})

test('the folder is watched, and problems are said once without names', async t => {
  const { store, folder, leave } = setUp(t), lines: string[] = []
  const stop = watchMail(store, folder, line => lines.push(line), 20)
  leave({ name: 'Secret' })
  for (let tries = 0; lines.length === 0 && tries < 200; tries++) await new Promise(resolve => setTimeout(resolve, 20))
  await stop()
  assert.deepEqual(lines, ['took in 1 by email'])
  const gone: string[] = [], stopGone = watchMail(store, join(folder, 'missing'), line => gone.push(line), 10)
  await new Promise(resolve => setTimeout(resolve, 120))
  await stopGone()
  assert.deepEqual(gone, ['email waits: ENOENT'])
  await watchMail(store, '', () => assert.fail())()
})
