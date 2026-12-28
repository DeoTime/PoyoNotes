// Sync Now: asks the iPad, through the server, to save what is being written and send it at once, and follows what came of it.
import { ask, SignedOut } from './copy.js'

/** How long the iPad has to answer, and how long the page goes on saying that it sends. */
const NO_ANSWER = 15_000, STILL_SENDING = 180_000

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
    /** Null, 'asking' until the iPad answers, or 'sending'. */
    this.state = null
    /** What came of the last one. */
    this.note = ''
    this.isLate = false
    this.id = null
  }

  get text() { return this.state === 'asking' ? 'Asking the iPad…' : this.state === 'sending' ? 'The iPad is sending…' : this.note }

  async run() {
    if (this.state) return
    this.id = null
    this.show('asking')
    this.wait(NO_ANSWER, 'The iPad didn’t answer. Open Math Notes on it, then try again.')
    // Also ends the pause after a failure, or of a page that was in the background.
    this.copy.wakeUp()
    try {
      const { body } = await ask('POST', '/viewer/sync', {})
      if (!this.state) return
      this.id = body.id
      // It may have been heard of already.
      this.hear()
    } catch (error) {
      this.end(error instanceof SignedOut ? 'This computer is no longer connected.' : 'The server couldn’t be reached.', true)
    }
  }

  /** The copy was brought up to date. What the iPad sent is here by the time it is said to be done. */
  hear() {
    const { sync } = this.copy
    if (!this.state || !this.id || sync.id !== this.id) return
    if (sync.state === 'done') this.end(sync.problem ? PROBLEMS[sync.problem] ?? PROBLEMS.failed : 'Everything is up to date', Boolean(sync.problem))
    else if (sync.state === 'heard' && this.state === 'asking') {
      this.show('sending')
      this.wait(STILL_SENDING, 'The iPad is still sending. New pages show up here as they arrive.')
    }
  }

  wait(length, note) {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.end(note, true), length)
  }

  end(note, isLate = false) {
    clearTimeout(this.timer)
    this.show(null, note, isLate)
  }

  show(state, note = '', isLate = false) {
    Object.assign(this, { state, note, isLate })
    this.onChange()
  }
}
