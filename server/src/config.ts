import { resolve } from 'node:path'

export type Config = {
  host: string
  port: number
  data: string
  name: string
  /** The most that notes, their history and unfinished uploads may take, in bytes. */
  limit: number
  /** Space on the disk that is never used, so that a full server doesn't fill the machine it runs on. */
  reserve: number
  /** Whether X-Notes-Address is believed. Only right when nothing but the Worker can reach the port. */
  behindWorker: boolean
  /** The folder the signer puts the signed app in, for iPads to install. Empty when there is none. */
  install: string
  /** The folder that tells the signer to look for a new release right away. Empty when there is none. */
  asked: string
  /** The folder the mailbox reader leaves PDFs in. Empty when there is none. */
  mail: string
}

export const CHUNK = 4 * 1024 * 1024
export const PROTOCOL = 1

function number(env: NodeJS.ProcessEnv, key: string, fallback: number): number {
  const text = env[key]
  if (text === undefined || text === '') return fallback
  const value = Number(text)
  if (!Number.isFinite(value) || value < 0) throw new Error(`${key} has to be a number.`)
  return value
}

export function readConfig(env: NodeJS.ProcessEnv = process.env): Config {
  return {
    host: env.HOST || '127.0.0.1',
    port: number(env, 'PORT', 8080),
    data: resolve(env.DATA_DIR || './data'),
    name: (env.SERVER_NAME || 'Notes').slice(0, 80),
    limit: number(env, 'MAX_GB', 8) * 1e9,
    reserve: number(env, 'KEEP_FREE_GB', 1) * 1e9,
    behindWorker: env.BEHIND_WORKER === '1',
    install: env.INSTALL_DIR ? resolve(env.INSTALL_DIR) : '',
    asked: env.ASKED_DIR ? resolve(env.ASKED_DIR) : '',
    mail: env.MAIL_DIR ? resolve(env.MAIL_DIR) : '',
  }
}
