#!/bin/sh
# Функциональный тест wg.sh без роутера: вместо wg, uci и ip подставляются заглушки.
# Проверяет то, чего не видит проверка синтаксиса: раздачу адресов, конфиг для телефона,
# применение пира «на живую», удаление и тексты ошибок. Запуск: sh tests/wg-functional.test.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
WG="$HERE/../files/usr/libexec/podkop-monitor/wg.sh"
WORK=$(mktemp -d)
STUB="$WORK/bin"
STATE="$WORK/state"
FAILS=0

trap 'rm -rf "$WORK"' EXIT

ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; FAILS=$((FAILS + 1)); }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1 (получено '$2', ждали '$3')"; }

# ---------- заглушка uci: секции файлами, порядок как в реальном конфиге ----------
mkdir -p "$STUB" "$STATE"
cat > "$STUB/uci" <<'STUB_EOF'
#!/bin/sh
[ "$1" = "-q" ] && shift
ST="$UCI_STATE"
cmd=$1; shift
seq_next() { n=$(cat "$1" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$1"; echo "$n"; }
case "$cmd" in
get)
	sec=$(echo "$1" | cut -d. -f2); opt=$(echo "$1" | cut -d. -f3)
	[ -f "$ST/$sec.$opt" ] || exit 1
	cat "$ST/$sec.$opt" ;;
show)
	while read -r name; do
		[ -f "$ST/$name.type" ] || continue
		echo "network.$name=$(cat "$ST/$name.type")"
		for o in "$ST/$name".*; do
			[ -f "$o" ] || continue
			case "$o" in *.type) continue ;; esac
			echo "network.$name.$(basename "$o" | sed "s/^$name\.//")='$(cat "$o")'"
		done
	done < "$ST/.order" ;;
add)
	name="cfg$(seq_next "$ST/.seq")"
	echo "$2" > "$ST/$name.type"
	echo "$name" >> "$ST/.order"
	echo "$name" ;;
set)
	left=${1%%=*}; val=${1#*=}
	sec=$(echo "$left" | cut -d. -f2); opt=$(echo "$left" | cut -d. -f3)
	printf '%s\n' "$(printf '%s' "$val" | tr -d "'")" > "$ST/$sec.$opt" ;;
add_list)
	left=${1%%=*}; val=${1#*=}
	sec=$(echo "$left" | cut -d. -f2); opt=$(echo "$left" | cut -d. -f3)
	old=""
	[ -f "$ST/$sec.$opt" ] && old=$(cat "$ST/$sec.$opt")
	printf '%s\n' "$(printf '%s %s' "$old" "$val" | sed 's/^ //')" > "$ST/$sec.$opt" ;;
delete)
	sec=$(echo "$1" | cut -d. -f2)
	rm -f "$ST/$sec".*
	grep -vx "$sec" "$ST/.order" > "$ST/.order.tmp" 2>/dev/null && mv "$ST/.order.tmp" "$ST/.order" ;;
commit) : ;;
*) exit 2 ;;
esac
STUB_EOF

# ---------- заглушка wg: пиры в файле ----------
cat > "$STUB/wg" <<'STUB_EOF'
#!/bin/sh
P="$WG_PEERS"; touch "$P"
if [ "$1" = show ]; then
	[ "$2" = wg0 ] || exit 1
	case "$3" in
	dump) echo "srvkey	srvpub	51820	off"; cat "$P"; exit 0 ;;
	public-key) echo "SERVERPUBKEYAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="; exit 0 ;;
	esac
	echo "interface: wg0"; exit 0
fi
case "$1" in
genkey|genpsk)
	n=$(cat "$UCI_STATE/.keyseq" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$UCI_STATE/.keyseq"
	printf 'KEY%s%s=\n' "$(date +%s | cksum | cut -d' ' -f1)" "$n"; exit 0 ;;
pubkey) read -r k; printf 'PUB%s=\n' "$(printf '%s' "$k" | cksum | cut -d' ' -f1)"; exit 0 ;;
set)
	pub=$4
	if [ "$5" = remove ]; then grep -v "^$pub" "$P" > "$P.tmp"; mv "$P.tmp" "$P"; exit 0; fi
	ip=$(echo "$*" | sed 's/.*allowed-ips \([^ ]*\).*/\1/')
	printf '%s\t(none)\t10.0.0.1:51820\t%s\t1700000000\t1024\t2048\t25\n' "$pub" "$ip" >> "$P"
	exit 0 ;;
esac
exit 1
STUB_EOF

# ---------- заглушка ip: внешний адрес ----------
cat > "$STUB/ip" <<'STUB_EOF'
#!/bin/sh
# как на GL-MT6000: устройства wan нет, белый адрес на eth1 из маршрута по умолчанию
case "$*" in
*"route show default"*)
	[ "${IP_MODE:-router}" = none ] && exit 1
	echo "default via 172.20.0.1 dev eth1 proto dhcp src 203.0.113.7 metric 10" ;;
*"addr show dev eth1"*)
	[ "${IP_MODE:-router}" = none ] && exit 1
	echo "    inet 203.0.113.7/24 brd 203.0.113.255 scope global eth1" ;;
*"addr show dev wan"*)
	echo 'Device "wan" does not exist.' >&2; exit 1 ;;
*) exit 1 ;;
esac
STUB_EOF

chmod +x "$STUB"/*

# исходное состояние роутера: интерфейс и два существующих пира, порядок как в /etc/config/network
: > "$STATE/.order"
echo interface > "$STATE/wg0.type"; echo wg0 >> "$STATE/.order"
echo 10.8.0.1/24 > "$STATE/wg0.addresses"
echo 51820 > "$STATE/wg0.listen_port"
echo 1280 > "$STATE/wg0.mtu"
for p in iphone:10.8.0.2 wife:10.8.0.3; do
	name=${p%%:*}; ip=${p##*:}
	echo wireguard_wg0 > "$STATE/$name.type"; echo "$name" >> "$STATE/.order"
	echo "wg_$name" > "$STATE/$name.description"
	echo "PUB_$name" > "$STATE/$name.public_key"
	echo "$ip/32" > "$STATE/$name.allowed_ips"
done

export UCI_STATE="$STATE" WG_PEERS="$WORK/peers"
export PATH="$STUB:$PATH"

# свежая перезагрузка роутера: рабочего каталога мониторинга ещё нет
rm -rf /tmp/podkop-monitor

echo "== 1. info =="
INFO=$("$WG" info)
eq "info отвечает ok" "$(printf '%s' "$INFO" | jq -r .ok)" true
eq "порт интерфейса" "$(printf '%s' "$INFO" | jq -r .port)" 51820
eq "endpoint — внешний адрес" "$(printf '%s' "$INFO" | jq -r .endpoint)" 203.0.113.7
eq "DNS — адрес роутера в туннеле" "$(printf '%s' "$INFO" | jq -r .dns)" 10.8.0.1

echo "== 2. list до создания =="
LIST=$("$WG" list)
eq "list отвечает ok" "$(printf '%s' "$LIST" | jq -r .ok)" true
eq "пиров в списке" "$(printf '%s' "$LIST" | jq '.peers | length')" 2
eq "первый пир — wg_iphone" "$(printf '%s' "$LIST" | jq -r '.peers[0].name')" wg_iphone

echo "== 3. create (каталога /tmp/podkop-monitor нет) =="
C=$("$WG" create test-phone)
eq "create отвечает ok" "$(printf '%s' "$C" | jq -r .ok)" true
eq "имя пира" "$(printf '%s' "$C" | jq -r .name)" test-phone
eq "свободный адрес" "$(printf '%s' "$C" | jq -r .ip)" 10.8.0.4
eq "endpoint в ответе" "$(printf '%s' "$C" | jq -r .endpoint)" 203.0.113.7:51820
eq "endpoint — не пустой" "$(printf '%s' "$C" | jq -r .endpoint | cut -d: -f1)" 203.0.113.7

CONF=$(printf '%s' "$C" | jq -r .conf)
printf '%s\n' "$CONF" | grep -qx 'Address = 10.8.0.4/32' && ok "в конфиге адрес пира" || no "в конфиге неверный Address"
printf '%s\n' "$CONF" | grep -qx 'AllowedIPs = 0.0.0.0/0' && ok "конфиг забирает весь трафик" || no "в конфиге нет AllowedIPs"
printf '%s\n' "$CONF" | grep -qx 'Endpoint = 203.0.113.7:51820' && ok "в конфиге внешний endpoint" || no "в конфиге неверный Endpoint"
printf '%s\n' "$CONF" | grep -qx 'DNS = 10.8.0.1' && ok "в конфиге DNS роутера" || no "в конфиге неверный DNS"

echo "== 4. пир применён и сохранён =="
PUB=$(printf '%s' "$C" | jq -r .public_key)
grep -q "^$PUB" "$WG_PEERS" && ok "пир в running wg0" || no "пира нет в wg show"
grep -rqs "test-phone" "$STATE" && ok "пир сохранён в uci" || no "пира нет в uci"

echo "== 5. приватный ключ клиента нигде не сохранён =="
PRIV=$(printf '%s\n' "$CONF" | sed -n 's/^PrivateKey = //p')
if [ -n "$PRIV" ] && grep -rqsF "$PRIV" "$STATE" "$WG_PEERS"; then
	no "приватный ключ клиента найден на диске"
else
	ok "приватного ключа клиента на диске нет"
fi

echo "== 6. второй пир =="
C2=$("$WG" create "")
eq "автоимя" "$(printf '%s' "$C2" | jq -r .name)" phone
eq "второй адрес не совпал" "$(printf '%s' "$C2" | jq -r .ip)" 10.8.0.5

echo "== 7. delete =="
eq "delete отвечает ok" "$("$WG" delete "$PUB" | jq -r .ok)" true
grep -q "^$PUB" "$WG_PEERS" && no "пир остался в running wg0" || ok "пира нет в running wg0"
grep -rqs "test-phone" "$STATE" && no "пир остался в uci" || ok "пира нет в uci"
eq "соседний пир не тронут" "$(printf '%s' "$("$WG" list)" | jq '.peers | length')" 3

echo "== 8. ошибки не роняют скрипт =="
eq "delete несуществующего" "$("$WG" delete AAAA 2>&1 | jq -r .ok)" false
eq "неизвестная команда" "$("$WG" bogus 2>&1 | jq -r .ok)" false
eq "интерфейс не поднят" "$(WG_IFACE=nosuch "$WG" list 2>&1 | jq -r .ok)" false

echo "== 9. внешний адрес не определяется =="
NOIP=$(IP_MODE=none "$WG" create broken 2>&1)
eq "create честно отказывает" "$(printf '%s' "$NOIP" | jq -r .ok)" false
printf '%s' "$NOIP" | grep -q "Endpoint = :" && no "выдан конфиг с пустым endpoint" || ok "конфиг с пустым endpoint не выдан"

echo
echo "ИТОГ: провалов $FAILS"
[ "$FAILS" = 0 ]
