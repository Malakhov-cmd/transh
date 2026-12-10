// Смоук JS-твина calculator.html — та же контрактная проверка, что golden_test.sh для bash-канона.
// Запуск: node calc/tests/js_smoke.js (node обязателен только здесь; сам движок dw_calc.sh
// внешних зависимостей не имеет). Выход: 0 = PASS, 1 = есть FAIL.
const fs = require('fs');
const path = require('path');
const html = fs.readFileSync(path.join(__dirname, '..', '..', 'calculator.html'), 'utf8');
let js = html.split('<script>')[1].split('</script>')[0];
js = js.split('/* ============================== UI')[0];
const mod = new Function(js + '\n; return {PRESET_PROD, PRESET_BROKEN, parseProfile, compute, emitResilience, emitSharding};')();

let fails = 0;
const ok = (label) => console.log('  OK   ' + label);
const fail = (label) => { console.log('  FAIL ' + label); fails++; };
function run(text) {
    const p = mod.parseProfile(text);
    return mod.compute({ ...p.vars, keyList: p.keyList });
}
function assertThrows(fn, label) {
    try { fn(); fail(label + ' (не бросил ошибку)'); }
    catch (e) { ok(label + ' → "' + e.message.slice(0, 60) + '"'); }
}

console.log('== prod-пресет ==');
const m = run(mod.PRESET_PROD);
m.bulkhead === 210 ? ok('bulkhead=210') : fail('bulkhead=' + m.bulkhead);
m.worker === 256 ? ok('worker=256') : fail('worker=' + m.worker);
m.leak === 190000 ? ok('leakDetection=190000 (измеренный холд 180s + margin)') : fail('leak=' + m.leak);
m.checks.some(c => c.sev === 'warn' && c.html.includes('де-факто не применяется'))
    ? ok('WARN: измеренный холд выше конфиг-предела, базовый таймаут не применяется')
    : fail('нет WARN об измеренном холде');
const mNoHold = run(mod.PRESET_PROD.replace('A_HOLD_MAX_MS=180000', ''));
mNoHold.leak === 130000 ? ok('без A_HOLD_MAX_MS leak остаётся 130000 (совместимость)') : fail('leak без замера=' + mNoHold.leak);
const res = mod.emitResilience(m, 'prod');
res.includes('instances:') && res.includes('maxConcurrentCalls: 210')
    ? ok('resilience: уровень instances:, 210') : fail('resilience без instances:/210:\n' + res);

const pProd = mod.parseProfile(mod.PRESET_PROD);
const sh = mod.emitSharding(m, 'prod', pProd.vars, pProd.keyList);
// секции environments и shards используют одинаковые строки "- nId: X", а id окружений
// (4,5,6) численно пересекаются с id шардов (1..4) — сравниваем только внутри секции shards
const shardsPart = sh.slice(sh.lastIndexOf('  shards:'));
const mainCount = (shardsPart.match(/isMain: true/g) || []).length;
if (mainCount !== 1) {
    fail('isMain встречается ' + mainCount + ' раз (ожидался 1)');
} else {
    const seg3 = shardsPart.split('- nId: 3')[1].split('- nId:')[0];
    const seg4 = shardsPart.split('- nId: 4')[1] || '';
    seg3.includes('isMain: true') && !seg4.includes('isMain')
        ? ok('isMain ровно один, на шарде 3 (document-шард чист)')
        : fail('isMain не на шарде 3 или document помечен');
}

console.log('== broken-пресет обязан FAIL ==');
const mb = run(mod.PRESET_BROKEN);
mb.checks.some(c => c.sev === 'fail') ? ok('broken: есть FAIL-проверки') : fail('broken без FAIL');

console.log('== мусорные входы обязаны бросать ошибку ==');
assertThrows(() => run('N=4.5\nCPU=4\nRAM_GB=16\nenv_4_url=jdbc:x\nenv_4_class=main\nenv_4_isMeta=true'), 'дробный N');
assertThrows(() => run('N=2\nCPU=2\nRAM_GB=8\nL_user=380\nP_pg=500\nA_peak=10\nLB_SKEW=2\nA_HOLD_MAX_MS=18O000\nenv_4_url=jdbc:x\nenv_4_class=main\nenv_4_isMeta=true'), 'нечисловой A_HOLD_MAX_MS');
assertThrows(() => run('N=2\nCPU=2\nRAM_GB=8\nL_user=380\nL_sys=50O0\nP_pg=500\nA_peak=10\nLB_SKEW=2\nenv_4_url=jdbc:x\nenv_4_class=main\nenv_4_isMeta=true'), 'нечисловой L_sys');
assertThrows(() => run('N=2\nCPU=2\nRAM_GB=8\nenv_4_url=jdbc:x\nenv_4_class=main\nenv_4_isMeta=true\nenv_5_url=jdbc:y\nenv_5_class=value\nenv_5_isMeta=true'), 'два isMeta=true');
assertThrows(() => run('N=0\nCPU=4\nRAM_GB=16\nenv_4_url=jdbc:x\nenv_4_class=main\nenv_4_isMeta=true'), 'N=0');

console.log('');
if (fails === 0) { console.log('JS-СМОУК: PASS'); process.exit(0); }
console.log('JS-СМОУК: ' + fails + ' FAIL'); process.exit(1);
