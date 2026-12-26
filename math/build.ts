// Packs the checker into the one plain script the app runs, with nothing but what comes with Node: node build.ts
import { readFileSync, writeFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const FILES = ['latex', 'poly', 'number', 'check']
// A .js file would be handed to the compiler by Xcode; a .txt is copied into the app.
export const OUTPUT = new URL('../OwlLuna/Resources/MathCheck.txt', import.meta.url)

/** Each file becomes a function that returns what it exports, so that their private names can't clash. */
export function bundle(): string {
  const parts = FILES.map(name => {
    const source = readFileSync(new URL(`src/${name}.ts`, import.meta.url), 'utf8').replaceAll('\r\n', '\n')
    const exported: string[] = []
    const code = stripTypeScriptTypes(source)
      .replace(/^import \{([^}]*)\} from '\.\/(\w+)\.ts'/gm, (_, names: string, from: string) =>
        `const { ${names.split(',').map(n => n.trim()).filter(n => n).join(', ')} } = ${from}`)
      .replace(/^export (class|const|function) (\w+)/gm, (_, kind: string, id: string) => { exported.push(id); return `${kind} ${id}` })
      .replace(/^\s*\/\/.*$/gm, '').replace(/[ \t]+$/gm, '').replace(/\n{2,}/g, '\n').trim()
    if (/^\s*(import|export)\b/m.test(code)) throw new Error(`${name}.ts has an import or export this can’t pack.`)
    return `const ${name} = (() => {\n${code}\nreturn { ${exported.join(', ')} }\n})()`
  })
  return `// Made by math/build.ts from math/src. Don't edit it here.
"use strict";
var checkMath = (() => {
${parts.join('\n')}
return (problem, answer) => {
  let given
  try { given = JSON.parse(answer) } catch { given = null }
  try { return JSON.stringify(check.check(problem, given)) } catch { return JSON.stringify({ status: 'unchecked', method: 'none', reason: '' }) }
}
})();
`
}

if (import.meta.main) writeFileSync(OUTPUT, bundle())
