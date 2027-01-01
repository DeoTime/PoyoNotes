import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { connect, type AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, test, type TestContext } from 'node:test'
import { run } from '../src/admin.ts'
import type { Config } from '../src/config.ts'
import { start } from '../src/main.ts'
import { blob, file, image, IPad, type File, type Reply } from '../tools/ipad.ts'

const MB = 1024 * 1024
const folders: string[] = []
after(() => folders.forEach(folder => rmSync(folder, { recursive: true, force: true, maxRetries: 5 })))

async function serve(t: TestContext, options: Partial<Config> = {}) {
  const data = options.data ?? mkdtempSync(join(tmpdir(), 'notes-'))
  folders.push(data)
  const lines: string[] = []
  const running = start({ host: '127.0.0.1', port: 0, data, name: 'Test', limit: 1e9, reserve: 0, behindWorker: false, install: '', asked: '', mail: '', ...options }, line => lines.push(line))
  await new Promise(resolve => running.server.once('listening', resolve))
  let stopped: Promise<void> | undefined
  const stop = () => stopped ??= running.stop()
  t.after(stop)
  const base = `http://127.0.0.1:${(running.server.address() as AddressInfo).port}`
  const paired = async (name = 'Test iPad') => {
    const ipad = new IPad(base, randomUUID(), name)
    assert.equal((await ipad.pair(running.store.makeCode())).status, 200)
    return ipad
  }
  return { ...running, stop, base, data, lines, paired }
}

const fill = (size: number, seed = 7) => file(Buffer.alloc(size).map((_, index) => (index * seed + (index >> 8)) & 0xff) as Buffer)
const NOW = '2027-01-05T15:42:00Z'

function view(pages: { id: string; text?: string; picture?: File }[], more: Record<string, unknown> = {}) {
  return {
    title: 'Unit 3', createdAt: NOW, modifiedAt: NOW, deletedAt: null, courseID: null, tags: [],
    pages: pages.map((page, index) => ({
      id: page.id, number: index + 1, width: 612, height: 792, bookmark: null, day: null, tags: [], text: page.text ?? '',
      image: page.picture ? image(page.picture) : null,
    })), recordings: [], cards: [], ...more,
  }
}

const is = (reply: Reply, status: number, error?: string) => {
  assert.equal(reply.status, status, JSON.stringify(reply.body)?.slice(0, 300))
  if (error) assert.equal(reply.body.error, error)
  return reply.body
}

/** A desktop paired as the viewer is, holding its token in a cookie. */
async function desktop(base: string, code: string) {
  const own = { 'Content-Type': 'application/json', 'Sec-Fetch-Site': 'same-origin' }
  const paired = await fetch(`${base}/viewer/pair`, { method: 'POST', headers: own, body: JSON.stringify({ code, device: { name: 'Desk' } }) })
  const setting = paired.headers.get('set-cookie') ?? ''
  const cookie = setting.split(';')[0]
  const ask = async (method: string, path: string, json?: unknown, headers: Record<string, string> = {}) => {
    const response = await fetch(base + path, { method, headers: { Cookie: cookie, ...own, ...headers }, body: json === undefined ? undefined : JSON.stringify(json) })
    return { status: response.status, body: await response.json().catch(() => null) as any, headers: response.headers }
  }
  return { base, paired, setting, cookie, ask }
}

// MARK: Pairing and devices

test('a code pairs one device, once', async t => {
  const { base, store } = await serve(t)
  const code = store.makeCode()
  assert.match(code, /^[2-9A-Z]{4}-[2-9A-Z]{4}$/)
  const ipad = new IPad(base, randomUUID())
  const { token, server } = is(await ipad.pair(code.toLowerCase().replace('-', ' ')), 200)
  assert.equal(Buffer.from(token, 'base64url').length, 32)
  assert.equal(server.name, 'Test')
  is(await new IPad(base, randomUUID()).pair(code), 403, 'bad_code')
  const hello = is(await ipad.ask('GET', '/v1/hello'), 200)
  assert.deepEqual({ ...hello, free: 0 }, { protocol: 1, server, rev: 0, chunk: 4 * MB, free: 0 })
  assert.ok(hello.free > 0)
})

test('a code stops working after ten minutes', async t => {
  const { base, store } = await serve(t)
  const code = store.makeCode()
  store.db.exec('UPDATE codes SET expires = expires - 600001')
  is(await new IPad(base, randomUUID()).pair(code), 403, 'bad_code')
})

test('guessing codes is stopped, and one caller can’t lock out the rest', async t => {
  const { base, store } = await serve(t, { behindWorker: true })
  const guess = (address: string, code = '2222-2222') => new IPad(base, randomUUID())
    .ask('POST', '/v1/pair', { json: { code, device: { id: randomUUID(), name: 'x' } }, headers: { 'X-Notes-Address': address } })
  for (let i = 0; i < 10; i++) is(await guess('192.0.2.1'), 403, 'bad_code')
  for (let i = 0; i < 100; i++) assert.equal((await guess('192.0.2.1')).status, 429)
  const refused = await guess('192.0.2.1', store.makeCode())
  is(refused, 429, 'too_many')
  assert.ok(Number(refused.headers.get('retry-after')) > 0)
  is(await guess('192.0.2.2', store.makeCode()), 200)
  // A whole IPv6 network counts as one caller.
  for (let i = 1; i <= 10; i++) is(await guess(`2001:db8::${i}`), 403)
  is(await guess('2001:db8:0:0:ffff::1'), 429)
  let status = 403
  for (let i = 0; status === 403; i++) status = (await guess(`198.51.100.${i}`)).status
  assert.equal(status, 429, 'many addresses together are stopped too')
})

test('the caller’s address is only taken from the header behind the Worker', async t => {
  const { base } = await serve(t)
  let status = 403
  for (let i = 0; i < 11; i++) {
    status = (await new IPad(base, randomUUID()).ask('POST', '/v1/pair', { json: { code: 'x' }, headers: { 'X-Notes-Address': `192.0.2.${i}` } })).status
  }
  assert.equal(status, 429)
})

test('everything but pairing needs a token, and a revoked one is refused at once', async t => {
  const { base, store, paired } = await serve(t)
  const stranger = new IPad(base, randomUUID()), id = randomUUID()
  for (const [method, path] of [['GET', '/v1/hello'], ['GET', '/v1/changes'], ['GET', '/v1/library'], ['PUT', '/v1/library'], ['GET', `/v1/blobs/${'a'.repeat(64)}`],
    ['PUT', `/v1/blobs/${'a'.repeat(64)}?size=1`], ['DELETE', `/v1/notebooks/${id}`], ['GET', `/v1/notebooks/${id}/backup`], ['GET', '/viewer/changes'], ['POST', '/viewer/search']]) {
    is(await stranger.ask(method, path), 401, 'unauthorized')
  }
  stranger.token = 'A'.repeat(43)
  is(await stranger.ask('GET', '/v1/hello'), 401)
  const ipad = await paired()
  is(await ipad.ask('GET', '/v1/hello'), 200)
  assert.equal(store.revoke(ipad.id), true)
  is(await ipad.ask('GET', '/v1/hello'), 401, 'unauthorized')
  is(await ipad.ask('PUT', '/v1/library', { json: {} }), 401)
})

test('no token, code or word of a note is stored in the clear or logged', async t => {
  const { store, base, lines, paired, stop, data } = await serve(t)
  const code = store.makeCode(), ipad = await paired('Kitchen iPad')
  const wrong = new IPad(base, randomUUID())
  await wrong.pair('SECR-ETXX')
  is(await ipad.ask('PUT', `/v1/notebooks/${randomUUID()}/view`, { bytes: Buffer.from('{"title": private words'), headers: { 'If-None-Match': '*' } }), 400, 'invalid')
  await ipad.ask('GET', '/v1/changes?since=0&token=querysecret')
  await stop()
  const log = lines.join('\n')
  assert.match(log, /POST \/v1\/pair 200/)
  for (const secret of [ipad.token, 'SECR', 'private', 'querysecret', 'Kitchen']) assert.ok(!log.includes(secret), secret)
  const kept = Buffer.concat(readdirSync(data).filter(name => name.startsWith('notes.')).map(name => readFileSync(join(data, name)))).toString('latin1')
  assert.ok(!kept.includes(ipad.token) && !kept.includes(code) && !kept.includes(code.replace('-', '')))
})

// MARK: Files

test('a file in several pieces, cut off and carried on', async t => {
  const { paired, base, store } = await serve(t)
  const ipad = await paired(), big = fill(9_000_000)
  assert.deepEqual(is(await ipad.ask('POST', '/v1/blobs/missing', { json: { blobs: [blob(big)] } }), 200).missing, [{ sha256: big.sha256, offset: 0 }])
  assert.deepEqual(is(await ipad.piece(big, 0), 200), { offset: 4 * MB, done: false })

  // The connection drops a third of the way through the second piece.
  const { hostname, port } = new URL(base)
  await new Promise<void>((resolve, reject) => {
    const socket = connect(Number(port), hostname, () => {
      socket.write(`PUT /v1/blobs/${big.sha256}?offset=${4 * MB}&size=${big.size} HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer ${ipad.token}\r\nContent-Length: ${4 * MB}\r\n\r\n`)
      socket.write(big.bytes.subarray(4 * MB, 4 * MB + MB), () => setTimeout(() => socket.destroy(), 200))
    })
    socket.on('close', () => resolve()).on('error', reject)
  })
  const { missing } = is(await ipad.ask('POST', '/v1/blobs/missing', { json: { blobs: [blob(big)] } }), 200)
  assert.ok(missing[0].offset > 4 * MB && missing[0].offset <= 5 * MB, 'what arrived was kept')
  assert.equal(is(await ipad.piece(big, 4 * MB), 409, 'offset').offset, missing[0].offset)
  await ipad.upload([big])
  assert.deepEqual(is(await ipad.piece(big, 8 * MB), 200), { offset: big.size, done: true }, 'a last piece sent twice is fine')
  assert.deepEqual(is(await ipad.ask('POST', '/v1/blobs/missing', { json: { blobs: [blob(big)] } }), 200).missing, [])
  assert.ok((is(await ipad.ask('GET', `/v1/blobs/${big.sha256}`), 200) as Buffer).equals(big.bytes))
  assert.equal(readdirSync(join(store.config.data, 'partial')).length, 0)
})

test('a new try takes over from one that hangs', async t => {
  const { paired, base } = await serve(t)
  const ipad = await paired(), one = fill(3 * MB)
  const { hostname, port } = new URL(base)
  const socket = connect(Number(port), hostname)
  socket.on('error', () => {})
  socket.write(`PUT /v1/blobs/${one.sha256}?offset=0&size=${one.size} HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer ${ipad.token}\r\nContent-Length: ${one.size}\r\n\r\n`)
  socket.write(one.bytes.subarray(0, 1000))
  await new Promise(resolve => setTimeout(resolve, 200))
  await ipad.upload([one])
  is(await ipad.ask('HEAD', `/v1/blobs/${one.sha256}`), 200)
  socket.destroy()
})

test('a file that doesn’t match its hash starts again', async t => {
  const { paired } = await serve(t)
  const ipad = await paired(), good = fill(1000), bad = { ...good, bytes: fill(1000, 5).bytes }
  is(await ipad.piece(bad, 0), 422, 'hash')
  assert.equal(is(await ipad.ask('POST', '/v1/blobs/missing', { json: { blobs: [blob(good)] } }), 200).missing[0].offset, 0)
  assert.equal(is(await ipad.piece(good, 0), 200).done, true)
})

test('an empty file, one too long and pieces too large', async t => {
  const { paired } = await serve(t)
  const ipad = await paired(), empty = file('')
  assert.equal(await ipad.upload([empty]), 1)
  assert.equal(is(await ipad.ask('GET', `/v1/blobs/${empty.sha256}`), 200).length, 0)
  const long = fill(2000)
  is(await ipad.ask('PUT', `/v1/blobs/${long.sha256}?offset=0&size=1000`, { bytes: long.bytes }), 400, 'invalid')
  assert.equal(is(await ipad.piece(long, 0), 200).done, true, 'none of the piece that was too long was kept')
  const huge = fill(6 * MB)
  is(await ipad.piece(huge, 0, 5 * MB), 413, 'too_large')
  is(await ipad.ask('PUT', `/v1/blobs/${huge.sha256}?offset=9&size=3`, { bytes: Buffer.alloc(0) }), 400, 'invalid')
  is(await ipad.ask('PUT', `/v1/blobs/${huge.sha256}?offset=-1&size=3`, { bytes: Buffer.alloc(0) }), 400, 'invalid')
  is(await ipad.ask('PUT', `/v1/blobs/${huge.sha256}`, { bytes: Buffer.alloc(0) }), 400, 'invalid')
})

test('parts of a file, for a download that carries on', async t => {
  const { paired } = await serve(t)
  const ipad = await paired(), one = fill(1000)
  await ipad.upload([one])
  const get = (range: string) => ipad.ask('GET', `/v1/blobs/${one.sha256}`, { headers: { Range: range } })
  const part = await get('bytes=600-')
  assert.equal(part.headers.get('content-range'), 'bytes 600-999/1000')
  assert.ok(is(part, 206).equals(one.bytes.subarray(600)))
  assert.ok(is(await get('bytes=0-9'), 206).equals(one.bytes.subarray(0, 10)))
  assert.ok(is(await get('bytes=-10'), 206).equals(one.bytes.subarray(990)))
  assert.equal(is(await get('bytes=0-1,5-6'), 200).length, 1000)
  is(await get('bytes=1000-'), 416, 'range')
})

test('only a real picture is served as one', async t => {
  const { paired } = await serve(t)
  const ipad = await paired(), page = file('<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>'), png = file(Buffer.from('\x89PNG\r\n\x1a\nrest', 'latin1'))
  await ipad.upload([page, png])
  const served = await ipad.ask('GET', `/v1/blobs/${page.sha256}`)
  assert.equal(served.headers.get('content-type'), 'application/octet-stream')
  assert.equal(served.headers.get('content-disposition'), 'attachment')
  assert.equal(served.headers.get('x-content-type-options'), 'nosniff')
  assert.match(served.headers.get('content-security-policy')!, /sandbox/)
  assert.equal((await ipad.ask('GET', `/v1/blobs/${png.sha256}`)).headers.get('content-type'), 'image/png')
})

// MARK: Notebooks

test('a view is stored once its files are, and read back as it was sent', async t => {
  const { paired } = await serve(t)
  const ipad = await paired(), id = randomUUID(), page = randomUUID(), picture = fill(5000)
  const sent = { ...view([{ id: page, text: 'x = 2', picture }]), later: { field: true } }
  const refused = is(await ipad.put(`/v1/notebooks/${id}/view`, sent), 409, 'missing_blobs')
  assert.deepEqual(refused.missing, [{ sha256: picture.sha256, offset: 0 }])
  await ipad.upload([picture])
  const { rev } = is(await ipad.put(`/v1/notebooks/${id}/view`, sent), 200)
  assert.equal(rev, 1)
  const read = await ipad.ask('GET', `/v1/notebooks/${id}/view`)
  assert.deepEqual(is(read, 200), sent)
  assert.equal(read.headers.get('etag'), '"1"')
  is(await ipad.ask('GET', `/v1/notebooks/${id}/view`, { headers: { 'If-None-Match': '"1"' } }), 304)
  is(await ipad.ask('GET', `/v1/notebooks/${id}/backup`), 404, 'not_found')
  const backup = { schemaVersion: 2, modifiedAt: NOW, files: { 'manifest.json': blob(picture), 'ink/a.pkdrawing': blob(picture) } }
  assert.equal(is(await ipad.put(`/v1/notebooks/${id.toUpperCase()}/backup`, backup), 200).rev, 2)
  assert.deepEqual(is(await ipad.ask('GET', `/v1/notebooks/${id}/backup`), 200), backup)
  assert.deepEqual(is(await ipad.ask('GET', '/v1/changes?since=0'), 200), { rev: 2, notebooks: [{ id, viewRev: 1, backupRev: 2, deleted: false }], libraryRev: 0 })
  assert.deepEqual(is(await ipad.ask('GET', '/v1/changes?since=2'), 200).notebooks, [])
  assert.equal(is(await ipad.ask('GET', '/v1/changes?since=99'), 200).notebooks.length, 1, 'a number from before a reset starts over')
})

test('two iPads don’t write over each other', async t => {
  const { paired } = await serve(t)
  const one = await paired('One'), two = await paired('Two'), id = randomUUID(), path = `/v1/notebooks/${id}/view`
  const { rev } = is(await one.put(path, view([])), 200)
  is(await two.put(path, view([], { title: 'Mine' })), 412, 'conflict')
  is(await two.put(path, view([], { title: 'Mine' }), rev + 5), 412, 'conflict')
  const next = is(await two.put(path, view([], { title: 'Mine' }), rev), 200).rev
  const conflict = is(await one.put(path, view([], { title: 'Older' }), rev), 412, 'conflict')
  assert.deepEqual(conflict, { error: 'conflict', message: conflict.message, rev: next, device: { id: two.id, name: 'Two' } })
  assert.equal(is(await two.put(path, view([], { title: 'Mine' }), rev), 200).rev, next, 'the same commit again, its answer lost, is no conflict')
  is(await one.ask('PUT', path, { json: view([]) }), 428, 'precondition_required')
  is(await one.ask('PUT', path, { json: view([]), headers: { 'If-Match': 'later' } }), 400)
})

test('the same from another iPad is no new revision', async t => {
  const { paired } = await serve(t)
  const one = await paired('One'), two = await paired('Two'), id = randomUUID(), path = `/v1/notebooks/${id}/backup`, ink = fill(100)
  await one.upload([ink])
  const backup = { schemaVersion: 2, modifiedAt: NOW, files: { 'manifest.json': blob(ink) } }
  const { rev } = is(await one.put(path, backup), 200)
  // Restored from here, so it knows of no revision yet.
  assert.equal(is(await two.put(path, backup), 200).rev, rev)
  assert.equal(is(await two.put(path, backup, rev), 200).rev, rev)
  assert.equal(is(await one.ask('GET', '/v1/hello'), 200).rev, rev)
  is(await one.put(path, { ...backup, modifiedAt: '2027-01-06T15:42:00Z' }, rev), 200)
})

test('a deleted notebook can come back for 30 days, and then is gone', async t => {
  const { paired, store } = await serve(t)
  const ipad = await paired(), id = randomUUID(), picture = fill(3000)
  await ipad.upload([picture])
  const viewed = is(await ipad.put(`/v1/notebooks/${id}/view`, view([{ id: randomUUID(), picture, text: 'parabola' }])), 200).rev
  const backed = is(await ipad.put(`/v1/notebooks/${id}/backup`, { schemaVersion: 2, files: { 'manifest.json': blob(picture) } }), 200).rev
  is(await ipad.ask('DELETE', `/v1/notebooks/${id}`), 428)
  is(await ipad.ask('DELETE', `/v1/notebooks/${id}`, { headers: { 'If-Match': '"77"' } }), 412, 'conflict')
  const { rev } = is(await ipad.ask('DELETE', `/v1/notebooks/${id}`, { headers: { 'If-Match': `"${backed}"` } }), 200)
  assert.equal(is(await ipad.ask('DELETE', `/v1/notebooks/${id}`, { headers: { 'If-Match': `"${backed}"` } }), 200).rev, rev)
  assert.deepEqual(is(await ipad.ask('GET', '/v1/changes?since=0'), 200).notebooks, [{ id, viewRev: 0, backupRev: 0, deleted: true }])
  is(await ipad.ask('GET', `/v1/notebooks/${id}/view`), 404)
  assert.equal(store.search('parabola').length, 0)

  const said: string[] = []
  assert.equal(await run(['restore', id], store, line => said.push(line)), 0)
  assert.equal(store.search('parabola').length, 1)
  is(await ipad.ask('GET', `/v1/notebooks/${id}/view`), 200)
  is(await ipad.ask('GET', `/v1/notebooks/${id}/backup`), 200)
  assert.ok(viewed < rev)

  const now = store.changes(0).notebooks[0].viewRev
  is(await ipad.ask('DELETE', `/v1/notebooks/${id}`, { headers: { 'If-Match': `"${now}"` } }), 200)
  store.db.exec(`UPDATE docs SET ended = ended - ${29 * 86_400_000}; UPDATE blobs SET touched = 1`)
  store.clean()
  is(await ipad.ask('GET', `/v1/blobs/${picture.sha256}`), 200)
  store.db.exec(`UPDATE docs SET ended = ended - ${2 * 86_400_000}`)
  assert.deepEqual(store.clean(), { revisions: 4, files: 1 })
  is(await ipad.ask('GET', `/v1/blobs/${picture.sha256}`), 404)
  assert.equal(store.changes(0).notebooks[0].deleted, true, 'a desktop that was off for months still hears of it')
  is(await ipad.put(`/v1/notebooks/${id}/view`, view([])), 200)
})

test('an edit wins over a deletion elsewhere', async t => {
  const { paired } = await serve(t)
  const ipad = await paired(), path = `/v1/notebooks/${randomUUID()}/view`
  const { rev } = is(await ipad.put(path, view([])), 200)
  is(await ipad.ask('DELETE', path.replace('/view', ''), { headers: { 'If-Match': String(rev) } }), 200)
  is(await ipad.put(path, view([], { title: 'Edited' }), rev), 200)
  assert.equal(is(await ipad.ask('GET', path), 200).title, 'Edited')
})

test('a purge leaves nothing behind but what others share', async t => {
  const { paired, store, data, stop } = await serve(t)
  const ipad = await paired(), locked = randomUUID(), other = randomUUID(), own = fill(4000, 3), shared = fill(4000, 9)
  await ipad.upload([own, shared])
  const path = `/v1/notebooks/${locked}/view`
  const { rev } = is(await ipad.put(path, view([{ id: randomUUID(), text: 'diaryentryone', picture: own }], { title: 'Diary' })), 200)
  is(await ipad.put(path, view([{ id: randomUUID(), text: 'diaryentrytwo', picture: shared }], { title: 'Diary' }), rev), 200)
  is(await ipad.put(`/v1/notebooks/${other}/view`, view([{ id: randomUUID(), picture: shared }])), 200)
  is(await ipad.ask('DELETE', `/v1/notebooks/${locked}?purge=1`), 200)
  is(await ipad.ask('GET', `/v1/blobs/${own.sha256}`), 404)
  is(await ipad.ask('GET', `/v1/blobs/${shared.sha256}`), 200)
  assert.equal(store.history(locked).length, 0)
  assert.equal(store.search('diaryentrytwo').length, 0)
  is(await ipad.ask('DELETE', `/v1/notebooks/${locked}?purge=1`), 200)
  is(await ipad.ask('DELETE', `/v1/notebooks/${randomUUID()}?purge=1`), 404)
  assert.ok(!existsSync(join(data, 'blobs', own.sha256.slice(0, 2), own.sha256)))
  await stop()
  const kept = readdirSync(data).filter(name => name.startsWith('notes.')).map(name => readFileSync(join(data, name), 'latin1')).join('')
  assert.ok(!/diaryentry|Diary/.test(kept), 'not in the database, its index or its log')
})

test('a purge also takes the library’s old revisions, which can name what was in the notebook', async t => {
  const { paired, data, stop } = await serve(t)
  const ipad = await paired(), locked = randomUUID(), other = randomUUID(), clip = fill(4000, 3), kept = fill(4000, 9)
  await ipad.upload([clip, kept])
  const mistake = (notebookID: string, answer: string, picture: typeof clip) => ({ id: randomUUID(), notebookID, answer, image: image(picture) })
  const stays = mistake(other, 'staysanswer', kept)
  is(await ipad.put(`/v1/notebooks/${locked}/view`, view([{ id: randomUUID() }])), 200)
  const first = is(await ipad.put('/v1/library', { mistakes: [mistake(locked, 'secretanswerone', clip), stays] }), 200)
  const second = is(await ipad.put('/v1/library', { mistakes: [mistake(locked, 'secretanswertwo', clip), stays] }, first.rev), 200)
  is(await ipad.ask('DELETE', `/v1/notebooks/${locked}?purge=1`), 200)
  is(await ipad.put('/v1/library', { mistakes: [stays] }, second.rev), 200)
  is(await ipad.ask('GET', `/v1/blobs/${clip.sha256}`), 404)
  is(await ipad.ask('GET', `/v1/blobs/${kept.sha256}`), 200)
  await stop()
  const left = readdirSync(data).filter(name => name.startsWith('notes.')).map(name => readFileSync(join(data, name), 'latin1')).join('')
  assert.ok(!/secretanswer/.test(left))
  assert.ok(/staysanswer/.test(left))
})

test('a purge takes what the library says of a notebook that never came', async t => {
  const { paired, store, data, stop } = await serve(t)
  const ipad = await paired(), locked = randomUUID(), clip = fill(4000, 3)
  const library = (...answers: string[]) => ({ mistakes: answers.map(answer => ({ id: randomUUID(), notebookID: locked, answer, image: image(clip) })) })
  await ipad.upload([clip])
  const first = is(await ipad.put('/v1/library', library('secretanswerone')), 200)
  const second = is(await ipad.put('/v1/library', library('secretanswertwo'), first.rev), 200)
  is(await ipad.ask('DELETE', `/v1/notebooks/${locked}`, { headers: { 'If-Match': '"1"' } }), 404)
  is(await ipad.ask('DELETE', `/v1/notebooks/${locked}?purge=1`), 404, 'not_found')
  assert.equal(store.history('library').length, 1, 'the 404 brings nothing back')
  const third = is(await ipad.put('/v1/library', {}, second.rev), 200)
  assert.equal(store.history('library').length, 1)
  is(await ipad.ask('GET', `/v1/blobs/${clip.sha256}`), 404)

  // Sent, purged, unlocked and locked again before its turn came.
  is(await ipad.put(`/v1/notebooks/${locked}/view`, view([])), 200)
  is(await ipad.ask('DELETE', `/v1/notebooks/${locked}?purge=1`), 200)
  await ipad.upload([clip])
  const fourth = is(await ipad.put('/v1/library', library('secretanswerthree'), third.rev), 200)
  is(await ipad.ask('DELETE', `/v1/notebooks/${locked}?purge=1`), 200)
  is(await ipad.put('/v1/library', {}, fourth.rev), 200)
  is(await ipad.ask('GET', `/v1/blobs/${clip.sha256}`), 404)
  await stop()
  const left = readdirSync(data).filter(name => name.startsWith('notes.')).map(name => readFileSync(join(data, name), 'latin1')).join('')
  assert.ok(!/secretanswer/.test(left))
})

test('a purge takes pages and half files no list names yet, but not one that is arriving', async t => {
  const { paired, base, data, store } = await serve(t)
  const ipad = await paired(), id = randomUUID(), page = fill(4000, 3), kept = fill(4000, 9), half = fill(5 * MB, 11), arriving = fill(3 * MB, 13)
  await ipad.upload([page, kept])
  is(await ipad.put(`/v1/notebooks/${randomUUID()}/view`, view([{ id: randomUUID(), picture: kept }])), 200)
  is(await ipad.piece(half, 0), 200)
  // The clock was an hour ahead when it came.
  store.db.exec(`UPDATE blobs SET touched = touched + 3600000 WHERE sha256 = '${page.sha256}'`)
  const { hostname, port } = new URL(base), socket = connect(Number(port), hostname)
  let answer = ''
  socket.on('data', piece => { answer += piece }).on('error', () => {})
  socket.write(`PUT /v1/blobs/${arriving.sha256}?offset=0&size=${arriving.size} HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer ${ipad.token}\r\nContent-Length: ${arriving.size}\r\nConnection: close\r\n\r\n`)
  socket.write(arriving.bytes.subarray(0, 1000))
  await new Promise(resolve => setTimeout(resolve, 200))
  is(await ipad.ask('DELETE', `/v1/notebooks/${id}?purge=1`), 404)
  is(await ipad.ask('GET', `/v1/blobs/${page.sha256}`), 404)
  is(await ipad.ask('GET', `/v1/blobs/${kept.sha256}`), 200)
  assert.deepEqual(readdirSync(join(data, 'partial')), [arriving.sha256])
  await new Promise<void>(resolve => { socket.on('close', () => resolve()); socket.write(arriving.bytes.subarray(1000)) })
  assert.match(answer, /"done":true/)
  // What was still to be named is asked for again.
  assert.equal(is(await ipad.piece(half, 4 * MB), 409, 'offset').offset, 0)
  is(await ipad.put(`/v1/notebooks/${id}/view`, view([{ id: randomUUID(), picture: page }])), 409, 'missing_blobs')
})

test('files wait a day for the list that names them, and used ones stay', async t => {
  const { paired, store } = await serve(t)
  const ipad = await paired(), loose = fill(100, 3), used = fill(100, 5)
  await ipad.upload([loose, used])
  is(await ipad.put('/v1/library', { mistakes: [{ id: randomUUID(), image: image(used) }] }), 200)
  assert.equal(store.clean().files, 0)
  store.db.exec('UPDATE blobs SET touched = 1')
  await ipad.ask('POST', '/v1/blobs/missing', { json: { blobs: [blob(loose)] } })
  assert.equal(store.clean().files, 0, 'asking about it starts the day again')
  store.db.exec('UPDATE blobs SET touched = 1')
  assert.equal(store.clean().files, 1)
  is(await ipad.ask('GET', `/v1/blobs/${used.sha256}`), 200)
  is(await ipad.ask('GET', `/v1/blobs/${loose.sha256}`), 404)
})

test('a full server says so, and gives up old revisions before it refuses new notes', async t => {
  const { paired, store } = await serve(t, { limit: 3 * MB })
  const ipad = await paired(), path = `/v1/notebooks/${randomUUID()}/view`, page = randomUUID()
  const [first, second, third] = [fill(MB, 3), fill(MB, 5), fill(MB, 9)]
  is(await ipad.piece(fill(4 * MB), 0), 507, 'full')
  await ipad.upload([first])
  const one = is(await ipad.put(path, view([{ id: page, picture: first }])), 200).rev
  await ipad.upload([second])
  is(await ipad.put(path, view([{ id: page, picture: second }]), one), 200)
  is(await ipad.piece(third, 0), 507, 'full')
  is(await ipad.ask('GET', '/v1/hello'), 200)
  store.db.exec(`UPDATE docs SET ended = ended - ${2 * 86_400_000}; UPDATE blobs SET touched = 1`)
  is(await ipad.piece(third, 0), 200)
  is(await ipad.ask('GET', `/v1/blobs/${first.sha256}`), 404)
  is(await ipad.ask('GET', `/v1/blobs/${second.sha256}`), 200)
  is(await ipad.piece(fill(MB, 11), 0), 507, 'full')
})

test('nothing is given up for what would be refused all the same', async t => {
  const { paired, store } = await serve(t, { limit: 3 * MB })
  const ipad = await paired(), id = randomUUID(), path = `/v1/notebooks/${id}/view`
  let rev: number | null = null
  for (let i = 0; i < 25; i++) rev = is(await ipad.put(path, view([{ id: randomUUID(), text: `line ${i}` }]), rev), 200).rev
  const [spare, loose] = [fill(MB, 3), fill(MB, 5)]
  await ipad.upload([spare])
  const last = view([{ id: randomUUID(), picture: spare }])
  rev = is(await ipad.put(path, last, rev), 200).rev
  rev = is(await ipad.put(path, view([]), rev), 200).rev
  store.db.exec(`UPDATE docs SET ended = ended - ${2 * 86_400_000}; UPDATE blobs SET touched = 1`)
  const before = store.history(id).length
  assert.equal(before, 27)

  // Bigger than all there is.
  is(await ipad.piece(fill(4 * MB, 7), 0), 507, 'full')
  assert.equal(store.history(id).length, before)
  // The disk is full of something else, and rows in the database give it nothing back.
  store.config.reserve = 1e18
  is(await ipad.put(path, view([], { title: 'Small' }), rev), 507, 'full')
  assert.equal(store.history(id).length, before)
  store.config.reserve = 0
  is(await ipad.ask('GET', `/v1/blobs/${spare.sha256}`), 200)

  // A file nothing refers to goes before any revision does.
  await ipad.upload([loose])
  store.db.exec('UPDATE blobs SET touched = 1')
  is(await ipad.piece(fill(MB, 9), 0), 200)
  is(await ipad.ask('GET', `/v1/blobs/${loose.sha256}`), 404)
  assert.equal(store.history(id).length, before)
  // And then the revisions, when that is enough.
  store.db.exec(`UPDATE blobs SET touched = ${Date.now()} WHERE sha256 != '${spare.sha256}'`)
  is(await ipad.piece(fill(MB, 11), 0), 200)
  assert.ok(store.history(id).length < before)
  is(await ipad.ask('GET', `/v1/blobs/${spare.sha256}`), 404)
})

test('a disk that is nearly full counts as full', async t => {
  const { paired } = await serve(t, { reserve: 1e18 })
  const ipad = await paired()
  assert.equal(is(await ipad.ask('GET', '/v1/hello'), 200).free, 0)
  is(await ipad.piece(fill(10), 0), 507, 'full')
})

test('the library, and starting it with If-Match 0', async t => {
  const { paired } = await serve(t)
  const ipad = await paired(), course = randomUUID(), folders = fill(50)
  is(await ipad.ask('GET', '/v1/library'), 404)
  const library = {
    courses: [{ id: course, name: 'Calculus', color: 'cobalt', parentID: null, order: 0 }],
    homework: [{ id: randomUUID(), courseID: course, title: 'p. 84 #1-9', due: '2027-01-08', doneAt: null, notebookID: null, pageID: null }],
    mistakes: [{ id: randomUUID(), courseID: course, notebookID: null, pageID: null, latex: 'x^2=4', answer: '$$x = \\pm 2$$', reason: 'careless', createdAt: NOW, due: '2027-01-06', image: null }],
    files: { 'folders.json': blob(folders) },
  }
  await ipad.upload([folders])
  const { rev } = is(await ipad.put('/v1/library', library, 0), 200)
  assert.deepEqual(is(await ipad.ask('GET', '/v1/library'), 200), library)
  is(await ipad.put('/v1/library', library, 0), 200)
  is(await ipad.put('/v1/library', { ...library, homework: [] }, 0), 412, 'conflict')
  assert.equal(is(await ipad.ask('GET', '/v1/changes?since=0'), 200).libraryRev, rev)
})

// MARK: Hostile requests

test('lists that are wrong are refused before anything is stored', async t => {
  const { paired, store } = await serve(t)
  const ipad = await paired(), id = randomUUID(), page = { id: randomUUID(), number: 1, width: 1, height: 1 }
  const bad: unknown[] = [null, [], 'x', {}, { title: 5 }, view([{ id: 'not-an-id' }]), view([], { deletedAt: 'yesterday' }), view([], { pages: {} }), view([], { tags: [1] }),
    view([], { pages: [{ ...page, width: 'wide' }] }), view([], { pages: [{ ...page, image: { sha256: '../../etc/passwd', size: 1, type: 'image/png' } }] }),
    view([], { pages: [{ ...page, image: { sha256: 'a'.repeat(64), size: -1, type: 'image/png' } }] }),
    view([], { pages: [{ ...page, image: { sha256: 'a'.repeat(64), size: 1, type: 'text/html' } }] }), view([], { cards: [{ id: randomUUID(), due: '2027-99-99' }] })]
  for (const body of bad) is(await ipad.put(`/v1/notebooks/${id}/view`, body), 400, 'invalid')
  const files = (path: string) => ({ schemaVersion: 2, files: JSON.parse(`{${JSON.stringify(path)}:{"sha256":"${'a'.repeat(64)}","size":1}}`) })
  for (const path of ['', '/etc/passwd', '../x', 'a/../../x', 'a//b', './a', 'a/', 'a\\b', 'a\u0000b', 'a\nb', 'x'.repeat(501)]) {
    is(await ipad.put(`/v1/notebooks/${id}/backup`, files(path)), 400, 'invalid')
  }
  is(await ipad.put(`/v1/notebooks/${id}/backup`, files('__proto__')), 409, 'missing_blobs')
  const deep = Buffer.from(`{"title":"x","deep":${'['.repeat(200_000)}${']'.repeat(200_000)}}`)
  is(await ipad.ask('PUT', `/v1/notebooks/${id}/view`, { bytes: deep, headers: { 'If-None-Match': '*' } }), 400, 'invalid')
  is(await ipad.ask('PUT', `/v1/notebooks/${id}/view`, { bytes: Buffer.from('{"title":"\xff"}', 'latin1'), headers: { 'If-None-Match': '*' } }), 400, 'invalid')
  assert.equal(store.rev, 0)
})

test('odd addresses and methods', async t => {
  const { base, paired } = await serve(t)
  const ipad = await paired()
  is(await ipad.ask('GET', '/v2/hello'), 426, 'update_needed')
  is(await ipad.ask('POST', '/v1/hello'), 405, 'method')
  is(await ipad.ask('GET', '/v1/blobs/..%2f..%2fnotes.sqlite'), 405)
  is(await ipad.ask('PUT', `/v1/blobs/..%2f..%2fnotes.sqlite?size=1`), 400, 'invalid')
  for (const path of ['/..%2f..%2fetc/passwd', '/src/main.ts', '/notes.sqlite', '/%', '/sw.js/', '/v1/', '/constructor']) is(await ipad.ask('GET', path), 404)
  // A path a browser would tidy up is sent as it is.
  const raw = (line: string) => new Promise<string>((resolve, reject) => {
    const { hostname, port } = new URL(base), socket = connect(Number(port), hostname, () => socket.write(`${line} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n`))
    let text = ''
    socket.on('data', piece => { text += piece }).on('end', () => resolve(text)).on('error', reject)
  })
  assert.match(await raw('GET /../../../etc/passwd'), /^HTTP\/1.1 404/)
  assert.match(await raw('GET http://other.example/'), /^HTTP\/1.1 400/)
  assert.match(await raw('GET //other.example/x'), /^HTTP\/1.1 404/)
  is(await ipad.ask('GET', '/healthz'), 200)
})

test('searching finds every kind of thing, and hostile words are only words', async t => {
  const { paired, base, store } = await serve(t)
  const ipad = await paired(), id = randomUUID(), page = randomUUID(), recording = randomUUID(), mistake = randomUUID(), homework = randomUUID()
  const text = 'Completing the square: <img src=x onerror=alert(1)> \u0001gives\u0002 the vertex of a parabole élégante'
  is(await ipad.put(`/v1/notebooks/${id}/view`, view([{ id: page, text }], { title: 'Vertex form', recordings: [{ id: recording, title: 'Lesson', duration: 61.5, text: 'today the vertex' }] })), 200)
  is(await ipad.put('/v1/library', { mistakes: [{ id: mistake, notebookID: id, latex: 'y=(x-1)^2', answer: 'the vertex is (1, 0)', reason: 'method' }], homework: [{ id: homework, title: 'Vertex worksheet' }] }), 200)
  const { ask } = await desktop(base, store.makeCode())
  const search = async (query: string) => is(await ask('POST', '/viewer/search', { query }), 200).results as { kind: string; id: string; snippet: { text: string; hit: boolean }[] }[]
  assert.deepEqual((await search('verte')).map(found => [found.kind, found.id]), [['notebook', id], ['page', page], ['recording', recording], ['mistake', mistake], ['homework', homework]])
  const [found] = await search('elegante square')
  assert.deepEqual(found.snippet.filter(part => part.hit).map(part => part.text), ['square', 'élégante'])
  assert.ok(found.snippet.every(part => !/[\u0001\u0002]/.test(part.text)))
  for (const query of ['"', '*', 'NEAR(', 'text:x', "'; DROP TABLE docs; --", 'a AND', '-', '^x', '\u0000', '('.repeat(500), 'NOT vertex OR']) await search(query)
  assert.equal((await search('  ')).length, 0)
  is(await ipad.put(`/v1/notebooks/${id}/view`, view([{ id: page, text }], { deletedAt: NOW }), 1), 200)
  assert.ok((await search('vertex')).every(found => found.kind === 'mistake' || found.kind === 'homework'), 'not in Recently Deleted')
})

// MARK: The viewer

test('a desktop is paired by cookie, and can only read', async t => {
  const { base, store, paired } = await serve(t)
  const ipad = await paired('Red iPad'), id = randomUUID()
  is(await ipad.put(`/v1/notebooks/${id}/view`, view([])), 200)
  is(await ipad.put(`/v1/notebooks/${id}/backup`, { schemaVersion: 2, files: {} }), 200)
  const { setting, ask, cookie, paired: answer } = await desktop(base, store.makeCode())
  assert.match(setting, /^__Host-notes=[\w-]{43}; Path=\/; Max-Age=\d+; HttpOnly; Secure; SameSite=Strict$/)
  assert.ok(!(await answer.text()).includes(cookie.split('=')[1]), 'the page never sees the token')
  const changes = is(await ask('GET', '/viewer/changes?since=0'), 200)
  assert.equal(changes.notebooks.length, 1)
  assert.equal(changes.ipad.name, 'Red iPad')
  assert.ok(Date.parse(changes.ipad.sentAt) > 0)
  is(await ask('GET', `/v1/notebooks/${id}/view`), 200)
  is(await ask('GET', `/v1/notebooks/${id}/backup`), 403, 'forbidden')
  is(await ask('PUT', '/v1/library', {}), 403, 'forbidden')
  is(await ask('DELETE', `/v1/notebooks/${id}?purge=1`), 403, 'forbidden')
  is(await ask('POST', '/viewer/search', { query: 'x' }, { 'Sec-Fetch-Site': 'cross-site' }), 403)
  is(await ask('POST', '/viewer/leave', {}, { 'Content-Type': 'text/plain' }), 403)
  is(await ipad.ask('GET', '/viewer/changes'), 403)
  is(await ask('POST', '/viewer/leave', {}), 200)
  is(await ask('GET', '/viewer/changes'), 401, 'unauthorized')
})

test('a waiting viewer hears of a change at once, and of being revoked', async t => {
  const { base, store, paired } = await serve(t)
  const ipad = await paired(), { ask } = await desktop(base, store.makeCode())
  const started = Date.now(), waiting = ask('GET', '/viewer/changes?since=0&wait=20')
  await new Promise(resolve => setTimeout(resolve, 150))
  is(await ipad.put('/v1/library', {}), 200)
  assert.equal(is(await waiting, 200).libraryRev, 1)
  assert.ok(Date.now() - started < 5000)
  const viewer = store.devices().find(device => device.kind === 'viewer')!
  const again = ask('GET', '/viewer/changes?since=1&wait=1')
  await new Promise(resolve => setTimeout(resolve, 150))
  store.revoke(viewer.id)
  is(await again, 401)
})

test('the viewer’s own files come with a strict policy', async t => {
  const { base } = await serve(t)
  const page = await fetch(`${base}/`)
  const policy = page.headers.get('content-security-policy')!
  assert.match(policy, /default-src 'none'/)
  assert.ok(!/unsafe|https?:|\*/.test(policy))
  const html = await page.text()
  assert.ok(!/<script(?![^>]*src=)|\son\w+=|style=|https?:\/\//.test(html), 'nothing written into the page or from elsewhere')
  // Any request counts as being heard from, one from an iPad whose notes were all refused too.
  assert.match(await (await fetch(`${base}/app.js`)).text(), /iPad last connected/)
  const worker = await (await fetch(`${base}/sw.js`)).text()
  const files = JSON.parse(/const FILES = (\[.*\])/.exec(worker)![1]) as string[]
  assert.ok(files.length > 5)
  for (const path of files) assert.equal((await fetch(base + path)).status, 200, path)
  assert.equal((await fetch(`${base}/`, { headers: { 'If-None-Match': page.headers.get('etag')! } })).status, 304)
})

// MARK: The admin command and restarts

test('the admin command', async t => {
  const { base, store, paired } = await serve(t)
  const out: string[] = [], admin = (...args: string[]) => run(args, store, line => out.push(line))
  await admin('pair')
  is(await new IPad(base, randomUUID()).pair(out[0]), 200)
  const ipad = await paired('Blue iPad'), picture = fill(500), id = randomUUID(), sent = view([{ id: randomUUID(), picture }])
  await ipad.upload([picture])
  is(await ipad.put(`/v1/notebooks/${id}/view`, sent), 200)
  for (const command of ['devices', 'notebooks', 'space', 'help']) assert.equal(await admin(command), 0)
  assert.ok(out.some(line => line.includes('Blue iPad')) && out.some(line => line.includes('Unit 3')))
  assert.ok(!out.some(line => line.includes(ipad.token)))
  await assert.rejects(admin('revoke', 'nonsense'))
  assert.equal(await admin('check'), 0)
  rmSync(join(store.config.data, 'blobs', picture.sha256.slice(0, 2), picture.sha256))
  assert.equal(await admin('check'), 1)
  is(await ipad.ask('GET', `/v1/blobs/${picture.sha256}`), 404, 'not_found')
  const known = store.server.id
  assert.equal(await admin('check', '--drop'), 0)
  assert.notEqual(store.server.id, known, 'by which the iPad knows to offer everything again')
  is(await ipad.put(`/v1/notebooks/${id}/view`, sent), 409, 'missing_blobs')
  assert.equal(await ipad.upload([picture]), 1)
  assert.equal(is(await ipad.put(`/v1/notebooks/${id}/view`, sent), 200).rev, 1, 'and nothing is stored twice for it')
  const dropped = is(await ipad.ask('GET', '/v1/hello'), 200).server.id
  assert.equal(await admin('check', '--drop'), 0)
  assert.equal(store.server.id, dropped, 'nothing was damaged')
  assert.equal(await admin('renew'), 0)
  assert.notEqual(is(await ipad.ask('GET', '/v1/hello'), 200).server.id, dropped)
  assert.equal(await admin('revoke', ipad.id), 0)
  is(await ipad.ask('GET', '/v1/hello'), 401)
  assert.equal(await admin('nonsense'), 1)
})

// MARK: PDFs from a desktop

const pdf = (size = 2000, seed = 3) => { const bytes = fill(size, seed).bytes; bytes.write('%PDF-1.7'); return file(bytes) }

async function post(desk: Awaited<ReturnType<typeof desktop>>, paper: File, more: Record<string, unknown> = {}) {
  const id = randomUUID()
  for (let at = 0; at < paper.size; at += 4 * MB) {
    const sent = await fetch(`${desk.base}/viewer/files/${paper.sha256}?offset=${at}&size=${paper.size}`, {
      method: 'PUT', body: paper.bytes.subarray(at, at + 4 * MB) as BodyInit, headers: { Cookie: desk.cookie, 'Sec-Fetch-Site': 'same-origin', 'Content-Type': 'application/octet-stream' } })
    assert.equal(sent.status, 200, await sent.text())
  }
  return { id, reply: await desk.ask('POST', '/viewer/inbox', { id, name: 'Worksheet 4', courseID: null, ...blob(paper), ...more }) }
}

test('a PDF goes from a desktop to one iPad, once', async t => {
  const { base, store, paired } = await serve(t)
  const desk = await desktop(base, store.makeCode()), ipad = await paired(), other = await paired('Other iPad')
  const paper = pdf(5 * MB), courseID = randomUUID()
  assert.deepEqual(is(await ipad.ask('POST', '/v1/inbox/take'), 200), { files: [] })
  const { id, reply } = await post(desk, paper, { courseID: courseID.toUpperCase(), name: ' Unit 3\n review ' })
  is(reply, 200)
  is(await desk.ask('POST', '/viewer/inbox', { id, name: 'Again', ...blob(paper) }), 200)

  const files = [{ id, name: 'Unit 3 review', courseID, ...blob(paper) }]
  assert.deepEqual(is(await ipad.ask('POST', '/v1/inbox/take'), 200), { files })
  assert.deepEqual(is(await ipad.ask('POST', '/v1/inbox/take'), 200), { files }, 'handed out again until it is done')
  assert.deepEqual(is(await other.ask('POST', '/v1/inbox/take'), 200), { files: [] }, 'one iPad brings it in, not two')
  assert.ok((await ipad.ask('GET', `/v1/blobs/${paper.sha256}`)).body.equals(paper.bytes))
  is(await ipad.ask('POST', `/v1/inbox/${id}/done`, { json: {} }), 200)
  is(await ipad.ask('POST', `/v1/inbox/${id}/done`, { json: {} }), 200)
  assert.deepEqual(is(await ipad.ask('POST', '/v1/inbox/take'), 200), { files: [] })

  const { sent } = is(await desk.ask('GET', '/viewer/changes'), 200)
  assert.deepEqual({ ...sent[0], sentAt: '', doneAt: '' }, { id, name: 'Unit 3 review', courseID, size: paper.size, sentAt: '', doneAt: '', problem: null })
  assert.ok(sent[0].doneAt)
  is(await ipad.ask('POST', `/v1/inbox/${randomUUID()}/done`, { json: {} }), 404)
  is(await ipad.ask('POST', `/v1/inbox/${id}/done`, { json: { problem: 'made up' } }), 400)
})

test('an iPad that waits hears of a PDF at once, and nothing else wakes it', async t => {
  const { base, store, paired } = await serve(t)
  const desk = await desktop(base, store.makeCode()), ipad = await paired()
  const waiting = ipad.ask('POST', '/v1/inbox/take?wait=20')
  is(await ipad.put('/v1/library', {}), 200)
  const { id } = await post(desk, pdf())
  const { files } = is(await waiting, 200)
  assert.deepEqual(files.map((file: { id: string }) => file.id), [id])
  const news = desk.ask('GET', `/viewer/changes?since=${store.rev}&wait=20`)
  is(await ipad.ask('POST', `/v1/inbox/${id}/done`, { json: { problem: 'locked' } }), 200)
  assert.equal(is(await news, 200).sent[0].problem, 'locked')
})

test('a desktop has the iPad sync at once, and hears how far it got', async t => {
  const { base, store, paired } = await serve(t)
  const desk = await desktop(base, store.makeCode()), ipad = await paired(), other = await paired('Other iPad')
  const news = async (n: number) => is(await desk.ask('GET', `/viewer/changes?since=${store.rev}&sync=${n}&wait=20`), 200).sync
  const first = is(await desk.ask('GET', '/viewer/changes'), 200).sync
  assert.deepEqual(first, { n: 0, id: null, state: 'none', problem: null })

  const waiting = ipad.ask('POST', '/v1/inbox/take?wait=20&sync=1'), hearing = news(0)
  assert.deepEqual(is(await desk.ask('POST', '/viewer/sync', {}), 200), { n: 1, isBusy: false, isOld: false })
  const id = is(await waiting, 200).sync as string
  // Told of at once, and of a step that was taken before it asked again.
  assert.equal((await hearing).id, id)
  assert.deepEqual(await news(1), { n: 2, id, state: 'heard', problem: null })
  assert.deepEqual(is(await other.ask('POST', '/v1/inbox/take?sync=1'), 200), { files: [] }, 'one iPad is enough')
  assert.deepEqual(is(await ipad.ask('POST', '/v1/inbox/take?sync=1'), 200), { files: [], sync: id }, 'told again until it is done')

  is(await other.ask('POST', `/v1/sync/${id}/done`, { json: {} }), 200)
  assert.equal(store.sync.state, 'heard', 'not the other’s to end')
  is(await ipad.ask('POST', `/v1/sync/${id}/done`, { json: { problem: 'made up' } }), 400)
  is(await ipad.ask('POST', `/v1/sync/${id}/done`, { json: { problem: 'busy' } }), 200)
  assert.deepEqual(await news(2), { n: 3, id, state: 'done', problem: 'busy' })
  assert.deepEqual(is(await ipad.ask('POST', '/v1/inbox/take?sync=1'), 200), { files: [] })
})

test('a sync asked for twice, too late, by a stranger or of an older app', async t => {
  let now = Date.now()
  const { base, store, paired } = await serve(t)
  t.mock.method(store as any, 'now', () => now)
  const desk = await desktop(base, store.makeCode()), ipad = await paired()
  const ask = async () => is(await desk.ask('POST', '/viewer/sync', {}), 200)
  assert.deepEqual(await ask(), { n: 1, isBusy: false, isOld: false })
  assert.equal((await ask()).n, 1, 'one that nobody took up does for both')
  assert.deepEqual(is(await ipad.ask('POST', '/v1/inbox/take'), 200), { files: [] }, 'an older app isn’t told what it can’t do')
  assert.ok((await ask()).isOld)
  const first = is(await ipad.ask('POST', '/v1/inbox/take?sync=1'), 200).sync as string
  assert.deepEqual(await ask(), { n: 3, isBusy: true, isOld: false }, 'something may have been written since')
  const second = store.sync.id as string
  is(await ipad.ask('POST', `/v1/sync/${first}/done`, { json: {} }), 200)
  assert.equal(store.sync.state, 'asked', 'the first says nothing of the second')
  assert.ok(!(await ask()).isBusy)
  assert.equal(is(await ipad.ask('POST', '/v1/inbox/take?sync=1'), 200).sync, second)
  assert.equal((await ask()).n, 5)
  now += 6 * 60_000
  assert.deepEqual(is(await ipad.ask('POST', '/v1/inbox/take?sync=1'), 200), { files: [] }, 'it has long sent everything by itself')
  assert.deepEqual(await ask(), { n: 6, isBusy: false, isOld: false }, 'nor is one that is long gone at work')

  is(await desk.ask('POST', '/viewer/sync', {}, { 'Sec-Fetch-Site': 'cross-site' }), 403)
  is(await ipad.ask('POST', '/viewer/sync', { json: {} }), 403)
  is(await desk.ask('POST', `/v1/sync/${second}/done`, {}), 403)
  // A page from before there was a sync waits as it always did.
  const waiting = desk.ask('GET', `/viewer/changes?since=${store.rev}&wait=20`)
  is(await ipad.put('/v1/library', {}), 200)
  assert.equal(is(await waiting, 200).rev, store.rev)
})

test('another iPad may bring a PDF in when the first never did', async t => {
  const { base, store, paired } = await serve(t)
  const desk = await desktop(base, store.makeCode()), ipad = await paired(), other = await paired()
  await post(desk, pdf())
  assert.equal(is(await ipad.ask('POST', '/v1/inbox/take'), 200).files.length, 1)
  store.db.exec('UPDATE inbox SET held = held - 900001')
  assert.equal(is(await other.ask('POST', '/v1/inbox/take'), 200).files.length, 1)
})

test('an iPad at work on its PDFs keeps them, and one whose notebook came is done', async t => {
  const { base, store, paired } = await serve(t)
  const desk = await desktop(base, store.makeCode()), ipad = await paired(), other = await paired(), papers = [pdf(2000), pdf(3000), pdf(4000)]
  const ids: string[] = []
  for (const paper of papers) ids.push((await post(desk, paper)).id)
  const late = () => store.db.exec('UPDATE inbox SET held = 1')
  const handed = async () => is(await other.ask('POST', '/v1/inbox/take'), 200).files.length
  assert.equal(is(await ipad.ask('POST', '/v1/inbox/take'), 200).files.length, 3)
  late()
  is(await ipad.ask('POST', `/v1/inbox/${ids[0]}/done`, { json: {} }), 200)
  assert.equal(await handed(), 0, 'finishing one holds the rest')
  late()
  await ipad.ask('GET', `/v1/blobs/${papers[1].sha256}`)
  assert.equal(await handed(), 0, 'fetching one does too')
  is(await ipad.put(`/v1/notebooks/${ids[1]}/view`, view([])), 200)
  late()
  assert.equal(await handed(), 1, 'the notebook of the second is here, so only the third is left')
  assert.ok(store.sent().find(({ id }) => id === ids[1])?.doneAt)
})

test('PDFs leave room for the notes, and a refused one is let go of', async t => {
  const { base, store, paired } = await serve(t, { limit: 8 * MB })
  const desk = await desktop(base, store.makeCode()), ipad = await paired(), first = pdf(3 * MB), second = pdf(3 * MB + 1), id = (await post(desk, first)).id
  const send = () => fetch(`${base}/viewer/files/${second.sha256}?size=${second.size}`, { method: 'PUT', body: second.bytes as BodyInit, headers: { Cookie: desk.cookie, 'Sec-Fetch-Site': 'same-origin', 'Content-Type': 'application/octet-stream' } })
  const refused = await send()
  assert.equal(refused.status, 507, 'it would fit, but only in the room kept for notes')
  await refused.arrayBuffer()
  is(await ipad.ask('POST', '/v1/inbox/take'), 200)
  is(await ipad.ask('POST', `/v1/inbox/${id}/done`, { json: { problem: 'locked' } }), 200)
  store.clean()
  assert.ok(!store.hasBlob(first.sha256))
})

test('a desktop can add PDFs and nothing else', async t => {
  const { base, store, paired } = await serve(t)
  const desk = await desktop(base, store.makeCode()), ipad = await paired(), paper = pdf()
  is((await post(desk, fill(3000))).reply, 422, 'not_pdf')
  is((await post(desk, paper, { id: 'x' })).reply, 400)
  is((await post(desk, paper, { courseID: 'x' })).reply, 400)
  is((await post(desk, paper, { size: 1 })).reply, 400)
  is(await desk.ask('POST', '/viewer/inbox', { id: randomUUID(), name: 'x', ...blob(pdf(10_000)) }), 409, 'missing_blobs')
  const put = (query: string, headers: Record<string, string>) => fetch(`${base}/viewer/files/${paper.sha256}?${query}`, { method: 'PUT', body: 'x', headers: { Cookie: desk.cookie, 'Content-Type': 'application/octet-stream', ...headers } })
  assert.equal((await put(`size=${201 * MB}`, { 'Sec-Fetch-Site': 'same-origin' })).status, 413)
  assert.equal((await put('size=9', { 'Sec-Fetch-Site': 'cross-site' })).status, 403)
  assert.equal((await put('size=9', { 'Content-Type': 'text/plain' })).status, 403)
  is(await desk.ask('POST', '/viewer/inbox', { id: randomUUID(), name: 'x', ...blob(paper) }, { 'Sec-Fetch-Site': 'cross-site' }), 403)
  // Each side has its own requests.
  is(await desk.ask('POST', '/v1/inbox/take'), 403)
  is(await desk.ask('PUT', '/v1/library', {}, { 'If-None-Match': '*' }), 403)
  is(await ipad.ask('POST', '/viewer/inbox', { json: {} }), 403)
  for (let count = 0; count < 50; count++) is((await post(desk, paper)).reply, 200)
  is((await post(desk, paper)).reply, 409, 'too_many_waiting')
})

test('a PDF is kept while it waits, and let go of once it is done or taken back', async t => {
  const { base, store, paired } = await serve(t)
  const desk = await desktop(base, store.makeCode()), ipad = await paired(), paper = pdf()
  const { id } = await post(desk, paper)
  store.db.exec('UPDATE blobs SET touched = 0')
  store.clean()
  // A lock erases every file in no list, which isn't one on its way.
  is(await ipad.ask('DELETE', `/v1/notebooks/${randomUUID()}?purge=1`), 404)
  assert.ok(store.hasBlob(paper.sha256))
  is(await desk.ask('DELETE', `/viewer/inbox/${id}`), 200)
  is(await desk.ask('DELETE', `/viewer/inbox/${id}`), 200)
  store.clean()
  assert.ok(!store.hasBlob(paper.sha256))
  is(await ipad.ask('POST', `/v1/inbox/${id}/done`, { json: {} }), 404)

  const next = await post(desk, paper)
  is(await ipad.ask('POST', `/v1/inbox/${next.id}/done`, { json: {} }), 200)
  assert.equal(store.sent().length, 1)
  // The notebook made of it was locked: its name goes too.
  is(await ipad.ask('DELETE', `/v1/notebooks/${next.id}?purge=1`), 404)
  assert.equal(store.sent().length, 0)
  assert.ok(!store.hasBlob(paper.sha256))
})

test('a PDF gives up nothing old of the notes to make room', async t => {
  const { base, store, paired } = await serve(t, { limit: 6 * MB })
  const ipad = await paired(), desk = await desktop(base, store.makeCode()), id = randomUUID(), picture = fill(3 * MB)
  await ipad.upload([picture])
  const { rev } = is(await ipad.put(`/v1/notebooks/${id}/view`, view([{ id: randomUUID(), picture }])), 200)
  is(await ipad.put(`/v1/notebooks/${id}/view`, view([]), rev), 200)
  store.db.exec('UPDATE docs SET ended = 1 WHERE ended IS NOT NULL; UPDATE blobs SET touched = 1')
  const paper = pdf(4 * MB)
  const refused = await fetch(`${base}/viewer/files/${paper.sha256}?size=${paper.size}`, { method: 'PUT', body: paper.bytes as BodyInit, headers: { Cookie: desk.cookie, 'Sec-Fetch-Site': 'same-origin', 'Content-Type': 'application/octet-stream' } })
  assert.equal(refused.status, 507)
  assert.ok(store.hasBlob(picture.sha256))
})

// MARK: The password

test('the password lets any desktop in, and no iPad', async t => {
  const { base, store, data } = await serve(t)
  const secret = 'correct horse 9'
  assert.equal((await desktop(base, secret)).paired.status, 403, 'there is none until it is set')
  const said: string[] = []
  assert.equal(await run(['password'], store, line => said.push(line), () => `${secret}\n`), 0)
  assert.ok(!said.join().includes(secret))
  for (const desk of [await desktop(base, secret), await desktop(base, secret)]) is(await desk.ask('GET', '/viewer/changes'), 200)
  assert.equal((await desktop(base, secret.toUpperCase())).paired.status, 403)
  assert.equal((await desktop(base, store.makeCode())).paired.status, 200, 'codes still work')
  is(await new IPad(base, randomUUID()).pair(secret), 403, 'bad_code')
  for (const name of readdirSync(data).filter(name => name.startsWith('notes.sqlite'))) assert.ok(!readFileSync(join(data, name)).includes(secret), 'only a hash of it is kept')
  await assert.rejects(run(['password'], store, () => {}, () => 'short'))
  assert.equal(await run(['password', '--off'], store, () => {}), 0)
  assert.equal((await desktop(base, secret)).paired.status, 403)
})

test('guessing the password is stopped as guessing codes is', async t => {
  const { base, store } = await serve(t)
  store.setPassword('correct horse 9')
  for (let i = 0; i < 10; i++) assert.equal((await desktop(base, `wrong horse ${i}`)).paired.status, 403)
  assert.equal((await desktop(base, 'correct horse 9')).paired.status, 429)
})

test('a restart loses nothing, not even half a file', async t => {
  const first = await serve(t)
  const ipad = await first.paired(), big = fill(5 * MB)
  is(await ipad.piece(big, 0), 200)
  is(await ipad.put('/v1/library', {}), 200)
  await first.stop()
  const second = await serve(t, { data: first.data })
  const again = new IPad(second.base, ipad.id)
  again.token = ipad.token
  assert.equal(is(await again.ask('GET', '/v1/hello'), 200).rev, 1)
  assert.deepEqual(is(await again.piece(big, 4 * MB), 200), { offset: big.size, done: true })
})

// MARK: Installing the app

test('the signed app is offered to someone signed in, and fetched with the key alone', async t => {
  const install = mkdtempSync(join(tmpdir(), 'install-'))
  folders.push(install)
  const { base, store, lines } = await serve(t, { install })
  const desk = await desktop(base, store.makeCode()), ipad = new IPad(base, randomUUID())
  is(await ipad.pair(store.makeCode()), 200)
  const put = (key: string, version: string, build: number, previous: string | null = null, until = '2099-01-01T00:00:00Z') => {
    mkdirSync(join(install, key), { recursive: true })
    writeFileSync(join(install, key, 'app.plist'), '<plist/>')
    writeFileSync(join(install, key, 'app.ipa'), `app ${build}`)
    writeFileSync(join(install, 'current.json'), JSON.stringify({ version, build, size: 6, key, previous, until, seal: 'private', ...build > 39 && { bundle: 'io.example.app' } }))
  }
  assert.deepEqual(is(await desk.ask('GET', '/viewer/install'), 200), { app: null })
  const first = 'a1'.repeat(32), second = 'b2'.repeat(32), third = 'c3'.repeat(32)
  put(first, '1.1.0', 39)
  assert.deepEqual(is(await desk.ask('GET', '/viewer/install'), 200), { app: { version: '1.1.0', build: 39, size: 6, key: first, bundle: null } })
  assert.equal((await fetch(`${base}/viewer/install`)).status, 401)

  const plist = await fetch(`${base}/install/${first}/app.plist`)
  assert.deepEqual([plist.status, plist.headers.get('content-type'), await plist.text()], [200, 'text/xml; charset=utf-8', '<plist/>'])
  const app = await fetch(`${base}/install/${first}/app.ipa`)
  assert.deepEqual([app.status, app.headers.get('content-length'), await app.text()], [200, '6', 'app 39'])
  const part = await fetch(`${base}/install/${first}/app.ipa`, { headers: { Range: 'bytes=4-' } })
  assert.deepEqual([part.status, part.headers.get('content-range'), await part.text()], [206, 'bytes 4-5/6', '39'])
  const head = await fetch(`${base}/install/${first}/app.ipa`, { method: 'HEAD' })
  assert.deepEqual([head.status, head.headers.get('content-length'), await head.text()], [200, '6', ''])

  put(second, '1.1.1', 40, first)
  // The app itself asks too, to say that there is a newer one.
  assert.deepEqual(is(await ipad.ask('GET', '/v1/install'), 200), { app: { version: '1.1.1', build: 40, size: 6, key: second, bundle: 'io.example.app' } })
  assert.equal((await fetch(`${base}/v1/install`)).status, 401)
  is(await desk.ask('GET', '/v1/install'), 403)
  // An iPad may be asking right then whether to install the one before.
  assert.equal(await (await fetch(`${base}/install/${first}/app.ipa`)).text(), 'app 39')
  for (const path of [`${'0'.repeat(64)}/app.ipa`, `${second}/current.json`, `${second}/..%2fcurrent.json`, `${second.toUpperCase()}/app.ipa`, 'current.json']) {
    assert.equal((await fetch(`${base}/install/${path}`)).status, 404, path)
  }
  assert.equal((await fetch(`${base}/install/${second}/app.ipa`)).status, 200)
  put(third, '1.1.2', 41, second)
  assert.deepEqual([(await fetch(`${base}/install/${first}/app.ipa`)).status, (await fetch(`${base}/install/${second}/app.ipa`)).status], [404, 200])
  put(third, '1.1.2', 41, second, '2026-01-01T00:00:00Z')
  assert.deepEqual(is(await desk.ask('GET', '/viewer/install'), 200), { app: null })
  assert.equal((await fetch(`${base}/install/${third}/app.ipa`)).status, 404)
  assert.ok(!lines.join().includes(first) && !lines.join().includes(second))
})

test('a finished build has the signer look, whoever asks and whatever they send', async t => {
  const asked = mkdtempSync(join(tmpdir(), 'asked-'))
  folders.push(asked)
  const { base } = await serve(t, { asked })
  assert.equal((await fetch(`${base}/install/look`)).status, 405)
  assert.deepEqual(readdirSync(asked), [])
  const first = await fetch(`${base}/install/look`, { method: 'POST' })
  assert.deepEqual([first.status, await first.json()], [202, { ok: true }])
  const before = readFileSync(join(asked, 'look'), 'utf8')
  assert.match(before, /^\d+$/)
  await new Promise(resolve => setTimeout(resolve, 5))
  assert.equal((await fetch(`${base}/install/look`, { method: 'POST', body: '{"repo":"someone/else"}' })).status, 202)
  assert.deepEqual(readdirSync(asked), ['look'])
  assert.ok(Number(readFileSync(join(asked, 'look'), 'utf8')) > Number(before))
  const other = await serve(t)
  assert.equal((await fetch(`${other.base}/install/look`, { method: 'POST' })).status, 404)
})

test('nothing is offered without a folder, or from one that makes no sense', async t => {
  const install = mkdtempSync(join(tmpdir(), 'install-'))
  folders.push(install)
  const { base, store } = await serve(t, { install }), desk = await desktop(base, store.makeCode())
  for (const text of ['', '{', '[]', 'null', '{"version":"1.1.0","build":39,"size":6,"key":"../../data"}', `{"version":"<b>","build":39,"size":6,"key":"${'a'.repeat(64)}"}`]) {
    writeFileSync(join(install, 'current.json'), text)
    assert.deepEqual(is(await desk.ask('GET', '/viewer/install'), 200), { app: null }, text)
  }
  const other = await serve(t)
  assert.equal((await fetch(`${other.base}/install/${'a'.repeat(64)}/app.ipa`)).status, 404)
})
