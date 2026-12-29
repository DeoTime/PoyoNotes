// A notebook as a PDF: every page's picture on a page of its own size. Made in the browser, so that it works offline too.
const LARGEST_SIDE = 14_400

/** The parts of a PNG that a PDF takes as they are, or null for a kind that has to be drawn again: see-through, interlaced or with a palette. */
export function readPNG(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  if (bytes.length < 33 || view.getUint32(0) !== 0x89504e47 || view.getUint32(4) !== 0x0d0a1a0a) return null
  const [depth, colour, , , lace] = bytes.subarray(24, 29)
  if (depth !== 8 || (colour !== 0 && colour !== 2) || lace !== 0) return null
  const data = []
  for (let at = 8; at + 12 <= bytes.length;) {
    const length = view.getUint32(at), type = String.fromCharCode(...bytes.subarray(at + 4, at + 8)), end = at + 12 + length
    if (end > bytes.length || type === 'tRNS') return null
    if (type === 'IDAT') data.push(bytes.subarray(at + 8, end - 4))
    if (type === 'IEND') return data.length > 0 ? { width: view.getUint32(16), height: view.getUint32(20), channels: colour === 0 ? 1 : 3, data } : null
    at = end
  }
  return null
}

/** Any other picture, drawn on white and kept as a JPEG. */
async function redraw(blob) {
  const image = await createImageBitmap(blob), { width, height } = image, canvas = new OffscreenCanvas(width, height), context = canvas.getContext('2d')
  context.fillStyle = '#fff'
  context.fillRect(0, 0, width, height)
  context.drawImage(image, 0, 0)
  image.close()
  const jpeg = await canvas.convertToBlob({ type: 'image/jpeg', quality: 0.95 })
  return { width, height, channels: 3, isJPEG: true, data: [new Uint8Array(await jpeg.arrayBuffer())] }
}

/** Text as a PDF has it, in UTF-16. */
const textOf = text => `<FEFF${Array.from({ length: text.length }, (_, index) => text.charCodeAt(index).toString(16).padStart(4, '0')).join('')}>`

/** Pages of `{ width, height, picture }`, in points. One without a picture is left blank. */
export function makePDF(title, pages) {
  const parts = [], starts = []
  let size = 0
  const add = part => {
    const bytes = typeof part === 'string' ? new TextEncoder().encode(part) : part
    parts.push(bytes)
    size += bytes.length
  }
  const object = (number, dictionary, data) => {
    starts[number] = size
    add(`${number} 0 obj\n`)
    if (data) {
      add(`<< ${dictionary} /Length ${data.reduce((sum, part) => sum + part.length, 0)} >>\nstream\n`)
      data.forEach(add)
      add('\nendstream')
    } else add(`<< ${dictionary} >>`)
    add('\nendobj\n')
  }
  // The second line says to whatever passes it on that this isn't text.
  add('%PDF-1.7\n')
  add(new Uint8Array([0x25, 0xe2, 0xe3, 0xcf, 0xd3, 0x0a]))
  const first = 4, numberOf = index => first + index * 3
  object(1, '/Type /Catalog /Pages 2 0 R /ViewerPreferences << /DisplayDocTitle true >>')
  object(2, `/Type /Pages /Count ${pages.length} /Kids [${pages.map((_, index) => `${numberOf(index)} 0 R`).join(' ')}]`)
  object(3, `/Title ${textOf(title)} /Producer (PoyoNotes)`)
  pages.forEach(({ width, height, picture }, index) => {
    const number = numberOf(index), scale = Math.min(1, LARGEST_SIDE / Math.max(width, height)), [w, h] = [width, height].map(side => Number((side * scale).toFixed(2)))
    object(number, `/Type /Page /Parent 2 0 R /MediaBox [0 0 ${w} ${h}] /Resources << ${picture ? `/XObject << /P ${number + 2} 0 R >> ` : ''}>> /Contents ${number + 1} 0 R`)
    object(number + 1, '', [new TextEncoder().encode(picture ? `q ${w} 0 0 ${h} 0 0 cm /P Do Q` : '')])
    if (!picture) return object(number + 2, '')
    const filter = picture.isJPEG ? '/Filter /DCTDecode'
      : `/Filter /FlateDecode /DecodeParms << /Predictor 15 /Colors ${picture.channels} /BitsPerComponent 8 /Columns ${picture.width} >>`
    object(number + 2, `/Type /XObject /Subtype /Image /Width ${picture.width} /Height ${picture.height} /ColorSpace /${picture.channels === 1 ? 'DeviceGray' : 'DeviceRGB'} /BitsPerComponent 8 ${filter}`, picture.data)
  })
  const table = size
  add(`xref\n0 ${starts.length}\n0000000000 65535 f \n${starts.slice(1).map(start => `${String(start).padStart(10, '0')} 00000 n \n`).join('')}`)
  add(`trailer\n<< /Size ${starts.length} /Root 1 0 R /Info 3 0 R >>\nstartxref\n${table}\n%%EOF\n`)
  return new Blob(parts, { type: 'application/pdf' })
}

/** The pictures of these pages in their order, null for one that the iPad hasn't sent yet or that can't be read. Throws when one can't be fetched. */
export async function fetchPictures(pages, onProgress = () => {}) {
  const pictures = new Array(pages.length).fill(null), waiting = [...pages.keys()]
  let done = 0, hasFailed = false
  const take = async () => {
    for (let index = waiting.shift(); index !== undefined; index = waiting.shift()) {
      const hash = pages[index].image?.sha256
      try {
        if (/^[0-9a-f]{64}$/.test(hash ?? '')) {
          const response = await fetch(`/v1/blobs/${hash}`)
          if (response.ok) {
            const blob = await response.blob()
            pictures[index] = readPNG(new Uint8Array(await blob.arrayBuffer())) ?? await redraw(blob).catch(() => null)
          } else if (response.status !== 404) throw new Error(`The server said ${response.status}.`)
        }
      } catch (error) {
        waiting.length = 0
        hasFailed = true
        throw error
      }
      // Those still on their way when one failed are nobody's news any more.
      if (!hasFailed) onProgress(++done)
    }
  }
  await Promise.all([take(), take(), take(), take()])
  return pictures
}

/** A title as a file's name, without what Windows doesn't allow in one. */
export function fileName(title) {
  const name = Array.from(title.replace(/[\p{Cc}\\/:*?"<>|]+/gu, ' ').replace(/\s+/g, ' ')).slice(0, 120).join('').replace(/^[. ]+|[. ]+$/g, '')
  return `${name || 'Notebook'}.pdf`
}

export function save(blob, name) {
  const address = URL.createObjectURL(blob), link = document.createElement('a')
  link.href = address
  link.download = name
  link.click()
  // Some browsers only start reading it after a moment.
  setTimeout(() => URL.revokeObjectURL(address), 60_000)
}
