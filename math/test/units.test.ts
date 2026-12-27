import assert from 'node:assert/strict'
import { test } from 'node:test'
import { checkUnits } from '../src/units.ts'

/** Units are written in square brackets here: 5[m/s]. */
function table(name: string, status: string, rows: string[]) {
  test(name, () => {
    for (const row of rows) {
      const got = checkUnits(row.replace(/\[([^\]]*)\]/g, (_, unit) => `\\mathrm{${unit}}`))
      assert.equal(got.status, status, `${row}: ${JSON.stringify(got)}`)
    }
  })
}

table('units that agree', 'ok', [
  '5\\,[m/s^{2}]', '5[kg\\cdot m/s^2]=5[N]', '4[J/(kg·K)]', '5[m/s/s]', '3[min]=180[s]', '2[cd]', '30[rad]/2[s]=15[1/s]',
  '5[km]+300[m]=5.3[km]', '90[km/h]=25[m/s]', '100[km/h]\\approx 27.8[m/s]', '1[mi]=1.6[km]', '2[cm^3]=2[mL]', '5[\\mu m]=0.005[mm]', '3[kW\\cdot h]=10.8[MJ]',
  '\\frac{100[m]}{5[s]}=20[m/s]', '100[m]/5[s]=20[m/s]', 'E=\\frac{1}{2}(2[kg])(3[m/s])^2=9[J]', 'A=3[m]\\cdot 4[m]=12[m]^2', '\\sqrt{16[m]^2}=4[m]',
  '5[m]-0=5[m]', 'd=5[m]', '\\frac{1}{2}[m]=50[cm]', '10^{3}[g]=1[kg]',
])

table('units that differ', 'wrong', [
  '5[m]+3[s]', '100[m]/5[s]=20[m]', 'A=3[m]\\cdot 4[m]=12[m]', 'd=5[m]=3[s]', 'x+5[m]=3[s]', '\\sqrt{16[m]^2}=4[m]^2', '5[N]=5[J]',
  '5[km]=500[m]', '1[lb]=2.2[kg]', '90[km/h]=324[m/s]',
])

table('one amount in two units', 'ok', [
  '90[min]=1[h]30[min]', '3[h]20[min]=200[min]', '2[h]\\,30[min]=2.5[h]', '5[ft]\\ 6[in]=66[in]', '5[ft]~6[in]=66[in]', '-5[ft]6[in]=-66[in]', '1[h]30[min]20[s]=5420[s]',
  '\\frac{90[km]}{1[h]30[min]}=60[km/h]', '90[km]/1[h]30[min]=60[km/h]', '60[km/h]\\cdot 1[h]30[min]=90[km]', '60[km/h]1[h]30[min]=90[km]', '3[h]20[min]-1[h]30[min]=1[h]50[min]',
  '\\frac{1}{2}[h]30[min]=60[min]', '170[cm]=5[ft]7[in]',
  // A product all the same.
  'A=3[m]4[m]=12[m]^2', '3[N]2[m]=6[J]',
])
table('one amount in two units, got wrong', 'wrong', ['1[h]30[min]=1.3[h]', '1[h]30[min]=30[m]', '1[h]\\cdot 30[min]=90[min]', '1[h]30[min]+2[m]', '90[min]=1[h]50[min]'])

table('conversions that were rounded', 'unread', [
  '20[min]\\approx 0.3[h]', '20[min]=0.3[h]', '45[min]=0.8[h]', '100[g]\\approx 0.2[lb]', '5[m]=16[ft]', '100[km]=60[mi]', '10[mi]\\approx 20[km]', '1[d]≈9\\times 10^4[s]',
  '5[km]=5000[m]\\approx 3[mi]', '20[mi]=30[km]', '402[lb]=200000[g]', 'A=2[m]50[cm]=1[m]^2',
])
table('conversions that are only wrong', 'wrong', [
  '5[km]\\approx 500[m]', '124[h]\\approx 10[d]', '1[h]=60[s]', '60[s]=1[h]', '1[km]=500[m]', '1[lb]\\approx 2.2[kg]', '2[h]=100[min]', '5[m]≈3[s]', '1[h]30[min]=5400[s]=1.4[h]', '20[min]=0.3[h]=500[s]',
])

table('units left out, or that can’t be known', 'unread', [
  'v=\\frac{20}{4}=5[m/s]', '5[m]+3=8[m]', '2a=5[m]', '\\sin(5[m])', '2^{3[m]}=8', '4[J/kg·K]', '20^\\circ[C]', '5[apples]', '1/2[m]=50[cm]', '6[J]/2[kg]\\cdot[K]',
  'v_{[N]}=3[N]', '5\\%[m]', '\\int 5[m]',
])

table('no units', 'none', ['', 'x+3=5', 'x=2 \\text{ or } x=3', '\\frac{[d]y}{[d]x}=3', '[e]^{x}=1', '5m+3s'])

test('nothing makes it throw', () => {
  for (const source of ['\\mathrm{', '\\mathrm{}', '\\mathrm{m}^', '\\mathrm{m}=\\mathrm{s}='.repeat(20), '\\mathrm{m}'.repeat(400), '\\mathrm{m^{99}}^{99}=\\mathrm{s}', '\\mathrm{__proto__}', '\\mathrm{constructor}',
    '\\mathrm{(((((m)))))}', '\\frac{1}{0}\\mathrm{m}=2\\mathrm{km}']) {
    assert.ok(['ok', 'wrong', 'none', 'unread'].includes(checkUnits(source).status), source)
  }
})
