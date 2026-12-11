
# Отчёт расчёта DW-параметров (dw_calc.sh v1.13)

Профиль: `input`; N=3 инстансов, CPU=4, RAM=12 ГБ

A_peak=100: пик запросов к одной БД со всех DW, запас 50%. Потребность на DW = ceil(100×150%/3) = 50. Автопул main/value = max(3, 50).
Распределение предполагается равномерным по N работающим DW. Проверка CPU, времени ответа и отказа узла требует отдельного НТ.
- ⚠️ **WARN:** LB_SKEW устарел и не применяется: используется LOAD_RESERVE_PCT=50%
- ✅ env_1: USER-пул 50 ≥ потребность 50 на DW


## Инстанс: `jdbc:postgresql://meta-db.example:5432/navigator` (классы: main)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 150 (= 50×3) |
| Номинал USER+TQ флота | 180 |
| Номинал TASK_QUEUE флота | 30 |
| Открытые сессии в резерве (minIdle) | 9 (= 3 DW × 1 USER-пулов на DW × minIdle 3) |

- ✅ USER: номинал 150 ≤ L_user=380
- ✅ Нагрузка USER: требуется 150 с запасом 50% ≤ L_user=380
- ✅ Общий бюджет: 180 ≤ P_pg=600
- ⚠️ **WARN:** TASK_QUEUE: потолок 30, лимит L_sys неизвестен. Уточните лимит фоновой роли этой базы у DBA.

## Пулы, лимитер, потоки

- ✅ callCommandJson: maxConcurrentCalls=204 (80% от worker=256, округление вниз, минимум 1). Разница worker − лимит: 52; это не гарантированно свободные потоки. maxWaitDuration=0s.
- ✅ Пресет потоков DataWeaver: worker=256, io=8 для 4 vCPU. Worker = min(2 × 128, 256) по UNDERTOW_SETUP §1.1.
- ✅ Проверка Bulkhead при пике к одной БД: 50 вызовов на DW с запасом 50%. При доле 80% нужно минимум 63 worker. Лимит Bulkhead=204 покрывает этот сценарий.

## Цепочка таймаутов

- ✅ leakDetectionThreshold=130000ms > max(statement_timeout(max)=120000ms; измеренный холд=0ms)
- ✅ idleTimeout=600000 < maxLifeTime=1800000
- ✅ keepAliveTime=300000 < idleTimeout=600000
- ✅ shardSize.timeout=45s < statement_timeout(max)
- ✅ connectionTimeout=5000ms — fail-fast

> Одно ожидание JDBC и один SQL: 5000 + 120000 = 125000 мс. Эта сумма превышает ориентир Portal (120000 мс). Фактический таймаут SQL и отмену запроса проверьте на стенде.

