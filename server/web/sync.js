// Sync Now: asks the iPad, through the server, to save what is being written and send it at once, and follows what came of it.
import { ask, SignedOut } from './copy.js'

/** How long the iPad has to answer, and how long the page goes on saying that it sends. */
const NO_ANSWER = 15_000, STILL_SENDING = 180_000
/** How long what came of it is shown: all is well only for as long as that is news. */
const WELL = 60_000, TROUBLE = 300_000

const PROBLEMS = {
  unsaved: 'The iPad couldn’t save your latest writing. Look at it there, then try again.',
  failed: 'The iPad couldn’t send everything. Settings › Server on it says why.',
  busy: 'A notebook in use on the iPad will be sent later.',
  look: 'Some of it needs an answer on the iPad, in Settings › Server.',
}

export class SyncNow {
  /** `copy` hears from the server, and `onChange` is called when there is something else to show. */
  constructor(copy, onChange = () => {}) {
    Object.assign(this, { copy, onChange })
    this.clear()
  }

  clear() {
    clearTimeout(this.timer)
    /** Null, 'asking' until the iPad answers, or 'sending'. */
    this.state = null
    /** What came of the last one, and whether that is bad news. */
    this.note = ''
    this.isLate = false
    /** The step on the server that asked, until it is done. Later ones cover it, whoever asked for them. */
    this.n = null
    /** The last step the iPad was heard of in. */
    this.heard = null
    /** Tells this press from those before it, whose answers may still come. */
    this.press = null
  }

  /** For another connection, or none. */
  reset() {
    this.clear()
    this.onChange()
  }

  get text() { return this.state === 'asking' ? 'Asking the iPad…' : this.state === 'sending' ? 'The iPad is sending…' : this.note }

  async run() {
    if (this.state) return
    this.clear()
    const press = this.press = {}
    this.show('asking')
    this.waitForAnswer()
    // Also ends the pause after a failure, or of a page that was in the background.
    this.copy.wakeUp()
    try {
      const { body } = await ask('POST', '/viewer/sync', {})
      if (this.press !== press) return
      this.n = body.n
      // An app that can't be asked still sends by itself.
      if (body.isOld) this.end('The app on the iPad needs its update first. Until then it only syncs by itself.', true)
      // At work on one from before, after which it does this one.
      else if (body.isBusy) this.send()
      // It may have been heard of already.
      this.hear()
    } catch (error) {
      if (this.press === press) this.end(error instanceof SignedOut ? 'This computer is no longer connected.' : 'The server couldn’t be reached.', true)
    }
  }

  /** There is news of the iPad. Late news counts too, and corrects what was said. */
  hear() {
    const { sync } = this.copy
    if (this.n === null || sync.n < this.n || sync.n === this.heard) return
    if (sync.state === 'done') {
      this.n = null
      this.end(sync.problem ? PROBLEMS[sync.problem] ?? PROBLEMS.failed : 'Everything is up to date', Boolean(sync.problem))
    } else if (sync.state === 'heard') {
      this.heard = sync.n
      this.send()
    }
  }

  send() {
    if (this.state !== 'sending') this.show('sending')
    this.after(STILL_SENDING, () => this.end('The iPad is still sending. New pages show up here as they arrive.', true))
  }

  waitForAnswer() {
    this.after(NO_ANSWER, () => {
      // Nothing is heard while many notes are being fetched.
      if (this.copy.isTaking) this.waitForAnswer()
      else this.end('The iPad didn’t answer. Open the app on it, then try again.', true)
    })
  }

  after(length, then) {
    clearTimeout(this.timer)
    this.timer = setTimeout(then, length)
  }

  end(note, isLate = false) {
    this.show(null, note, isLate)
    this.after(isLate ? TROUBLE : WELL, () => this.show(null))
  }

  show(state, note = '', isLate = false) {
    Object.assign(this, { state, note, isLate })
    this.onChange()
  }
}
