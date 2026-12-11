#!/usr/bin/env bash
# Золотой тест: генерация по пресету ПРОМ и сверка ключевых чисел,
# плюс негативный профиль broken.kv, который обязан упасть с кодом 3.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CALC="$HERE/../dw_calc.sh"
OUT="$(mktemp -d)"
FAILS=0

assert_contains() { # file pattern label
    if grep -q -- "$2" "$1"; then echo "  OK   $3"; else echo "  FAIL $3 (нет '$2' в $1)"; FAILS=$((FAILS+1)); fi
}
assert_not_contains() {
    if ! grep -q -- "$2" "$1"; then echo "  OK   $3"; else echo "  FAIL $3 (найдено запрещённое '$2')"; FAILS=$((FAILS+1)); fi
}

echo "== Прогон prod.kv =="
bash "$CALC" --profile "$HERE/../profiles/prod.kv" --outdir "$OUT/prod" >/dev/null 2>"$OUT/prod.err"; RC=$?
[ "$RC" -eq 0 ] || { echo "  FAIL ожидался rc=0, получен $RC"; cat "$OUT/prod.err"; FAILS=$((FAILS+1)); }

UN="$OUT/prod/undertow.generated.yml"
RES="$OUT/prod/resilience4j.generated.yml"
JVM="$OUT/prod/jvm-launch.generated.sh"
REP="$OUT/prod/report.generated.md"
SH="$OUT/prod/sharding-properties.generated.yml"

echo "== Underscore-пресеты (UNDERTOW_SETUP + решения) =="
assert_contains "$UN" "io: 8"             "io=8 при CPU=4 (фикс исторического io=4)"
assert_contains "$UN" "worker: 256"       "worker=256 по отдельному пресету DW (2 × 128)"
assert_contains "$RES" "maxConcurrentCalls: 204" "bulkhead=204 (80% от 256 worker с округлением вниз)"
assert_contains "$RES" "maxWaitDuration: 0s"     "bulkhead wait=0"
assert_contains "$RES" "instances:"             "уровень instances: как ждёт resilience4j-spring-boot3"
assert_contains "$JVM" "-Xms10g -Xmx10g"                     "heap 10g для 16GB (нотация таблицы §2.1)"
assert_contains "$JVM" "MaxMetaspaceSize=512m"               "metaspace 512m для 16GB"
assert_contains "$JVM" "MaxDirectMemorySize=1g"              "direct 1g для 16GB (нотация таблицы §2.1)"

echo "== Структура sharding-properties (эталон Doc/config-yaml) =="
assert_contains "$SH" "pools:"                              "пулы вложены в окружение"
assert_contains "$SH" "USER_REQUESTS:"                      "пул USER_REQUESTS"
assert_contains "$SH" "TASK_QUEUE:"                         "пул TASK_QUEUE"
assert_contains "$SH" "maxPoolSize: 39"                     "автоподбор для main/value даёт 39"
assert_contains "$SH" "maxPoolSize: 30"                     "класс document — 30"
assert_contains "$SH" "keepAliveTime: 300000"               "keepAliveTime в USER_REQUESTS"
assert_contains "$SH" "statementTimeoutInMilliseconds: 120000" "base.statementTimeout внутри sharding:"
assert_contains "$SH" "timeoutInSeconds: 45"                "shardSize.timeoutInSeconds внутри sharding:"
assert_contains "$SH" "skipLoading: false"                  "shardSize.skipLoading"
assert_contains "$SH" "isMain: true"                        "ЦС-шард помечен isMain"
MAIN_COUNT="$(grep -c "isMain: true" "$SH")"
if [ "$MAIN_COUNT" -eq 1 ] && sed -n '/- nId: 3/,/- nId: 4/p' "$SH" | grep -q "isMain: true"; then
    echo "  OK   isMain ровно один и принадлежит шарду 3 (document-шард не ЦС)"
else
    echo "  FAIL isMain: найдено $MAIN_COUNT, ожидается ровно 1 на шарде 3"; FAILS=$((FAILS+1))
fi
assert_contains "$SH" 'name: "Шард 3"'                      "имя шарда по умолчанию"
assert_contains "$SH" "DOCUMENT: 6"                         "документ-шард проходит насквозь"
assert_contains "$SH" "leakDetectionThreshold: 190000"       "leak поднят от измеренного холда 180s (A_HOLD_MAX_MS)"
assert_not_contains "$UN" "statementTimeoutInMilliseconds"  "undertow не содержит настроек шардирования"

echo "== Отчёт: WARN на потолок, потребность USER проходит =="
assert_contains "$REP" "дефицит 34)"      "номинал меты и документов 414 против L_user=380 → дефицит 34"
assert_contains "$REP" "НЕ блокирует"     "превышение L_user — предупреждение, не FAIL"
assert_contains "$REP" "✅ Нагрузка USER: требуется 234 с запасом 50%"    "потребность USER укладывается в лимит"
assert_contains "$UN" "Отступление для DataWeaver по UNDERTOW_SETUP" "отступление от общей таблицы оформлено в YAML"
assert_contains "$REP" "Одновременные пики к нескольким БД требуют отдельной проверки" "граница проверки для многобазового ПРОМ"
assert_contains "$REP" "TASK_QUEUE"       "напоминание про L_sys"
assert_contains "$REP" "измеренный холд=180000ms" "WARN об измеренном холде выше конфиг-предела (базовый таймаут не применяется)"

echo "== Негативный профиль broken.kv обязан падать с кодом 3 =="
bash "$CALC" --profile "$HERE/../profiles/broken.kv" --outdir "$OUT/broken" >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 3 ]; then echo "  OK   rc=3 на нарушенных инвариантах"; else echo "  FAIL ожидался rc=3, получен $RC"; FAILS=$((FAILS+1)); fi
assert_contains "$OUT/broken/report.generated.md" "❌" "есть хотя бы один FAIL в отчёте"

echo "== Мусорные входы отклоняются с rc=2; %s в dbUrl не искажается =="
BADF="$OUT/bad_float.kv"
cat > "$BADF" <<'EOF_KV'
N=4.5
CPU=4
RAM_GB=16
env_4_url=jdbc:postgresql://meta-db.example.sbrf.ru:5432/navigator
env_4_class=main
env_4_isMeta=true
EOF_KV
bash "$CALC" --profile "$BADF" --outdir "$OUT/badf" >/dev/null 2>"$OUT/badf.err"; RC=$?
if [ "$RC" -eq 2 ] && grep -q "целым неотрицательным" "$OUT/badf.err"; then
    echo "  OK   дробный N отклонён rc=2 с понятной ошибкой"
else
    echo "  FAIL дробный N: rc=$RC (ожидался 2)"; cat "$OUT/badf.err"; FAILS=$((FAILS+1))
fi

BADL="$OUT/bad_lsys.kv"
cat > "$BADL" <<'EOF_KV'
N=2
CPU=2
RAM_GB=8
L_user=380
L_sys=50O0
P_pg=500
A_peak=10
LB_SKEW=2
env_4_url=jdbc:postgresql://meta-db.example.sbrf.ru:5432/navigator
env_4_class=main
env_4_isMeta=true
EOF_KV
bash "$CALC" --profile "$BADL" --outdir "$OUT/badl" >/dev/null 2>"$OUT/badl.err"; RC=$?
if [ "$RC" -eq 2 ] && grep -q "L_sys" "$OUT/badl.err"; then
    echo "  OK   нечисловой L_sys отклонён rc=2 (раньше давал зелёное ✅)"
else
    echo "  FAIL нечисловой L_sys: rc=$RC (ожидался 2)"; cat "$OUT/badl.err"; FAILS=$((FAILS+1))
fi

PCT="$OUT/pct_url.kv"
cat > "$PCT" <<'EOF_KV'
N=2
CPU=2
RAM_GB=8
L_user=380
P_pg=500
A_peak=10
LB_SKEW=2
env_7_url=jdbc:postgresql://db.example.sbrf.ru:5432/nav?ApplicationName=%s_prod
env_7_class=main
env_7_isMeta=true
EOF_KV
bash "$CALC" --profile "$PCT" --outdir "$OUT/pct" >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 0 ] && grep -q "ApplicationName=%s_prod" "$OUT/pct/sharding-properties.generated.yml"; then
    echo "  OK   %s в dbUrl проходит насквозь без искажений"
else
    echo "  FAIL %s в dbUrl: rc=$RC или URL искажён"; FAILS=$((FAILS+1))
fi
if grep -q 'leakDetectionThreshold: 130000' "$OUT/pct/sharding-properties.generated.yml"; then
    echo "  OK   без A_HOLD_MAX_MS leak остаётся 130000 (обратная совместимость)"
else
    echo "  FAIL профиль без замера должен давать leak=130000"; FAILS=$((FAILS+1))
fi

BADH="$OUT/bad_hold.kv"
cat > "$BADH" <<'EOF_KV'
N=2
CPU=2
RAM_GB=8
L_user=380
P_pg=500
A_peak=10
LB_SKEW=2
A_HOLD_MAX_MS=18O000
env_4_url=jdbc:postgresql://meta-db.example.sbrf.ru:5432/navigator
env_4_class=main
env_4_isMeta=true
EOF_KV
bash "$CALC" --profile "$BADH" --outdir "$OUT/badh" >/dev/null 2>"$OUT/badh.err"; RC=$?
if [ "$RC" -eq 2 ] && grep -q "A_HOLD_MAX_MS" "$OUT/badh.err"; then
    echo "  OK   нечисловой A_HOLD_MAX_MS отклонён rc=2 (раньше дал бы зелёный расчёт)"
else
    echo "  FAIL нечисловой A_HOLD_MAX_MS: rc=$RC (ожидался 2)"; cat "$OUT/badh.err"; FAILS=$((FAILS+1))
fi

rm -rf "$OUT"
echo ""
if [ "$FAILS" -eq 0 ]; then echo "ЗОЛОТОЙ ТЕСТ: PASS"; exit 0; else echo "ЗОЛОТОЙ ТЕСТ: $FAILS FAIL"; exit 1; fi
