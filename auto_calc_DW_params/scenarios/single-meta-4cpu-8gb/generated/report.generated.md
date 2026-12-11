
# Отчёт расчёта DW-параметров (dw_calc.sh v1.13)

Профиль: `input`; N=1 инстансов, CPU=4, RAM=8 ГБ

A_peak=20: пик запросов к одной БД со всех DW, запас 50%. Потребность на DW = ceil(20×150%/1) = 30. Автопул main/value = max(3, 30).
Распределение предполагается равномерным по N работающим DW. Проверка CPU, времени ответа и отказа узла требует отдельного НТ.
- ✅ env_1: USER-пул 30 ≥ потребность 30 на DW


## Инстанс: `jdbc:postgresql://meta-db.example:5432/navigator` (классы: main)

| Метрика | Значение |
|---|---|
| Номинал USER-пулов флота | 30 (= 30×1) |
| Номинал USER+TQ флота | 40 |
| Номинал TASK_QUEUE флота | 10 |
| Открытые сессии в резерве (minIdle) | 3 (= 1 DW × 1 USER-пулов на DW × minIdle 3) |

- ✅ USER: номинал 30 ≤ L_user=380
- ✅ Нагрузка USER: требуется 30 с запасом 50% ≤ L_user=380
- ✅ Общий бюджет: 40 ≤ P_pg=500
- ✅ TASK_QUEUE: потолок 10 ≤ L_sys=30

## Пулы, лимитер, потоки

- ✅ callCommandJson: maxConcurrentCalls=204 (80% от worker=256, округление вниз, минимум 1). Разница worker − лимит: 52; это не гарантированно свободные потоки. maxWaitDuration=0s.
- ✅ Пресет потоков DataWeaver: worker=256, io=8 для 4 vCPU. Worker = min(2 × 128, 256) по UNDERTOW_SETUP §1.1.
- ✅ Проверка Bulkhead при пике к одной БД: 30 вызовов на DW с запасом 50%. При доле 80% нужно минимум 38 worker. Лимит Bulkhead=204 покрывает этот сценарий.

## Цепочка таймаутов

- ✅ leakDetectionThreshold=130000ms > max(statement_timeout(max)=120000ms; измеренный холд=0ms)
- ✅ idleTimeout=600000 < maxLifeTime=1800000
- ✅ keepAliveTime=300000 < idleTimeout=600000
- ✅ shardSize.timeout=45s < statement_timeout(max)
- ✅ connectionTimeout=5000ms — fail-fast

> Одно ожидание JDBC и один SQL: 5000 + 120000 = 125000 мс. Эта сумма превышает ориентир Portal (120000 мс). Фактический таймаут SQL и отмену запроса проверьте на стенде.

