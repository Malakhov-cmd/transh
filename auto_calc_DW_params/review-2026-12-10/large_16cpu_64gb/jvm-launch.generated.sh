#!/bin/sh
# Сгенерировано dw_calc.sh v1.2 из профиля input (RAM=64GB, CPU=16)
# Строка запуска по UNDERTOW_SETUP §2.1–2.3
JAVA_OPTS="-Xms31g -Xmx31g \
 -XX:MaxMetaspaceSize=512m \
 -XX:MaxDirectMemorySize=2g \
 -XX:+UseG1GC -XX:+AlwaysPreTouch"
export JAVA_OPTS
