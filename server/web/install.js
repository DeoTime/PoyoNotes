// Installing the app on the iPad this page is open on. iPadOS fetches it itself, from an address that only someone signed in is told.
import { ask } from './copy.js'
import { h, icon } from './parts.js'

/** Safari on an iPad says that it is a Mac, but no Mac has a touch screen. */
export const isIPad = ({ userAgent, maxTouchPoints }) => /iPad/.test(userAgent) || (/Macintosh/.test(userAgent) && maxTouchPoints > 1)

export const installAddress = (origin, key) => `itms-services://?action=download-manifest&url=${encodeURIComponent(`${origin}/install/${key}/app.plist`)}`

/** Puts the button in `place`, or nothing: anywhere but on an iPad, or when no app is signed. */
export async function offerInstall(place) {
  if (!isIPad(navigator)) return
  try {
    const { body: { app } } = await ask('GET', '/viewer/install')
    place.replaceChildren(...app ? [h('a', { class: 'button small install', href: installAddress(location.origin, app.key) }, icon('send'), `Install PoyoNotes ${app.version}`)] : [])
  } catch { /* It is offered the next time the page is opened. */ }
}
