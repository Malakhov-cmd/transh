
# Отчёт расчёта DW-параметров (dw_calc.sh v1.4)

Профиль: `input`; N=1 инстансов, CPU=8, RAM=24 ГБ

A_peak=150: одновременные запросы на весь флот; запас 50%; потребность на DW = ceil(150×1.5/1) = 225. Автопул main/value = max(90; 225).
Распределение предполагается равномерным по N работающим DW. Проверка CPU, времени ответа и отказа узла требует отдельного НТ.
- ✅ env_1: USER-пул 225 ≥ потребность 225 на DW


## Инстанс: `jdbc:postgresql://meta-db.example:5432/navigator` (классы: main)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 225 (= 225×1) |
| Номинал USER+TQ флота | 235 |
| Статистическая оценка (ceil(A_peak×1.5) + N×minIdle) | 228 |

- ✅ USER: номинал 225 ≤ L_user=500
- ✅ Статистика: 228 ≤ L_user=500
- ✅ Общий бюджет: 235 ≤ P_pg=500

- ⚠️ **WARN:** L_sys не задан: подтвердите у DBA лимит роли TASK_QUEUE (номинал TQ флота = 10)

## Пулы, лимитер, потоки

- ✅ bulkhead=255 ≥ Σ_hot(USER)=225 (maxWaitDuration=0s → мгновенный 503)
- ✅ worker=301 (таблица=256, Σ_hot+фон=301, bulkhead+прочее=301); io=16

> **Обоснование отступления от UNDERTOW_SETUP §1.1** (для согласования с Java-командой):
> DW — особое приложение, обслуживающее почти весь трафик к БД других прикладных приложений;
> нижняя граница потоков задана ёмкостью пулов и bulkhead: Σ_hot(225)+фон(+76), bulkhead(255)+прочее(+46).


## Цепочка таймаутов

- ✅ leakDetectionThreshold=130000ms > max(statement_timeout(max)=120000ms; измеренный холд=0ms)
- ✅ idleTimeout=600000 < maxLifeTime=1800000
- ✅ keepAliveTime=300000 < idleTimeout=600000
- ✅ shardSize.timeout=45s < statement_timeout(max)
- ✅ connectionTimeout=5000ms — fail-fast

> Известный компромисс (зафиксирован в модели): worst-case запрос = connectionTimeout(5000ms) + statement_timeout(120000ms) = 125000ms > таймаута Portal (120s). Отвал по cancel на стороне клиента, коннект остаётся busy до statement_timeout.

