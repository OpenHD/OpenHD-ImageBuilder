#!/bin/sh
# SysUtils persists the role before systemd starts OpenHD.
config=/usr/local/share/OpenHD/SysUtils/config.json
if grep -Eq '"run_mode"[[:space:]]*:[[:space:]]*"(air|record)"' "$config" 2>/dev/null; then
    case "$1" in
        plymouth) /usr/bin/plymouth quit || : ;;
        rockchip) systemctl stop openhd-rockchip-boot-splash.service || : ;;
        nxp) systemctl stop openhd-nxp-boot-splash.service || : ;;
    esac

    if [ -c /dev/tty0 ] && [ -c /dev/tty1 ]; then
        systemctl stop getty@tty1.service || :
        if [ "$(cat /sys/class/tty/tty0/active 2>/dev/null)" = tty1 ] || chvt 1; then
            printf '\033[2J\033[H' >/dev/tty1
            TERM=linux exec /usr/local/bin/openhd </dev/tty1 >/dev/tty1
        fi
    fi
fi

exec /usr/local/bin/openhd
