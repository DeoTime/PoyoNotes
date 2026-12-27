// Run inside the container: docker compose exec notes node src/admin.ts pair
import { readFileSync } from 'node:fs'
import { check } from './api.ts'
import { readConfig } from './config.ts'
import { HttpError } from './errors.ts'
import { uuid } from './shape.ts'
import { Store } from './store.ts'

const HELP = `node src/admin.ts <command>

  pair                      make a code for one iPad or desktop, good once and for ten minutes
  password [--off]          let any desktop in with the password typed on standard input; --off goes back to codes only
  devices                   list the devices and when each was last heard from
  revoke <device>           disconnect a device at once
  notebooks                 list the notebooks, deleted ones too
  history <notebook>        list the revisions kept of a notebook, or of "library"
  restore <notebook> [rev]  bring back a deleted notebook, or one old revision
  space                     show what is in use
  check [--drop]            check every file against its hash; --drop forgets damaged ones, so the iPad sends them again
  renew                     after putting the notes back from a copy: every iPad sends what the copy lacks`

const when = (time: number | null) => time === null ? 'never' : new Date(time).toISOString().slice(0, 16).replace('T', ' ')
const gigabytes = (bytes: number) => `${(bytes / 1e9).toFixed(2)} GB`

/** `read` gives what was typed on standard input, so that a password is never in the command's own line. */
export async function run(args: string[], store: Store, print: (line: string) => void, read = () => readFileSync(0, 'utf8')): Promise<number> {
  const [command, target, extra] = args
  const id = target === 'library' ? target : uuid(target)
  const needID = (): string => {
    if (!id) throw new HttpError(400, 'invalid', 'Give the whole ID, as the list shows it.')
    return id
  }
  switch (command) {
    case 'pair':
      print(store.makeCode())
      print('Type this on the device within ten minutes. It works once.')
      return 0
    case 'password': {
      if (target === '--off') {
        store.setPassword(null)
        print('Desktops need a code again. Those that are in stay in until they are revoked.')
        return 0
      }
      const password = read().replace(/[\r\n]+$/, '')
      if (password.length < 8 || password.length > 200) throw new HttpError(400, 'invalid', 'A password has 8 to 200 characters. Type it on standard input.')
      store.setPassword(password)
      print('Any desktop can now be let in with it. iPads still need a code.')
      return 0
    }
    case 'devices':
      for (const device of store.devices()) {
        print(`${device.id}  ${device.kind.padEnd(6)}  seen ${when(device.seen)}  ${device.revoked === null ? '' : 'REVOKED  '}${device.name}`)
      }
      return 0
    case 'revoke':
      if (!store.revoke(needID())) throw new HttpError(404, 'not_found', 'There is no such device, or it was revoked already.')
      print('Revoked.')
      return 0
    case 'notebooks':
      for (const notebook of store.titles()) print(`${notebook.id}  ${notebook.deleted === null ? '' : `DELETED ${when(notebook.deleted)}  `}${notebook.title}`)
      return 0
    case 'history':
      for (const doc of store.history(needID())) print(`${doc.rev}  ${doc.kind.padEnd(7)}  ${when(doc.made)}  ${doc.ended === null ? 'current' : `replaced ${when(doc.ended)}`}`)
      return 0
    case 'restore': {
      const kept = store.history(needID())
      const revs = extra !== undefined ? [Number(extra)]
        : (['view', 'backup'] as const).flatMap(kind => kept.find(doc => doc.kind === kind && kept.every(other => other.ended !== null))?.rev ?? [])
      if (revs.length === 0) throw new HttpError(400, 'invalid', 'It isn’t deleted, or nothing of it is left. Give a revision from its history.')
      store.restore(needID(), revs, (kind, value, id) => check[kind](value, id))
      print('Restored. The iPad gets it with Restore from Server.')
      return 0
    }
    case 'space':
      print(`${gigabytes(store.used())} of ${gigabytes(store.config.limit)} in use, ${gigabytes(store.free())} free for notes`)
      return 0
    case 'check': {
      const bad = await store.damaged()
      bad.forEach(hash => print(`damaged ${hash}`))
      if (target === '--drop' && bad.length > 0) store.drop(bad)
      print(bad.length === 0 ? 'Every file is as it was sent.' : target === '--drop' ? 'Forgotten. The iPad sends them again at its next sync.' : 'Run it again with --drop to forget these.')
      return bad.length === 0 || target === '--drop' ? 0 : 1
    }
    case 'renew':
      store.renew()
      print('Renewed. Every iPad offers all it has at its next sync, and every desktop reads its copy again.')
      return 0
    default:
      print(HELP)
      return command === undefined || command === 'help' ? 0 : 1
  }
}

if (import.meta.main) {
  const store = new Store(readConfig())
  try {
    process.exitCode = await run(process.argv.slice(2), store, line => console.log(line))
  } catch (error) {
    if (!(error instanceof HttpError)) throw error
    console.error(error.message)
    process.exitCode = 1
  } finally {
    store.close()
  }
}
