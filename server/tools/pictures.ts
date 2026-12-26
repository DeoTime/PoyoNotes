// Pictures of made-up handwritten pages, so that the viewer has something to show without an iPad.
import { crc32, deflateSync } from 'node:zlib'

type Point = [number, number]
type Colour = [number, number, number]

/** Each character as pen strokes on a square of 10 by 10, with y down. */
const STROKES: Record<string, string> = {
  '0': '5,0 2,2 1,5 2,9 5,10 8,8 9,5 8,1 5,0', '1': '3,2 5,0 5,10', '2': '1,2 4,0 8,2 7,5 1,10 9,10', '3': '1,1 6,0 8,2 5,5 8,7 6,10 1,9',
  '4': '6,10 6,0 1,7 9,7', '5': '8,0 2,0 2,4 6,4 8,7 6,10 1,9', '6': '7,0 2,5 2,9 5,10 8,8 6,5 2,7', '7': '1,0 9,0 4,10', '8': '5,5 2,2 5,0 8,2 5,5 2,8 5,10 8,8 5,5',
  '9': '8,3 5,5 2,3 4,0 8,1 8,4 7,10', x: '1,4 8,10|8,4 1,10', y: '1,4 4,8|8,4 3,13', a: '8,5 4,4 1,7 4,10 8,8|8,4 8,10', b: '2,0 2,10 7,9 7,5 2,6', n: '2,4 2,10|2,6 5,4 8,6 8,10',
  s: '8,4 3,4 3,7 8,7 7,10 2,10', i: '4,4 4,10|4,1 4,2', t: '4,1 4,9 7,10|1,4 7,4', '=': '1,5 9,5|1,8 9,8', '+': '5,3 5,9|1,6 9,6', '-': '1,6 9,6', '(': '6,-1 3,3 3,7 6,11', ')': '3,-1 6,3 6,7 3,11',
  '/': '8,-1 1,11', '.': '4,9 5,10', ',': '5,9 4,12', d: '7,0 7,10 2,9 2,5 7,6', o: '5,4 1,7 5,10 8,7 5,4', r: '2,4 2,10|2,6 6,4', e: '1,7 8,7 5,4 1,7 4,10 8,9', '√': '0,6 2,5 4,10 8,-1 13,-1',
}

function chunk(type: string, data: Buffer): Buffer {
  const out = Buffer.alloc(12 + data.length)
  out.writeUInt32BE(data.length, 0)
  out.write(type, 4, 'latin1')
  data.copy(out, 8)
  out.writeUInt32BE(crc32(out.subarray(4, 8 + data.length)), 8 + data.length)
  return out
}

/** Lined paper with these lines written on it. `^` raises the character after it. */
export function drawPage(lines: string[], { width = 1224, height = 1584, ink = [27, 34, 48] as Colour, size = 5 } = {}): Buffer {
  const row = width * 3 + 1, pixels = Buffer.alloc(row * height, 0xff)
  for (let y = 0; y < height; y++) {
    pixels[y * row] = 0
    const isRule = y > 150 && y % 70 < 2
    for (let x = 0; x < width; x++) {
      const at = y * row + 1 + x * 3, colour: Colour = x === 130 || x === 131 ? [232, 170, 160] : isRule ? [199, 211, 226] : [253, 252, 248]
      pixels.set(colour, at)
    }
  }
  const dot = (cx: number, cy: number, radius: number) => {
    for (let y = Math.max(0, Math.floor(cy - radius - 1)); y <= Math.min(height - 1, cy + radius + 1); y++) {
      for (let x = Math.max(0, Math.floor(cx - radius - 1)); x <= Math.min(width - 1, cx + radius + 1); x++) {
        const cover = Math.min(1, Math.max(0, radius + 0.5 - Math.hypot(x - cx, y - cy)))
        const at = y * row + 1 + x * 3
        for (let i = 0; i < 3; i++) pixels[at + i] = Math.min(pixels[at + i], Math.round(255 - (255 - ink[i]) * cover))
      }
    }
  }
  const line = ([ax, ay]: Point, [bx, by]: Point) => {
    const steps = Math.max(1, Math.ceil(Math.hypot(bx - ax, by - ay)))
    for (let i = 0; i <= steps; i++) dot(ax + (bx - ax) * i / steps, ay + (by - ay) * i / steps, 2.4)
  }
  lines.forEach((text, index) => {
    let x = 160, raised = false
    const base = 170 + index * 140
    for (const character of text) {
      if (character === '^') { raised = true; continue }
      const scale = raised ? size * 0.6 : size, top = raised ? base - 24 : base
      for (const stroke of (STROKES[character] ?? '').split('|').filter(part => part)) {
        const points = stroke.split(' ').map(point => point.split(',').map(Number) as Point)
          .map(([px, py]): Point => [x + px * scale + Math.sin(py + x) * 1.2, top + py * scale + Math.cos(px + x) * 1.2])
        for (let i = 1; i < points.length; i++) line(points[i - 1], points[i])
      }
      x += (character === ' ' ? 6 : 12) * scale
      raised = false
    }
  })
  const header = Buffer.alloc(13)
  header.writeUInt32BE(width, 0)
  header.writeUInt32BE(height, 4)
  header.set([8, 2, 0, 0, 0], 8)
  return Buffer.concat([Buffer.from('\x89PNG\r\n\x1a\n', 'latin1'), chunk('IHDR', header), chunk('IDAT', deflateSync(pixels, { level: 6 })), chunk('IEND', Buffer.alloc(0))])
}
