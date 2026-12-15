#!/bin/sh
# Проверяем сетевые сбои без доступа к роутеру и реальной подписке.
set -eu
lib=$(cd "$(dirname "$0")/../files/usr/libexec/podkop-monitor" && pwd)
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
PM_RUN=$d/run; PM_STATE=$d/state; TMP=$d/file
mkdir "$PM_RUN" "$PM_STATE"
PM_SUB_URL=https://example.invalid/TOKEN; PM_SUB_HWID=HWID; PM_SUB_UA=agent
os_ver=OpenWrt; model=test
pm_log() { echo "$*" >> "$d/log"; }
sleep() { echo "$1" >> "$d/waits"; }
curl() {
    [ ! -e "$TMP.raw" ] && [ ! -e "$TMP.hdr" ] || exit 99
    read -r rc code body < "$d/plan"
    sed '1d' "$d/plan" > "$d/rest"; mv "$d/rest" "$d/plan"
    echo header > "$TMP.hdr"; printf '%s' "$body" > "$TMP.raw"
    printf '%s' "$code"; return "$rc"
}
. "$lib/download.sh"
printf '28 302 junk\n6 000 dns\n0 200 success\n' > "$d/plan"
pm_download
[ "$(cat "$TMP.raw")" = success ]
[ "$(tr '\n' ' ' < "$d/waits")" = '5 15 ' ]
grep -q ',1,28,302$' "$PM_RUN/download.csv"
grep -q ',3,0,200$' "$PM_RUN/download.csv"
if grep -E 'TOKEN|HWID' "$d/log" "$PM_RUN/download.csv"; then exit 1; fi
echo 'PASS: redirect timeout, DNS error, successful retry, redacted history'
printf '0 503 bad\n0 502 bad\n28 200 partial\n' > "$d/plan"
if pm_download; then exit 1; fi
case "$PM_DOWNLOAD_ERROR" in *'curl 28, HTTP 200'*'3') ;; *) exit 1;; esac
for plan in '0 401 denied' '0 403 denied' '60 000 cert'; do
    echo "$plan" > "$d/plan"
    if pm_download; then exit 1; fi
    case "$PM_DOWNLOAD_ERROR" in *'попыток: 1') ;; *) exit 1;; esac
done
printf '0 200 \n0 200 retry\n' > "$d/plan"
pm_download
[ "$(cat "$TMP.raw")" = retry ]
echo 'PASS: partial body, retry limit, permanent errors, empty response'

# История запускается в отдельной оболочке, с имитацией команд OpenWrt.
sed '/^\. .*common.sh/d' "$lib/health.sh" > "$d/health"
cat > "$d/test" <<'STUB'
config_get_bool() { health=1; }
ubus() { echo '{"up":true,"l3_device":"eth1"}'; }
curl() {
    case "$*" in *'--noproxy * --interface eth1'*1.1.1.1*) echo 0.051;; *) return 28;; esac
}
dig() {
    echo ';; status: NOERROR'
    echo 'www.kernel.org. 100 IN A 192.0.2.1'
    echo ';; Query time: 23 msec'
}
ip() { echo '3: wg0: <NOARP,UP,LOWER_UP>'; }
wg() {
    echo 'PRIVATE PUBLIC 51820 off'
    echo 'PEERKEY PSK 203.0.113.8:1234 10.1.0.2/32 123 5000000000 600 0'
    echo 'PEERKEY PSK 203.0.113.9:1234 192.0.2.1/32 456 12 30 0'
}
if [ "$MODE" = down ]; then
    ip() { return 1; }
    uci() { return 0; }
    dig() { echo ';; status: SERVFAIL'; }
    ubus() { echo '{"up":false}'; }
fi
. "$1"
STUB
export PM_RUN PM_STATE PM_ENABLED=1 PM_KEEP_DAYS=7
echo '1,old' > "$PM_RUN/health.csv"
MODE=up sh "$d/test" "$d/health"
grep -Eq '^[0-9]+,51,-1,23,1,456,5000000012,630,10.1.0.2=123$' "$PM_RUN/health.csv"
[ "$(wc -l < "$PM_RUN/health.csv")" -eq 1 ]
MODE=down sh "$d/test" "$d/health"
tail -1 "$PM_RUN/health.csv" |grep -Eq '^[0-9]+,-1,-1,-1,0,0,0,0,$'
echo 'PASS: mixed WAN, DNS, interface down, expiry, 64-bit counters, private addresses only'
