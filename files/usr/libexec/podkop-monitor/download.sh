# Функции загрузки подписки. В журнал попадают только числовые коды и время,
# без URL, заголовков, HWID и текста ошибок curl (он может содержать URL).
pm_download() {
    local attempt=1 delay=5 code rc reason retry stamp
    while :; do
        rm -f "$TMP.hdr" "$TMP.raw"
        rc=0
        code=$(curl -s -L -m 30 -A "$PM_SUB_UA" -H "x-hwid: $PM_SUB_HWID" -H "x-device-os: Linux" \
            -H "x-ver-os: $os_ver" -H "x-device-model: ${model:-OpenWrt router}" \
            -D "$TMP.hdr" -o "$TMP.raw" -w "%{http_code}" "$PM_SUB_URL") || rc=$?
        case "$code" in [0-9][0-9][0-9]) ;; *) code=000 ;; esac
        stamp=$(date +%s)
        printf '%s,%s,%s,%s\n' "$stamp" "$attempt" "$rc" "$code" >> "$PM_RUN/download.csv"
        tail -60 "$PM_RUN/download.csv" > "$TMP.recent" && mv "$TMP.recent" "$PM_RUN/download.csv"
        if [ "$rc" = 0 ] && [ "$code" = 200 ] && [ -s "$TMP.raw" ]; then
            [ "$attempt" = 1 ] || pm_log "подписка: загрузка удалась с попытки $attempt"
            return 0
        fi

        retry=1
        case "$rc" in
            0) case "$code" in
                200) reason="пустой ответ" ;;
                408|429|500|502|503|504) reason="HTTP $code" ;;
                *) reason="HTTP $code"; retry=0 ;;
               esac ;;
            6) reason="ошибка DNS" ;;
            7) reason="нет соединения" ;;
            28) reason="таймаут 30 с" ;;
            5|16|18|35|52|55|56|92) reason="сбой передачи" ;;
            *) reason="ошибка загрузки"; retry=0 ;;
        esac
        [ "$rc" = 0 ] || reason="$reason (curl $rc, HTTP $code)"
        if [ "$retry" = 0 ] || [ "$attempt" -ge 3 ]; then
            PM_DOWNLOAD_ERROR="$reason, попыток: $attempt"
            return 1
        fi
        pm_log "подписка: $reason, повтор через $delay с"
        sleep "$delay"
        delay=15
        attempt=$((attempt + 1))
    done
}
