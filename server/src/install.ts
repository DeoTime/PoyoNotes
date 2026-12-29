// The signed app, to install on an iPad straight from the viewer. The signer (../signer) puts it in a folder that this only reads.
import { randomUUID, timingSafeEqual } from 'node:crypto'
import { createReadStream } from 'node:fs'
import { readFile, rename, stat, writeFile } from 'node:fs/promises'
import type { IncomingMessage, ServerResponse } from 'node:http'
import { join } from 'node:path'
import { pipeline } from 'node:stream/promises'
import { notFound } from './errors.ts'
import { isHash } from './shape.ts'

/** `bundle` is the ID it is signed with, which tells an app whether this is a newer one of itself. */
export type Offer = { version: string; build: number; size: number; key: string; bundle: string | null }

const TYPES: Record<string, string> = { 'app.plist': 'text/xml; charset=utf-8', 'app.ipa': 'application/octet-stream' }

type Current = { app: Offer; previous: string | null }

async function readCurrent(folder: string): Promise<Current | null> {
  if (!folder) return null
  try {
    const { version, build, size, key, bundle, previous, until } = JSON.parse(await readFile(join(folder, 'current.json'), 'utf8'))
    if (typeof version !== 'string' || !/^\d+\.\d+\.\d+$/.test(version) || !Number.isSafeInteger(build) || !Number.isSafeInteger(size) || !isHash(key)) return null
    // Past the profile's last day no iPad installs it or opens it.
    if (!(Date.parse(until) > Date.now())) return null
    return { app: { version, build, size, key, bundle: typeof bundle === 'string' ? bundle : null }, previous: isHash(previous) ? previous : null }
  } catch {
    return null
  }
}

/** The newest signed app, or null when there is none. Read each time, as the signer puts a new one there by itself. */
export const readOffer = async (folder: string): Promise<Offer | null> => (await readCurrent(folder))?.app ?? null

/**
 * Has the signer look for a new release now. Anyone may ask, so it takes nothing from the caller: the signer sees only that the file
 * is newer, finds the release on GitHub by itself, and decides how soon to look again.
 */
export async function askSigner(folder: string) {
  if (!folder) throw notFound()
  // Put in place whole, so that whatever is called `look` already is never opened or followed.
  const fresh = join(folder, randomUUID())
  await writeFile(fresh, String(Date.now()), { flag: 'wx' })
  await rename(fresh, join(folder, 'look'))
}

const isSame = (one: string, other: string) => timingSafeEqual(Buffer.from(one), Buffer.from(other))

/**
 * iPadOS fetches these itself, without the viewer's cookie. So the address is the secret: it has a key that only someone signed in
 * is told, and that is another one with every build. The one before still works, for an iPad that is just asking whether to install it.
 */
export async function sendInstall(folder: string, key: string, name: string, req: IncomingMessage, res: ServerResponse, range: (header: string | undefined, size: number) => [number, number] | null) {
  const current = await readCurrent(folder)
  if (!current || !isHash(key) || ![current.app.key, current.previous].some(known => known && isSame(key, known))) throw notFound()
  const path = join(folder, key, name)
  const { size } = await stat(path).catch(() => { throw notFound() })
  const part = range(req.headers.range, size), [first, last] = part ?? [0, size - 1]
  res.writeHead(part ? 206 : 200, {
    'Content-Type': TYPES[name], 'Content-Length': last - first + 1, 'Accept-Ranges': 'bytes', ...part ? { 'Content-Range': `bytes ${first}-${last}/${size}` } : {},
  })
  if (req.method === 'HEAD') return void res.end()
  await pipeline(createReadStream(path, { start: first, end: last }), res)
}
