#!/usr/bin/env bash
# =============================================================================
# dw_calc.sh — калькулятор параметров Data Weaver (пулы/bulkhead/undertow/JVM)
#
# Канонический движок формул, согласованных в обсуждении (см. auto_calc_DW_params).
# Чистый bash >= 3.2 (macOS + Linux), без внешних зависимостей кроме coreutils.
#
# Использование:
#   ./dw_calc.sh --profile profiles/prod.kv [--outdir DIR] [--stdout]
#
# Вход:  файл профиля "ключ=значение" (шаблон: profiles/prod.kv)
# Выход: <outdir>/sharding-properties.generated.yml
#        <outdir>/resilience4j.generated.yml
#        <outdir>/undertow.generated.yml
#        <outdir>/jvm-launch.generated.sh
#        <outdir>/report.generated.md
# Статус выхода: 0 = OK/WARN; 2 = ошибка профиля (недопустимое значение ключа);
#                 3 = есть FAIL (конфиг не выпускать).
# =============================================================================
set -euo pipefail

VERSION="1.4"
PROGNAME="$(basename "$0")"

die()  { echo "ERROR: $*" >&2; exit 2; }
warn() { echo "WARN: $*" >&2; }
ceil_div() { echo $(( ($1 + $2 - 1) / $2 )); }          # деление с округлением вверх
req_with_reserve() { echo $(( ($1 * 11 + 9) / 10 )); }  # ×1.1 с округлением вверх (целочисленно)

usage() {
    sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
}

PROFILE=""
OUTDIR=""
PRINT_STDOUT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --profile) PROFILE="${2:?}"; shift 2 ;;
        --outdir)  OUTDIR="${2:?}"; shift 2 ;;
        --stdout)  PRINT_STDOUT=1; shift ;;
        -h|--help) usage ;;
        *) die "неизвестный аргумент: $1" ;;
    esac
done
[ -n "$PROFILE" ] || usage
[ -f "$PROFILE" ] || die "профиль не найден: $PROFILE"
PROFILE_NAME="$(basename "$PROFILE")"; PROFILE_NAME="${PROFILE_NAME%.*}"

# -----------------------------------------------------------------------------
# 1. Загрузка профиля (ключ=значение; ключи [A-Za-z_][A-Za-z0-9_]*)
# -----------------------------------------------------------------------------
trim() { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"; printf '%s' "$s"; }

NUMERIC_KEYS="N CPU RAM_GB L_user P_pg A_peak LB_SKEW A_HOLD_MAX_MS STMT_TIMEOUT_MS STMT_TIMEOUT_CMD_MAX_MS CONN_TIMEOUT_MS IDLE_TIMEOUT_MS MAX_LIFETIME_MS KEEPALIVE_MS INIT_FAIL_MS LEAK_MARGIN_MS SHARD_SIZE_TIMEOUT_S BULKHEAD_BG_RESERVE WORKER_HOT_F WORKER_BH_F MIN_IDLE"
validate_uint() {
    local value="$2"
    case "$value" in ''|*[!0-9]*) die "ключ '$1' должен быть целым неотрицательным числом, получено: '$2'" ;; esac
    while [ "${#value}" -gt 1 ] && [ "${value#0}" != "$value" ]; do value="${value#0}"; done
    [ "${#value}" -le 10 ] && [ "$value" -le 2147483647 ] || die "ключ '$1' превышает 2147483647"
    printf -v "$1" '%s' "$value"
}
KEY_LIST=""
while IFS= read -r line || [ -n "$line" ]; do
    line="$(trim "$line")"
    case "$line" in ''|\#*) continue ;; esac
    case "$line" in *=*) ;; *) die "строка без =: $line" ;; esac
    key="${line%%=*}"; val="${line#*=}"
    val="${val%%\#*}"                    # срез инлайн-комментария "...  # пояснение"
    key="$(trim "$key")"; val="$(trim "$val")"
    printf '%s' "$key" | grep -Eq '^[A-Za-z_][A-Za-z0-9_]*$' \
        || die "недопустимый ключ профиля: '$key'"
    case " $KEY_LIST " in *" $key "*) die "повтор ключа: $key" ;; esac
    case " $NUMERIC_KEYS " in
        *" $key "*) validate_uint "$key" "$val" ;;
        *)
            if [[ "$key" =~ ^class_(main|value|document)_(user|tq)$ ]]; then
                validate_uint "$key" "$val"
            elif [ "$key" = L_sys ]; then
                if [ "$val" = - ]; then L_sys=-; else validate_uint "$key" "$val"; fi
            elif [[ "$key" =~ ^env_([1-9][0-9]*)_(url|class|isMeta)$ ]] || [[ "$key" =~ ^shard_([1-9][0-9]*)_(target_env|preview_env|document_env|name|isMain)$ ]]; then
                [ -n "$val" ] || die "пустое значение: $key"
                case "$key" in
                    *_isMeta|*_isMain) case "$val" in true|false) ;; *) die "$key: ожидается true или false" ;; esac ;;
                    *_class) case "$val" in main|value|document) ;; *) die "$key: неизвестный класс" ;; esac ;;
                    shard_*_env) validate_uint "$key" "$val"; val="${!key}" ;;
                esac
                printf -v "$key" '%s' "$val"
            else die "неизвестный ключ: $key"; fi ;;
    esac
    KEY_LIST="$KEY_LIST $key"
done < "$PROFILE"

# --- ПОЛИТИКА ПЛАТФОРМЫ (не для профиля DevOps!) -----------------------------
# Все константы ниже рассчитывает движок; профиль стенд-файла их НЕ содержит.
# Переопределить их из профиля МОЖНО, но это зона Java-команды (согласование
# по UNDERTOW_SETUP / решению об изменении политики таймаутов).
# DevOps-профиль см. profiles/prod.kv — там только мощность, лимиты DBA,
# нагрузка и топология.
: "${CPU:=4}"; : "${RAM_GB:=16}"; : "${N:=6}"
: "${L_user:=380}"                    # enforced rolconnlimit роли USER (единый, задаёт DBA)
: "${L_sys:=-}"                       # лимит роли TASK_QUEUE; '-' = неизвестен → напоминание
: "${P_pg:=500}"                      # планировочный бюджет на инстанс PG
: "${A_peak:=30}"                     # пик одновременных долгих коннектов на env (по логам)
: "${LB_SKEW:=2}"                     # устаревший ключ: принимается для совместимости, не участвует в расчёте
: "${A_HOLD_MAX_MS:=0}"               # измеренный макс. холд легитимного запроса, мс (0 = не замеряли)
: "${STMT_TIMEOUT_MS:=120000}"        # базовый statement_timeout
: "${STMT_TIMEOUT_CMD_MAX_MS:=$STMT_TIMEOUT_MS}"  # максимум per-command из rm.tcommand
: "${CONN_TIMEOUT_MS:=5000}"
: "${IDLE_TIMEOUT_MS:=600000}"        # 10 мин
: "${MAX_LIFETIME_MS:=1800000}"       # 30 мин
: "${KEEPALIVE_MS:=300000}"           # 5 мин
: "${INIT_FAIL_MS:=60000}"
: "${LEAK_MARGIN_MS:=10000}"
: "${SHARD_SIZE_TIMEOUT_S:=45}"
: "${BULKHEAD_BG_RESERVE:=30}"        # резерв фоновой нагрузки внутри bulkhead (истор. 210-180)
: "${WORKER_HOT_F:=76}"               # worker = Σ_hot + 76   (фон + Java API, из письма)
: "${WORKER_BH_F:=46}"                # worker = bulkhead + 46 (ожидающие коннект + прочее)
: "${MIN_IDLE:=3}"

# Дефолты классов окружений (тоже политика платформы; ключи class_<c>_user / class_<c>_tq)
CLASS_DEFAULT_USER_main=90
CLASS_DEFAULT_USER_value=90
CLASS_DEFAULT_USER_document=30
CLASS_DEFAULT_TQ_main=10
CLASS_DEFAULT_TQ_value=10
CLASS_DEFAULT_TQ_document=0

# --- Валидация числовых ключей -----------------------------------------------
# Арифметика bash при синтаксической ошибке значения молча обрывает тело цикла,
# set -e не срабатывает, скрипт завершается rc=0 без части проверок. Поэтому все
# числа обязаны быть проверены до первого использования.
for k in N CPU RAM_GB L_user P_pg A_peak LB_SKEW A_HOLD_MAX_MS \
         STMT_TIMEOUT_MS STMT_TIMEOUT_CMD_MAX_MS CONN_TIMEOUT_MS IDLE_TIMEOUT_MS \
         MAX_LIFETIME_MS KEEPALIVE_MS INIT_FAIL_MS LEAK_MARGIN_MS SHARD_SIZE_TIMEOUT_S \
         BULKHEAD_BG_RESERVE WORKER_HOT_F WORKER_BH_F MIN_IDLE; do
    validate_uint "$k" "${!k}"
done
for k in $KEY_LIST; do
    case "$k" in class_*_user|class_*_tq) validate_uint "$k" "${!k}" ;; esac
done
[ "$L_sys" = "-" ] || validate_uint L_sys "$L_sys"
[ "$N"   -ge 1 ] || die "ключ 'N' должен быть >= 1, получено: '$N'"
[ "$CPU" -ge 1 ] || die "ключ 'CPU' должен быть >= 1, получено: '$CPU'"

[ "$LB_SKEW" -ge 1 ] || die "LB_SKEW должен быть >= 1"
[ "$CONN_TIMEOUT_MS" -ge 250 ] || die "CONN_TIMEOUT_MS должен быть >= 250"

# -----------------------------------------------------------------------------
# 2. Обнаружение окружений: env_<id>_url обязателен
# -----------------------------------------------------------------------------
ENV_IDS="$(printf '%s\n' $KEY_LIST | sed -n 's/^env_\([0-9][0-9]*\)_url$/\1/p' | sort -n -u)"
[ -n "$ENV_IDS" ] || die "в профиле нет ни одного окружения (env_<id>_url=...)"

get_env_prop() { # id prop default
    eval "local v=\"\${env_${1}_${2}:-}\""
    if [ -z "$v" ]; then printf '%s' "$3"; else printf '%s' "$v"; fi
}

# host:port из jdbc-url — для метки окружения по умолчанию
yaml_name() { local s="$1"; s="${s#*//}"; s="${s%%/*}"; printf '%s' "$s"; }

# isMain: шард, ВСЕ окружения TARGET/PREVIEW которого указывают на meta-env (кейс ЦС).
# document-связь доказательством не считается: документ физически живёт на инстансе
# меты, и без этого исключения документ-шард ошибочно становился вторым ЦС.
# Перекрёстные шарды (TARGET на мете, PREVIEW на value) главными не считаются.
# Явный ключ shard_<n>_isMain=true имеет приоритет.
shard_is_main() {
    local sid="$1" key val eid eurl total=0 meta_hits=0
    eval "local override=\"\${shard_${sid}_isMain:-}\""
    if [ -n "$override" ]; then printf '%s' "$override"; return; fi
    for key in target preview; do
        val="$(eval "echo \${shard_${sid}_${key}_env:-0}")"
        [ "$val" != "0" ] || continue
        total=$((total + 1))
        eurl="$(get_env_prop "$val" url "")"
        [ "$eurl" = "$META_URL" ] && meta_hits=$((meta_hits + 1))
    done
    if [ "$total" -gt 0 ] && [ "$meta_hits" -eq "$total" ]; then echo true; else echo false; fi
}

# A_peak — одновременные обращения на весь флот, а не RPS.
# Фиксированный запас 50%; целочисленное округление только после деления на N.
LOAD_TARGET=$(( (A_peak * 3 + 1) / 2 ))
LOAD_PER_DW=$(( (A_peak * 3 + 2 * N - 1) / (2 * N) ))
[ "$LOAD_PER_DW" -le 2147483647 ] || die "расчётный USER-пул превышает 2147483647"

# Explicit class overrides remain exact; insufficient capacity is a FAIL below.
pool_user_for_class() {
    eval "local v=\"\${class_${1}_user:-}\""
    if [ -z "$v" ]; then
        eval "v=\$CLASS_DEFAULT_USER_${1}"
        if [ "$1" != document ] && [ "$LOAD_PER_DW" -gt "$v" ]; then v="$LOAD_PER_DW"; fi
    fi
    [ -n "$v" ] || die "нет дефолта пула для класса '$1' (задайте class_${1}_user=...)"
    printf '%s' "$v"
}
pool_tq_for_class() {
    eval "local v=\"\${class_${1}_tq:-}\""
    [ -n "$v" ] || eval "v=\$CLASS_DEFAULT_TQ_${1}"
    [ -n "$v" ] || printf '%s' "0"
    printf '%s' "$v"
}

META_URL=""
HOT_USER_SUM=0      # Σ USER-пулов «горячих» классов (не document) — основа worker/bulkhead
ALL_USER_SUM=0
ALL_TQ_SUM=0
ENV_TABLE=""        # строки "id|url|class|isMeta|user|tq" через \n

for id in $ENV_IDS; do
    url="$(get_env_prop "$id" url "")"
    [ -n "$url" ] || die "env_${id}: пустой url"
    cls="$(get_env_prop "$id" class value)"
    ismeta="$(get_env_prop "$id" isMeta false)"
    case "$cls" in main|value|document) ;; *) die "неизвестный класс: $cls" ;; esac
    u="$(pool_user_for_class "$cls")"
    t="$(pool_tq_for_class "$cls")"
    [ "$u" -ge 1 ] || die "USER maxPoolSize должен быть >= 1"
    [ "$MIN_IDLE" -le "$u" ] || die "MIN_IDLE превышает USER maxPoolSize"
    ENV_TABLE="${ENV_TABLE}${id}|${url}|${cls}|${ismeta}|${u}|${t}|$(yaml_name "$url")\n"
    ALL_USER_SUM=$((ALL_USER_SUM + u))
    ALL_TQ_SUM=$((ALL_TQ_SUM + t))
    if [ "$cls" != "document" ]; then HOT_USER_SUM=$((HOT_USER_SUM + u)); fi
    if [ "$ismeta" = "true" ]; then
        [ -z "$META_URL" ] || die "более одного окружения помечено isMeta=true"
        META_URL="$url"
    fi
done
[ -n "$META_URL" ] || warn "ни одно окружение не помечено isMeta=true (meta-пул не будет hot-swappable)"

# Шарды — сквозная передача в генерируемый YAML (id узнаём по любому ключу окружения шарда)
SHARD_IDS="$(printf '%s\n' $KEY_LIST \
    | sed -n -E 's/^shard_([0-9]+)_(target|preview|document)_env$/\1/p' \
    | sort -n -u)"

for sid in $SHARD_IDS; do
    for prop in target preview document; do
        k="shard_${sid}_${prop}_env"; ref="${!k:-0}"
        [ "$ref" != 0 ] || continue
        case " $(echo $ENV_IDS) " in *" $ref "*) ;; *) die "$k: неизвестное окружение $ref" ;; esac
    done
done
if [ -n "$SHARD_IDS" ]; then
    main_count=0
    for sid in $SHARD_IDS; do
        if [ "$(shard_is_main "$sid")" = true ]; then main_count=$((main_count + 1)); fi
    done
    [ "$main_count" -eq 1 ] || die "ожидается ровно один isMain-шард, найдено $main_count"
fi

# -----------------------------------------------------------------------------
# 3. Формулы
# -----------------------------------------------------------------------------
# Keep all products (including the 11/10 reserve) exact in both Bash and JS.
CALC_LIMIT=818836295885544
safe_product() {
    [ "$2" -eq 0 ] || [ "$1" -le "$((CALC_LIMIT / $2))" ] || die "расчёт превышает безопасный числовой диапазон"
}
safe_product "$((ALL_USER_SUM + ALL_TQ_SUM))" "$N"
safe_product "$N" "$MIN_IDLE"
TABLE_IO=0; TABLE_WORKER=0
case "$CPU" in
    1)  TABLE_IO=2;  TABLE_WORKER=32 ;;
    2)  TABLE_IO=4;  TABLE_WORKER=64 ;;
    4)  TABLE_IO=8;  TABLE_WORKER=128 ;;
    8)  TABLE_IO=16; TABLE_WORKER=256 ;;
    16) TABLE_IO=32; TABLE_WORKER=256 ;;
    *)  TABLE_IO=$((2 * CPU)); TABLE_WORKER=$(( 32 * CPU )); [ "$TABLE_WORKER" -gt 256 ] && TABLE_WORKER=256
        warn "CPU=$CPU отсутствует в таблице UNDERTOW_SETUP §1.1 — рассчитано по правилу io=2×CPU, worker=min(32×CPU;256)" ;;
esac

BULKHEAD=$((HOT_USER_SUM + BULKHEAD_BG_RESERVE))
WORKER_MIN_HOT=$((HOT_USER_SUM + WORKER_HOT_F))          # 90+90+76 историческая развязка
WORKER_MIN_BH=$((BULKHEAD + WORKER_BH_F))                # 210+46  вторая развязка
WORKER=$((TABLE_WORKER))
[ "$WORKER_MIN_HOT" -gt "$WORKER" ] && WORKER=$WORKER_MIN_HOT
[ "$WORKER_MIN_BH"  -gt "$WORKER" ] && WORKER=$WORKER_MIN_BH
IO=$((2 * CPU))

# JVM пресет по RAM (UNDERTOW_SETUP §2.1) — нотация как в таблице документа
case "$RAM_GB" in
    2)  HEAP_STR="1g";   META_STR="256m"; DIRECT_STR="128m" ;;
    4)  HEAP_STR="2560m"; META_STR="256m"; DIRECT_STR="256m" ;;
    6)  HEAP_STR="3840m"; META_STR="512m"; DIRECT_STR="512m" ;;
    8)  HEAP_STR="5g";   META_STR="512m"; DIRECT_STR="512m" ;;
    12) HEAP_STR="7680m"; META_STR="512m"; DIRECT_STR="1g" ;;
    16) HEAP_STR="10g";  META_STR="512m"; DIRECT_STR="1g" ;;
    24) HEAP_STR="15g"; META_STR="512m"; DIRECT_STR="1g" ;;
    32) HEAP_STR="24g";  META_STR="512m"; DIRECT_STR="1g" ;;
    64) HEAP_STR="31g";  META_STR="512m"; DIRECT_STR="2g" ;;
    *)  die "RAM_GB=$RAM_GB отсутствует в таблице §2.1 — пресет согласовывается с Java-командой" ;;
esac

max_stmt_ms() { if [ "$STMT_TIMEOUT_CMD_MAX_MS" -gt "$STMT_TIMEOUT_MS" ]; then echo "$STMT_TIMEOUT_CMD_MAX_MS"; else echo "$STMT_TIMEOUT_MS"; fi; }
# Фактический предел легитимного холда: max(сконфигурированные statement-таймауты; измеренный
# максимум длительности). Конфиг alone — недостаточно: базовый таймаут ставится в сессию только
# при отличии per-command (BaseCallProcedureService), при ntimeout=NULL везде сессии живут
# на серверном default PG; потому измеренный холд обязан участвовать в leakDetection.
hold_cap_ms() { local m; m="$(max_stmt_ms)"; if [ "$A_HOLD_MAX_MS" -gt "$m" ]; then echo "$A_HOLD_MAX_MS"; else echo "$m"; fi; }
LEAK_THRESHOLD_MS=$(( $(hold_cap_ms) + LEAK_MARGIN_MS ))

# -----------------------------------------------------------------------------
# 4. Проверки (агрегация по физическому инстансу = dbUrl)
# -----------------------------------------------------------------------------
FAIL_COUNT=0
REPORT="$(mktemp)"
r_add() { printf '%s\n' "$*" >> "$REPORT"; }
check_fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); r_add "- ❌ **FAIL:** $*"; }
check_warn() { r_add "- ⚠️ **WARN:** $*"; }
check_ok()   { r_add "- ✅ $*"; }

r_add ""
r_add "# Отчёт расчёта DW-параметров (dw_calc.sh v${VERSION})"
r_add ""
r_add "Профиль: \`$PROFILE_NAME\`; N=${N} инстансов, CPU=${CPU}, RAM=${RAM_GB} ГБ"
r_add ""
r_add "A_peak=${A_peak}: одновременные запросы на весь флот; запас 50%; потребность на DW = ceil(${A_peak}×1.5/${N}) = ${LOAD_PER_DW}. Автопул main/value = max(90; ${LOAD_PER_DW})."
r_add "Распределение предполагается равномерным по N работающим DW. Проверка CPU, времени ответа и отказа узла требует отдельного НТ."
case " $KEY_LIST " in *" LB_SKEW "*) check_warn "LB_SKEW устарел и не применяется: используется единый запас нагрузки ×1.5" ;; esac
for id in $ENV_IDS; do
    cls="$(get_env_prop "$id" class value)"
    [ "$cls" != document ] || continue
    u="$(pool_user_for_class "$cls")"
    if [ "$u" -lt "$LOAD_PER_DW" ]; then
        check_fail "env_${id}: USER-пул ${u} меньше требуемого ${LOAD_PER_DW} на DW (запас 50%); увеличьте пул или число DW"
    else
        check_ok "env_${id}: USER-пул ${u} ≥ потребность ${LOAD_PER_DW} на DW"
    fi
done
r_add ""

# Агрегация по url: user_sum, tq_sum, hot_user_sum, minidle_user_sum
AGG="$(printf '%b' "$ENV_TABLE" | awk -F'|' '
    {
        url=$2; user=$5; tq=$6; cls=$3;
        users[url]+=user; tqs[url]+=tq;
        if (cls!="document") { hots[url]+=user; hot_seen=1 }
        classes[url]=classes[url] (classes[url]==""?"":",") cls;
    }
    END { for (u in users) printf "%s|%d|%d|%d|%s\n", u, users[u], tqs[u], hots[u]+0, classes[u]; }' | sort)"

while IFS='|' read -r g_url g_user g_tq g_hot g_cls; do
    [ -n "$g_url" ] || continue
    nominal_user=$((g_user * N))
    nominal_all=$(((g_user + g_tq) * N))
    stat_est=$((LOAD_TARGET + N * MIN_IDLE))

    r_add ""
    r_add "## Инстанс: \`${g_url}\` (классы: ${g_cls})"
    r_add ""
    r_add "| Метрика | Значение |"
    r_add "|---|---|"
    r_add "| Номинал USER-пулов флота | ${nominal_user} (= ${g_user}×${N}) |"
    r_add "| Номинал USER+TQ флота | ${nominal_all} |"
    r_add "| Статистическая оценка (ceil(A_peak×1.5) + N×minIdle) | ${stat_est} |"
    r_add ""

    if [ "$nominal_user" -le "$L_user" ]; then
        check_ok "USER: номинал ${nominal_user} ≤ L_user=${L_user}"
    else
        deficit=$((nominal_user - L_user))
        req="$(req_with_reserve "$nominal_user")"
        check_warn "USER: номинал ${nominal_user} > L_user=${L_user} (дефицит ${deficit}). По решению — НЕ блокирует, но требуется уведомить DBA: запросить rolconnlimit ≥ ${req}. Это превышение потолка пулов, а не измеренной нагрузки; статистика ниже не гарантирует соблюдение лимита."
    fi

    if [ "$stat_est" -le "$L_user" ]; then
        check_ok "Статистика: ${stat_est} ≤ L_user=${L_user}"
    else
        check_fail "Статистика: оценка ${stat_est} > L_user=${L_user} — реальный риск упереться в rolconnlimit"
    fi

    required_all=$((LOAD_TARGET + g_tq * N))
    if [ "$required_all" -gt "$P_pg" ]; then
        check_fail "Нагрузка с запасом + TQ: ${required_all} > P_pg=${P_pg}; увеличение числа DW не устраняет дефицит бюджета БД"
    fi
    if [ "$nominal_all" -le "$P_pg" ]; then
        check_ok "Общий бюджет: ${nominal_all} ≤ P_pg=${P_pg}"
    else
        req_all="$(req_with_reserve "$nominal_all")"
        check_warn "Общий бюджет: ${nominal_all} > P_pg=${P_pg}; потолок пулов выше планового бюджета. Согласовать доступный DW бюджет с DBA, ориентир с резервом ≥ ${req_all}"
    fi
done <<EOF_AGGS
$AGG
EOF_AGGS

if [ "$L_sys" = "-" ]; then
    r_add ""
    check_warn "L_sys не задан: подтвердите у DBA лимит роли TASK_QUEUE (номинал TQ флота = $((ALL_TQ_SUM * N)))"
elif [ "$((ALL_TQ_SUM * N))" -gt "$L_sys" ]; then
    check_warn "TQ: номинал $((ALL_TQ_SUM * N)) > L_sys=${L_sys} — уведомить DBA"
else
    check_ok "TQ: номинал $((ALL_TQ_SUM * N)) ≤ L_sys=${L_sys}"
fi

r_add ""
r_add "## Пулы, лимитер, потоки"
r_add ""
if [ "$BULKHEAD" -ge "$HOT_USER_SUM" ]; then
    check_ok "bulkhead=${BULKHEAD} ≥ Σ_hot(USER)=${HOT_USER_SUM} (maxWaitDuration=0s → мгновенный 503)"
else
    check_fail "bulkhead=${BULKHEAD} < Σ_hot(USER)=${HOT_USER_SUM} — bulkhead обязан покрывать пользовательские слоты"
fi
check_ok "worker=${WORKER} (таблица=${TABLE_WORKER}, Σ_hot+фон=${WORKER_MIN_HOT}, bulkhead+прочее=${WORKER_MIN_BH}); io=${IO}"
if [ "$WORKER" -gt "$TABLE_WORKER" ]; then
    r_add ""
    r_add "> **Обоснование отступления от UNDERTOW_SETUP §1.1** (для согласования с Java-командой):"
    r_add "> DW — особое приложение, обслуживающее почти весь трафик к БД других прикладных приложений;"
    r_add "> нижняя граница потоков задана ёмкостью пулов и bulkhead: Σ_hot(${HOT_USER_SUM})+фон(+${WORKER_HOT_F}), bulkhead(${BULKHEAD})+прочее(+${WORKER_BH_F})."
    r_add ""
fi

r_add ""
r_add "## Цепочка таймаутов"
r_add ""
[ "$(hold_cap_ms)" -lt "$LEAK_THRESHOLD_MS" ] \
    && check_ok "leakDetectionThreshold=${LEAK_THRESHOLD_MS}ms > max(statement_timeout(max)=$(max_stmt_ms)ms; измеренный холд=${A_HOLD_MAX_MS}ms)" \
    || check_fail "leakDetectionThreshold должен превышать max(statement_timeout(max); измеренный холд)"
if [ "$(max_stmt_ms)" -gt "$STMT_TIMEOUT_MS" ]; then
    check_warn "в rm.tcommand есть команды с пер командным timeout=${STMT_TIMEOUT_CMD_MAX_MS}ms > базового ${STMT_TIMEOUT_MS}ms — учтено в leakDetection"
fi
if [ "$A_HOLD_MAX_MS" -gt "$(max_stmt_ms)" ]; then
    check_warn "измеренный холд=${A_HOLD_MAX_MS}ms > statement_timeout(max)=$(max_stmt_ms)ms: базовый таймаут де-факто не применяется в сессиях (SET ставится только при отличии per-command, BaseCallProcedureService), фактический предел задаёт серверный default PG; leakDetection поднят от измерения"
fi
[ "$IDLE_TIMEOUT_MS" -lt "$MAX_LIFETIME_MS" ] \
    && check_ok "idleTimeout=${IDLE_TIMEOUT_MS} < maxLifeTime=${MAX_LIFETIME_MS}" \
    || check_fail "idleTimeout должен быть меньше maxLifeTime"
[ "$KEEPALIVE_MS" -lt "$IDLE_TIMEOUT_MS" ] \
    && check_ok "keepAliveTime=${KEEPALIVE_MS} < idleTimeout=${IDLE_TIMEOUT_MS}" \
    || check_fail "keepAliveTime должен быть меньше idleTimeout"
SHARD_SIZE_MS=$((SHARD_SIZE_TIMEOUT_S * 1000))
[ "$SHARD_SIZE_MS" -lt "$(max_stmt_ms)" ] \
    && check_ok "shardSize.timeout=${SHARD_SIZE_TIMEOUT_S}s < statement_timeout(max)" \
    || check_fail "shardSize.timeout не должен превышать statement_timeout"
if [ "$CONN_TIMEOUT_MS" -gt 15000 ]; then
    check_warn "connectionTimeout=${CONN_TIMEOUT_MS}ms велик: fail-fast удерживает поток worker, рекомендовано ≤ 15s"
else
    check_ok "connectionTimeout=${CONN_TIMEOUT_MS}ms — fail-fast"
fi
KNOWN_COMPROMISE=$(( (STMT_TIMEOUT_MS + CONN_TIMEOUT_MS) ))
r_add ""
r_add "> Известный компромисс (зафиксирован в модели): worst-case запрос = connectionTimeout(${CONN_TIMEOUT_MS}ms) + statement_timeout(${STMT_TIMEOUT_MS}ms) = ${KNOWN_COMPROMISE}ms > таймаута Portal (120s). Отвал по cancel на стороне клиента, коннект остаётся busy до statement_timeout."
r_add ""

# -----------------------------------------------------------------------------
# 5. Генерация артефактов
# -----------------------------------------------------------------------------
if [ -z "$OUTDIR" ]; then OUTDIR="generated/${PROFILE_NAME}"; fi
mkdir -p "$OUTDIR"

emit_sharding() {
    echo "# Сгенерировано dw_calc.sh v${VERSION} из профиля ${PROFILE_NAME} — НЕ редактировать вручную"
    echo "# Перед сдачей заполнить: dbUser/dbPassword (ENC(...) или secman) в каждом пуле."
    echo "sharding:"
    echo "  shardSize:"
    echo "    skipLoading: false"
    echo "    timeoutInSeconds: ${SHARD_SIZE_TIMEOUT_S}"
    echo "  base:"
    echo "    statementTimeoutInMilliseconds: ${STMT_TIMEOUT_MS}"
    echo "  environments:"
    printf '%b' "$ENV_TABLE" | awk -F'|' '{ id=$1; url=$2; cls=$3; meta=$4; user=$5; tq=$6; name=$7;
        printf "    - nId: %s\n", id;
        printf "      name: %s (%s)\n", name, cls;
        printf "      dbUrl: %s\n", url;
        printf "      dbDriver: org.postgresql.Driver\n";
        printf "      pools:\n";
        printf "        USER_REQUESTS:\n";
        printf "          dbUser: \"<роль USER>\"\n";
        printf "          dbPassword: \"ENC(<заполните>)\"\n";
        printf "          maxPoolSize: %s\n", user;
        printf "          minIdle: %d\n", '"$MIN_IDLE"';
        printf "          connectionTimeout: %s\n", '"$CONN_TIMEOUT_MS"';
        printf "          keepAliveTime: %s\n", '"$KEEPALIVE_MS"';
        printf "          idleTimeout: %s\n", '"$IDLE_TIMEOUT_MS"';
        printf "          maxLifeTime: %s\n", '"$MAX_LIFETIME_MS"';
        printf "          leakDetectionThreshold: %s\n", '"$LEAK_THRESHOLD_MS"';
        printf "          initializationFailTimeout: %s\n", '"$INIT_FAIL_MS"';
        printf "        TASK_QUEUE:\n";
        printf "          dbUser: \"<роль TASK_QUEUE>\"\n";
        printf "          dbPassword: \"ENC(<заполните>)\"\n";
        printf "          maxPoolSize: %s\n", tq;
    }'
    echo "  shards:"
    for sid in $SHARD_IDS; do
        t="$(eval "echo \${shard_${sid}_target_env:-0}")"
        p="$(eval "echo \${shard_${sid}_preview_env:-0}")"
        d="$(eval "echo \${shard_${sid}_document_env:-0}")"
        nm="$(eval "echo \${shard_${sid}_name:-}")"
        [ -n "$nm" ] || nm="Шард ${sid}"
        echo "    - nId: $sid"
        echo "      name: $nm"
        if [ "$(shard_is_main "$sid")" = "true" ]; then
            echo "      isMain: true #Флаг для определения ЦС"
        fi
        echo "      env:"
        [ "$t" != "0" ] && echo "        TARGET: $t"
        [ "$p" != "0" ] && echo "        PREVIEW: $p"
        if [ "$d" != "0" ]; then echo "        DOCUMENT: $d"; fi
    done
}

emit_resilience() {
    cat <<EOF
# Сгенерировано dw_calc.sh v${VERSION} из профиля ${PROFILE_NAME} — НЕ редактировать вручную
resilience4j:
  bulkhead:
    instances:
      callCommandJson:
        maxConcurrentCalls: ${BULKHEAD}
        maxWaitDuration: 0s
EOF
}

emit_undertow() {
    {
        echo "# Сгенерировано dw_calc.sh v${VERSION} из профиля ${PROFILE_NAME} — НЕ редактировать вручную"
        if [ "$WORKER" -gt "$TABLE_WORKER" ]; then
            echo "# Отступление от UNDERTOW_SETUP §1.1 (worker=${WORKER} > таблицы ${TABLE_WORKER}) —"
            echo "# обоснование: DW обслуживает почти весь трафик к БД прикладных приложений;"
            echo "# worker = max(Σ_hot(${HOT_USER_SUM})+${WORKER_HOT_F}; bulkhead(${BULKHEAD})+${WORKER_BH_F}). Требует согласования с Java-командой."
        fi
        echo "server:"
        echo "  undertow:"
        echo "    threads:"
        echo "      io: ${IO}"
        echo "      worker: ${WORKER}"
        echo "    buffer-size: 16384"
        echo "    direct-buffers: true"
        echo "    max-http-post-size: 52428800"
        echo "    options:"
        echo "      server:"
        echo "        MAX_ENTITY_SIZE: 157286400"
        echo "        MULTIPART_MAX_ENTITY_SIZE: 157286400"
    }
}

emit_jvm() {
    cat <<EOF
#!/bin/sh
# Сгенерировано dw_calc.sh v${VERSION} из профиля ${PROFILE_NAME} (RAM=${RAM_GB}GB, CPU=${CPU})
# Строка запуска по UNDERTOW_SETUP §2.1–2.3
JAVA_OPTS="-Xms${HEAP_STR} -Xmx${HEAP_STR} \\
 -XX:MaxMetaspaceSize=${META_STR} \\
 -XX:MaxDirectMemorySize=${DIRECT_STR} \\
 -XX:+UseG1GC -XX:+AlwaysPreTouch"
export JAVA_OPTS
EOF
}

emit_sharding     > "$OUTDIR/sharding-properties.generated.yml"
emit_resilience   > "$OUTDIR/resilience4j.generated.yml"
emit_undertow     > "$OUTDIR/undertow.generated.yml"
emit_jvm          > "$OUTDIR/jvm-launch.generated.sh"
cat "$REPORT"     > "$OUTDIR/report.generated.md"
rm -f "$REPORT"

if [ "$PRINT_STDOUT" -eq 1 ]; then
    cat "$OUTDIR/report.generated.md" "$OUTDIR/sharding-properties.generated.yml" \
        "$OUTDIR/resilience4j.generated.yml" "$OUTDIR/undertow.generated.yml" "$OUTDIR/jvm-launch.generated.sh"
fi

echo "Готово: $OUTDIR/"
if [ "$FAIL_COUNT" -gt 0 ]; then
    echo "Проверок с FAIL: ${FAIL_COUNT} — конфиг не выпускать, см. report.generated.md" >&2
    exit 3
fi
exit 0
