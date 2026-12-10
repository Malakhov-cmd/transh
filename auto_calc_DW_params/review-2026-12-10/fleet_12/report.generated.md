
# Отчёт расчёта DW-параметров (dw_calc.sh v1.2)

Профиль: `input`; N=12 инстансов, CPU=4, RAM=16 ГБ


## Инстанс: `jdbc:postgresql://meta-db.example.sbrf.ru:5432/navigator` (классы: main,document)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 1440 (= 120×12) |
| Номинал USER+TQ флота | 1560 |
| Статистическая оценка (A_peak×S + N×minIdle) | 348 |

- ⚠️ **WARN:** USER: номинал 1440 > L_user=380 (дефицит 1060). По решению — НЕ блокирует, но требуется уведомить DBA: запросить rolconnlimit ≥ 1584. Фактическое потребление держится статистикой (bulkhead, ленивый рост Hikari).
- ✅ Статистика: 348 ≤ L_user=380
- ⚠️ **WARN:** Общий бюджет: 1560 > P_pg=500; при подтверждении max_connections=1000 допустимо, иначе запросить поднятый план ≥ 1716

## Инстанс: `jdbc:postgresql://value-db.example.sbrf.ru:5432/navigator` (классы: value)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 1080 (= 90×12) |
| Номинал USER+TQ флота | 1200 |
| Статистическая оценка (A_peak×S + N×minIdle) | 348 |

- ⚠️ **WARN:** USER: номинал 1080 > L_user=380 (дефицит 700). По решению — НЕ блокирует, но требуется уведомить DBA: запросить rolconnlimit ≥ 1188. Фактическое потребление держится статистикой (bulkhead, ленивый рост Hikari).
- ✅ Статистика: 348 ≤ L_user=380
- ⚠️ **WARN:** Общий бюджет: 1200 > P_pg=500; при подтверждении max_connections=1000 допустимо, иначе запросить поднятый план ≥ 1320

- ⚠️ **WARN:** L_sys не задан: подтвердите у DBA лимит роли TASK_QUEUE (номинал TQ флота = 240)

## Пулы, лимитер, потоки

- ✅ bulkhead=210 ≥ Σ_hot(USER)=180 (maxWaitDuration=0s → мгновенный 503)
- ✅ worker=256 (таблица=128, Σ_hot+фон=256, bulkhead+прочее=256); io=8

> **Обоснование отступления от UNDERTOW_SETUP §1.1** (для согласования с Java-командой):
> DW — особое приложение, обслуживающее почти весь трафик к БД других прикладных приложений;
> нижняя граница потоков задана ёмкостью пулов и bulkhead: Σ_hot(180)+фон(+76), bulkhead(210)+прочее(+46).


## Цепочка таймаутов

- ✅ leakDetectionThreshold=190000ms > max(statement_timeout(max)=120000ms; измеренный холд=180000ms)
- ⚠️ **WARN:** измеренный холд=180000ms > statement_timeout(max)=120000ms: базовый таймаут де-факто не применяется в сессиях (SET ставится только при отличии per-command, BaseCallProcedureService), фактический предел задаёт серверный default PG; leakDetection поднят от измерения
- ✅ idleTimeout=600000 < maxLifeTime=1800000
- ✅ keepAliveTime=300000 < idleTimeout=600000
- ✅ shardSize.timeout=45s < statement_timeout(max)
- ✅ connectionTimeout=5000ms — fail-fast

> Известный компромисс (зафиксирован в модели): worst-case запрос = connectionTimeout(5000ms) + statement_timeout(120000ms) = 125000ms > таймаута Portal (120s). Отвал по cancel на стороне клиента, коннект остаётся busy до statement_timeout.

