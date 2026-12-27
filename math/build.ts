// Packs the checker into the one plain script the app runs, with nothing but what comes with Node: node build.ts
import { readFileSync, writeFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const FILES = ['latex', 'poly', 'number', 'check', 'lines', 'units', 'derive', 'graph', 'elements', 'chem', 'triangle']
// A .js file would be handed to the compiler by Xcode; a .txt is copied into the app.
export const OUTPUT = new URL('../OwlLuna/Resources/MathCheck.txt', import.meta.url)

/** Each file becomes a function that returns what it exports, so that their private names can't clash. _check and the rest are named apart from what they export. */
export function bundle(): string {
  const parts = FILES.map(name => {
    const source = readFileSync(new URL(`src/${name}.ts`, import.meta.url), 'utf8').replaceAll('\r\n', '\n')
    const exported: string[] = []
    const code = stripTypeScriptTypes(source)
      .replace(/^import \{([^}]*)\} from '\.\/(\w+)\.ts'/gm, (_, names: string, from: string) =>
        `const { ${names.split(',').map(n => n.trim()).filter(n => n).join(', ')} } = _${from}`)
      .replace(/^export (class|const|function) (\w+)/gm, (_, kind: string, id: string) => { exported.push(id); return `${kind} ${id}` })
      .replace(/^\s*\/\/.*$/gm, '').replace(/[ \t]+$/gm, '').replace(/\n{2,}/g, '\n').trim()
    if (/^\s*(import|export)\b/m.test(code)) throw new Error(`${name}.ts has an import or export this can’t pack.`)
    return `const _${name} = (() => {\n${code}\nreturn { ${exported.join(', ')} }\n})()`
  })
  return `// Made by math/build.ts from math/src. Don't edit it here.
"use strict";
var { checkMath, checkLines, checkUnits, graphMath, deriveMath, chemMath, elementTable, triangleMath, vectorMath } = (() => {
${parts.join('\n')}
const reply = (work, otherwise) => { try { return JSON.stringify(work()) } catch { return JSON.stringify(otherwise) } }
const parsed = text => { try { return JSON.parse(text) } catch { return null } }
const unchecked = { status: 'unchecked', reason: '', from: null }
return {
  checkMath: (problem, answer) => reply(() => _check.check(problem, parsed(answer)), { status: 'unchecked', method: 'none', reason: '' }),
  checkLines: text => {
    const given = parsed(text), lines = Array.isArray(given) ? given : []
    return reply(() => _lines.checkLines(lines.map(line => ({ latex: String(line?.latex ?? ''), words: String(line?.words ?? '') }))), lines.map(() => unchecked))
  },
  checkUnits: latex => reply(() => _units.checkUnits(String(latex)), { status: 'unread', reason: '' }),
  graphMath: source => reply(() => _graph.graph(String(source)), { reason: 'It can’t be drawn.' }),
  deriveMath: (source, axis) => reply(() => _graph.derivative(String(source), axis ? String(axis) : undefined), { reason: 'Its derivative can’t be found.' }),
  chemMath: source => reply(() => _chem.chemistry(String(source)), { status: 'unread', reason: 'It can’t be read.', latex: '', balanced: null, substances: [], counts: [] }),
  elementTable: () => reply(() => _elements.ELEMENTS, []),
  triangleMath: (given, radians) => reply(() => _triangle.solveTriangle(parsed(given) ?? {}, Boolean(radians)),
    { status: 'unread', reason: 'It can’t be worked out.', field: null, triangles: [], steps: [] }),
  vectorMath: (given, radians) => {
    const all = parsed(given)
    return reply(() => _triangle.addVectors(Array.isArray(all) ? all : [], Boolean(radians)),
      { status: 'unread', reason: 'It can’t be worked out.', at: null, vectors: [], sum: null, dot: null, between: null, steps: [] })
  },
}
})();
`
}

if (import.meta.main) writeFileSync(OUTPUT, bundle())
