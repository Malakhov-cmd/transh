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

VERSION="1.13"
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

NUMERIC_KEYS="N CPU RAM_GB L_user P_pg A_peak LOAD_RESERVE_PCT CALL_COMMAND_WORKER_PCT CALL_COMMAND_PEAK LB_SKEW A_HOLD_MAX_MS STMT_TIMEOUT_MS STMT_TIMEOUT_CMD_MAX_MS CONN_TIMEOUT_MS IDLE_TIMEOUT_MS MAX_LIFETIME_MS KEEPALIVE_MS INIT_FAIL_MS LEAK_MARGIN_MS SHARD_SIZE_TIMEOUT_S BULKHEAD_BG_RESERVE WORKER_HOT_F WORKER_BH_F MIN_IDLE"
CLASS_KEY_RE='^class_(main|value|document)_(user|tq)$'
ENV_KEY_RE='^env_([1-9][0-9]*)_(url|class|isMeta)$'
SHARD_KEY_RE='^shard_([1-9][0-9]*)_(target_env|preview_env|document_env|name|isMain)$'
ENV_FIELD_SEP=$'\037'

# Профиль и встроенные значения определяют расчёт независимо от окружения CLI.
while IFS= read -r inherited_key; do
    case " $NUMERIC_KEYS L_sys " in
        *" $inherited_key "*) unset -v "$inherited_key"; continue ;;
    esac
    if [[ "$inherited_key" =~ $CLASS_KEY_RE || "$inherited_key" =~ $ENV_KEY_RE || "$inherited_key" =~ $SHARD_KEY_RE ]]; then
        unset -v "$inherited_key"
    fi
done < <(compgen -e)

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
            if [[ "$key" =~ $CLASS_KEY_RE ]]; then
                validate_uint "$key" "$val"
            elif [ "$key" = L_sys ]; then
                if [ "$val" = - ]; then L_sys=-; else validate_uint "$key" "$val"; fi
            elif [[ "$key" =~ $ENV_KEY_RE || "$key" =~ $SHARD_KEY_RE ]]; then
                [ -n "$val" ] || die "пустое значение: $key"
                case "$key" in
                    *_isMeta|*_isMain) case "$val" in true|false) ;; *) die "$key: ожидается true или false" ;; esac ;;
                    *_class) case "$val" in main|value|document) ;; *) die "$key: неизвестный класс" ;; esac ;;
                    *_url) [[ "$val" != *"$ENV_FIELD_SEP"* ]] || die "$key: недопустимый управляющий символ в URL" ;;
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
: "${A_peak:=30}"                     # пик одновременных обращений к одной БД со всех DW
: "${CALL_COMMAND_WORKER_PCT:=80}"    # доля worker для callCommandJson, 1–100%
: "${LOAD_RESERVE_PCT:=50}"           # запас к пику нагрузки, проценты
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
: "${MIN_IDLE:=3}"

# Дефолты классов окружений (тоже политика платформы; ключи class_<c>_user / class_<c>_tq)
CLASS_DEFAULT_USER_document=30
CLASS_DEFAULT_TQ_main=10
CLASS_DEFAULT_TQ_value=10
CLASS_DEFAULT_TQ_document=0

# --- Валидация числовых ключей -----------------------------------------------
# Арифметика bash при синтаксической ошибке значения молча обрывает тело цикла,
# set -e не срабатывает, скрипт завершается rc=0 без части проверок. Поэтому все
# числа обязаны быть проверены до первого использования.
for k in N CPU RAM_GB L_user P_pg A_peak LOAD_RESERVE_PCT CALL_COMMAND_WORKER_PCT LB_SKEW A_HOLD_MAX_MS \
         STMT_TIMEOUT_MS STMT_TIMEOUT_CMD_MAX_MS CONN_TIMEOUT_MS IDLE_TIMEOUT_MS \
         MAX_LIFETIME_MS KEEPALIVE_MS INIT_FAIL_MS LEAK_MARGIN_MS SHARD_SIZE_TIMEOUT_S \
         MIN_IDLE; do
    validate_uint "$k" "${!k}"
done
for k in $KEY_LIST; do
    case "$k" in class_*_user|class_*_tq) validate_uint "$k" "${!k}" ;; esac
done
[ "$L_sys" = "-" ] || validate_uint L_sys "$L_sys"
[ "$N"   -ge 1 ] || die "ключ 'N' должен быть >= 1, получено: '$N'"
[ "$CPU" -ge 1 ] || die "ключ 'CPU' должен быть >= 1, получено: '$CPU'"

[ "$LOAD_RESERVE_PCT" -ge 50 ] || die "LOAD_RESERVE_PCT должен быть >= 50"
[ "$CALL_COMMAND_WORKER_PCT" -ge 1 ] && [ "$CALL_COMMAND_WORKER_PCT" -le 100 ] || die "CALL_COMMAND_WORKER_PCT должен быть от 1 до 100"
AUTO_POOL_MIN="$MIN_IDLE"
if [ "$AUTO_POOL_MIN" -lt 1 ]; then AUTO_POOL_MIN=1; fi
CLASS_DEFAULT_USER_main="$AUTO_POOL_MIN"
CLASS_DEFAULT_USER_value="$AUTO_POOL_MIN"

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

# Keep all products (including the 11/10 reserve) exact in both Bash and JS.
CALC_LIMIT=818836295885544
safe_product() {
    [ "$2" -eq 0 ] || [ "$1" -le "$((CALC_LIMIT / $2))" ] || die "расчёт превышает безопасный числовой диапазон"
}
# A_peak is the concurrency toward one DB, summed across all DW.
LOAD_PERCENT=$((100 + LOAD_RESERVE_PCT))
safe_product "$A_peak" "$LOAD_PERCENT"
LOAD_TARGET=$(( (A_peak * LOAD_PERCENT + 99) / 100 ))
LOAD_PER_DW=$(( (LOAD_TARGET + N - 1) / N ))
[ "$LOAD_PER_DW" -le 2147483647 ] || die "расчётный USER-пул превышает 2147483647"

# Explicit class overrides remain exact; insufficient capacity is a FAIL below.
base_user_for_class() {
    eval "local v=\"\${class_${1}_user:-}\""
    [ -n "$v" ] || eval "v=\$CLASS_DEFAULT_USER_${1}"
    printf '%s' "$v"
}
pool_user_for_class() {
    local v override
    v="$(base_user_for_class "$1")"
    eval "override=\"\${class_${1}_user:-}\""
    if [ -z "$override" ] && [ "$1" != document ] && [ "$LOAD_PER_DW" -gt "$v" ]; then v="$LOAD_PER_DW"; fi
    printf '%s' "$v"
}
pool_tq_for_class() {
    eval "local v=\"\${class_${1}_tq:-}\""
    [ -n "$v" ] || eval "v=\$CLASS_DEFAULT_TQ_${1}"
    [ -n "$v" ] || printf '%s' "0"
    printf '%s' "$v"
}

META_URL=""
ALL_USER_SUM=0
ALL_TQ_SUM=0
ENV_TABLE=""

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
    ENV_TABLE+="${id}${ENV_FIELD_SEP}${url}${ENV_FIELD_SEP}${cls}${ENV_FIELD_SEP}${u}${ENV_FIELD_SEP}${t}"$'\n'
    ALL_USER_SUM=$((ALL_USER_SUM + u))
    ALL_TQ_SUM=$((ALL_TQ_SUM + t))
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
safe_product "$((ALL_USER_SUM + ALL_TQ_SUM))" "$N"
safe_product "$N" "$MIN_IDLE"
IO=$((2 * CPU))
TABLE_WORKER=$((32 * CPU))
[ "$TABLE_WORKER" -le 256 ] || TABLE_WORKER=256
WORKER=$((2 * TABLE_WORKER))
[ "$WORKER" -le 256 ] || WORKER=256
BULKHEAD=$((WORKER * CALL_COMMAND_WORKER_PCT / 100))
[ "$BULKHEAD" -ge 1 ] || BULKHEAD=1

# Для проверки допуска берём сценарий пика к одной БД.
BASE_CALLS_PER_DW=$(( (A_peak + N - 1) / N ))
WORKER_REQUIRED=$LOAD_PER_DW
if [ "$LOAD_PER_DW" -gt 1 ]; then
    WORKER_REQUIRED=$(( (LOAD_PER_DW * 100 + CALL_COMMAND_WORKER_PCT - 1) / CALL_COMMAND_WORKER_PCT ))
fi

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
r_add "A_peak=${A_peak}: пик запросов к одной БД со всех DW, запас ${LOAD_RESERVE_PCT}%. Потребность на DW = ceil(${A_peak}×${LOAD_PERCENT}%/${N}) = ${LOAD_PER_DW}. Автопул main/value = max(${AUTO_POOL_MIN}, ${LOAD_PER_DW})."
r_add "Распределение предполагается равномерным по N работающим DW. Проверка CPU, времени ответа и отказа узла требует отдельного НТ."
case " $KEY_LIST " in *" LB_SKEW "*) check_warn "LB_SKEW устарел и не применяется: используется LOAD_RESERVE_PCT=${LOAD_RESERVE_PCT}%" ;; esac
for id in $ENV_IDS; do
    cls="$(get_env_prop "$id" class value)"
    [ "$cls" != document ] || continue
    u="$(pool_user_for_class "$cls")"
    if [ "$u" -lt "$LOAD_PER_DW" ]; then
        check_fail "env_${id}: USER-пул ${u} меньше требуемого ${LOAD_PER_DW} на DW (запас ${LOAD_RESERVE_PCT}%); увеличьте пул или число DW"
    else
        check_ok "env_${id}: USER-пул ${u} ≥ потребность ${LOAD_PER_DW} на DW"
    fi
done
r_add ""

# Агрегация по url: суммы размеров USER и TQ, число USER-пулов и классы.
AGG="$(printf '%s' "$ENV_TABLE" | awk -F "$ENV_FIELD_SEP" -v sep="$ENV_FIELD_SEP" '
    {
        url=$2; user=$4; tq=$5; cls=$3;
        users[url]+=user; tqs[url]+=tq;
        user_pools[url]++;
        classes[url]=classes[url] (classes[url]==""?"":",") cls;
    }
    END { for (u in users) printf "%s%s%.0f%s%.0f%s%d%s%s\n", u, sep, users[u], sep, tqs[u], sep, user_pools[u], sep, classes[u]; }' | sort)"

while IFS="$ENV_FIELD_SEP" read -r g_url g_user g_tq g_user_pools g_cls; do
    [ -n "$g_url" ] || continue
    nominal_user=$((g_user * N))
    nominal_tq=$((g_tq * N))
    nominal_all=$((nominal_user + nominal_tq))
    idle_target=$((N * g_user_pools * MIN_IDLE))

    r_add ""
    r_add "## Инстанс: \`${g_url}\` (классы: ${g_cls})"
    r_add ""
    r_add "| Метрика | Значение |"
    r_add "|---|---|"
    r_add "| Номинал USER-пулов флота | ${nominal_user} (= ${g_user}×${N}) |"
    r_add "| Номинал USER+TQ флота | ${nominal_all} |"
    r_add "| Номинал TASK_QUEUE флота | ${nominal_tq} |"
    r_add "| Открытые сессии в резерве (minIdle) | ${idle_target} (= ${N} DW × ${g_user_pools} USER-пулов на DW × minIdle ${MIN_IDLE}) |"
    r_add ""

    if [ "$nominal_user" -le "$L_user" ]; then
        check_ok "USER: номинал ${nominal_user} ≤ L_user=${L_user}"
    else
        deficit=$((nominal_user - L_user))
        req="$(req_with_reserve "$nominal_user")"
        check_warn "USER: номинал ${nominal_user} > L_user=${L_user} (дефицит ${deficit}). По решению — НЕ блокирует, но требуется уведомить DBA: запросить rolconnlimit ≥ ${req}. При полном раскрытии пулов подключение может упереться в лимит роли."
    fi

    if [ "$LOAD_TARGET" -le "$L_user" ]; then
        check_ok "Нагрузка USER: требуется ${LOAD_TARGET} с запасом ${LOAD_RESERVE_PCT}% ≤ L_user=${L_user}"
    else
        check_fail "Нагрузка USER: требуется ${LOAD_TARGET} с запасом ${LOAD_RESERVE_PCT}% > L_user=${L_user}. Лимита пользовательской роли недостаточно."
    fi

    required_all=$((LOAD_TARGET + nominal_tq))
    if [ "$required_all" -gt "$P_pg" ]; then
        check_fail "Нагрузка с запасом + TQ: ${required_all} > P_pg=${P_pg}; увеличение числа DW не устраняет дефицит бюджета БД"
    fi
    if [ "$nominal_all" -le "$P_pg" ]; then
        check_ok "Общий бюджет: ${nominal_all} ≤ P_pg=${P_pg}"
    else
        req_all="$(req_with_reserve "$nominal_all")"
        check_warn "Общий бюджет: ${nominal_all} > P_pg=${P_pg}; потолок пулов выше планового бюджета. Согласовать доступный DW бюджет с DBA, ориентир с резервом ≥ ${req_all}"
    fi

    if [ "$nominal_tq" -gt 0 ]; then
        if [ "$L_sys" = "-" ]; then
            check_warn "TASK_QUEUE: потолок ${nominal_tq}, лимит L_sys неизвестен. Уточните лимит фоновой роли этой базы у DBA."
        elif [ "$nominal_tq" -gt "$L_sys" ]; then
            check_warn "TASK_QUEUE: потолок ${nominal_tq} > L_sys=${L_sys}. Согласуйте лимит фоновой роли этой базы или уменьшите её пул по результатам нагрузочного теста."
        else
            check_ok "TASK_QUEUE: потолок ${nominal_tq} ≤ L_sys=${L_sys}"
        fi
    fi
done <<EOF_AGGS
$AGG
EOF_AGGS

r_add ""
r_add "## Пулы, лимитер, потоки"
r_add ""
check_ok "callCommandJson: maxConcurrentCalls=${BULKHEAD} (${CALL_COMMAND_WORKER_PCT}% от worker=${WORKER}, округление вниз, минимум 1). Разница worker − лимит: $((WORKER - BULKHEAD)); это не гарантированно свободные потоки. maxWaitDuration=0s."
for legacy_key in BULKHEAD_BG_RESERVE WORKER_BH_F; do
    case " $KEY_LIST " in
        *" $legacy_key "*) check_warn "${legacy_key} устарел и не применяется: bulkhead рассчитывается от worker." ;;
    esac
done
case " $KEY_LIST " in
    *" WORKER_HOT_F "*) check_warn "WORKER_HOT_F устарел и не применяется: worker берётся из пресета DataWeaver." ;;
esac
check_ok "Пресет потоков DataWeaver: worker=${WORKER}, io=${IO} для ${CPU} vCPU. Worker = min(2 × ${TABLE_WORKER}, 256) по UNDERTOW_SETUP §1.1."
case " $KEY_LIST " in
    *" CALL_COMMAND_PEAK "*) check_warn "CALL_COMMAND_PEAK устарел: для проверки Bulkhead используется пик к одной БД (A_peak)." ;;
esac
demand_note="Проверка Bulkhead при пике к одной БД: ${LOAD_PER_DW} вызовов на DW с запасом ${LOAD_RESERVE_PCT}%. При доле ${CALL_COMMAND_WORKER_PCT}% нужно минимум ${WORKER_REQUIRED} worker."
if [[ "$AGG" == *$'\n'* ]]; then
    demand_note="${demand_note} Одновременные пики к нескольким БД требуют отдельной проверки."
fi
if [ "$LOAD_PER_DW" -gt "$BULKHEAD" ]; then
    required_dw=$(( (LOAD_TARGET + BULKHEAD - 1) / BULKHEAD ))
    deficit_note="${demand_note} Bulkhead=${BULKHEAD}, дефицит $((LOAD_PER_DW - BULKHEAD)) допусков на DW с запасом. Для этого пика при том же пресете и равномерной нагрузке потребуется минимум ${required_dw} DW."
    if [ "$BASE_CALLS_PER_DW" -gt "$BULKHEAD" ]; then
        check_fail "Потоки DW: базовый пик ${BASE_CALLS_PER_DW} вызовов на DW выше лимита Bulkhead=${BULKHEAD}. ${deficit_note}"
    else
        check_warn "Потоки DW: базовый пик ${BASE_CALLS_PER_DW} вызовов на DW укладывается в лимит, а надбавка к пику превышает его. ${deficit_note}"
    fi
else
    check_ok "${demand_note} Лимит Bulkhead=${BULKHEAD} покрывает этот сценарий."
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
r_add ""
PORTAL_TIMEOUT_MS=120000
if [ "$STMT_TIMEOUT_MS" -eq 0 ]; then
    r_add "> Базовый SQL-таймаут задан как 0. По нему нельзя оценить длительность SQL. Проверьте фактический таймаут в сессии БД."
else
    timeout_sum=$((CONN_TIMEOUT_MS + STMT_TIMEOUT_MS))
    if [ "$timeout_sum" -gt "$PORTAL_TIMEOUT_MS" ]; then
        comparison="превышает ориентир"
    elif [ "$timeout_sum" -lt "$PORTAL_TIMEOUT_MS" ]; then
        comparison="ниже ориентира"
    else
        comparison="равна ориентиру"
    fi
    r_add "> Одно ожидание JDBC и один SQL: ${CONN_TIMEOUT_MS} + ${STMT_TIMEOUT_MS} = ${timeout_sum} мс. Эта сумма ${comparison} Portal (${PORTAL_TIMEOUT_MS} мс). Фактический таймаут SQL и отмену запроса проверьте на стенде."
fi
r_add ""

# -----------------------------------------------------------------------------
# 5. Генерация артефактов
# -----------------------------------------------------------------------------
if [ -z "$OUTDIR" ]; then OUTDIR="generated/${PROFILE_NAME}"; fi
mkdir -p "$OUTDIR"

yaml_string() {
    local value="$1"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    value="${value//$'\t'/\\t}"
    value="${value//$'\r'/\\r}"
    printf '"%s"' "$value"
}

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
    local id url cls user tq sid t p d nm name_key
    while IFS="$ENV_FIELD_SEP" read -r id url cls user tq; do
        [ -n "$id" ] || continue
        cat <<EOF_ENV
    - nId: ${id}
      name: $(yaml_string "$(yaml_name "$url") ($cls)")
      dbUrl: $(yaml_string "$url")
      dbDriver: org.postgresql.Driver
      pools:
        USER_REQUESTS:
          dbUser: "<роль USER>"
          dbPassword: "ENC(<заполните>)"
          maxPoolSize: ${user}
          minIdle: ${MIN_IDLE}
          connectionTimeout: ${CONN_TIMEOUT_MS}
          keepAliveTime: ${KEEPALIVE_MS}
          idleTimeout: ${IDLE_TIMEOUT_MS}
          maxLifeTime: ${MAX_LIFETIME_MS}
          leakDetectionThreshold: ${LEAK_THRESHOLD_MS}
          initializationFailTimeout: ${INIT_FAIL_MS}
        TASK_QUEUE:
          dbUser: "<роль TASK_QUEUE>"
          dbPassword: "ENC(<заполните>)"
          maxPoolSize: ${tq}
EOF_ENV
    done <<< "$ENV_TABLE"
    echo "  shards:"
    echo "    # ВНИМАНИЕ: СВЯЗИ ШАРДОВ НИЖЕ — ТЕСТОВЫЙ ПРИМЕР, НЕ ФАКТИЧЕСКИЙ РЕЕСТР БД."
    echo "    # ПЕРЕД ПРИМЕНЕНИЕМ СВЕРЬТЕ ИХ С ДАННЫМИ POSTGRES (tool.tshards,"
    echo "    # tool.tshardenv, rm.tenvironment). КАК СВЕРЯТЬ — СПРАВКА КАЛЬКУЛЯТОРА"
    echo "    # (РАЗДЕЛ «БАЗЫ И СВЯЗИ ШАРДОВ») И ПРИМЕЧАНИЕ К ТОПОЛОГИИ В ПРОФИЛЕ .kv."
    for sid in $SHARD_IDS; do
        t="$(eval "echo \${shard_${sid}_target_env:-0}")"
        p="$(eval "echo \${shard_${sid}_preview_env:-0}")"
        d="$(eval "echo \${shard_${sid}_document_env:-0}")"
        name_key="shard_${sid}_name"
        nm="${!name_key:-}"
        [ -n "$nm" ] || nm="Шард ${sid}"
        echo "    - nId: $sid"
        printf '      name: %s\n' "$(yaml_string "$nm")"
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
            echo "# Отступление для DataWeaver по UNDERTOW_SETUP §1.1: min(2 × ${TABLE_WORKER}, 256) = ${WORKER} worker."
            echo "# Пресет учитывает большой объём блокирующих запросов с ожиданием БД."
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
