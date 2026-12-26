import assert from 'node:assert/strict'
import { test } from 'node:test'
import { type Answer, check } from '../src/check.ts'

const x = (...latex: string[]): Answer => ({ kind: 'solutions', solutions: latex.map(l => ({ variable: 'x', latex: l })) })
const is = (latex: string): Answer => ({ kind: 'expression', latex })
const none: Answer = { kind: 'none' }
const all: Answer = { kind: 'all_reals' }

function table(name: string, status: string, rows: [string, Answer][]) {
  test(name, () => {
    for (const [problem, answer] of rows) {
      const result = check(problem, answer)
      assert.equal(result.status, status, `${problem} with ${JSON.stringify(answer)}: ${JSON.stringify(result)}`)
    }
  })
}

table('right solutions', 'checked', [
  ['x^2-5x+6=0', x('2', '3')],
  ['x^2-5x+6=0', x('3', '2', '2')],
  ['x^2-5x+2=0', x('\\frac{5+\\sqrt{17}}{2}', '\\frac{5-\\sqrt{17}}{2}')],
  ['2x+3=7', x('2')],
  ['3x=1', x('\\frac{1}{3}')],
  ['0.5x=1.25', x('2.5')],
  ['x^2=0', x('0')],
  ['(x-1)^2(x+2)=0', x('1', '-2')],
  ['x^3-2=0', x('\\sqrt[3]{2}')],
  ['x^4-10x^2+1=0', x('\\sqrt{2}+\\sqrt{3}', '\\sqrt{3}-\\sqrt{2}', '\\sqrt{2}-\\sqrt{3}', '-\\sqrt{2}-\\sqrt{3}')],
  ['\\frac{x^2-1}{x-1}=0', x('-1')],
  ['\\frac{1}{x}+\\frac{1}{x+1}=\\frac{3}{2}', x('1', '-\\frac{2}{3}')],
  ['x^2+1=0', none],
  ['\\frac{1}{x}=0', none],
  ['\\frac{x}{x}=2', none],
  ['2(x+1)=2x+2', all],
])

table('wrong solutions', 'mismatch', [
  ['x^2-5x+6=0', x('2')],
  ['x^2-5x+6=0', x('2', '2')],
  ['x^2-5x+6=0', x('2', '4')],
  ['x^2-5x+6=0', x('2', '3', '5')],
  ['x^2-5x+6=0', x('2.5')],
  ['x^2-5x+6=0', none],
  ['x^2-5x+6=0', all],
  ['x^2+1=0', x('1')],
  ['x^2-2=0', x('\\sqrt{2}')],
  ['x^2-2=0', x('\\sqrt{2}', '-\\sqrt{2}', '\\sqrt{3}')],
  ['\\frac{x^2-1}{x-1}=0', x('1', '-1')],
  ['\\sqrt{x+2}=x', x('2', '-1')],
  ['\\log_{2}(x)+\\log_{2}(x-2)=3', x('4', '-2')],
  ['2(x+1)=2x+2', x('1')],
])

table('solutions that can’t be settled', 'unchecked', [
  ['x^2-5x+2=0', x('4.56', '0.44')],
  ['\\frac{x}{x}=1', all],
  ['\\sqrt{x+2}=x', x('2')],
  ['\\sin x=0', x('0')],
  ['x^2+y^2=1', x('0')],
  ['x^2+1=0', x('i', '-i')],
  ['x^2-4=0', x('\\pm 2')],
  ['ax+b=0', x('-\\frac{b}{a}')],
  ['x<3', x('2')],
  ['x=1=1', x('1')],
  ['x^{20}=1', x('1', '-1')],
  ['2x+3=7', { kind: 'solutions', solutions: [{ variable: 'y', latex: '2' }] }],
  ['2x+3=7', { kind: 'solutions', solutions: [] }],
  ['2x+3=7', is('2')],
])

table('right values and equal expressions', 'checked', [
  ['3+4=', is('7')],
  ['\\frac{1}{3}+\\frac{1}{6}', is('\\frac{1}{2}')],
  ['\\frac{1}{4}', is('0.25')],
  ['\\sqrt{12}', is('2\\sqrt{3}')],
  ['\\sin\\frac{\\pi}{6}', is('\\frac{1}{2}')],
  ['\\log_{2}(8)', is('3')],
  ['\\ln(e^{2})', is('2')],
  ['(x+1)^2', is('x^2+2x+1')],
  ['\\sin^2 x+\\cos^2 x', is('1')],
  ['\\sin 2x', is('2\\sin x\\cos x')],
  ['\\frac{x^2-1}{x-1}', is('x+1')],
  ['\\sqrt{x^2}', is('\\left|x\\right|')],
  ['(a+b)(a-b)', is('a^2-b^2')],
])

table('wrong values and unequal expressions', 'mismatch', [
  ['x|y^2-4|', is('x(y^2-4)')],
  ['3+4=', is('8')],
  ['\\frac{1}{3}', is('0.34')],
  ['\\sqrt{12}', is('3\\sqrt{2}')],
  ['(x+1)^2', is('x^2+1')],
  ['\\sqrt{x^2}', is('x')],
  ['\\sin 2x', is('2\\sin x')],
  ['-3^2', is('9')],
])

table('expressions that can’t be settled', 'unchecked', [
  ['(x+1)^2', is('(x+1)^2')],
  ['\\frac{1}{3}', is('0.333')],
  ['\\sqrt{2}', is('1.41')],
  ['\\pi', is('3.14')],
  ['\\frac{1}{0}', is('0')],
  ['\\int x\\,dx', is('\\frac{x^2}{2}')],
  ['(x+1)^2', is('x^2+2x+c')],
  ['\\begin{matrix}1\\end{matrix}', is('1')],
])

table('writing that can be read in two ways', 'unchecked', [
  ['1/2x', is('\\frac{x}{2}')],
  ['1\\frac{1}{2}', is('\\frac{3}{2}')],
  ['|x|x|x|', is('x^2|x|')],
  ['x^23', is('x^{23}')],
  ['f(x)', is('fx')],
  ['\\log 100', is('2')],
  ['\\sin x(x+1)', is('(x+1)\\sin x')],
  ['\\sin(x)^2', is('\\sin^2 x')],
  ['8/2/2', is('2')],
  ['1,000+1', is('1001')],
  ['(-8)^{\\frac{1}{3}}', is('-2')],
])

table('one solution, and no room for another', 'checked', [
  ['2^{x}=8', x('3')],
  ['\\log_{2}(x+3)=4', x('13')],
  ['\\ln(2x+1)=3', x('\\frac{e^3-1}{2}')],
  ['\\sqrt{x+2}=5', x('23')],
  ['5=\\sqrt[3]{x}', x('125')],
  ['A=\\pi(5)^{2}', { kind: 'solutions', solutions: [{ variable: 'A', latex: '25\\pi' }] }],
  ['x=2^{20}', x('1048576')],
  ['x=\\sqrt{3^2+4^2}', x('5')],
])

table('equations that may have more solutions', 'unchecked', [
  ['e^{x^2}=1', x('0')],
  ['|x|=2', x('2')],
  ['1^{x}=1', x('3')],
  ['0\\sqrt{x}=0', x('4')],
  ['x\\ln(x)=0', x('1')],
  ['\\sin x=\\frac{1}{2}', x('30')],
  ['1000x=5', x('5e-3')],
])

table('large numbers and near misses', 'mismatch', [
  ['2^{50}', is('1125899906842625')],
  ['3^{32}', is('1853020188851842')],
  ['\\sqrt{123456789^2+1}', is('123456789')],
  ['x=10^{10}', x('\\sqrt{10^{20}+1}')],
  ['10^{20}+x', is('10^{20}+2x')],
  ['(x+1000)^5', is('x^5+5000x^4+10000000x^3+10000000000x^2+5000000000000x+1000000000000001')],
  ['\\sin(100\\pi x)', is('0')],
])

table('large numbers that are right', 'checked', [
  ['2^{50}', is('1125899906842624')],
  ['\\sqrt{2^{100}}', is('2^{50}')],
  ['\\cos\\pi', is('-1')],
  ['\\tan^{-1}(1)', is('\\frac{\\pi}{4}')],
  ['\\sin^{-1}(1)', is('\\frac{\\pi}{2}')],
  ['\\cos^{-1}(\\frac{1}{2})', is('\\frac{\\pi}{3}')],
  ['\\sec\\frac{\\pi}{3}', is('2')],
  ['\\csc\\frac{\\pi}{6}', is('2')],
  ['\\cot\\frac{\\pi}{4}', is('1')],
  ['\\exp(1)', is('e')],
  ['8^{\\frac{2}{3}}', is('4')],
  ['\\sqrt{3+2\\sqrt{2}}', is('1+\\sqrt{2}')],
])

table('equal only in some places', 'mismatch', [
  ['|x-15|', is('15-x')],
  ['|x-15|', is('x-15')],
  ['\\sqrt{x^2-30x+225}', is('15-x')],
  ['|x-1000|', is('1000-x')],
  ['x|y|', is('xy')],
  ['\\sqrt{x^2y^2}', is('xy')],
])

table('equal everywhere, both sides of a turn', 'checked', [
  ['|x-15|', is('\\sqrt{(x-15)^2}')],
  ['|15-x|', is('|x-15|')],
  ['|xy|', is('\\left|x\\right|\\left|y\\right|')],
  ['(\\sqrt{x})^2', is('x')],
  ['\\ln(e^{2x})', is('2x')],
  ['\\ln x+\\ln y', is('\\ln(xy)')],
  ['\\sqrt{x^4}', is('x^2')],
])

table('not surely equal', 'unchecked', [
  ['\\ln(x^2)', is('2\\ln(x)')],
  ['x+1', is('\\frac{x^2-1}{x-1}')],
  ['\\sqrt{\\sin^2 x}', is('|\\sin x|')],
  ['\\exp(-800)', is('0')],
  ['\\sin 30', is('\\frac{1}{2}')],
  ['\\tan^{-1}(1)', is('45')],
  ['\\frac{1}{0}', is('1')],
])

table('writing the page shows in one way and LaTeX groups in another', 'unchecked', [
  ['\\ln x\\frac{1}{x}', is('0')],
  ['\\ln x\\sqrt{2}', is('\\ln(\\sqrt{2}x)')],
  ['5cos(0)+2', is('2')],
  ['ln(x^2)', is('xln(x)')],
  ['\\sin 1\\frac{1}{2}\\pi', is('1')],
  ['{-3}^{2}', is('9')],
  ['x^2{-9}=0', x('0')],
  ['\\ln{x+1}', is('\\ln(x+1)')],
  ['\\sin{2}x', is('x\\sin(2)')],
  ['P(0)', is('0')],
  ['f[0]', is('0')],
  ['a_{10}', is('29')],
  ['f^{-1}(x)', is('\\frac{x}{f}')],
  ['y(0)', is('0')],
  ['\\log_{2}(x-1)(x+1)=3', x('3')],
  ['5C_{2}', is('10')],
  ['3km', is('3000m')],
])

test('answers of the wrong shape are never checked', () => {
  const bad = [undefined, null, 1, 'none', {}, { kind: 'None' }, { kind: 'solutions' }, { kind: 'solutions', solutions: [{ variable: 'x' }] },
    { kind: 'solutions', solutions: [null] }, { kind: 'expression' }, { kind: 'expression', latex: 3 }]
  for (const answer of bad) for (const p of ['x=1', 'x^2+1=0', '1+1']) assert.equal(check(p, answer as Answer).status, 'unchecked')
  assert.equal(check(undefined as unknown as string, none).status, 'unchecked')
})

test('the reason says what was not shown', () => {
  assert.match(check('\\frac{x^2-9}{x+3}', is('x-3')).reason, /wherever/)
  assert.match(check('\\frac{6}{8}', is('\\frac{12}{16}')).reason, /simplified/)
  assert.match(check('\\frac{6}{8}', is('\\frac{3}{4}')).reason, /exactly right/)
})

test('hostile input never throws, and is quick', () => {
  const long = (s: string, n: number) => s.repeat(n)
  const problems = [
    '', '=', '==', '\\', '{', '}', '^', '_', long('(', 1900), long('\\sqrt{', 300), long('x+', 900) + 'x=0', long('-', 1900) + '1',
    '9^{9^{9^{9}}}', '(x+1)^{16}(x-1)^{16}=0', '999999999999999999999999x^8+x-999999999999999999999999=0',
    '__proto__', '\\constructor{x}', '\\toString', 'constructor=1', 'x^{-999999999}', '\\frac{1}{x^{16}}=\\frac{1}{x^{15}+1}', '\u0000', '😀',
  ]
  for (const p of problems) {
    for (const a of [x('1'), x(p), is(p), is('1'), none, all]) {
      const start = performance.now()
      const result = check(p, a)
      assert.ok(['checked', 'unchecked', 'mismatch'].includes(result.status))
      assert.ok(performance.now() - start < 100, `${p.slice(0, 40)} took too long`)
    }
  }
})

const degreesOrRadians: [string, Answer][] = [
  ['\\cos(90-x)', is('\\sin(x)')],
  ['\\sin(x+180)', is('-\\sin(x)')],
  ['\\sin(45+x)\\sin(45-x)', is('\\frac{1}{2}\\cos(2x)')],
  ['\\sin(x+30)=\\frac{1}{2}', x('0')],
  ['\\tan(9x)=1', x('5')],
  ['\\sin(x)=1', x('90')],
]
table('what is right in degrees is not called wrong', 'unchecked', degreesOrRadians)

table('what is wrong in degrees and radians is', 'mismatch', [
  ['\\sin(90-x)', is('\\sin(x)')],
  ['\\sin(x+1)', is('\\sin(x)')],
  ['\\sin 30^\\circ', is('\\frac{\\sqrt{3}}{2}')],
])

table('answers with holes the problem lacks', 'unchecked', [
  ['\\sin(x)', is('\\frac{x\\sin(x)}{x}')],
  ['e^{x}', is('\\frac{e^{x}(x-3)}{x-3}')],
  ['\\cos(x)', is('\\frac{\\sin(x)}{\\tan(x)}')],
  ['ab', is('\\frac{ab^2}{b}')],
  ['\\frac{ab}{c}', is('\\frac{ab^2}{bc}')],
  ['\\frac{1}{x-2}+\\sqrt{x}', is('\\frac{x-7}{(x-2)(x-7)}+\\sqrt{x}')],
  ['\\frac{1}{\\cos(x)}', is('\\frac{x}{x\\cos(x)}')],
  ['\\left|(10000000x-1)(10000000x-2)\\right|', is('(10000000x-1)(10000000x-2)')],
])

table('holes the problem has too', 'checked', [
  ['\\frac{1}{a}+\\frac{1}{b}', is('\\frac{a+b}{ab}')],
  ['\\frac{\\sin(x)}{\\cos(x)}', is('\\tan(x)')],
  ['\\frac{x^2-y^2}{x-y}', is('x+y')],
  ['\\frac{1}{x}+\\ln(x)', is('\\frac{1+x\\ln(x)}{x}')],
  ['\\frac{\\sqrt{x}}{x}', is('\\frac{1}{\\sqrt{x}}')],
])

table('differences too small to see', 'unchecked', [
  ['e^{170}+1', is('e^{170}')],
  ['\\ln(1+e^{180})', is('180')],
  ['\\frac{e^{180}}{e^{180}+1}', is('1')],
  ['\\arctan(x)=\\frac{\\pi}{2}', x('10^{80}')],
])

table('writing with two readings', 'unchecked', [
  ['\\log_{2}4\\cdot 8', is('16')],
  ['\\sin 30^{0}', is('0')],
  ['\\sin 5^{0}', is('0')],
  ['2x+30^{0}=90^{0}', x('0')],
  ['(2)\\quad\\frac{1}{2}+\\frac{1}{3}', is('\\frac{4}{3}')],
  ['\\frac{2}{3}^{2}', is('\\frac{4}{3}')],
  ['nC_{2}', is('\\frac{n(n-1)}{2}')],
  ['p(-2)', is('5')],
  ['(f+g)(2)', is('7')],
  ['Ln(2x)', is('\\ln 2+\\ln x')],
  ['arc\\tan(\\sqrt{3})', is('\\frac{\\pi}{3}')],
  ['4L+500ml', is('4500ml')],
  ['x+60^{\\circ}=180^{\\circ}', x('120')],
  ['\\frac{d}{dx}(x^2)', is('2x')],
  ['\\frac{d^{2}}{dx^{2}}x^2', is('2')],
  ['\\frac123', is('\\frac{3}{2}')],
  ['5--3', is('8')],
])

table('ordinary writing', 'checked', [
  ['(1+\\sin x)(1-\\sin x)', is('\\cos^2 x')],
  ['\\sin x\\cdot\\cos x', is('\\frac{1}{2}\\sin(2x)')],
  ['\\sin 30^\\circ', is('\\frac{1}{2}')],
  ['\\cos(60^{\\circ})', is('\\frac{1}{2}')],
  ['\\frac12+\\sqrt4', is('\\frac{5}{2}')],
  ['3\\times-2', is('-6')],
  ['2d+3=7', { kind: 'solutions', solutions: [{ variable: 'd', latex: '2' }] }],
  ['x^2=4.', x('2', '-2')],
  ['3+4=?', is('7')],
  ['(f+g)(f-g)', is('f^2-g^2')],
])
