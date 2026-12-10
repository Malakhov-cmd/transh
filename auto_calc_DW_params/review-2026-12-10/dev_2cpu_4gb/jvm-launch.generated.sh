#!/bin/sh
# Сгенерировано dw_calc.sh v1.2 из профиля input (RAM=4GB, CPU=2)
# Строка запуска по UNDERTOW_SETUP §2.1–2.3
JAVA_OPTS="-Xms2.5g -Xmx2.5g \
 -XX:MaxMetaspaceSize=256m \
 -XX:MaxDirectMemorySize=256m \
 -XX:+UseG1GC -XX:+AlwaysPreTouch"
export JAVA_OPTS
