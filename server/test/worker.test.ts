// The Worker in front, with a stand-in for its VPC binding that leads to a real server; and the sample notes sent through it.
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { mkdtempSync, rmSync } from 'node:fs'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test, type TestContext } from 'node:test'
import { start } from '../src/main.ts'
import { fill } from '../tools/fake-ipad.ts'
import { file, IPad, type Reply } from '../tools/ipad.ts'
import worker from '../worker/src/index.ts'

const OUTSIDE = 'https://notes.example.com'

/** An iPad whose requests go through the Worker, from the address given. */
class Caller extends IPad {
  readonly through: (request: Request) => Promise<Response>
  readonly address: string

  constructor(through: (request: Request) => Promise<Response>, address = '192.0.2.1') {
    super(OUTSIDE, randomUUID(), 'Far iPad')
    this.through = through
    this.address = address
  }

  override async ask(method: string, path: string, { json, bytes, headers = {} }: { json?: unknown; bytes?: Buffer; headers?: Record<string, string> } = {}): Promise<Reply> {
    const request = new Request(OUTSIDE + path, {
      method, body: json !== undefined ? JSON.stringify(json) : bytes as BodyInit | undefined,
      headers: { ...this.token ? { Authorization: `Bearer ${this.token}` } : {}, 'CF-Connecting-IP': this.address, ...headers },
    })
    const response = await this.through(request)
    const data = Buffer.from(await response.arrayBuffer())
    const isJSON = response.headers.get('content-type')?.startsWith('application/json')
    return { status: response.status, body: isJSON && data.length > 0 ? JSON.parse(data.toString()) : data, headers: response.headers }
  }
}

async function serve(t: TestContext) {
  const data = mkdtempSync(join(tmpdir(), 'notes-'))
  const { server, store, stop } = start({ host: '127.0.0.1', port: 0, data, name: 'Test', limit: 1e9, reserve: 0, behindWorker: true, install: '', asked: '', mail: '' })
  await new Promise(resolve => server.once('listening', resolve))
  t.after(async () => { await stop(); rmSync(data, { recursive: true, force: true, maxRetries: 5 }) })
  const seen: string[] = []
  const VPC_SERVICE = {
    fetch(input: string, init: RequestInit) {
      seen.push(input)
      return fetch(input.replace('http://notes.example.com', `http://127.0.0.1:${(server.address() as AddressInfo).port}`), init)
    },
  }
  return { store, seen, through: (request: Request) => worker.fetch(request, { VPC_SERVICE }) }
}

test('requests, whole chunks and answers pass through the Worker unchanged', async t => {
  const { store, seen, through } = await serve(t)
  const ipad = new Caller(through)
  assert.equal((await ipad.pair(store.makeCode())).status, 200)
  const big = file(Buffer.alloc(5 * 1024 * 1024, 'notes'))
  await ipad.upload([big])
  assert.ok(seen.includes(`http://notes.example.com/v1/blobs/${big.sha256}?offset=0&size=${big.size}`))
  assert.deepEqual((await ipad.ask('GET', `/v1/blobs/${big.sha256}`)).body, big.bytes)
  const part = await ipad.ask('GET', `/v1/blobs/${big.sha256}`, { headers: { Range: 'bytes=0-4' } })
  assert.deepEqual([part.status, part.body.toString()], [206, 'notes'])
  assert.equal((await ipad.ask('GET', '/v1/library')).status, 404)
})

test('the Worker says who is calling, whatever the caller claims', async t => {
  const { through } = await serve(t)
  const guess = async (address: string, claimed: string) => (await new Caller(through, address)
    .ask('POST', '/v1/pair', { json: { code: '2222-2222', device: { id: randomUUID(), name: 'x' } }, headers: { 'X-Notes-Address': claimed } })).status
  for (let i = 0; i < 10; i++) assert.equal(await guess('192.0.2.1', `198.51.100.${i}`), 403)
  assert.equal(await guess('192.0.2.1', '198.51.100.99'), 429)
  assert.equal(await guess('192.0.2.2', '192.0.2.1'), 403)
})

test('a server that can’t be reached is a plain 503', async () => {
  const reply = await worker.fetch(new Request(`${OUTSIDE}/v1/hello`), { VPC_SERVICE: { fetch: () => Promise.reject(new Error('no tunnel to 127.0.0.1')) } })
  assert.equal(reply.status, 503)
  assert.equal(reply.headers.get('Retry-After'), '30')
  assert.deepEqual(Object.keys(await reply.json() as object), ['error', 'message'])
})

test('the sample notes are ones the server takes and finds again', async t => {
  const { store, through } = await serve(t)
  const ipad = new Caller(through)
  await ipad.pair(store.makeCode())
  const notes = await fill(ipad)
  await notes.write('7 + 7 = 14')
  const { body } = await ipad.ask('GET', '/v1/changes?since=0')
  assert.equal(body.notebooks.length, notes.notebooks.length)
  assert.ok(body.notebooks.every((notebook: { viewRev: number; backupRev: number }) => notebook.viewRev > 0 && notebook.backupRev > 0))
  assert.deepEqual(store.search('discriminant').map((found: { kind: string }) => found.kind).sort(), ['page', 'recording'])
  assert.equal(store.search('"7 + 7"').length > 0, true)
})
