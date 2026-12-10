
# Отчёт расчёта DW-параметров (dw_calc.sh v1.3)

Профиль: `candidate`; N=1 инстансов, CPU=4, RAM=8 ГБ


## Инстанс: `jdbc:postgresql://meta-db.example:5432/navigator` (классы: main)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 45 (= 45×1) |
| Номинал USER+TQ флота | 55 |
| Статистическая оценка (A_peak×S + N×minIdle) | 43 |

- ✅ USER: номинал 45 ≤ L_user=380
- ✅ Статистика: 43 ≤ L_user=380
- ✅ Общий бюджет: 55 ≤ P_pg=500

- ⚠️ **WARN:** L_sys не задан: подтвердите у DBA лимит роли TASK_QUEUE (номинал TQ флота = 10)

## Пулы, лимитер, потоки

- ✅ bulkhead=75 ≥ Σ_hot(USER)=45 (maxWaitDuration=0s → мгновенный 503)
- ✅ worker=128 (таблица=128, Σ_hot+фон=121, bulkhead+прочее=121); io=8

## Цепочка таймаутов

- ✅ leakDetectionThreshold=130000ms > max(statement_timeout(max)=120000ms; измеренный холд=0ms)
- ✅ idleTimeout=600000 < maxLifeTime=1800000
- ✅ keepAliveTime=300000 < idleTimeout=600000
- ✅ shardSize.timeout=45s < statement_timeout(max)
- ✅ connectionTimeout=5000ms — fail-fast

> Известный компромисс (зафиксирован в модели): worst-case запрос = connectionTimeout(5000ms) + statement_timeout(120000ms) = 125000ms > таймаута Portal (120s). Отвал по cancel на стороне клиента, коннект остаётся busy до statement_timeout.

