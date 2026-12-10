
# Отчёт расчёта DW-параметров (dw_calc.sh v1.3)

Профиль: `input`; N=3 инстансов, CPU=4, RAM=12 ГБ


## Инстанс: `jdbc:postgresql://meta-db.example:5432/navigator` (классы: main)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 270 (= 90×3) |
| Номинал USER+TQ флота | 300 |
| Статистическая оценка (A_peak×S + N×minIdle) | 209 |

- ✅ USER: номинал 270 ≤ L_user=380
- ✅ Статистика: 209 ≤ L_user=380
- ✅ Общий бюджет: 300 ≤ P_pg=600

- ⚠️ **WARN:** L_sys не задан: подтвердите у DBA лимит роли TASK_QUEUE (номинал TQ флота = 30)

## Пулы, лимитер, потоки

- ✅ bulkhead=120 ≥ Σ_hot(USER)=90 (maxWaitDuration=0s → мгновенный 503)
- ✅ worker=166 (таблица=128, Σ_hot+фон=166, bulkhead+прочее=166); io=8

> **Обоснование отступления от UNDERTOW_SETUP §1.1** (для согласования с Java-командой):
> DW — особое приложение, обслуживающее почти весь трафик к БД других прикладных приложений;
> нижняя граница потоков задана ёмкостью пулов и bulkhead: Σ_hot(90)+фон(+76), bulkhead(120)+прочее(+46).


## Цепочка таймаутов

- ✅ leakDetectionThreshold=130000ms > max(statement_timeout(max)=120000ms; измеренный холд=0ms)
- ✅ idleTimeout=600000 < maxLifeTime=1800000
- ✅ keepAliveTime=300000 < idleTimeout=600000
- ✅ shardSize.timeout=45s < statement_timeout(max)
- ✅ connectionTimeout=5000ms — fail-fast

> Известный компромисс (зафиксирован в модели): worst-case запрос = connectionTimeout(5000ms) + statement_timeout(120000ms) = 125000ms > таймаута Portal (120s). Отвал по cancel на стороне клиента, коннект остаётся busy до statement_timeout.

