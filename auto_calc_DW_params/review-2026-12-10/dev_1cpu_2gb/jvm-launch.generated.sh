#!/bin/sh
# Сгенерировано dw_calc.sh v1.2 из профиля input (RAM=2GB, CPU=1)
# Строка запуска по UNDERTOW_SETUP §2.1–2.3
JAVA_OPTS="-Xms1g -Xmx1g \
 -XX:MaxMetaspaceSize=256m \
 -XX:MaxDirectMemorySize=128m \
 -XX:+UseG1GC -XX:+AlwaysPreTouch"
export JAVA_OPTS
