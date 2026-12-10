
# Отчёт расчёта DW-параметров (dw_calc.sh v1.2)

Профиль: `input`; N=6 инстансов, CPU=4, RAM=16 ГБ


## Инстанс: `jdbc:postgresql://meta-db.example.sbrf.ru:5432/navigator` (классы: main,document)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 720 (= 120×6) |
| Номинал USER+TQ флота | 780 |
| Статистическая оценка (A_peak×S + N×minIdle) | 618 |

- ⚠️ **WARN:** USER: номинал 720 > L_user=380 (дефицит 340). По решению — НЕ блокирует, но требуется уведомить DBA: запросить rolconnlimit ≥ 792. Фактическое потребление держится статистикой (bulkhead, ленивый рост Hikari).
- ❌ **FAIL:** Статистика: оценка 618 > L_user=380 — реальный риск упереться в rolconnlimit
- ⚠️ **WARN:** Общий бюджет: 780 > P_pg=500; при подтверждении max_connections=1000 допустимо, иначе запросить поднятый план ≥ 858

## Инстанс: `jdbc:postgresql://value-db.example.sbrf.ru:5432/navigator` (классы: value)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 540 (= 90×6) |
| Номинал USER+TQ флота | 600 |
| Статистическая оценка (A_peak×S + N×minIdle) | 618 |

- ⚠️ **WARN:** USER: номинал 540 > L_user=380 (дефицит 160). По решению — НЕ блокирует, но требуется уведомить DBA: запросить rolconnlimit ≥ 594. Фактическое потребление держится статистикой (bulkhead, ленивый рост Hikari).
- ❌ **FAIL:** Статистика: оценка 618 > L_user=380 — реальный риск упереться в rolconnlimit
- ⚠️ **WARN:** Общий бюджет: 600 > P_pg=500; при подтверждении max_connections=1000 допустимо, иначе запросить поднятый план ≥ 660

- ⚠️ **WARN:** L_sys не задан: подтвердите у DBA лимит роли TASK_QUEUE (номинал TQ флота = 120)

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

