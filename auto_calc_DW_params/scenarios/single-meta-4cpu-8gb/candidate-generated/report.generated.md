
# Отчёт расчёта DW-параметров (dw_calc.sh v1.8)

Профиль: `candidate`; N=1 инстансов, CPU=4, RAM=8 ГБ

A_peak=20: пик запросов к одной БД со всех DW, запас 50%. Потребность на DW = ceil(20×150%/1) = 30. Автопул main/value = max(3, 30).
Распределение предполагается равномерным по N работающим DW. Проверка CPU, времени ответа и отказа узла требует отдельного НТ.
- ⚠️ **WARN:** LB_SKEW устарел и не применяется: используется LOAD_RESERVE_PCT=50%
- ✅ env_1: USER-пул 45 ≥ потребность 30 на DW


## Инстанс: `jdbc:postgresql://meta-db.example:5432/navigator` (классы: main)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 45 (= 45×1) |
| Номинал USER+TQ флота | 55 |
| Номинал TASK_QUEUE флота | 10 |
| Открытые сессии в резерве (minIdle) | 3 (= 1 DW × 1 USER-пулов на DW × minIdle 3) |

- ✅ USER: номинал 45 ≤ L_user=380
- ✅ Нагрузка USER: требуется 30 с запасом 50% ≤ L_user=380
- ✅ Общий бюджет: 55 ≤ P_pg=500
- ⚠️ **WARN:** TASK_QUEUE: потолок 10, лимит L_sys неизвестен. Уточните лимит фоновой роли этой базы у DBA.

## Пулы, лимитер, потоки

- ✅ callCommandJson: maxConcurrentCalls=102 (80% от worker=128, округление вниз). Вне лимита остаётся 26 worker. maxWaitDuration=0s.
- ✅ worker=128 (таблица=128, Σ_hot+резерв=121); io=8

## Цепочка таймаутов

- ✅ leakDetectionThreshold=130000ms > max(statement_timeout(max)=120000ms; измеренный холд=0ms)
- ✅ idleTimeout=600000 < maxLifeTime=1800000
- ✅ keepAliveTime=300000 < idleTimeout=600000
- ✅ shardSize.timeout=45s < statement_timeout(max)
- ✅ connectionTimeout=5000ms — fail-fast

> Известный компромисс (зафиксирован в модели): worst-case запрос = connectionTimeout(5000ms) + statement_timeout(120000ms) = 125000ms > таймаута Portal (120s). Отвал по cancel на стороне клиента, коннект остаётся busy до statement_timeout.

