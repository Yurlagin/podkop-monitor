#!/bin/sh
# Отдельный cron: задержки проверок прокси не должны создавать дырки в истории связи.
# ts,https1_ms,https2_ms,dns_ms,wg_up,last_handshake,rx,tx,private_ip=handshake;...
# -1 — не ответил, -2 — измерение невозможно. Время в секундах Unix.
. /usr/libexec/podkop-monitor/common.sh
config_get_bool health main health_enabled 1
[ "$PM_ENABLED" = 1 ] && [ "$health" = 1 ] || exit 0

umask 077
file=$PM_RUN/health.csv
lock=$PM_RUN/health.lock
[ -d "$lock" ] && [ -n "$(find "$lock" -maxdepth 0 -mmin +5 2>/dev/null)" ] && rmdir "$lock"
mkdir "$lock" 2>/dev/null || exit 0
tmp=$PM_RUN/health.$$
trap 'rm -f "$tmp".*; rmdir "$lock"' EXIT
now=$(date +%s)
wan=$(ubus call network.interface.wan status 2>/dev/null | jq -r 'if .up then .l3_device // empty else "-" end' 2>/dev/null)

https_probe() {
    case "$wan" in '') echo -2; return ;; -) echo -1; return ;; esac
    # IP без редиректов и разрешения имён. Не учитываем переменные окружения прокси.
    local elapsed
    elapsed=$(curl -q -4 -s --noproxy '*' --interface "$wan" -m 5 -o /dev/null \
        -w '%{time_total}' "https://$1/") || { echo -1; return; }
    awk -v t="$elapsed" 'BEGIN { printf "%.0f\n", t * 1000 }'
}

dns_probe() {
    command -v dig >/dev/null 2>&1 || { echo -2; return; }
    dig @127.0.0.1 www.kernel.org A +tries=1 +time=4 2>/dev/null | awk '
        /status: NOERROR/ { ok=1 }
        $3=="IN" && $4=="A" && $5 ~ /^[0-9.]+$/ { answer=1 }
        /Query time:/ { ms=$4 }
        END { print (ok && answer && ms ~ /^[0-9]+$/ ? ms : -1) }'
}

wg_sample() {
    if ! ip -o link show dev wg0 2>/dev/null | grep -Eq '[<,]UP[,>]'; then
        if uci -q get network.wg0 >/dev/null; then echo '0,0,0,0,'; else echo '-2,0,0,0,'; fi
        return
    fi
    # Не записываем вывод wg на диск. Сохраняем только локальные адреса пиров /32.
    wg show wg0 dump 2>/dev/null | awk '
        NR==1 { up=($3+0 > 0); next }
        NF>=8 {
            rx+=$6; tx+=$7; if ($5>last) last=$5
            split($4,addr,","); ip=addr[1]
            if (ip ~ /^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)[0-9.]+\/32$/) {
                sub(/\/32$/, "", ip)
                peers=peers sep ip "=" $5; sep=";"
            }
        }
        END { printf "%d,%.0f,%.0f,%.0f,%s\n", NR ? up : -2, last, rx, tx, peers }'
}

https_probe 1.1.1.1 > "$tmp.a" &
https_probe 8.8.8.8 > "$tmp.b" &
dns_probe > "$tmp.d" &
wg_sample > "$tmp.w"
wait
[ -f "$file" ] || [ ! -f "$PM_STATE/health.csv" ] || cp "$PM_STATE/health.csv" "$file"
{
    if [ -f "$file" ]; then
        awk -F, -v t="$now" -v days="$PM_KEEP_DAYS" '$1>t-days*86400 && $1<t' "$file" || exit 1
    fi
    echo "$now,$(cat "$tmp.a"),$(cat "$tmp.b"),$(cat "$tmp.d"),$(cat "$tmp.w")"
} > "$tmp.csv" && mv "$tmp.csv" "$file" || exit 1
if [ "$(date +%M)" -lt 5 ]; then
    cp "$file" "$PM_STATE/health.new" && mv "$PM_STATE/health.new" "$PM_STATE/health.csv"
fi
exit 0
