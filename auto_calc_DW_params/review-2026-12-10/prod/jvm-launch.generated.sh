#!/bin/sh
# Сгенерировано dw_calc.sh v1.2 из профиля input (RAM=16GB, CPU=4)
# Строка запуска по UNDERTOW_SETUP §2.1–2.3
JAVA_OPTS="-Xms10g -Xmx10g \
 -XX:MaxMetaspaceSize=512m \
 -XX:MaxDirectMemorySize=1g \
 -XX:+UseG1GC -XX:+AlwaysPreTouch"
export JAVA_OPTS
