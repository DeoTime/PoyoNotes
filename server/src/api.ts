import { randomUUID } from 'node:crypto'
import { createReadStream } from 'node:fs'
import { open } from 'node:fs/promises'
import type { IncomingMessage, ServerResponse } from 'node:http'
import { pipeline } from 'node:stream/promises'
import { CHUNK, PROTOCOL } from './config.ts'
import { HttpError, invalid, notFound } from './errors.ts'
import { askSigner, readOffer, sendInstall } from './install.ts'
import { callerName, Limiter } from './limits.ts'
import { POLICY, readPages } from './pages.ts'
import { checkBackup, checkLibrary, checkView, checkWanted, isHash, isSize, plain, uuid, type Checked } from './shape.ts'
import type { Device, DocKind, Expected, Store } from './store.ts'

const MEGABYTE = 1024 * 1024
/** __Host- makes browsers insist on HTTPS, on this very address and on every path. */
const COOKIE = '__Host-notes'
const YEAR = 365 * 86_400
const LONGEST_WAIT = 25
/** The largest PDF a desktop can send: it reads the file whole to name it by its hash. */
const LARGEST_PDF = 200 * MEGABYTE
const PROBLEMS = new Set(['locked', 'unreadable', 'empty'])
/** Why not all of the iPad’s notes went when a desktop asked for them. */
const SYNC_PROBLEMS = new Set(['unsaved', 'failed', 'busy', 'look'])

type Call = { req: IncomingMessage; res: ServerResponse; url: URL; store: Store; parts: string[] }
type Signed = Call & { device: Device }
type Route = { method: string; path: RegExp; name: string } & (
  | { who: 'anyone'; run: (call: Call) => Promise<void> | void }
  | { who: 'ipad' | 'device' | 'viewer'; run: (call: Signed) => Promise<void> | void })

export const check: Record<DocKind, (value: unknown, id: string) => Checked> = { view: checkView, backup: checkBackup, library: checkLibrary }

// MARK: Reading a request

async function readJSON(req: IncomingMessage, most: number): Promise<unknown> {
  const tooLarge = () => new HttpError(413, 'too_large', 'That is too much at once.')
  if (Number(req.headers['content-length'] ?? 0) > most) throw tooLarge()
  const pieces: Buffer[] = []
  let size = 0
  for await (const piece of req as AsyncIterable<Buffer>) {
    size += piece.length
    if (size > most) throw tooLarge()
    pieces.push(piece)
  }
  try {
    return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(pieces)))
  } catch {
    // The parser's own message quotes what was sent.
    throw invalid('That is not JSON.')
  }
}

function wholeNumber(url: URL, key: string, fallback?: number): number {
  const text = url.searchParams.get(key)
  if (text === null && fallback !== undefined) return fallback
  if (text === null || !/^\d{1,15}$/.test(text)) throw invalid(`${key} has to be a whole number.`)
  return Number(text)
}

function readExpected(req: IncomingMessage): Expected | null {
  if (req.headers['if-none-match']?.trim() === '*') return { none: true }
  const match = req.headers['if-match']
  if (match === undefined) return null
  const rev = /^\s*(?:W\/)?"?(\d{1,15})"?\s*$/.exec(match)?.[1]
  if (rev === undefined) throw invalid('If-Match has to be a revision.')
  return { none: false, rev: Number(rev) }
}

function needExpected(req: IncomingMessage): Expected {
  const expected = readExpected(req)
  if (!expected) throw new HttpError(428, 'precondition_required', 'Say which revision this replaces, with If-Match or If-None-Match: *.')
  return expected
}

function readName(value: unknown, fallback: string): string {
  return typeof value === 'string' && value.trim() ? plain(value).replace(/\s+/g, ' ').trim().slice(0, 80) : fallback
}

function cookie(req: IncomingMessage): string | undefined {
  return req.headers.cookie?.split(';').map(part => part.trim()).find(part => part.startsWith(`${COOKIE}=`))?.slice(COOKIE.length + 1)
}

function signedIn(call: Call, who: 'ipad' | 'device' | 'viewer'): Device {
  const { req, store } = call
  const bearer = /^Bearer ([\w-]{20,100})$/.exec(req.headers.authorization ?? '')?.[1]
  const token = bearer ?? (req.headers.authorization === undefined ? cookie(req) : undefined)
  const device = token ? store.device(token) : null
  if (!device) throw new HttpError(401, 'unauthorized', 'Pair this device again.', {}, { 'WWW-Authenticate': 'Bearer' })
  if (who !== 'device' && device.kind !== who) throw new HttpError(403, 'forbidden', 'This device is not allowed to do that.')
  return device
}

/** Another site can make a browser send a form here, but not JSON, and browsers say where a request comes from. */
function sameSite(req: IncomingMessage, type = /^application\/json\b/i) {
  const from = req.headers['sec-fetch-site']
  if ((from !== undefined && from !== 'same-origin') || !type.test(req.headers['content-type'] ?? '')) {
    throw new HttpError(403, 'forbidden', 'That has to come from the viewer itself.')
  }
}

// MARK: Answering

function send(res: ServerResponse, status: number, body: unknown, headers: Record<string, string> = {}) {
  sendText(res, status, JSON.stringify(body), headers)
}

function sendText(res: ServerResponse, status: number, text: string, headers: Record<string, string> = {}) {
  const body = Buffer.from(text)
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Content-Length': body.length, ...headers })
  res.end(res.req.method === 'HEAD' ? undefined : body)
}

function sendDoc({ req, res, store }: Call, kind: DocKind, id?: string) {
  const { rev, json } = store.read(kind, id)
  const tag = `"${rev}"`
  if (req.headers['if-none-match']?.replace(/^W\//, '') === tag) return void res.writeHead(304, { ETag: tag }).end()
  sendText(res, 200, json, { ETag: tag })
}

/** What a file is, from its first bytes. Anything but a picture is only ever a download, whatever it was sent as. */
export function pictureType(head: Buffer): string | null {
  const text = head.toString('latin1')
  if (text.startsWith('\x89PNG\r\n\x1a\n')) return 'image/png'
  if (text.startsWith('\xff\xd8\xff')) return 'image/jpeg'
  if (text.startsWith('RIFF') && text.slice(8, 12) === 'WEBP') return 'image/webp'
  if (text.slice(4, 8) === 'ftyp' && /^(heic|heix|mif1|msf1)/.test(text.slice(8))) return 'image/heic'
  return null
}

/** One range of a file, as [first, last]. null is the whole file: a range this can't read is left out, as HTTP allows. */
export function readRange(header: string | undefined, size: number): [number, number] | null {
  const match = /^bytes=(\d*)-(\d*)$/.exec(header ?? '')
  if (!match || (match[1] === '' && match[2] === '')) return null
  const [first, last] = match[1] === '' ? [Math.max(0, size - Number(match[2])), size - 1]
    : [Number(match[1]), match[2] === '' ? size - 1 : Math.min(Number(match[2]), size - 1)]
  if (match[1] !== '' && match[2] !== '' && Number(match[2]) < Number(match[1])) return null
  if (first >= size || last < first) throw new HttpError(416, 'range', 'The file ends before that.', {}, { 'Content-Range': `bytes */${size}` })
  return [first, last]
}

/** How long the caller said to wait for news, in milliseconds. */
const waitOf = (url: URL) => Math.min(wholeNumber(url, 'wait', 0), LONGEST_WAIT) * 1000

/** Waits until something changes, for `limit` milliseconds at most. False when the caller hung up meanwhile. */
async function changed(call: Signed, who: 'ipad' | 'viewer', limit: number): Promise<boolean> {
  const { res, store } = call, gone = new AbortController(), hangUp = () => gone.abort()
  res.on('close', hangUp)
  await store.change(limit, gone.signal)
  res.off('close', hangUp)
  if (gone.signal.aborted) return false
  // It may have been disconnected while it waited.
  signedIn(call, who)
  return true
}

/** Whether a file says it is a PDF, somewhere in its first kilobyte as the readers of PDFs allow. */
async function isPDF(path: string): Promise<boolean> {
  const file = await open(path)
  try {
    const { buffer, bytesRead } = await file.read(Buffer.alloc(1024), 0, 1024, 0)
    return buffer.subarray(0, bytesRead).includes('%PDF-')
  } finally {
    await file.close()
  }
}

async function sendBlob({ req, res, store, parts, device }: Call) {
  const { path, size } = store.blob(parts[0])
  // It may be a PDF it is bringing in, piece by piece.
  if (device.kind === 'ipad') store.hold(device.id)
  const range = readRange(req.headers.range, size)
  const head = Buffer.alloc(16)
  // Gone from the disk, which `check` finds. That is no fault of the request, and the rest can still be had.
  const file = await open(path).catch(error => { throw error.code === 'ENOENT' ? notFound('This file is not on the server.') : error })
  try {
    const { bytesRead } = await file.read(head, 0, head.length, 0)
    const picture = pictureType(head.subarray(0, bytesRead))
    const [first, last] = range ?? [0, size - 1]
    res.writeHead(range ? 206 : 200, {
      'Content-Type': picture ?? 'application/octet-stream',
      'Content-Length': last - first + 1,
      'Content-Security-Policy': "default-src 'none'; sandbox",
      'Accept-Ranges': 'bytes',
      ETag: `"${parts[0]}"`,
      ...picture ? {} : { 'Content-Disposition': 'attachment' },
      ...range ? { 'Content-Range': `bytes ${first}-${last}/${size}` } : {},
    })
    if (req.method === 'HEAD' || size === 0) return void res.end()
    await pipeline(createReadStream(path, { start: first, end: last }), res)
  } finally {
    await file.close()
  }
}

const setCookie = (token: string, age: number) => ({ 'Set-Cookie': `${COOKIE}=${token}; Path=/; Max-Age=${age}; HttpOnly; Secure; SameSite=Strict` })

// MARK: The routes

const ID = '([0-9A-Fa-f-]{36})'

function pairing(limiter: Limiter) {
  return async (call: Call, kind: Device['kind']): Promise<{ token: string; device: Device }> => {
    const { req, store } = call
    const address = store.config.behindWorker ? req.headers['x-notes-address'] : req.socket.remoteAddress
    const wait = limiter.try(callerName(Array.isArray(address) ? undefined : address))
    if (wait > 0) throw new HttpError(429, 'too_many', 'Too many tries. Wait a little.', {}, { 'Retry-After': String(wait) })
    const body = await readJSON(req, 4096) as { code?: unknown; device?: { id?: unknown; name?: unknown } } | null
    if (typeof body?.code !== 'string') throw invalid('code has to be text.')
    // A viewer has no ID of its own, and may not take the place of an iPad.
    const id = kind === 'viewer' ? randomUUID() : uuid(body.device?.id)
    if (!id) throw invalid('device.id has to be a UUID.')
    const device = { id, name: readName(body.device?.name, kind === 'viewer' ? 'Desktop' : 'iPad'), kind }
    // An iPad can write and erase, so the password isn't enough for one.
    const token = store.pair(body.code, device) ?? store.signIn(body.code, device)
    if (!token) {
      throw new HttpError(403, 'bad_code', kind === 'viewer' ? 'That password is wrong, or the code is wrong, used or older than ten minutes.'
        : 'This code is wrong, used or older than ten minutes.')
    }
    return { token, device }
  }
}

function put(kind: 'view' | 'backup' | 'library', most: number) {
  return async ({ req, res, store, parts, device }: Signed) => {
    const id = kind === 'library' ? 'library' : parts[0].toLowerCase(), expected = needExpected(req)
    const checked = check[kind](await readJSON(req, most), id)
    send(res, 200, { rev: store.commit(kind, id, checked, expected, device) })
  }
}

function routes(limiter: Limiter, install: string, asked: string): Route[] {
  const pair = pairing(limiter)
  return [
    { method: 'POST', path: /^\/v1\/pair$/, name: '/v1/pair', who: 'anyone', run: async call => {
      const { token } = await pair(call, 'ipad')
      send(call.res, 200, { token, server: call.store.server })
    } },
    { method: 'GET', path: /^\/v1\/hello$/, name: '/v1/hello', who: 'device', run: ({ res, store }) => {
      send(res, 200, { protocol: PROTOCOL, server: store.server, rev: store.rev, chunk: CHUNK, free: store.free() })
    } },
    { method: 'POST', path: /^\/v1\/blobs\/missing$/, name: '/v1/blobs/missing', who: 'ipad', run: async ({ req, res, store }) => {
      send(res, 200, { missing: store.missing(checkWanted(await readJSON(req, 8 * MEGABYTE))) })
    } },
    { method: 'PUT', path: /^\/v1\/blobs\/([^/]+)$/, name: '/v1/blobs/:sha256', who: 'ipad', run: async ({ req, res, url, store, parts }) => {
      if (!isHash(parts[0])) throw invalid('The hash has to be 64 lowercase hex digits.')
      const offset = wholeNumber(url, 'offset', 0), size = wholeNumber(url, 'size')
      if (offset > size) throw invalid('offset is past the end.')
      if (Number(req.headers['content-length'] ?? 0) > CHUNK) throw new HttpError(413, 'too_large', 'Send at most 4 MiB at a time.')
      send(res, 200, await store.receive({ sha256: parts[0], size }, offset, req, () => req.destroy()))
    } },
    { method: 'GET', path: /^\/v1\/blobs\/([0-9a-f]{64})$/, name: '/v1/blobs/:sha256', who: 'device', run: sendBlob },
    { method: 'PUT', path: new RegExp(`^/v1/notebooks/${ID}/view$`), name: '/v1/notebooks/:id/view', who: 'ipad', run: put('view', 32 * MEGABYTE) },
    { method: 'PUT', path: new RegExp(`^/v1/notebooks/${ID}/backup$`), name: '/v1/notebooks/:id/backup', who: 'ipad', run: put('backup', 16 * MEGABYTE) },
    { method: 'PUT', path: /^\/v1\/library$/, name: '/v1/library', who: 'ipad', run: put('library', 16 * MEGABYTE) },
    { method: 'DELETE', path: new RegExp(`^/v1/notebooks/${ID}$`), name: '/v1/notebooks/:id', who: 'ipad', run: ({ req, res, url, store, parts, device }) => {
      const purge = url.searchParams.get('purge') === '1'
      send(res, 200, { rev: store.remove(parts[0].toLowerCase(), purge ? readExpected(req) : needExpected(req), purge, device) })
    } },
    // A POST, because it is this iPad's to bring in from then on.
    { method: 'POST', path: /^\/v1\/inbox\/take$/, name: '/v1/inbox/take', who: 'ipad', run: async call => {
      const { res, url, store, device } = call, until = performance.now() + waitOf(url), canSync = url.searchParams.get('sync') === '1'
      // An app from before desktops could ask for a sync doesn't say that it can.
      if (!canSync) store.meetOlder()
      for (;;) {
        const files = store.take(device.id), sync = canSync ? store.hearSync(device.id) : null, left = until - performance.now()
        // What this iPad sends itself is a change too, so it goes on waiting after one.
        if (files.length > 0 || sync || left <= 0 || store.isStopping) return send(res, 200, { files, ...sync ? { sync } : {} })
        if (!await changed(call, 'ipad', left)) return
      }
    } },
    { method: 'POST', path: new RegExp(`^/v1/inbox/${ID}/done$`), name: '/v1/inbox/:id/done', who: 'ipad', run: async ({ req, res, store, parts, device }) => {
      const body = await readJSON(req, 4096) as { problem?: unknown } | null, problem = body?.problem ?? null
      if (problem !== null && !PROBLEMS.has(problem as string)) throw invalid('problem has to be one of the known ones.')
      store.finish(parts[0].toLowerCase(), problem as string | null, device.id)
      send(res, 200, {})
    } },
    { method: 'POST', path: new RegExp(`^/v1/sync/${ID}/done$`), name: '/v1/sync/:id/done', who: 'ipad', run: async ({ req, res, store, parts, device }) => {
      const body = await readJSON(req, 4096) as { problem?: unknown } | null, problem = body?.problem ?? null
      if (problem !== null && !SYNC_PROBLEMS.has(problem as string)) throw invalid('problem has to be one of the known ones.')
      store.finishSync(parts[0].toLowerCase(), problem as string | null, device.id)
      send(res, 200, {})
    } },
    { method: 'GET', path: /^\/v1\/changes$/, name: '/v1/changes', who: 'device', run: ({ res, url, store }) => {
      send(res, 200, store.changes(wholeNumber(url, 'since', 0)))
    } },
    { method: 'GET', path: new RegExp(`^/v1/notebooks/${ID}/view$`), name: '/v1/notebooks/:id/view', who: 'device', run: call => sendDoc(call, 'view', call.parts[0].toLowerCase()) },
    // The raw files are for putting an iPad right. A desktop has no use for them.
    { method: 'GET', path: new RegExp(`^/v1/notebooks/${ID}/backup$`), name: '/v1/notebooks/:id/backup', who: 'ipad', run: call => sendDoc(call, 'backup', call.parts[0].toLowerCase()) },
    { method: 'GET', path: /^\/v1\/library$/, name: '/v1/library', who: 'device', run: call => sendDoc(call, 'library') },

    { method: 'POST', path: /^\/viewer\/pair$/, name: '/viewer/pair', who: 'anyone', run: async call => {
      sameSite(call.req)
      const { token, device } = await pair(call, 'viewer')
      send(call.res, 200, { server: call.store.server, device: { id: device.id, name: device.name } }, setCookie(token, YEAR))
    } },
    { method: 'POST', path: /^\/viewer\/leave$/, name: '/viewer/leave', who: 'viewer', run: ({ req, res, store, device }) => {
      sameSite(req)
      store.revoke(device.id)
      send(res, 200, {}, setCookie('', 0))
    } },
    { method: 'POST', path: /^\/viewer\/search$/, name: '/viewer/search', who: 'viewer', run: async ({ req, res, store }) => {
      // Not a GET, so that what is searched for stays out of every log on the way.
      sameSite(req)
      const body = await readJSON(req, 4096) as { query?: unknown } | null
      if (typeof body?.query !== 'string') throw invalid('query has to be text.')
      send(res, 200, { results: store.search(body.query) })
    } },
    { method: 'GET', path: /^\/viewer\/changes$/, name: '/viewer/changes', who: 'viewer', run: async call => {
      const { req, res, url, store, device } = call, since = wholeNumber(url, 'since', 0)
      // How far it followed a sync that was asked for. A step taken since the last answer isn't waited past.
      const step = url.searchParams.has('sync') ? wholeNumber(url, 'sync') : store.sync.n, wait = waitOf(url)
      if (wait > 0 && store.rev === since && store.sync.n === step && !await changed(call, 'viewer', wait)) return
      // Sent again each time, so that a viewer in use never runs out.
      const token = cookie(req)
      send(res, 200, { ...store.changes(since), server: store.server, device: { name: device.name }, ipad: store.lastSync(), sent: store.sent(), sync: store.sync },
        token ? setCookie(token, YEAR) : {})
    } },

    // Nothing of the notes: the iPad is only asked to send what it would send a little later by itself.
    { method: 'POST', path: /^\/viewer\/sync$/, name: '/viewer/sync', who: 'viewer', run: ({ req, res, store }) => {
      sameSite(req)
      send(res, 200, store.askSync())
    } },

    // The only things a desktop can add: PDFs, which stay apart from the notes until an iPad makes a notebook of each.
    { method: 'PUT', path: /^\/viewer\/files\/([^/]+)$/, name: '/viewer/files/:sha256', who: 'viewer', run: async ({ req, res, url, store, parts }) => {
      sameSite(req, /^application\/octet-stream$/i)
      if (!isHash(parts[0])) throw invalid('The hash has to be 64 lowercase hex digits.')
      const offset = wholeNumber(url, 'offset', 0), size = wholeNumber(url, 'size')
      if (offset > size) throw invalid('offset is past the end.')
      if (size > LARGEST_PDF) throw new HttpError(413, 'too_large', 'A PDF can have 200 MB at most.')
      if (Number(req.headers['content-length'] ?? 0) > CHUNK) throw new HttpError(413, 'too_large', 'Send at most 4 MiB at a time.')
      // Nothing old of the notes is given up for it.
      send(res, 200, await store.receive({ sha256: parts[0], size }, offset, req, () => req.destroy(), false))
    } },
    { method: 'POST', path: /^\/viewer\/inbox$/, name: '/viewer/inbox', who: 'viewer', run: async ({ req, res, store }) => {
      sameSite(req)
      const body = await readJSON(req, 4096) as Record<string, unknown> | null
      const id = uuid(body?.id), courseID = body?.courseID === undefined || body.courseID === null ? null : uuid(body.courseID)
      if (!id) throw invalid('id has to be a UUID.')
      if (body?.courseID && !courseID) throw invalid('courseID has to be a UUID.')
      if (!isHash(body?.sha256) || !isSize(body.size) || body.size > LARGEST_PDF) throw invalid('sha256 and size have to be the file’s.')
      const parcel = { id, courseID, sha256: body.sha256, size: body.size, name: readName(body.name, 'PDF') }
      if (store.hasBlob(parcel.sha256) && !await isPDF(store.blob(parcel.sha256).path)) throw new HttpError(422, 'not_pdf', 'This is not a PDF.')
      store.post(parcel)
      send(res, 200, {})
    } },
    { method: 'DELETE', path: new RegExp(`^/viewer/inbox/${ID}$`), name: '/viewer/inbox/:id', who: 'viewer', run: ({ req, res, store, parts }) => {
      sameSite(req)
      store.unpost(parts[0].toLowerCase())
      send(res, 200, {})
    } },

    // The app itself, signed. Only someone signed in is told the key, and iPadOS then fetches the two files on its own.
    { method: 'GET', path: /^\/viewer\/install$/, name: '/viewer/install', who: 'viewer', run: async ({ res }) => send(res, 200, { app: await readOffer(install) }) },
    { method: 'GET', path: /^\/v1\/install$/, name: '/v1/install', who: 'ipad', run: async ({ res }) => send(res, 200, { app: await readOffer(install) }) },
    // GitHub's own job calls this once a build is out.
    { method: 'POST', path: /^\/install\/look$/, name: '/install/look', who: 'anyone', run: async ({ res }) => {
      await askSigner(asked)
      send(res, 202, { ok: true })
    } },
    { method: 'GET', path: /^\/install\/([0-9a-f]{64})\/(app\.plist|app\.ipa)$/, name: '/install/:key', who: 'anyone', run: ({ req, res, parts }) =>
      sendInstall(install, parts[0], parts[1], req, res, readRange) },

    { method: 'GET', path: /^\/healthz$/, name: '/healthz', who: 'anyone', run: ({ res, store }) => send(res, 200, { ok: store.rev >= 0 }) },
  ]
}

export type Log = (line: string) => void

export function makeHandler(store: Store, log: Log = () => {}, now?: () => number, install = '', asked = '') {
  const table = routes(new Limiter(10, 60, 10 * 60_000, now), install, asked)
  const pages = readPages()

  function find(req: IncomingMessage, url: URL): { route?: Route; parts: string[] } {
    const method = req.method === 'HEAD' ? 'GET' : req.method
    const here = table.filter(route => route.path.test(url.pathname))
    const route = here.find(route => route.method === method)
    if (!route && here.length > 0) throw new HttpError(405, 'method', 'That can’t be done here.', {}, { Allow: here.map(other => other.method).join(', ') })
    return { route, parts: route?.path.exec(url.pathname)?.slice(1) ?? [] }
  }

  function sendPage(req: IncomingMessage, res: ServerResponse, url: URL) {
    const page = pages.get(url.pathname)
    if (!page || (req.method !== 'GET' && req.method !== 'HEAD')) throw notFound()
    const headers = { ETag: page.tag, 'Cache-Control': 'no-cache', 'Content-Security-Policy': POLICY }
    if (req.headers['if-none-match']?.replace(/^W\//, '') === page.tag) return void res.writeHead(304, headers).end()
    res.writeHead(200, { ...headers, 'Content-Type': page.type, 'Content-Length': page.body.length })
    res.end(req.method === 'HEAD' ? undefined : page.body)
  }

  return async (req: IncomingMessage, res: ServerResponse) => {
    const started = performance.now()
    // The route's name and not the address asked for, which can hold anything.
    let name = 'page'
    res.on('close', () => log(`${req.method} ${name} ${res.headersSent ? res.statusCode : 'dropped'} ${Math.round(performance.now() - started)}ms`))
    const fixed: Record<string, string> = {
      'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer',
      'Cross-Origin-Resource-Policy': 'same-origin', 'Cross-Origin-Opener-Policy': 'same-origin', 'X-Frame-Options': 'DENY',
      'X-Robots-Tag': 'noindex', 'Strict-Transport-Security': 'max-age=31536000',
      'Permissions-Policy': 'camera=(), microphone=(), geolocation=()',
    }
    for (const [key, value] of Object.entries(fixed)) res.setHeader(key, value)
    try {
      const url = URL.parse(req.url ?? '', 'http://server.invalid')
      if (!url || !req.url?.startsWith('/')) throw invalid('That is not an address.')
      const { route, parts } = find(req, url)
      if (!route) {
        if (/^\/v\d+\//.test(url.pathname) && !url.pathname.startsWith('/v1/')) {
          throw new HttpError(426, 'update_needed', 'This server only speaks version 1.', { protocol: PROTOCOL })
        }
        return sendPage(req, res, url)
      }
      name = route.name
      const call = { req, res, url, store, parts }
      if (route.who === 'anyone') await route.run(call)
      else await route.run({ ...call, device: signedIn(call, route.who) })
    } catch (error) {
      fail(res, error, log)
    }
  }
}

function fail(res: ServerResponse, error: unknown, log: Log) {
  // The caller hung up, or half the answer is out already.
  if (res.headersSent || res.destroyed) return void res.destroy()
  // Too deeply nested to read is a bad request, not a fault here.
  const known = error instanceof HttpError ? error : error instanceof RangeError ? invalid('That is nested too deeply.') : null
  if (known) return send(res, known.status, { error: known.code, message: known.message, ...known.extra }, known.headers)
  const { code, name, stack } = error as NodeJS.ErrnoException
  if (code === 'ENOSPC' || (error as { errcode?: number }).errcode === 13) {
    return send(res, 507, { error: 'full', message: 'The server has no room left.' })
  }
  // Never the message, which could quote someone's notes.
  log(`fault ${code ?? name} ${(stack ?? '').split('\n').filter(line => /^\s+at /.test(line)).slice(0, 4).map(line => line.trim()).join(' | ')}`)
  send(res, 500, { error: 'fault', message: 'Something went wrong on the server.' })
}
