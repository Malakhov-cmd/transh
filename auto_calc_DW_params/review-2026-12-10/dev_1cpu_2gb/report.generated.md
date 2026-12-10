
# Отчёт расчёта DW-параметров (dw_calc.sh v1.2)

Профиль: `input`; N=1 инстансов, CPU=1, RAM=2 ГБ


## Инстанс: `jdbc:postgresql://meta-db.example.sbrf.ru:5432/navigator` (классы: main,document)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 120 (= 120×1) |
| Номинал USER+TQ флота | 130 |
| Статистическая оценка (A_peak×S + N×minIdle) | 13 |

- ✅ USER: номинал 120 ≤ L_user=380
- ✅ Статистика: 13 ≤ L_user=380
- ✅ Общий бюджет: 130 ≤ P_pg=500

## Инстанс: `jdbc:postgresql://value-db.example.sbrf.ru:5432/navigator` (классы: value)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 90 (= 90×1) |
| Номинал USER+TQ флота | 100 |
| Статистическая оценка (A_peak×S + N×minIdle) | 13 |

- ✅ USER: номинал 90 ≤ L_user=380
- ✅ Статистика: 13 ≤ L_user=380
- ✅ Общий бюджет: 100 ≤ P_pg=500

- ⚠️ **WARN:** L_sys не задан: подтвердите у DBA лимит роли TASK_QUEUE (номинал TQ флота = 20)

## Пулы, лимитер, потоки

- ✅ bulkhead=210 ≥ Σ_hot(USER)=180 (maxWaitDuration=0s → мгновенный 503)
- ✅ worker=256 (таблица=32, Σ_hot+фон=256, bulkhead+прочее=256); io=2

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

