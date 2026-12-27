// Speaks the protocol as the iPad does, for the tests and the sample notes.
import { createHash } from 'node:crypto'

export type File = { bytes: Buffer; sha256: string; size: number }
export type Reply = { status: number; body: any; headers: Headers }

export const file = (bytes: Buffer | string): File => {
  const data = Buffer.from(bytes)
  return { bytes: data, sha256: createHash('sha256').update(data).digest('hex'), size: data.length }
}

export const blob = ({ sha256, size }: File) => ({ sha256, size })
export const image = (picture: File) => ({ ...blob(picture), type: 'image/png' })

export class IPad {
  readonly base: string
  readonly id: string
  readonly name: string
  token = ''

  constructor(base: string, id: string, name = 'Test iPad') {
    this.base = base
    this.id = id
    this.name = name
  }

  async ask(method: string, path: string, { json, bytes, headers = {} }: { json?: unknown; bytes?: Buffer; headers?: Record<string, string> } = {}): Promise<Reply> {
    const body = json !== undefined ? JSON.stringify(json) : bytes as BodyInit | undefined
    const response = await fetch(this.base + path, {
      method, body, headers: { ...this.token ? { Authorization: `Bearer ${this.token}` } : {}, ...json !== undefined ? { 'Content-Type': 'application/json' } : {}, ...headers },
    })
    const type = response.headers.get('content-type') ?? ''
    const answer = type.startsWith('application/json') && response.status !== 304 && method !== 'HEAD' ? await response.json() : Buffer.from(await response.arrayBuffer())
    return { status: response.status, body: answer, headers: response.headers }
  }

  async pair(code: string): Promise<Reply> {
    const reply = await this.ask('POST', '/v1/pair', { json: { code, device: { id: this.id, name: this.name } } })
    if (reply.status === 200) this.token = reply.body.token
    return reply
  }

  piece({ sha256, size, bytes }: File, offset: number, length = 4 * 1024 * 1024): Promise<Reply> {
    return this.ask('PUT', `/v1/blobs/${sha256}?offset=${offset}&size=${size}`, {
      bytes: bytes.subarray(offset, offset + length), headers: { 'Content-Type': 'application/octet-stream' },
    })
  }

  /** Sends the files the server doesn't have yet, from where it says. */
  async upload(files: File[]): Promise<number> {
    const { body } = await this.ask('POST', '/v1/blobs/missing', { json: { blobs: files.map(blob) } })
    for (const { sha256, offset } of body.missing as { sha256: string; offset: number }[]) {
      const one = files.find(file => file.sha256 === sha256)!
      let at = offset
      for (let done = false; !done;) {
        const reply = await this.piece(one, at)
        if (reply.status !== 200) throw new Error(`${reply.status} ${JSON.stringify(reply.body)}`)
        at = reply.body.offset
        done = reply.body.done
      }
    }
    return body.missing.length
  }

  /** `rev` is the revision it replaces, or null when there is none yet. */
  put(path: string, json: unknown, rev: number | null = null): Promise<Reply> {
    return this.ask('PUT', path, { json, headers: rev === null ? { 'If-None-Match': '*' } : { 'If-Match': `"${rev}"` } })
  }
}
