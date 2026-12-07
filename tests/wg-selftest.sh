#!/bin/sh
# Самопроверка wg.sh на роутере. Запускается как: sh /tmp/wg-selftest.sh
# Ничего не оставляет после себя: тестовый пир удаляется в конце.
WG=/usr/libexec/podkop-monitor/wg.sh
FAILS=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; FAILS=$((FAILS + 1)); }

echo "== 1. скрипт на месте =="
[ -x "$WG" ] && ok "wg.sh установлен и исполняемый" || { no "wg.sh отсутствует или не исполняемый"; echo "ИТОГ: провал, дальше проверять нечего"; exit 1; }

echo "== 2. info =="
INFO=$("$WG" info 2>&1)
echo "$INFO"
echo "$INFO" | grep -q '"ok":true' && ok "info отвечает ok" || no "info не отвечает ok"
PORT=$(echo "$INFO" | sed -n 's/.*"port":"\([0-9]*\)".*/\1/p')
[ -n "$PORT" ] && ok "порт $PORT" || no "порт пустой"
EP=$(echo "$INFO" | sed -n 's/.*"endpoint":"\([^"]*\)".*/\1/p')
[ -n "$EP" ] && ok "endpoint определён: $EP" || no "endpoint пустой"

echo "== 3. list до создания =="
BEFORE=$("$WG" list 2>&1)
echo "$BEFORE" | grep -q '"ok":true' && ok "list отвечает ok" || no "list не отвечает ok"
CNT_BEFORE=$(echo "$BEFORE" | grep -o '"public_key"' | wc -l | tr -d ' ')
ok "пиров до теста: $CNT_BEFORE"

echo "== 4. create =="
OUT=$("$WG" create "selftest-$$" 2>&1)
echo "$OUT" | grep -q '"ok":true' && ok "create отвечает ok" || { no "create не сработал: $OUT"; }
PUB=$(echo "$OUT" | sed -n 's/.*"public_key":"\([^"]*\)".*/\1/p')
IP=$(echo "$OUT" | sed -n 's/.*"ip":"\([^"]*\)".*/\1/p')
NAME=$(echo "$OUT" | sed -n 's/.*"name":"\([^"]*\)".*/\1/p')
[ -n "$PUB" ] && ok "выдан публичный ключ" || no "публичный ключ не выдан"
[ -n "$IP" ] && ok "выдан адрес $IP" || no "адрес не выдан"
echo "$NAME" | grep -q '^selftest-' && ok "имя принято: $NAME" || no "имя не принято: $NAME"
echo "$OUT" | grep -q 'PrivateKey = ' && ok "conf содержит PrivateKey" || no "conf без PrivateKey"
echo "$OUT" | grep -q "Endpoint = $EP:$PORT" && ok "conf смотрит на $EP:$PORT" || no "в conf неверный endpoint"
echo "$OUT" | grep -q "DNS = " && ok "conf содержит DNS" || no "conf без DNS"
echo "$OUT" | grep -q 'AllowedIPs = 0.0.0.0/0' && ok "conf забирает весь трафик" || no "conf без AllowedIPs 0.0.0.0/0"

echo "== 5. пир в живом интерфейсе и в uci =="
wg show wg0 2>/dev/null | grep -q "$PUB" && ok "пир в running wg0" || no "пира нет в wg show"
uci show network 2>/dev/null | grep -q "$PUB" && ok "пир сохранён в uci (переживёт reboot)" || no "пира нет в uci"

echo "== 6. приватный ключ клиента нигде не сохранён =="
PRIV=$(echo "$OUT" | sed -n 's/.*"conf":"\[Interface\]\\nPrivateKey = \([^\\]*\)\\n.*/\1/p')
if [ -n "$PRIV" ]; then
	if grep -rqsF "$PRIV" /etc /tmp /root 2>/dev/null; then
		no "приватный ключ клиента найден на диске"
	else
		ok "приватного ключа клиента на диске нет"
	fi
else
	no "не удалось выделить приватный ключ из ответа"
fi

echo "== 7. уникальность адреса =="
OUT2=$("$WG" create "selftest2-$$" 2>&1)
IP2=$(echo "$OUT2" | sed -n 's/.*"ip":"\([^"]*\)".*/\1/p')
PUB2=$(echo "$OUT2" | sed -n 's/.*"public_key":"\([^"]*\)".*/\1/p')
[ -n "$IP2" ] && [ "$IP2" != "$IP" ] && ok "второй пир получил другой адрес: $IP2" || no "адреса совпали: $IP / $IP2"

echo "== 8. пустое имя =="
OUT3=$("$WG" create "" 2>&1)
NAME3=$(echo "$OUT3" | sed -n 's/.*"name":"\([^"]*\)".*/\1/p')
PUB3=$(echo "$OUT3" | sed -n 's/.*"public_key":"\([^"]*\)".*/\1/p')
echo "$NAME3" | grep -qE '^phone(-[0-9]+)?$' && ok "автоимя: $NAME3" || no "автоимя странное: $NAME3"

echo "== 9. delete =="
for p in "$PUB" "$PUB2" "$PUB3"; do
	[ -n "$p" ] || continue
	D=$("$WG" delete "$p" 2>&1)
	echo "$D" | grep -q '"ok":true' && ok "удалён $p" || no "не удалился $p: $D"
done
wg show wg0 2>/dev/null | grep -q "$PUB" && no "пир остался в wg show после удаления" || ok "в wg show пиров не осталось"
uci show network 2>/dev/null | grep -q "$PUB" && no "пир остался в uci" || ok "в uci пиров не осталось"

echo "== 10. delete несуществующего =="
"$WG" delete "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=" 2>&1 | grep -q '"ok":false' && ok "ошибка на несуществующем пире" || no "несуществующий пир удалился молча"

echo "== 11. мусорный вызов =="
"$WG" bogus 2>&1 | grep -q '"ok":false' && ok "неизвестная команда — ошибка" || no "неизвестная команда прошла молча"

echo
echo "ИТОГ: провалов $FAILS"
[ "$FAILS" = 0 ]
