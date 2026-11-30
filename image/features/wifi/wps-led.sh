#!/bin/sh
# WPS is removed; this callback only records the event.
echo "$(date '+%F %X') wps-led ${1:-}" >> /var/run/wps-led.log
exit 0
