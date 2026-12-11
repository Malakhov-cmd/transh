#!/bin/sh
# Сгенерировано dw_calc.sh v1.13 из профиля input (RAM=12GB, CPU=4)
# Строка запуска по UNDERTOW_SETUP §2.1–2.3
JAVA_OPTS="-Xms7680m -Xmx7680m \
 -XX:MaxMetaspaceSize=512m \
 -XX:MaxDirectMemorySize=1g \
 -XX:+UseG1GC -XX:+AlwaysPreTouch"
export JAVA_OPTS
