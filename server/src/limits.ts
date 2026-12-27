import { isIPv4, isIPv6 } from 'node:net'

type Window = { count: number; ends: number }

/** Counts tries for each caller and for everyone together, so that codes can't be guessed from many addresses either. */
export class Limiter {
  private readonly callers = new Map<string, Window>()
  private everyone: Window = { count: 0, ends: 0 }
  private readonly each: number
  private readonly all: number
  private readonly length: number
  private readonly now: () => number

  constructor(each: number, all: number, length: number, now: () => number = Date.now) {
    this.each = each
    this.all = all
    this.length = length
    this.now = now
  }

  /** Counts one try. Gives the seconds to wait when there were too many, or 0. */
  try(caller: string): number {
    const now = this.now(), wait = (window: Window) => Math.ceil((window.ends - now) / 1000)
    let mine = this.callers.get(caller)
    if (!mine || mine.ends <= now) mine = { count: 0, ends: now + this.length }
    // One caller past its own limit doesn't use up everyone's.
    if (mine.count >= this.each) return wait(mine)
    if (this.everyone.ends <= now) {
      this.everyone = { count: 0, ends: now + this.length }
      for (const [key, window] of this.callers) if (window.ends <= now) this.callers.delete(key)
    }
    if (this.everyone.count >= this.all) return wait(this.everyone)
    mine.count++
    this.everyone.count++
    this.callers.set(caller, mine)
    return 0
  }
}

/** One name for all the addresses a single caller is likely to have: an IPv6 network, or an IPv4 address. */
export function callerName(address: string | undefined): string {
  if (!address) return 'unknown'
  const mapped = /^::ffff:(\d+\.\d+\.\d+\.\d+)$/i.exec(address)?.[1] ?? address
  if (isIPv4(mapped)) return mapped
  if (!isIPv6(mapped)) return 'unknown'
  const [head, tail] = mapped.toLowerCase().split('%')[0].split('::')
  const groups = (part: string | undefined) => part ? part.split(':') : []
  const start = groups(head), end = groups(tail)
  const full = tail === undefined ? start : [...start, ...Array(Math.max(0, 8 - start.length - end.length)).fill('0'), ...end]
  return full.slice(0, 4).map(group => group.replace(/^0+(?=.)/, '')).join(':')
}
