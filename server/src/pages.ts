// The desktop viewer's files, read once at the start. Only these can be asked for, so no path ever reaches the disk.
import { createHash } from 'node:crypto'
import { readFileSync, readdirSync } from 'node:fs'
import { extname } from 'node:path'

export type Page = { type: string; body: Buffer; tag: string }

const FOLDER = new URL('../web/', import.meta.url)
const TYPES: Record<string, string> = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.webmanifest': 'application/manifest+json; charset=utf-8',
  '.png': 'image/png',
  '.ttf': 'font/ttf',
  '.txt': 'text/plain; charset=utf-8',
}

/** Nothing from anywhere else, no code or styles written into the page, and no text turned into markup. */
export const POLICY = [
  "default-src 'none'", "script-src 'self'", "style-src 'self'", "img-src 'self'", "font-src 'self'", "connect-src 'self'",
  "manifest-src 'self'", "worker-src 'self'", "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'",
  "require-trusted-types-for 'script'", 'trusted-types viewer',
].join('; ')

export function readPages(folder: URL = FOLDER): Map<string, Page> {
  const names = readdirSync(folder).filter(name => TYPES[extname(name)]).sort()
  const bodies = names.map(name => readFileSync(new URL(encodeURIComponent(name), folder)))
  const version = createHash('sha256')
  bodies.forEach((body, index) => version.update(names[index]).update(body))
  const tag = version.digest('hex').slice(0, 16)
  const pages = new Map<string, Page>()
  names.forEach((name, index) => {
    let body = bodies[index]
    // A new version of any file makes a new service worker, which then takes all of them again.
    if (name === 'sw.js') {
      const files = names.filter(other => other !== 'sw.js' && other !== 'index.html').map(other => `/${other}`)
      body = Buffer.from(body.toString('utf8').replace("'VERSION'", JSON.stringify(tag)).replace("['FILES']", JSON.stringify(['/', ...files])))
    }
    pages.set(name === 'index.html' ? '/' : `/${name}`, { type: TYPES[extname(name)], body, tag: `"${tag}"` })
  })
  return pages
}
