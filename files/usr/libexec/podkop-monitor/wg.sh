#!/bin/sh
# podkop-monitor: пиры WireGuard по запросу.
#
#   wg.sh info                 — параметры сервера (endpoint, порт, подсеть)
#   wg.sh list                 — список пиров с состоянием
#   wg.sh create [имя]         — создать пира, вернуть готовый конфиг (один раз)
#   wg.sh delete <public_key>  — удалить пира
#
# Приватный ключ клиента и его PSK нигде не сохраняются: живут только в памяти
# этого скрипта (tmpfs) и уходят в ответ один раз. Второй раз конфиг не отдать.
set -u

IFACE=${WG_IFACE:-wg0}
BASE=${WG_BASE:-10.8.0}
LOCK=/tmp/podkop-monitor/wg.lock
TMPROOT=/tmp/podkop-monitor
# скрипт самостоятельный (common.sh не подключает): каталог может не успеть появиться после перезагрузки
mkdir -p "$TMPROOT" 2>/dev/null

json_escape() {
	awk 'BEGIN{ORS=""} NR>1{printf "\\n"} {gsub(/\\/,"\\\\"); gsub(/"/,"\\\""); gsub(/\t/,"\\t"); printf "%s", $0}'
}

# fail "текст" — вернуть ошибку в JSON и выйти штатно (код 0, чтобы LuCI показал текст)
fail() {
	printf '{"ok":false,"error":"%s"}\n' "$(printf '%s' "$1" | json_escape)"
	exit 0
}

wg_up() {
	wg show "$IFACE" >/dev/null 2>&1
}

server_ip() {
	uci -q get network.$IFACE.addresses | awk '{print $1}' | cut -d/ -f1
}

iface_port() {
	uci -q get network.$IFACE.listen_port
}

iface_mtu() {
	m=$(uci -q get network.$IFACE.mtu)
	echo "${m:-1280}"
}

is_ipv4() {
	printf '%s' "$1" | grep -qE '^[0-9]{1,3}(\.[0-9]{1,3}){3}$'
}

wan_ip() {
	# имя устройства не обязано быть wan: на GL-MT6000 белый адрес живёт на eth1,
	# бывает pppoe-wan. Берём устройство маршрута по умолчанию, остальное — запасные варианты.
	dev=$(ip -4 route show default 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n1)
	for d in "$dev" wan eth1 pppoe-wan; do
		[ -n "$d" ] || continue
		a=$(ip -4 addr show dev "$d" 2>/dev/null | awk '/inet /{print $2; exit}' | cut -d/ -f1)
		is_ipv4 "$a" && { printf '%s\n' "$a"; return 0; }
	done
	return 1
}

lock() {
	i=0
	while ! mkdir "$LOCK" 2>/dev/null; do
		i=$((i + 1))
		if [ "$i" -gt 50 ]; then
			rmdir "$LOCK" 2>/dev/null
			mkdir "$LOCK" 2>/dev/null || return 1
			break
		fi
		sleep 0.2
	done
	return 0
}

unlock() {
	rmdir "$LOCK" 2>/dev/null
}

used_ips() {
	uci show network 2>/dev/null |
		sed -n "s/^network\.\([^.=]*\)=wireguard_${IFACE}$/\1/p" |
		while read -r sec; do
			uci -q get network."$sec".allowed_ips
		done
}

cmd_info() {
	port=$(iface_port)
	sip=$(server_ip)
	printf '{"ok":true,"iface":"%s","endpoint":"%s","port":"%s","subnet":"%s.0/24","dns":"%s","mtu":"%s","up":%s}\n' \
		"$IFACE" "$(wan_ip)" "$port" "$BASE" "$sip" "$(iface_mtu)" \
		"$(wg_up && echo true || echo false)"
}

cmd_list() {
	wg_up || fail "интерфейс $IFACE не поднят — проверьте, что установлен kmod-wireguard и поднят wg0"
	dump=$(wg show "$IFACE" dump 2>/dev/null | tail -n +2)
	bk=$(server_ip)

	printf '{"ok":true,"iface":"%s","endpoint":"%s","port":"%s","server_ip":"%s","peers":[' \
		"$IFACE" "$(wan_ip)" "$(iface_port)" "$bk"

	first=1
	for sec in $(uci show network 2>/dev/null | sed -n "s/^network\.\([^.=]*\)=wireguard_${IFACE}$/\1/p"); do
		pub=$(uci -q get network."$sec".public_key)
		[ -n "$pub" ] || continue
		name=$(uci -q get network."$sec".description)
		ip=$(uci -q get network."$sec".allowed_ips | awk '{print $1}' | cut -d/ -f1)
		line=$(printf '%s\n' "$dump" | awk -F'\t' -v k="$pub" '$1==k {print $3"\t"$5"\t"$6"\t"$7; exit}')
		ep=$(printf '%s' "$line" | cut -f1)
		hs=$(printf '%s' "$line" | cut -f2)
		rx=$(printf '%s' "$line" | cut -f3)
		tx=$(printf '%s' "$line" | cut -f4)
		[ -n "$hs" ] || hs=0
		[ -n "$rx" ] || rx=0
		[ -n "$tx" ] || tx=0
		[ "$ep" = "(none)" ] && ep=""
		[ -n "$first" ] || printf ','
		first=""
		printf '{"name":"%s","ip":"%s","public_key":"%s","endpoint":"%s","handshake":%s,"rx":%s,"tx":%s}' \
			"$(printf '%s' "$name" | json_escape)" "$ip" "$pub" "$ep" "$hs" "$rx" "$tx"
	done

	printf ']}\n'
}

unique_name() {
	want=$1
	[ -n "$want" ] || want="phone"
	cand=$want
	n=1
	while :; do
		taken=0
		for sec in $(uci show network 2>/dev/null | sed -n "s/^network\.\([^.=]*\)=wireguard_${IFACE}$/\1/p"); do
			[ "$(uci -q get network."$sec".description)" = "$cand" ] && taken=1 && break
		done
		[ "$taken" = 0 ] && break
		n=$((n + 1))
		cand="$want-$n"
	done
	echo "$cand"
}

cmd_create() {
	[ -n "${1:-}" ] && raw_name=$(printf '%s' "$1" | tr -d '\r\n\t' | cut -c1-40) || raw_name=""
	wg_up || fail "интерфейс $IFACE не поднят — сначала поднимите WireGuard на роутере"
	command -v wg >/dev/null 2>&1 || fail "не установлен wireguard-tools"

	ep=$(wan_ip)
	is_ipv4 "$ep" || fail "не удалось определить внешний IP роутера (WAN) — пир не создан, чтобы не выдать нерабочий конфиг"

	srv_pub=$(wg show "$IFACE" public-key 2>/dev/null)
	[ -n "$srv_pub" ] || fail "не удалось прочитать публичный ключ $IFACE"

	lock || fail "не удалось получить блокировку, попробуйте ещё раз"

	used=$(used_ips | cut -d/ -f1 | awk -F. '{print $4}' | sort -n | tr '\n' ' ')
	ip=""
	n=2
	while [ "$n" -le 254 ]; do
		echo " $used " | grep -q " $n " || { ip="$BASE.$n"; break; }
		n=$((n + 1))
	done
	[ -n "$ip" ] || { unlock; fail "в подсети $BASE.0/24 не осталось свободных адресов"; }

	name=$(unique_name "$raw_name")

	tmpd=$(mktemp -d "$TMPROOT/wg.XXXXXX" 2>/dev/null) || { unlock; fail "нет места во временном каталоге"; }
	chmod 700 "$tmpd"
	umask 077
	wg genkey >"$tmpd/priv" 2>/dev/null || { rm -rf "$tmpd"; unlock; fail "wg genkey не сработал"; }
	wg pubkey <"$tmpd/priv" >"$tmpd/pub" 2>/dev/null
	wg genpsk >"$tmpd/psk" 2>/dev/null
	priv=$(cat "$tmpd/priv")
	pub=$(cat "$tmpd/pub")
	psk=$(cat "$tmpd/psk")
	[ -n "$priv" ] && [ -n "$pub" ] && [ -n "$psk" ] || { rm -rf "$tmpd"; unlock; fail "не удалось сгенерировать ключи"; }

	uci add network "wireguard_$IFACE" >/dev/null 2>&1 || { rm -rf "$tmpd"; unlock; fail "не удалось создать секцию в /etc/config/network"; }
	sec=$(uci show network | sed -n "s/^network\.\([^.=]*\)=wireguard_${IFACE}$/\1/p" | tail -n1)
	uci set network."$sec".description="$name"
	uci set network."$sec".public_key="$pub"
	uci set network."$sec".preshared_key="$psk"
	uci add_list network."$sec".allowed_ips="$ip/32" >/dev/null 2>&1
	uci set network."$sec".route_allowed_ips='1'
	if ! uci commit network; then
		uci -q delete network."$sec"
		uci commit network
		rm -rf "$tmpd"
		unlock
		fail "не удалось сохранить конфиг сети"
	fi

	# применяем в живой интерфейс: без перезапуска сети, доступ не рвётся
	if ! wg set "$IFACE" peer "$pub" preshared-key "$tmpd/psk" allowed-ips "$ip/32" 2>/dev/null; then
		uci -q delete network."$sec"
		uci commit network
		rm -rf "$tmpd"
		unlock
		fail "не удалось применить пира к $IFACE"
	fi

	port=$(iface_port)
	mtu=$(iface_mtu)
	sip=$(server_ip)

	conf="[Interface]
PrivateKey = $priv
Address = $ip/32
DNS = $sip
MTU = $mtu

[Peer]
PublicKey = $srv_pub
PresharedKey = $psk
AllowedIPs = 0.0.0.0/0
Endpoint = $ep:$port
PersistentKeepalive = 25"

	rm -rf "$tmpd"
	unlock

	printf '{"ok":true,"name":"%s","ip":"%s","public_key":"%s","endpoint":"%s:%s","conf":"%s"}\n' \
		"$(printf '%s' "$name" | json_escape)" "$ip" "$pub" "$ep" "$port" \
		"$(printf '%s' "$conf" | json_escape)"
}

cmd_delete() {
	pub=${1:-}
	[ -n "$pub" ] || fail "не указан публичный ключ пира"
	sec=""
	for s in $(uci show network 2>/dev/null | sed -n "s/^network\.\([^.=]*\)=wireguard_${IFACE}$/\1/p"); do
		if [ "$(uci -q get network."$s".public_key)" = "$pub" ]; then
			sec=$s
			break
		fi
	done
	[ -n "$sec" ] || fail "пир с таким ключом не найден"
	wg_up && wg set "$IFACE" peer "$pub" remove 2>/dev/null
	uci -q delete network."$sec"
	uci commit network || fail "не удалось сохранить конфиг сети"
	printf '{"ok":true}\n'
}

case "${1:-}" in
info) cmd_info ;;
list) cmd_list ;;
create) shift; cmd_create "${1:-}" ;;
delete) shift; cmd_delete "${1:-}" ;;
*)
	printf '{"ok":false,"error":"использование: wg.sh info|list|create [имя]|delete <public_key>"}\n'
	;;
esac
