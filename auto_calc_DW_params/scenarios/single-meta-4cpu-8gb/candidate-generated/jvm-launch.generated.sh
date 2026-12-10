#!/bin/sh
# Сгенерировано dw_calc.sh v1.3 из профиля candidate (RAM=8GB, CPU=4)
# Строка запуска по UNDERTOW_SETUP §2.1–2.3
JAVA_OPTS="-Xms5g -Xmx5g \
 -XX:MaxMetaspaceSize=512m \
 -XX:MaxDirectMemorySize=512m \
 -XX:+UseG1GC -XX:+AlwaysPreTouch"
export JAVA_OPTS
