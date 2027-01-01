import { createServer, type Server } from 'node:http'
import { makeHandler, type Log } from './api.ts'
import { readConfig, type Config } from './config.ts'
import { watchMail } from './mail.ts'
import { Store } from './store.ts'

const HOUR = 3_600_000

export function start(config: Config, log: Log = () => {}): { server: Server; store: Store; stop: () => Promise<void> } {
  const store = new Store(config)
  // Longer than the slowest 4 MiB, shorter than a caller that sends a byte now and then.
  const server = createServer({ requestTimeout: 5 * 60_000, headersTimeout: 30_000, keepAliveTimeout: 65_000 }, makeHandler(store, log, undefined, config.install, config.asked))
  server.maxConnections = 200
  const tidy = () => {
    try {
      const { revisions, files } = store.clean()
      if (revisions + files > 0) log(`cleaned ${revisions} old revisions and ${files} files`)
    } catch (error) {
      log(`cleaning failed: ${(error as NodeJS.ErrnoException).code ?? 'unknown'}`)
    }
  }
  tidy()
  const timer = setInterval(tidy, HOUR)
  timer.unref()
  const stopMail = watchMail(store, config.mail, log)
  const stop = async () => {
    clearInterval(timer)
    const closed = new Promise<void>(resolve => server.close(() => resolve()))
    store.isStopping = true
    store.wake()
    const quiet = stopMail()
    server.closeIdleConnections()
    const last = setTimeout(() => server.closeAllConnections(), 5000)
    await closed
    clearTimeout(last)
    await quiet
    store.close()
  }
  server.listen(config.port, config.host)
  return { server, store, stop }
}

if (import.meta.main) {
  const config = readConfig()
  const log = (line: string) => console.log(`${new Date().toISOString()} ${line}`)
  const { server, stop } = start(config, log)
  server.on('listening', () => log(`listening on ${config.host}:${config.port}`))
  server.on('error', error => {
    log(`could not listen: ${(error as NodeJS.ErrnoException).code}`)
    process.exit(1)
  })
  for (const signal of ['SIGTERM', 'SIGINT'] as const) process.once(signal, () => void stop().then(() => process.exit(0)))
}
