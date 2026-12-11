#!/bin/sh
# Сгенерировано dw_calc.sh v1.13 из профиля input (RAM=24GB, CPU=8)
# Строка запуска по UNDERTOW_SETUP §2.1–2.3
JAVA_OPTS="-Xms15g -Xmx15g \
 -XX:MaxMetaspaceSize=512m \
 -XX:MaxDirectMemorySize=1g \
 -XX:+UseG1GC -XX:+AlwaysPreTouch"
export JAVA_OPTS
