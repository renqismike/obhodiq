#!/bin/sh

urldecode_text() {
  value="$1"
  value="$(printf '%s' "$value" | sed 's/+/ /g; s/%/\\x/g')"
  printf '%b' "$value"
}

decode_meta_value() {
  value="$1"
  case "$value" in
    base64:*)
      decoded_value="$(printf '%s' "${value#base64:}" | base64 -d 2>/dev/null || true)"
      [ -n "${decoded_value:-}" ] && value="$decoded_value"
      ;;
  esac
  printf '%s\n' "$value"
}

get_url_param() {
  url="$1"
  key="$2"
  query="${url#*\?}"
  [ "$query" != "$url" ] || {
    printf '\n'
    return 0
  }

  printf '%s' "$query" | tr '&' '\n' | sed -n "s/^${key}=//p" | head -n 1
}

get_server_transport() {
  url="$1"
  case "${url%%://*}" in
    hy2|hysteria|hysteria2)
      printf '%s\n' "hysteria"
      return 0
      ;;
  esac
  transport="$(get_url_param "$url" type)"
  [ -n "${transport:-}" ] || transport="tcp"
  printf '%s\n' "$transport"
}

get_server_security() {
  url="$1"
  case "${url%%://*}" in
    hy2|hysteria|hysteria2)
      printf '%s\n' "tls"
      return 0
      ;;
  esac
  security="$(get_url_param "$url" security)"
  [ -n "${security:-}" ] || security="plain"
  printf '%s\n' "$security"
}

extract_body_meta_line() {
  key_regex="$1"
  [ -f "$RAW_FILE" ] || return 0
  sed -n "s/^#${key_regex}:[[:space:]]*//p" "$RAW_FILE" | head -n 1 | tr -d '\r'
}

extract_header_meta_line() {
  key_regex="$1"
  [ -f "$HEADER_FILE" ] || return 0
  sed -n "s/^${key_regex}:[[:space:]]*//p" "$HEADER_FILE" | tail -n 1 | tr -d '\r'
}

build_type_label() {
  scheme="$1"
  transport="$2"
  security="$3"
  from_json="${4:-false}"

  case "$scheme" in
    vless) scheme_label="VLESS" ;;
    vmess) scheme_label="VMESS" ;;
    trojan) scheme_label="TROJAN" ;;
    ss) scheme_label="SHADOWSOCKS" ;;
    hy2|hysteria|hysteria2) scheme_label="HYSTERIA" ;;
    *) scheme_label="$(printf '%s' "$scheme" | awk '{print toupper($0)}')" ;;
  esac

  case "$transport" in
    tcp) transport_label="TCP" ;;
    grpc) transport_label="GRPC" ;;
    ws) transport_label="WS" ;;
    xhttp) transport_label="XHTTP" ;;
    httpupgrade) transport_label="HTTPUPGRADE" ;;
    hysteria) transport_label="HYSTERIA" ;;
    *) transport_label="$(printf '%s' "$transport" | awk '{print toupper($0)}')" ;;
  esac

  case "$security" in
    reality) security_label="REALITY" ;;
    tls) security_label="TLS" ;;
    none|plain) security_label="PLAIN" ;;
    *) security_label="$(printf '%s' "$security" | awk '{print toupper($0)}')" ;;
  esac

  if [ "$from_json" = "true" ]; then
    printf '%s / %s / %s / JSON\n' \
      "$scheme_label" \
      "$transport_label" \
      "$security_label"
  else
    printf '%s / %s / %s\n' \
      "$scheme_label" \
      "$transport_label" \
      "$security_label"
  fi
}

is_helper_subscription_entry() {
  url="$1"
  name="$2"
  scheme="${url%%://*}"
  lowered_name="$(printf '%s' "$name" | tr 'A-Z' 'a-z')"

  case "$scheme" in
    happ)
      return 0
      ;;
  esac

  case "$lowered_name" in
    *"превышен лимит устройств"*|*"разрешено только"*|*"поддержка:"*|*"доступ к telegram"*|*"доступ к telegr"*|*"device limit"*|*"support:"*|*"конфиг не найден"*|*"продлить"*|*"extend subscription"*|*"renew subscription"*)
      return 0
      ;;
  esac

  case "$name" in
    *"Конфиг не найден"*|*"Продлить"*|*"Доступ к TELEGRAM"*)
      return 0
      ;;
  esac

  return 1
}

is_auto_profile_name() {
  name="$1"
  case "$name" in
    *"Автоматический выбор"*|*"автоматический выбор"*|*"Automatic selection"*|*"automatic selection"*|*"Automatic choice"*|*"automatic choice"*|*"Самый быстрый"*|*"самый быстрый"*|*"Fastest"*|*"fastest"*|*"URLTest"*|*"urltest"*|*"Авто |"*|*"Авто|"*|*"авто |"*|*"авто|"*|*"Auto |"*|*"Auto|"*|*"auto |"*|*"auto|"*)
      return 0
      ;;
  esac

  return 1
}

collect_subscription_notices() {
  tmp_notices="$(mktemp)"
  announce_value="$(extract_header_meta_line '[Aa]nnounce')"
  [ -n "${announce_value:-}" ] || announce_value="$(extract_body_meta_line '[Aa]nnounce')"
  announce_value="$(decode_meta_value "$announce_value" | tr -d '\r')"
  if [ -n "${announce_value:-}" ]; then
    printf '%s\n' "$announce_value" >> "$tmp_notices"
  fi

  [ -f "$RAW_FILE" ] || {
    jq -Rn '[]'
    rm -f "$tmp_notices"
    return 0
  }

  while IFS= read -r line || [ -n "${line:-}" ]; do
    line="$(printf '%s' "$line" | sed 's/\r$//;s/^[[:space:]]*//;s/[[:space:]]*$//')"
    [ -n "$line" ] || continue
    case "$line" in
      \#*|//* ) continue ;;
    esac
    case "$line" in
      *://*)
        url="${line%%#*}"
        notice_name=""
        if [ "$url" != "$line" ]; then
          notice_name="${line#*#}"
          notice_name="$(printf '%s' "$notice_name" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
          notice_name="$(urldecode_text "$notice_name")"
        fi
        if is_helper_subscription_entry "$url" "$notice_name" && [ -n "${notice_name:-}" ]; then
          printf '%s\n' "$notice_name" >> "$tmp_notices"
        fi
        ;;
    esac
  done < "$RAW_FILE"

  awk '
    {
      gsub(/\r/, "", $0)
      sub(/^[[:space:]]+/, "", $0)
      sub(/[[:space:]]+$/, "", $0)
      if (length($0) > 0 && !seen[$0]++) print $0
    }
  ' "$tmp_notices" | jq -Rn '[inputs | select(length > 0)]'
  rm -f "$tmp_notices"
}

extract_placeholder_notice() {
  file_path="$1"
  [ -f "$file_path" ] || return 0
  placeholder_line="$(
    sed -n '/^vless:\/\/00000000-0000-0000-0000-000000000000@0\.0\.0\.0:1/p' "$file_path" | head -n 1 | tr -d '\r'
  )"
  [ -n "${placeholder_line:-}" ] || return 0
  fragment="${placeholder_line##*#}"
  [ -n "${fragment:-}" ] || return 0
  urldecode_text "$fragment" | tr -d '\r'
}

extract_hwid_limit_notice() {
  [ -f "$HEADER_FILE" ] || return 0

  hwid_limit="$(sed -n 's/^[Xx]-[Hh][Ww][Ii][Dd]-[Ll][Ii][Mm][Ii][Tt]:[[:space:]]*//p' "$HEADER_FILE" | tail -n 1 | tr -d '\r')"
  hwid_max="$(sed -n 's/^[Xx]-[Hh][Ww][Ii][Dd]-[Mm][Aa][Xx]-[Dd][Ee][Vv][Ii][Cc][Ee][Ss]-[Rr][Ee][Aa][Cc][Hh][Ee][Dd]:[[:space:]]*//p' "$HEADER_FILE" | tail -n 1 | tr -d '\r')"

  case "$hwid_limit:$hwid_max" in
    true:true|true:True|True:true|True:True)
      printf '%s\n' 'Превышен лимит устройств для этой подписки'
      return 0
      ;;
  esac

  return 0
}

extract_links_from_json_config() {
  json_file="$1"
  blocked_file="$2"
  tmp_items="$(mktemp)"
  field_sep="$(printf '\037')"
  # В обычном объекте jq уже потерял повторные ключи. В потоке скаляр и пустой
  # контейнер дают свой путь, а закрытие непустого — путь последнего дочернего элемента.
  jq -nr --stream --slurpfile document "$json_file" '
    def tls_paths:
      inputs
      | if length == 1 then .[0][:-1] else .[0] end
      | if (.[0] | type) == "number" then . else [0] + . end
      | select(length >= 2 and length <= 6)
      | map(if type == "string" then ascii_downcase else . end)
      | select(.[1] == "outbounds" and (length == 2 or
          (.[3] == "streamsettings" and (length <= 5 or .[4] == "tlssettings"))));
    def supported_outbound:
      (
        .protocol == "vless"
        or .protocol == "vmess"
        or .protocol == "trojan"
        or .protocol == "shadowsocks"
        or .protocol == "socks"
        or .protocol == "hysteria"
        or .protocol == "hysteria2"
      );
    def helper_tag:
      ((.tag // "") as $tag
      | ($tag | startswith("fallback-"))
        or ($tag | startswith("WL-"))
        or ($tag | startswith("LOOP-"))
        or ($tag == "bridge")
        or ($tag | startswith("bridge-"))
        or ($tag == "direct")
        or ($tag == "block")
        or ($tag == "block-http")
        or ($tag == "api"));

    ([tls_paths] | group_by(.) | map(select(length > 1) | .[0][:3]) | unique) as $duplicates
    | $document[]
    | if type == "array" then . else [.] end
    | to_entries[]
    | select((.value.remarks // "") != "")
    | . as $cfg
    | .value.outbounds // [] | to_entries[]
    | [$cfg.key,"outbounds",.key] as $path
    | .value
    | select(supported_outbound and (helper_tag | not))
    | . + {name:$cfg.value.remarks, duplicate_tls:any($duplicates[]; . == $path or . == $path[:2])}
    | "\($cfg.key) \(@json)"
  ' "$json_file" > "$tmp_items" 2>/dev/null || {
    rm -f "$tmp_items"
    return 1
  }

  while IFS=" " read -r profile item; do
    [ -n "${item:-}" ] || continue
    protocol="$(printf '%s' "$item" | jq -r '.protocol // empty' 2>/dev/null)" || return 1

    case "$protocol" in
      vless)
        fields="$(
          printf '%s' "$item" | jq -cr '
          def lowercase_keys: with_entries(.key |= ascii_downcase);
          def valid_fp:
            . as $fp | type == "string" and
            (["","chrome","firefox","edge","safari","360","qq","ios","android","random","randomized"]
             | index($fp) != null);
          def required($key):
            has($key) and .[$key] != "" and .[$key] != null;
          # Podkop декодирует весь URI до разбора параметров и делит ALPN по запятой.
          def valid_alpn:
            type == "string" and length > 0 and length <= 255 and . != "fromMitm"
            and (split("/") | all(. == @uri));
          def tls_options:
            if type != "object" then {reason:"Некорректные настройки TLS"}
            else
              . as $original | lowercase_keys
              | [if required("pinnedpeercertsha256") then "закрепление сертификата" else empty end,
                 if required("verifypeercertbyname") then "проверка имени сертификата" else empty end] as $checks
              | (.fingerprint | if type == "string" then ascii_downcase else . end) as $fp
              | (.alpn | if . == null or . == "" then [] elif type == "string" then split(",") else . end) as $alpn
              | if length != ($original | length) then {reason:"Неоднозначные настройки TLS"}
                elif ($checks | length) > 0 then {reason:("Podkop не поддерживает TLS: " + ($checks | join(", ")))}
                elif $fp != null and ($fp | valid_fp | not)
                  then {reason:"Неподдерживаемый отпечаток клиента TLS"}
                elif ($alpn | type) != "array" or ($alpn | all(valid_alpn) | not)
                  then {reason:"Неподдерживаемый ALPN для TLS"}
                else {serverName:.servername,fingerprint:$fp,alpn:($alpn | join(",") | @uri)} end
            end;

          # Xray сопоставляет ключи без учёта регистра. При коллизии нельзя выбирать последний блок.
          [to_entries[] | select((.key | ascii_downcase) == "streamsettings") | .value] as $streams
          | ($streams[0] // {}) as $raw
          | ($raw | lowercase_keys) as $stream
          | ($stream.security // "none" | ascii_downcase) as $security
          | (if .duplicate_tls or ($streams | length) > 1 or ($raw | length) != ($stream | length) then {reason:"Неоднозначные настройки TLS"}
             elif $security == "reality" then ($stream.realitysettings | {serverName,fingerprint,publicKey,shortId})
             elif $security == "tls" or $stream.tlssettings != null then
               ($stream.tlssettings | if . == null then {} else . end | tls_options
                | if $security == "tls" then . else {reason} end)
             else {} end) as $opts
          | [
            $opts.reason // "",
            .name // "",
            .settings.vnext[0].address // "",
            (.settings.vnext[0].port // "" | tostring),
            .settings.vnext[0].users[0].id // "",
            .settings.vnext[0].users[0].encryption // "none",
            .settings.vnext[0].users[0].flow // "",
            $security,
            $stream.network // "tcp",
            $opts.serverName // "",
            $opts.fingerprint // "",
            $opts.alpn // "",
            $opts.publicKey // "",
            $opts.shortId // "",
            $stream.tcpsettings.header.type // "",
            ($stream.wssettings.path // $stream.httpupgradesettings.path // ""),
            ($stream.wssettings.headers.Host // $stream.httpupgradesettings.host // ""),
            $stream.grpcsettings.serviceName // ""
          ] | map(tostring | split("\n") | join("") | split("\u001f") | join("")) | join("\u001f")' 2>/dev/null
        )" || return 1
        [ -n "${fields:-}" ] || continue
        IFS="$field_sep" read -r tls_reason name address port user_id encryption flow security network sni fp alpn pbk sid header_type path host service_name <<EOF
$fields
EOF
        unset IFS
        [ -n "${name:-}" ] || continue
        if is_auto_profile_name "$name"; then
          continue
        fi
        [ -n "${address:-}" ] || continue
        [ "$address" = "0.0.0.0" ] && continue
        # Для неподдерживаемого TLS не создаём даже временную ссылку без ограничений.
        if [ -n "$tls_reason" ]; then
          label="$(build_type_label vless "$network" tls true)"
          jq -nc --arg name "$name" --arg transport "$network" --arg label "$label" --arg reason "$tls_reason" '
            {name:$name,scheme:"vless",transport:$transport,security:"tls",type_label:$label,
             unsupported:true,unsupported_reason:$reason,excluded:true,
             url:"",link:"",group:"default",helper:false,maybe_unsupported:false,maybe_unsupported_reason:""}
          ' >> "$blocked_file" || return 1
          continue
        fi
        link="vless://${user_id}@${address}:${port}?encryption=${encryption}&security=${security}&type=${network}"
        [ -n "${flow:-}" ] && link="${link}&flow=${flow}"
        [ -n "${sni:-}" ] && link="${link}&sni=${sni}"
        [ "$security" = "reality" ] && [ -n "${fp:-}" ] && link="${link}&fp=${fp}"
        [ -n "${pbk:-}" ] && link="${link}&pbk=${pbk}"
        [ -n "${sid:-}" ] && link="${link}&sid=${sid}"
        [ -n "${header_type:-}" ] && [ "$header_type" != "none" ] && link="${link}&headerType=${header_type}"
        [ -n "${path:-}" ] && link="${link}&path=${path}"
        [ -n "${host:-}" ] && link="${link}&host=${host}"
        [ -n "${service_name:-}" ] && link="${link}&serviceName=${service_name}"
        if [ "$security" = "tls" ]; then
          [ -n "$fp" ] && link="${link}&fp=${fp}"
          [ -n "$alpn" ] && link="${link}&alpn=${alpn}"
        fi
        printf '%s %s#%s\n' "$profile" "$link" "$name"
        ;;
      vmess)
        fields="$(
          printf '%s' "$item" | jq -r '[
            .name // "",
            .settings.vnext[0].address // "",
            (.settings.vnext[0].port // "" | tostring),
            .settings.vnext[0].users[0].id // "",
            (.settings.vnext[0].users[0].alterId // 0 | tostring),
            .settings.vnext[0].users[0].security // "auto",
            .streamSettings.network // "tcp",
            .streamSettings.security // "",
            (.streamSettings.wsSettings.headers.Host // .streamSettings.httpupgradeSettings.host // ""),
            (.streamSettings.wsSettings.path // .streamSettings.httpupgradeSettings.path // ""),
            .streamSettings.grpcSettings.serviceName // "",
            .streamSettings.tlsSettings.serverName // ""
          ] | map(tostring) | join("\u001f")' 2>/dev/null
        )" || return 1
        [ -n "${fields:-}" ] || continue
        IFS="$field_sep" read -r name address port user_id alter_id security network tls host path service_name sni <<EOF
$fields
EOF
        unset IFS
        [ -n "${name:-}" ] || continue
        if is_auto_profile_name "$name"; then
          continue
        fi
        [ -n "${address:-}" ] || continue
        [ -n "${user_id:-}" ] || continue
        vmess_json="$(jq -nc \
          --arg v "2" \
          --arg ps "$name" \
          --arg add "$address" \
          --arg port "$port" \
          --arg id "$user_id" \
          --arg aid "$alter_id" \
          --arg scy "$security" \
          --arg net "$network" \
          --arg type "none" \
          --arg host "$host" \
          --arg path "$path" \
          --arg tls "$tls" \
          --arg sni "$sni" \
          --arg alpn "" \
          --arg fp "" \
          --arg serviceName "$service_name" \
          '{
            v:$v, ps:$ps, add:$add, port:$port, id:$id, aid:$aid, scy:$scy,
            net:$net, type:$type, host:$host, path:$path, tls:$tls, sni:$sni,
            alpn:$alpn, fp:$fp, serviceName:$serviceName
          }')" || return 1
        vmess_b64="$(printf '%s' "$vmess_json" | base64 | tr -d '\r\n')"
        [ -n "${vmess_b64:-}" ] || continue
        printf '%s vmess://%s#%s\n' "$profile" "$vmess_b64" "$name"
        ;;
      trojan)
        fields="$(
          printf '%s' "$item" | jq -r '[
            .name // "",
            .settings.servers[0].address // "",
            (.settings.servers[0].port // "" | tostring),
            .settings.servers[0].password // "",
            .streamSettings.network // "tcp",
            .streamSettings.security // "tls",
            .streamSettings.tlsSettings.serverName // "",
            (.streamSettings.wsSettings.headers.Host // .streamSettings.httpupgradeSettings.host // ""),
            (.streamSettings.wsSettings.path // .streamSettings.httpupgradeSettings.path // ""),
            .streamSettings.grpcSettings.serviceName // ""
          ] | map(tostring) | join("\u001f")' 2>/dev/null
        )" || return 1
        [ -n "${fields:-}" ] || continue
        IFS="$field_sep" read -r name address port password network security sni host path service_name <<EOF
$fields
EOF
        unset IFS
        [ -n "${name:-}" ] || continue
        if is_auto_profile_name "$name"; then
          continue
        fi
        [ -n "${address:-}" ] || continue
        [ -n "${password:-}" ] || continue
        link="trojan://${password}@${address}:${port}?security=${security}&type=${network}"
        [ -n "${sni:-}" ] && link="${link}&sni=${sni}"
        [ -n "${host:-}" ] && link="${link}&host=${host}"
        [ -n "${path:-}" ] && link="${link}&path=${path}"
        [ -n "${service_name:-}" ] && link="${link}&serviceName=${service_name}"
        printf '%s %s#%s\n' "$profile" "$link" "$name"
        ;;
      shadowsocks)
        fields="$(
          printf '%s' "$item" | jq -r '[
            .name // "",
            .settings.servers[0].address // "",
            (.settings.servers[0].port // "" | tostring),
            .settings.servers[0].method // "",
            .settings.servers[0].password // "",
            .settings.servers[0].plugin // "",
            .settings.servers[0].pluginOpts // ""
          ] | map(tostring) | join("\u001f")' 2>/dev/null
        )" || return 1
        [ -n "${fields:-}" ] || continue
        IFS="$field_sep" read -r name address port method password plugin plugin_opts <<EOF
$fields
EOF
        unset IFS
        [ -n "${name:-}" ] || continue
        if is_auto_profile_name "$name"; then
          continue
        fi
        [ -n "${address:-}" ] || continue
        [ -n "${method:-}" ] || continue
        ss_cred="$(printf '%s:%s' "$method" "$password" | base64 | tr -d '\r\n')"
        link="ss://${ss_cred}@${address}:${port}"
        if [ -n "${plugin:-}" ]; then
          link="${link}?plugin=${plugin}"
          [ -n "${plugin_opts:-}" ] && link="${link};${plugin_opts}"
        fi
        printf '%s %s#%s\n' "$profile" "$link" "$name"
        ;;
      socks)
        fields="$(
          printf '%s' "$item" | jq -r '[
            .name // "",
            .settings.servers[0].address // "",
            (.settings.servers[0].port // "" | tostring),
            (.settings.version // "5" | tostring),
            .settings.servers[0].users[0].user // "",
            .settings.servers[0].users[0].pass // ""
          ] | map(tostring) | join("\u001f")' 2>/dev/null
        )" || return 1
        [ -n "${fields:-}" ] || continue
        IFS="$field_sep" read -r name address port version username password <<EOF
$fields
EOF
        unset IFS
        [ -n "${name:-}" ] || continue
        if is_auto_profile_name "$name"; then
          continue
        fi
        [ -n "${address:-}" ] || continue
        scheme_name="socks5"
        [ "$version" = "4" ] && scheme_name="socks4"
        if [ -n "${username:-}" ]; then
          link="${scheme_name}://${username}:${password}@${address}:${port}"
        else
          link="${scheme_name}://${address}:${port}"
        fi
        printf '%s %s#%s\n' "$profile" "$link" "$name"
        ;;
      hysteria|hysteria2)
        fields="$(
          printf '%s' "$item" | jq -r '[
            .name // "",
            .settings.address // "",
            (.settings.port // "" | tostring),
            (.streamSettings.hysteriaSettings.auth // .settings.auth // ""),
            (.streamSettings.tlsSettings.serverName // .settings.address // ""),
            .streamSettings.finalmask.udp[0].type // "",
            .streamSettings.finalmask.udp[0].settings.password // ""
          ] | map(tostring) | join("\u001f")' 2>/dev/null
        )" || return 1
        [ -n "${fields:-}" ] || continue
        IFS="$field_sep" read -r name address port auth sni obfs obfs_password <<EOF
$fields
EOF
        unset IFS
        [ -n "${name:-}" ] || continue
        if is_auto_profile_name "$name"; then
          continue
        fi
        [ -n "${address:-}" ] || continue
        link="hy2://${auth}@${address}:${port}?sni=${sni}&insecure=0"
        [ -n "${obfs:-}" ] && link="${link}&obfs=${obfs}"
        [ -n "${obfs_password:-}" ] && link="${link}&obfs-password=${obfs_password}"
        printf '%s %s#%s\n' "$profile" "$link" "$name"
        ;;
    esac
  done < "$tmp_items"

  rm -f "$tmp_items"
}

get_subscription_url() {
  printf '%s\n' "$(config_get main subscription_url '')"
}

set_subscription_error() {
  require_jq || return 1
  init_storage_files
  message="${1:-Unknown subscription error}"
  updated_at="$(date +%s 2>/dev/null || printf '0')"
  jq -n \
    --arg message "$message" \
    --argjson updated_at "$updated_at" \
    '{message:$message, updated_at:$updated_at}' > "$ERROR_FILE"
}

clear_subscription_error() {
  require_jq || return 1
  init_storage_files
  printf '%s\n' '{}' > "$ERROR_FILE"
}

reset_subscription_cache() {
  init_storage_files
  printf '%s\n' '{"updated_at":null,"source_url":"","count":0,"servers":[]}' > "$PARSED_FILE"
  printf '%s\n' '{}' > "$META_FILE"
  printf '%s\n' '{}' > "$EXPORT_FILE"
  printf '%s\n' '{}' > "$PODKOP_FILE"
  printf '%s\n' '{}' > "$LATENCY_FILE"
  printf '%s\n' '{}' > "$PODKOP_APPLY_RESULT_FILE"
}

get_update_schedule() {
  printf '%s\n' "$(config_get main update_schedule 'never')"
}

normalize_update_schedule() {
  schedule="${1:-never}"
  case "$schedule" in
    never|30m|1h|3h|6h|12h|24h)
      printf '%s\n' "$schedule"
      ;;
    *)
      printf '%s\n' "never"
      ;;
  esac
}

update_schedule_to_cron() {
  schedule="$(normalize_update_schedule "${1:-never}")"
  case "$schedule" in
    30m) printf '%s\n' '*/30 * * * *' ;;
    1h) printf '%s\n' '0 * * * *' ;;
    3h) printf '%s\n' '0 */3 * * *' ;;
    6h) printf '%s\n' '0 */6 * * *' ;;
    12h) printf '%s\n' '0 */12 * * *' ;;
    24h) printf '%s\n' '0 3 * * *' ;;
    never) printf '\n' ;;
  esac
}

sync_update_schedule() {
  schedule="$(get_update_schedule)"
  manager_enabled="$(get_manager_enabled)"
  if [ "$manager_enabled" != "1" ]; then
    schedule="never"
  fi
  cron_expr="$(update_schedule_to_cron "$schedule")"
  crontab_file="/etc/crontabs/root"
  tmp_file="$(mktemp)"
  marker_begin="# BEGIN PODKOP-SUB-MANAGER"
  marker_end="# END PODKOP-SUB-MANAGER"

  [ -f "$crontab_file" ] || : > "$crontab_file"

  awk -v begin="$marker_begin" -v end="$marker_end" '
    $0 == begin { skip = 1; next }
    $0 == end { skip = 0; next }
    skip != 1 { print }
  ' "$crontab_file" > "$tmp_file"

  if [ -n "${cron_expr:-}" ]; then
    {
      printf '%s\n' "$marker_begin"
      printf '%s /usr/bin/obhodiq refresh-apply >/tmp/obhodiq-auto-update.log 2>&1\n' "$cron_expr"
      printf '%s\n' "$marker_end"
    } >> "$tmp_file"
  fi

  mv "$tmp_file" "$crontab_file"
  /etc/init.d/cron restart >/dev/null 2>&1 || /etc/init.d/cron reload >/dev/null 2>&1 || true
}

set_subscription_url() {
  url="$1"
  url="$(printf '%s' "$url" | tr -d '\r\n')"
  [ -n "${url:-}" ] || {
    log_msg "subscription url is empty"
    return 1
  }

  config_set main subscription_url "$url"
  log_msg "subscription url saved"
}

set_update_schedule() {
  schedule="$(normalize_update_schedule "${1:-never}")"
  config_set main update_schedule "$schedule"
  sync_update_schedule
  log_msg "update schedule saved: $schedule"
}

fetch_subscription_with_profile() {
  profile="${1:-fallback}"
  url="$2"
  body_file="$3"
  headers_file="$4"
  error_file="$5"
  device_id="$6"

  case "$profile" in
    happ)
      curl -fsSL \
        --connect-timeout 20 \
        --max-time 120 \
        --retry 2 \
        --retry-delay 1 \
        --compressed \
        -A 'Happ/1.0' \
        -H 'Accept: */*' \
        -H 'User-Agent: Happ/1.0' \
        -H "X-Hwid: ${device_id}" \
        -H "X-Device-Id: ${device_id}" \
        -H "Device-Id: ${device_id}" \
        -H "Hwid: ${device_id}" \
        -D "$headers_file" \
        "$url" \
        -o "$body_file" \
        2>"$error_file"
      ;;
    v2raytun)
      curl -fsSL \
        --connect-timeout 20 \
        --max-time 120 \
        --retry 1 \
        --retry-delay 1 \
        --compressed \
        -A 'v2rayTun/1.0' \
        -H 'Accept: */*' \
        -H 'User-Agent: v2rayTun/1.0' \
        -H 'X-Requested-With: v2rayTun' \
        -H "X-Hwid: ${device_id}" \
        -H "X-Device-Id: ${device_id}" \
        -H "Device-Id: ${device_id}" \
        -H "Hwid: ${device_id}" \
        -D "$headers_file" \
        "$url" \
        -o "$body_file" \
        2>"$error_file"
      ;;
    fallback|*)
      curl -fsSLk \
        --http1.1 \
        --connect-timeout 20 \
        --max-time 120 \
        --retry 1 \
        --retry-delay 1 \
        --compressed \
        -A 'Mozilla/5.0' \
        -H 'Accept: */*' \
        -H 'User-Agent: Mozilla/5.0' \
        -H "X-Hwid: ${device_id}" \
        -H "X-Device-Id: ${device_id}" \
        -H "Device-Id: ${device_id}" \
        -H "Hwid: ${device_id}" \
        -D "$headers_file" \
        "$url" \
        -o "$body_file" \
        2>"$error_file"
      ;;
  esac
}

fetch_subscription() {
  init_storage_files
  clear_subscription_error
  url="$(config_get main subscription_url '')"
  [ -n "${url:-}" ] || {
    log_msg "subscription url is empty"
    set_subscription_error "Ошибка подписки: не задана ссылка"
    return 1
  }

  tmp_body="$(mktemp)"
  tmp_headers="$(mktemp)"
  tmp_error="$(mktemp)"
  device_id="$(get_client_device_id)"

  curl_exit=1
  used_profile=''
  for fetch_profile in happ v2raytun fallback; do
    : > "$tmp_body"
    : > "$tmp_headers"
    : > "$tmp_error"
    if fetch_subscription_with_profile "$fetch_profile" "$url" "$tmp_body" "$tmp_headers" "$tmp_error" "$device_id"; then
      curl_exit=0
      used_profile="$fetch_profile"
      break
    else
      curl_exit=$?
    fi
  done

  if [ "${curl_exit:-0}" -ne 0 ] 2>/dev/null; then
    rm -f "$tmp_body" "$tmp_headers" "$tmp_error"
    # stderr curl может содержать приватный URL подписки.
    log_msg "failed to fetch subscription: curl_exit=$curl_exit"
    set_subscription_error "Ошибка подписки: не удалось загрузить ссылку (curl ${curl_exit})"
    return 1
  fi

  mv "$tmp_body" "$RAW_FILE"
  mv "$tmp_headers" "$HEADER_FILE"
  rm -f "$tmp_error"
  clear_subscription_error
  if [ -n "${used_profile:-}" ]; then
    log_msg "subscription fetched with profile: $used_profile"
  else
    log_msg "subscription fetched"
  fi
}

parse_subscription_meta() {
  require_jq || return 1
  init_storage_files
  updated_at="$(date +%s 2>/dev/null || printf '0')"

  [ -f "$HEADER_FILE" ] || {
    printf '%s\n' '{}' > "$META_FILE"
    return 0
  }

  userinfo_line="$(
    sed -n 's/^[Ss]ubscription-[Uu]serinfo:[[:space:]]*//p' "$HEADER_FILE" | tail -n 1 | tr -d '\r'
  )"
  profile_title="$(
    {
      sed -n 's/^[Pp]rofile-[Tt]itle:[[:space:]]*//p' "$HEADER_FILE"
      sed -n 's/^[Pp]rofile-[Ww]eb-[Pp]age-[Nn]ame:[[:space:]]*//p' "$HEADER_FILE"
    } | tail -n 1 | tr -d '\r'
  )"
  profile_url="$(
    sed -n 's/^[Pp]rofile-[Ww]eb-[Pp]age-[Uu]rl:[[:space:]]*//p' "$HEADER_FILE" | tail -n 1 | tr -d '\r'
  )"
  support_url="$(
    sed -n 's/^[Ss]upport-[Uu]rl:[[:space:]]*//p' "$HEADER_FILE" | tail -n 1 | tr -d '\r'
  )"
  update_interval="$(
    sed -n 's/^[Pp]rofile-[Uu]pdate-[Ii]nterval:[[:space:]]*//p' "$HEADER_FILE" | tail -n 1 | tr -d '\r'
  )"

  [ -n "${userinfo_line:-}" ] || userinfo_line="$(extract_body_meta_line '[Ss]ubscription-[Uu]serinfo')"
  [ -n "${profile_title:-}" ] || profile_title="$(extract_body_meta_line '[Pp]rofile-[Tt]itle')"
  [ -n "${profile_title:-}" ] || profile_title="$(extract_body_meta_line '[Pp]rofile-[Ww]eb-[Pp]age-[Nn]ame')"
  [ -n "${profile_url:-}" ] || profile_url="$(extract_body_meta_line '[Pp]rofile-[Ww]eb-[Pp]age-[Uu][Rr][Ll]')"
  [ -n "${support_url:-}" ] || support_url="$(extract_body_meta_line '[Ss]upport-[Uu][Rr][Ll]')"
  [ -n "${update_interval:-}" ] || update_interval="$(extract_body_meta_line '[Pp]rofile-[Uu]pdate-[Ii]nterval')"

  profile_title="$(decode_meta_value "$profile_title" | tr -d '\r')"
  announce="$(extract_header_meta_line '[Aa]nnounce')"
  [ -n "${announce:-}" ] || announce="$(extract_body_meta_line '[Aa]nnounce')"
  announce="$(decode_meta_value "$announce" | tr -d '\r')"
  notices_json="$(collect_subscription_notices)"
  if ! printf '%s' "${notices_json:-}" | jq -e . >/dev/null 2>&1; then
    notices_json='[]'
  fi

  upload="$(printf '%s' "$userinfo_line" | sed -n 's/.*upload=\([0-9][0-9]*\).*/\1/p')"
  download="$(printf '%s' "$userinfo_line" | sed -n 's/.*download=\([0-9][0-9]*\).*/\1/p')"
  total="$(printf '%s' "$userinfo_line" | sed -n 's/.*total=\([0-9][0-9]*\).*/\1/p')"
  expire="$(printf '%s' "$userinfo_line" | sed -n 's/.*expire=\([0-9][0-9]*\).*/\1/p')"

  [ -n "${upload:-}" ] || upload=0
  [ -n "${download:-}" ] || download=0
  [ -n "${total:-}" ] || total=0
  [ -n "${expire:-}" ] || expire=0

  jq -n \
    --argjson updated_at "$updated_at" \
    --arg raw_userinfo "$userinfo_line" \
    --arg profile_title "$profile_title" \
    --arg profile_url "$profile_url" \
    --arg support_url "$support_url" \
    --arg announce "$announce" \
    --argjson notices "$notices_json" \
    --arg update_interval "$update_interval" \
    --argjson upload "$upload" \
    --argjson download "$download" \
    --argjson total "$total" \
    --argjson expire "$expire" \
    '{
      updated_at: $updated_at,
      raw_userinfo: $raw_userinfo,
      profile_title: $profile_title,
      profile_url: $profile_url,
      support_url: $support_url,
      announce: $announce,
      notices: $notices,
      update_interval: $update_interval,
      upload: $upload,
      download: $download,
      total: $total,
      expire: $expire,
      used: ($upload + $download),
      remaining: (if $total > ($upload + $download) then ($total - ($upload + $download)) else 0 end)
    }' > "$META_FILE"
}

is_supported_proxy_scheme() {
  case "$1" in
    vless|vmess|trojan|ss|hy2|hysteria|hysteria2|socks|socks4|socks5) return 0 ;;
    *) return 1 ;;
  esac
}

# Пока меняются позиционные id и настройки, экспорт не должен видеть смешанное состояние.
publish_subscription() (
  local active_id new_id mode staged
  active_id="$(config_get main active_server_id '')" || exit 1
  staged="$(mktemp -d "$DATA_DIR/.import.XXXXXX")" || exit 1
  trap 'rm -rf "$staged"' EXIT
  if [ -n "$active_id" ]; then
    new_id="$(jq -r --arg id "$active_id" '.servers[] | select(.previous_id == $id) | .id' "$tmp_dedup")" || exit 1
    [ "$source_url_changed" = 0 ] || new_id=''
    mode="$(config_get main selection_mode auto)" || exit 1
    jq -ce --arg id "$new_id" 'first(.servers[] | select(.id == $id)) // {}' "$parsed_tmp" > "$staged/state" || exit 1
    cp "$STATE_FILE" "$staged/old-state" || exit 1
  fi
  if [ -n "$excluded_tmp" ]; then
    cp "$EXCLUDED_FILE" "$staged/old-excluded" || exit 1
  fi
  cp "$PARSED_FILE" "$staged/old-servers" || exit 1

  # При ошибке записи нельзя оставлять старый id для уже перенумерованного списка.
  publish_files() {
    mv "$parsed_tmp" "$PARSED_FILE" || return 1
    if [ -n "$excluded_tmp" ]; then
      mv "$excluded_tmp" "$EXCLUDED_FILE" || return 1
    fi
    [ -n "$active_id" ] || return 0
    mv "$staged/state" "$STATE_FILE" || return 1
    [ "$active_id" != "$new_id" ] || return 0
    if [ -z "$new_id" ] && [ "$mode" != auto ]; then
      config_set main selection_mode auto || return 1
    fi
    if ! config_set main active_server_id "$new_id"; then
      if [ -z "$new_id" ] && [ "$mode" != auto ]; then
        config_set main selection_mode "$mode" || return 1
      fi
      return 1
    fi
  }
  if ! publish_files; then
    mv "$staged/old-servers" "$PARSED_FILE"
    [ -z "$excluded_tmp" ] || mv "$staged/old-excluded" "$EXCLUDED_FILE"
    [ -z "$active_id" ] || mv "$staged/old-state" "$STATE_FILE"
    exit 1
  fi
)

parse_subscription() (
  local blocked_file="" excluded_tmp="" tmp_list="" tmp_dedup="" parsed_tmp="" tmp_items="" prev_file="" decoded_file="" json_file="" json_links_file=""
  trap 'rm -f "$blocked_file" "$excluded_tmp" "$tmp_list" "$tmp_dedup" "$parsed_tmp" "$tmp_items" "$prev_file" "$decoded_file" "$json_file" "$json_links_file"' EXIT
  # refresh-apply вызывает парсер в цепочке &&, поэтому set -e не останавливает его при сбое.
  parse_failed() {
    set_subscription_error "Ошибка подписки: не удалось разобрать список серверов"
    exit 1
  }
  require_jq || return 1
  init_storage_files
  source_url="$(config_get main subscription_url '')"
  [ -f "$RAW_FILE" ] || {
    log_msg "raw subscription not found"
    set_subscription_error "Ошибка подписки: данные подписки не загружены"
    return 1
  }

  blocked_file="$(mktemp)" || parse_failed
  prev_file="$(mktemp)" || parse_failed
  cp "$PARSED_FILE" "$prev_file" || parse_failed
  previous_source_url="$(jq -r '.source_url // ""' "$prev_file" 2>/dev/null || printf '')"
  if [ "$previous_source_url" != "$source_url" ]; then
    source_url_changed="1"
  else
    source_url_changed="0"
  fi
  parse_input_file="$RAW_FILE"
  decoded_file=''
  json_file=''
  json_links_file=''
  source_links_from_json='false'
  count=0

  compact="$(tr -d '\r\n' < "$RAW_FILE")"
  if [ "${#compact}" -gt 32 ] && printf '%s' "$compact" | grep -Eq '^[A-Za-z0-9+/=]+$' && ! grep -q '://' "$RAW_FILE"; then
    decoded="$(printf '%s' "$compact" | base64 -d 2>/dev/null || true)"
    if [ -n "$decoded" ]; then
      decoded_file="$(mktemp)" || parse_failed
      printf '%s' "$decoded" > "$decoded_file"
      parse_input_file="$decoded_file"
    fi
  fi

  json_file="$(mktemp)" || parse_failed
  cp "$parse_input_file" "$json_file" || parse_failed
  if jq -e 'type == "array" or type == "object"' "$json_file" >/dev/null 2>&1; then
    json_links_file="$(mktemp)" || parse_failed
    if jq -e 'type == "object" and (.links | type == "array")' "$json_file" >/dev/null; then
      jq -r '.links[] | strings | select(contains("\n") | not)' "$json_file" > "$json_links_file" || parse_failed
    else
      extract_links_from_json_config "$json_file" "$blocked_file" > "$json_links_file" || parse_failed
      source_links_from_json='true'
    fi
    parse_input_file="$json_links_file"
  fi

  tmp_list="$(mktemp)" || parse_failed
  while IFS= read -r line || [ -n "${line:-}" ]; do
    line="$(printf '%s' "$line" | sed 's/\r$//;s/^[[:space:]]*//;s/[[:space:]]*$//')"
    [ -n "$line" ] || continue
    profile=null
    if [ "$source_links_from_json" = true ]; then
      profile="${line%% *}"
      line="${line#* }"
    fi
    case "$line" in
      \#*|//* ) continue ;;
    esac
    case "$line" in
      *://*)
        proxy_link="$line"
        url="${line%%#*}"
        name=""
        if [ "$url" != "$line" ]; then
          name="${line#*#}"
          name="$(printf '%s' "$name" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
          name="$(urldecode_text "$name")"
        fi
        if is_auto_profile_name "$name"; then
          continue
        fi
        if is_helper_subscription_entry "$url" "$name"; then
          continue
        fi
        scheme="${url%%://*}"
        transport="$(get_server_transport "$url")"
        security="$(get_server_security "$url")"
        type_label="$(build_type_label "$scheme" "$transport" "$security" "$source_links_from_json")"
        unsupported_flag="false"
        unsupported_reason=""
        maybe_unsupported_flag="false"
        maybe_unsupported_reason=""
        if [ "$transport" = "xhttp" ]; then
          unsupported_flag="true"
          unsupported_reason="Podkop не поддерживает XHTTP"
        elif [ "$transport" = "ws" ]; then
          maybe_unsupported_flag="true"
          maybe_unsupported_reason="WS может не поддерживаться"
        elif [ "$scheme" = "happ" ]; then
          unsupported_flag="true"
          unsupported_reason="Podkop не поддерживает HAPP"
        elif ! is_supported_proxy_scheme "$scheme"; then
          unsupported_flag="true"
          unsupported_reason="Podkop не поддерживает этот тип ссылки"
        fi
        [ -n "$name" ] || name="${scheme}"
        count=$((count + 1))
        [ -n "$name" ] || name="${scheme}-${count}"
        jq -n \
          --argjson profile "$profile" \
          --arg name "$name" \
          --arg scheme "$scheme" \
          --arg transport "$transport" \
          --arg security "$security" \
          --arg type_label "$type_label" \
          --arg link "$proxy_link" \
          --arg url "$url" \
          --arg maybe_unsupported_reason "$maybe_unsupported_reason" \
          --arg unsupported_reason "$unsupported_reason" \
          --argjson maybe_unsupported "$maybe_unsupported_flag" \
          --argjson unsupported "$unsupported_flag" \
          '{
            profile:$profile,
            name:$name,
            scheme:$scheme,
            transport:$transport,
            security:$security,
            type_label:$type_label,
            link:$link,
            url:$url,
            helper:false,
            maybe_unsupported:$maybe_unsupported,
            maybe_unsupported_reason:$maybe_unsupported_reason,
            unsupported:$unsupported,
            unsupported_reason:$unsupported_reason
          }' >> "$tmp_list" || parse_failed
        ;;
    esac
  done < "$parse_input_file"

  if [ "${count:-0}" -le 0 ] && [ ! -s "$blocked_file" ]; then
    if [ "$source_url_changed" = "1" ]; then
      jq -n \
        --arg source_url "$source_url" \
        '{updated_at:null,source_url:$source_url,count:0,servers:[]}' > "$PARSED_FILE"
      printf '%s\n' '{}' > "$EXPORT_FILE"
      printf '%s\n' '{}' > "$PODKOP_FILE"
      printf '%s\n' '{}' > "$LATENCY_FILE"
      printf '%s\n' '{}' > "$PODKOP_APPLY_RESULT_FILE"
    fi
    parse_subscription_meta
    notice_message="$(extract_hwid_limit_notice || true)"
    if [ -z "${notice_message:-}" ]; then
      notice_message="$(extract_placeholder_notice "$parse_input_file" || true)"
    fi
    if [ -z "${notice_message:-}" ]; then
      notice_message="$(jq -r '(.notices[0] // .announce // "")' "$META_FILE" 2>/dev/null || true)"
    fi
    if [ -n "${notice_message:-}" ]; then
      set_subscription_error "Ошибка подписки: $notice_message"
    else
      set_subscription_error "Ошибка подписки: не найдено поддерживаемых серверов"
    fi
    log_msg "no supported servers found in subscription"
    return 1
  fi

  tmp_dedup="$(mktemp)" || parse_failed
  jq -es --argjson count "$count" --slurpfile blocked "$blocked_file" \
    --argjson xray "$source_links_from_json" --rawfile previous "$prev_file" --rawfile excluded "$EXCLUDED_FILE" '
    if length != $count then error("Неполный список серверов") else . end |
    def transport_rank:
      if .transport == "tcp" then 50
      elif .transport == "grpc" then 40
      elif .transport == "hysteria" then 35
      elif .transport == "ws" then 20
      elif .transport == "httpupgrade" then 10
      elif .transport == "xhttp" then 0
      else 5 end;
    def security_rank:
      if .security == "reality" then 6
      elif .security == "tls" then 4
      elif .security == "none" or .security == "plain" then 0
      else 1 end;
    def unsupported_rank:
      if .unsupported == true then -1000 else 0 end;
    def server_score:
      unsupported_rank + transport_rank + security_rank;

    def read_array:
      if type == "array" then . else [] end;

    # Изменение fp/alpn не меняет узел. При нескольких вариантах нужен точный URI.
    def tls_key:
      split("&") | map(select(startswith("fp=") or startswith("alpn=") | not)) | join("&");
    def tls_groups:
      map(select(type == "string" and startswith("vless://") and contains("&security=tls&")))
      | unique | group_by(tls_key)
      | INDEX(.[0] | tls_key);
    def tls_updates($old; $saved):
      if $xray then
        ($old | map(.url) | tls_groups) as $known
        | ($saved | map(if type == "string" then . else .url? end) | tls_groups) as $disabled
        | map(.url) | tls_groups | to_entries
        | map(select(.value | length == 1)
            | ($known[.key] // $disabled[.key] // []) as $from
            | select(($from | length) == 1 and $from[0] != .value[0])
            | {key:$from[0],value:.value[0]})
        | from_entries
      else {} end;

    # У старых исключений есть только URL. Имя можно восстановить до замены servers.json.
    def migrate_exclusion($old; $current):
      (if type == "string" then . else .url? end) as $url
      | ($old | map(select(.url == $url))) as $known
      | ($current | map(select(.url == $url))) as $matches
      | if type == "string" then
          if ($known | length) > 0 then
            $known[] | select(.excluded == true) | {url,name}
          elif ($matches | length) == 1 then $matches[0] | {url,name}
          elif $matches == [] then $url
          else empty end
        else . end
      | if ($known | length) == 1 and ($matches | length) == 1 and .name == $known[0].name
        then .name = $matches[0].name
        else . end;

    # Повреждение одного файла не должно мешать восстановлению из другого.
    (try ($previous | fromjson | .servers | read_array | map(objects)) catch []) as $servers
    | (try ($excluded | fromjson | read_array) catch []) as $stored
    # Только outbounds одного JSON-профиля конкурируют по рейтингу.
    | group_by(.profile // [.url, .name])
    | map(min_by([-(server_score), .url]))
    | unique_by([.url, .name])
    | . as $current
    | tls_updates($servers; $stored) as $updates
    | ($servers | map(select(.url | type == "string" and length > 0) | .url = ($updates[.url] // .url))) as $previous_servers
    | ($stored | map(
        if type == "string" then ($updates[.] // .)
        elif type == "object" and (.url | type == "string") then .url = ($updates[.url] // .url)
        else empty end
        | migrate_exclusion($previous_servers; $current))) as $saved
    | group_by(.url)
    | map(
        .[0].url as $url
        | ($previous_servers | map(select(.url == $url))) as $old
        | (length == 1) as $single
        | .[]
        | .name as $name
        | (if $single and ($old | length) == 1 then $old[0]
           else first($old[] | select(.name == $name)) // null end) as $prev
        | del(.profile)
        | .previous_id = (if .unsupported or $prev.unsupported or $prev.excluded
            or ($xray and .scheme == "vless" and .security == "tls" and $prev.name != .name)
            then null else $prev.id end)
        | .group = ($prev.group // "default")
        | .excluded = (.unsupported or
            (if $prev then $prev.excluded == true
             else .maybe_unsupported or
               any($saved[]; . == {url:$url,name:$name})
             end))
      )
    # У заблокированных профилей нет URI. Они не участвуют в сопоставлении и дедупликации.
    | . + $blocked
    | to_entries
    | map(
        .value + {
          id: ("srv-" + ((.key + 1) | tostring)),
          tag: ("main-" + ((.key + 1) | tostring) + "-out")
        }
      )
    | {servers:., migrated:(if $saved != $stored then $saved else null end)}
  ' "$tmp_list" > "$tmp_dedup" || parse_failed
  parsed_tmp="$(mktemp "$PARSED_FILE.XXXXXX")" || parse_failed
  if jq -e '.migrated != null' "$tmp_dedup" >/dev/null; then
    excluded_tmp="$(mktemp "$EXCLUDED_FILE.XXXXXX")" || parse_failed
    jq -e '.migrated' "$tmp_dedup" > "$excluded_tmp" || parse_failed
  fi
  updated_at="$(date +%s 2>/dev/null || printf '0')"
  jq -e --argjson updated_at "$updated_at" --arg source_url "$source_url" '
    .servers | select(length > 0) | {updated_at:$updated_at,source_url:$source_url,count:length,servers:map(del(.previous_id))}
  ' "$tmp_dedup" > "$parsed_tmp" || parse_failed
  with_podkop_apply_lock publish_subscription || parse_failed
  parse_subscription_meta
  if [ "$source_links_from_json" = true ]; then
    write_podkop_apply_script >/dev/null || parse_failed
  fi
  clear_subscription_error
  log_msg "subscription parsed"
)

publish_export() {
  local file="$1" json="$2" tmp
  tmp="$(mktemp "$file.XXXXXX")" || return 1
  if ! printf '%s\n' "$json" > "$tmp" || ! mv "$tmp" "$file"; then
    rm -f "$tmp"
    return 1
  fi
  # Другой процесс может заменить файл сразу после публикации.
  printf '%s\n' "$json"
}

export_active_server() {
  require_jq || return 1
  init_storage_files

  active_id="$(config_get main active_server_id '')" || return "$?"
  if [ -z "${active_id:-}" ]; then
    active_id="$(jq -r '
      first(
        .servers[]?
        | select((.excluded // false) != true and (.unsupported // false) != true)
        | .id
      ) // .servers[0].id // empty
    ' "$PARSED_FILE")" || return 1
  fi

  selected_json="$(jq -c --arg id "$active_id" '
    first(
      .servers[]?
      | select(.id == $id and (.excluded // false) != true and (.unsupported // false) != true)
    ) // first(
      .servers[]?
      | select((.excluded // false) != true and (.unsupported // false) != true)
    ) // empty
  ' "$PARSED_FILE")" || return 1

  if [ -n "${selected_json:-}" ]; then
    active_id="$(printf '%s' "$selected_json" | jq -r '.id // empty')" || return 1
  else
    active_id=''
    selected_json='null'
  fi

  local active_export
  active_export="$(jq -n \
    --arg active_id "$active_id" \
    --arg generated_at "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || printf '')" \
    --argjson server "$selected_json" \
    --slurpfile meta "$META_FILE" \
    '{
      active_server_id: $active_id,
      generated_at: $generated_at,
      server: $server,
      meta: ($meta[0] // {})
    }')" || return 1
  publish_export "$EXPORT_FILE" "$active_export"
}

sync_podkop_export() {
  require_jq || return 1
  init_storage_files

  active_json="$(export_active_server)" || return "$?"
  [ -n "${active_json:-}" ] || return 1

  enabled_json="$(
    jq -c '
      [
        .servers[]
        | select(.excluded != true and (.unsupported // false) != true and (.transport // "") != "xhttp")
        | {
            id,
            original_tag: .tag,
            name,
            type_label,
            link,
            url
          }
      ]
      | to_entries
      | map(
          .value + {
            tag: ("main-" + ((.key + 1) | tostring) + "-out"),
            runtime_tag: ("main-" + ((.key + 1) | tostring) + "-out")
          }
        )
    ' "$PARSED_FILE"
  )" || return 1
  [ -n "$enabled_json" ] || return 1
  active_server_id="$(printf '%s' "$active_json" | jq -r '.active_server_id // empty')" || return 1
  enabled_count="$(printf '%s' "$enabled_json" | jq -er 'length')" || return 1
  if [ "$enabled_count" -eq 0 ]; then
    active_server_id=''
  fi
  active_tag="$(
    printf '%s' "$enabled_json" | jq -r --arg id "$active_server_id" '
      first(.[]? | select(.id == $id) | .tag) // empty
    '
  )" || return 1
  selection_mode="$(config_get main selection_mode 'auto')" || return "$?"
  podkop_node=""
  if [ "${enabled_count:-0}" -gt 0 ] 2>/dev/null; then
    podkop_node="main-urltest-out"
    [ "$selection_mode" = "manual" ] && podkop_node="$active_tag"
  fi

  local podkop_export
  podkop_export="$(jq -n \
    --arg mode "urltest" \
    --arg selection_mode "$selection_mode" \
    --arg active_server_id "$active_server_id" \
    --arg active_tag "$active_tag" \
    --arg podkop_node "$podkop_node" \
    --argjson enabled_servers "$enabled_json" \
    --argjson source "$active_json" \
    '{
      mode: $mode,
      selection_mode: $selection_mode,
      active_server_id: $active_server_id,
      active_tag: $active_tag,
      podkop_node: $podkop_node,
      enabled_servers: $enabled_servers,
      source: $source
    }')" || return 1
  publish_export "$PODKOP_FILE" "$podkop_export"
}

with_podkop_apply_lock() (
  local apply_uci_timeout="${PODKOP_UCI_TIMEOUT:-5}" limit
  for limit in "$apply_uci_timeout" "${PODKOP_SERVICE_TIMEOUT:-60}" "${PODKOP_API_TIMEOUT:-5}"; do
    case "$limit" in *[!0-9]*) exit 1 ;; esac
    [ "$limit" -gt 0 ] || exit 1
  done
  local remaining="${PODKOP_LOCK_TIMEOUT:-30}"
  ensure_runtime_dir || exit 1
  exec 8>"$RUNTIME_DIR/apply.lock"
  until flock -n 8; do
    [ "$remaining" -gt 0 ] || exit 1
    remaining=$((remaining - 1))
    sleep 1
  done
  "$@"
)

podkop_uci() {
  timeout -k 1 "${apply_uci_timeout:-5}" "$UCI_BIN" -q "$@"
}

podkop_config_matches() {
  local section="$1" links="$2" current expected
  shift 2
  # Отсутствие proxy_string допустимо только при успешном чтении всей секции.
  current="$(podkop_uci "$@" show "$section")" || {
    case $? in 124|137) return 124 ;; *) return 2 ;; esac
  }
  # Порядок задаёт теги main-N-out. uci show экранирует каждый элемент как shell-строку.
  expected="$(printf '%s' "$links" | jq -Rrs 'split("\n") | @sh')" || return 2
  local line connection="" mode="" proxy="" list=""
  while IFS= read -r line; do
    case "$line" in
      "$section.connection_type="*) connection="${line#*=}" ;;
      "$section.proxy_config_type="*) mode="${line#*=}" ;;
      "$section.proxy_string="*) proxy="${line#*=}" ;;
      "$section.urltest_proxy_links="*) list="${line#*=}" ;;
    esac
  done <<EOF
$current
EOF
  [ "$connection" = "'proxy'" ] && [ "$mode" = "'urltest'" ] &&
    { [ -z "$proxy" ] || [ "$proxy" = "''" ]; } &&
    [ "$list" = "$expected" ]
}

write_podkop_links() (
  local section="$1" links="$2" link stage package current replacement=""
  # Отдельное имя пакета исключает чужие изменения из /tmp/.uci.
  stage="$(mktemp -d "$RUNTIME_DIR/uci.XXXXXX")" || exit 1
  package="obhodiq_${stage##*.}"
  trap 'rm -f "$replacement"; rm -rf "$stage"' EXIT
  mkdir "$stage/delta" || exit 1
  cp -p /etc/config/podkop "$stage/original" || exit 1
  cp -p "$stage/original" "$stage/$package" || exit 1
  section="$package.${section#podkop.}"
  set -- -t "$stage/delta" -c "$stage"

  podkop_uci "$@" set "$section.connection_type=proxy" || exit "$?"
  podkop_uci "$@" set "$section.proxy_config_type=urltest" || exit "$?"
  podkop_uci "$@" set "$section.proxy_string=" || exit "$?"
  current="$(podkop_uci "$@" show "$section")" || exit "$?"
  if printf '%s\n' "$current" | grep -Fq "$section.urltest_proxy_links="; then
    podkop_uci "$@" delete "$section.urltest_proxy_links" || exit "$?"
  fi
  while IFS= read -r link; do
    [ -n "$link" ] || continue
    podkop_uci "$@" add_list "$section.urltest_proxy_links=$link" || exit "$?"
  done <<EOF
$links
EOF
  podkop_config_matches "$section" "$links" "$@" || exit "$?"
  podkop_uci "$@" commit "$package" || exit "$?"
  current="$(podkop_uci changes podkop)" || exit "$?"
  [ -z "$current" ] || exit 75

  # libuci блокирует сам файл. Пока ждали, другой commit мог заменить inode.
  replacement="$(mktemp /etc/config/.obhodiq.XXXXXX)" || exit 1
  cp -p "$stage/$package" "$replacement" || exit 1
  exec 7</etc/config/podkop
  timeout "$apply_uci_timeout" flock 7 || exit "$?"
  [ /proc/self/fd/7 -ef /etc/config/podkop ] && cmp -s "$stage/original" /etc/config/podkop || exit 76
  mv "$replacement" /etc/config/podkop
)

# Внешний commit очищает список изменений UCI и не берёт блокировку Obhodiq.
verify_podkop_config() {
  local section="$1" links="$2" changes status
  changes="$(podkop_uci changes podkop)" || { status=$?; reason=uci_failed; return "$status"; }
  [ -z "$changes" ] || { reason=uci_pending; return 1; }
  podkop_config_matches "$section" "$links" || {
    status=$?
    uci_applied=false
    reason=uci_failed
    [ "$status" != 1 ] || reason=uci_conflict
    return "$status"
  }
}

apply_podkop_links() {
  local section="podkop.$1" links="$2" pid previous attempt signature changes status
  local stamp="$RUNTIME_DIR/podkop-applied"
  previous="$(pidof sing-box || true)"
  signature="$(printf '%s\n' "$section" "$links" | sha256sum)" || return 1

  changes="$(podkop_uci changes podkop)" || return "$?"
  [ -z "$changes" ] || { reason=uci_pending; return 1; }
  if podkop_config_matches "$section" "$links"; then
    uci_applied=true
    # После неудачного reload UCI уже обновлён, а старый процесс может ещё работать.
    [ -n "$previous" ] && [ "$(cat "$stamp" 2>/dev/null || true)" = "$previous $signature" ] && return 0
  else
    status=$?
    [ "$status" = 1 ] || return "$status"
    write_podkop_links "$section" "$links" || {
      status=$?
      case "$status" in
        75) reason=uci_pending ;;
        76) reason=uci_conflict; rm -f "$stamp" ;;
      esac
      return "$status"
    }
    uci_applied=true
  fi

  rm -f "$stamp" || return 1
  has_podkop_service || return 1
  local service_timeout="${PODKOP_SERVICE_TIMEOUT:-60}"
  verify_podkop_config "$section" "$links" || return "$?"
  if ! timeout -k 2 "$service_timeout" /etc/init.d/podkop reload 8>&- >/dev/null 2>&1; then
    verify_podkop_config "$section" "$links" || return "$?"
    timeout -k 2 "$service_timeout" /etc/init.d/podkop restart 8>&- >/dev/null 2>&1 || return 1
  fi
  attempt=0
  while [ "$attempt" -lt 10 ]; do
    pid="$(pidof sing-box || true)"
    if [ -n "$pid" ] && [ "$pid" != "$previous" ]; then
      verify_podkop_config "$section" "$links" || return "$?"
      printf '%s\n' "$pid $signature" > "$stamp"
      return
    fi
    attempt=$((attempt + 1))
    sleep 1
  done
  return 1
}

write_podkop_apply_script() {
  with_podkop_apply_lock prepare_podkop_apply
}

prepare_podkop_apply() {
  require_jq || return 1
  init_storage_files

  podkop_json="$(sync_podkop_export)" || return "$?"
  [ -n "${podkop_json:-}" ] || return 1

  selection_mode="$(printf '%s' "$podkop_json" | jq -r '.selection_mode')" || return 1
  section_name="$(config_get main podkop_section_name 'main')" || return "$?"
  active_tag="$(printf '%s' "$podkop_json" | jq -r '.active_tag // empty')" || return 1
  podkop_node="$(printf '%s' "$podkop_json" | jq -r '.podkop_node // empty')" || return 1
  local link address expected_count link_count=0
  # Проверяем управляющие символы до подстановки в shell, где теряются завершающие переводы строк.
  expected_count="$(
    printf '%s' "$podkop_json" | jq -er '
      .enabled_servers
      | select(type == "array")
      | select(all(.[]; .url | type == "string" and length > 0 and (explode | all(. >= 32 and . != 127))))
      | length
    '
  )" || return 1
  enabled_links="$(
    printf '%s' "$podkop_json" | jq -r '.enabled_servers[]? | .url'
  )" || return 1

  if [ -n "$enabled_links" ]; then
    while IFS= read -r link; do
      is_supported_proxy_scheme "${link%%://*}" || return 1
      address="${link#*://}"
      case "${address%%#*}" in
        "$link"|""|[?]*|*[[:space:]]*) return 1 ;;
      esac
      link_count=$((link_count + 1))
    done <<EOF
$enabled_links
EOF
  fi
  [ "$link_count" = "$expected_count" ] || return 1
  enabled_count="$link_count"
  if [ "$selection_mode" = manual ] && [ "$enabled_count" -gt 0 ]; then
    [ -n "$active_tag" ] && [ "$active_tag" = "$podkop_node" ] || return 1
  fi

  cat > "$PODKOP_UCI_SNIPPET_FILE" <<EOF
config section '${section_name}'
        option connection_type 'proxy'
        option proxy_config_type 'urltest'
        option proxy_string ''
EOF

  printf '%s\n' "$enabled_links" | while IFS= read -r link; do
    [ -n "$link" ] || continue
    printf "        list urltest_proxy_links '%s'\n" "$link" >> "$PODKOP_UCI_SNIPPET_FILE"
  done

  cat > "$PODKOP_APPLY_FILE.tmp" <<'EOF'
#!/bin/sh
set -eu
exec /usr/bin/obhodiq apply-podkop
EOF
  chmod 700 "$PODKOP_APPLY_FILE.tmp" || return 1
  mv "$PODKOP_APPLY_FILE.tmp" "$PODKOP_APPLY_FILE" || return 1

  jq -n \
    --arg section_name "$section_name" \
    --arg active_tag "$active_tag" \
    --arg podkop_node "$podkop_node" \
    --arg enabled_count "$enabled_count" \
    --arg script_path "$PODKOP_APPLY_FILE" \
    --arg uci_snippet_path "$PODKOP_UCI_SNIPPET_FILE" \
    '{
      section_name: $section_name,
      active_tag: $active_tag,
      podkop_node: $podkop_node,
      enabled_count: ($enabled_count | tonumber),
      script_path: $script_path,
      uci_snippet_path: $uci_snippet_path
    }'
}

apply_podkop_config() {
  with_podkop_apply_lock apply_podkop_config_locked
}

podkop_apply_api() {
  local podkop_bin=podkop
  [ ! -x /usr/bin/podkop ] || podkop_bin=/usr/bin/podkop
  timeout -s KILL "${PODKOP_API_TIMEOUT:-5}" "$podkop_bin" clash_api "$@" 8>&-
}

select_podkop_proxy() {
  local target="$1" proxies current attempt=0 status
  while [ "$attempt" -lt 10 ]; do
    status=0
    proxies="$(podkop_apply_api get_proxies 2>/dev/null)" || status=$?
    case "$status" in 124|137) return 124 ;; esac
    if [ "$status" = 0 ] && current="$(printf '%s' "$proxies" | jq -er '.proxies["main-out"].now // empty' 2>/dev/null)"; then
      if [ "$current" = "$target" ]; then
        live_apply='{"success":true,"skipped":true}'
        return 0
      fi
      break
    fi
    attempt=$((attempt + 1))
    sleep 1
  done
  [ "$attempt" -lt 10 ] || return 1

  attempt=0
  while [ "$attempt" -lt 8 ]; do
    status=0
    verify_podkop_config "podkop.$section_name" "$enabled_links" || return "$?"
    live_apply="$(podkop_apply_api set_group_proxy main-out "$target" 2>/dev/null)" || status=$?
    case "$status" in 124|137) live_apply='{}'; return 124 ;; esac
    live_apply="$(printf '%s' "$live_apply" | jq -cs 'first(.[] | objects) // {}' 2>/dev/null || printf '{}')"
    if [ "$status" = 0 ] && printf '%s' "$live_apply" | jq -e '.success == true' >/dev/null 2>&1; then
      return 0
    fi
    attempt=$((attempt + 1))
    sleep 1
  done
  return 1
}

apply_podkop_config_locked() {
  require_jq || return 1
  init_storage_files

  local uci_applied=false reason="" live_apply='{}' desired_proxy=""
  local section_name="" active_tag="" podkop_node="" selection_mode="" enabled_count=0
  local manager_enabled status=0
  manager_enabled="$(get_manager_enabled)" || status=$?
  if [ "$status" != 0 ]; then
    reason=prepare_failed
  elif [ "$manager_enabled" != 1 ]; then
    reason=manager_disabled
  else
    prepare_podkop_apply >/dev/null || status=$?
    if [ "$status" != 0 ]; then
      reason=prepare_failed
    elif [ "$enabled_count" -eq 0 ]; then
      # Podkop останавливает sing-box до проверки обязательных ссылок URLTest.
      reason=no_enabled_servers
    elif ! has_uci; then
      reason=uci_unavailable
    else
      apply_podkop_links "$section_name" "$enabled_links" || status=$?
      if [ "$status" != 0 ]; then
        if [ "$uci_applied" = true ]; then
          reason="${reason:-reload_failed}"
        else
          reason="${reason:-uci_failed}"
        fi
      elif ! has_podkop_cmd; then
        reason=podkop_unavailable
      fi
    fi
  fi
  case "$status" in 124|137) reason=uci_timeout ;; esac

  if [ -z "$reason" ]; then
    desired_proxy="$podkop_node"
    status=0
    select_podkop_proxy "$desired_proxy" || status=$?
    if [ "$status" = 0 ]; then
      verify_podkop_config "podkop.$section_name" "$enabled_links" || status=$?
    fi
    if [ "$status" != 0 ]; then
      if [ -n "$reason" ]; then
        rm -f "$RUNTIME_DIR/podkop-applied"
        case "$status" in 124|137) reason=uci_timeout ;; esac
      elif [ "$status" = 124 ]; then
        reason=api_timeout
      else
        reason=selection_failed
      fi
    fi

    if [ -z "$reason" ] || [ "$reason" = selection_failed ]; then
      (
        exec 8>&-
        /usr/bin/obhodiq refresh-latency >/tmp/obhodiq-auto-latency.log 2>&1 \
          || obhodiq refresh-latency >/tmp/obhodiq-auto-latency.log 2>&1 \
          || true
      ) &
    fi
  fi

  jq -n \
    --arg reason "$reason" \
    --argjson uci_applied "$uci_applied" \
    --argjson updated_at "$(date +%s 2>/dev/null || printf '0')" \
    --arg section_name "$section_name" \
    --arg active_tag "$active_tag" \
    --arg podkop_node "$podkop_node" \
    --arg selection_mode "$selection_mode" \
    --arg desired_proxy "$desired_proxy" \
    --arg enabled_count "$enabled_count" \
    --argjson live_apply "$live_apply" \
    --arg script_path "$PODKOP_APPLY_FILE" \
    --arg uci_snippet_path "$PODKOP_UCI_SNIPPET_FILE" \
    '{
      applied: ($reason == ""),
      uci_applied: $uci_applied,
      updated_at: $updated_at,
      section_name: $section_name,
      active_tag: $active_tag,
      podkop_node: $podkop_node,
      selection_mode: $selection_mode,
      desired_proxy: $desired_proxy,
      live_apply: $live_apply,
      enabled_count: ($enabled_count | tonumber),
      script_path: $script_path,
      uci_snippet_path: $uci_snippet_path
    } + (if $reason == "" then {} else {reason: $reason} end)
      + (if $reason == "manager_disabled" then {skipped: true} else {} end)' \
    > "$PODKOP_APPLY_RESULT_FILE.tmp" || return 1
  mv "$PODKOP_APPLY_RESULT_FILE.tmp" "$PODKOP_APPLY_RESULT_FILE" || return 1
  [ "$reason" != manager_disabled ] || return 0
  cat "$PODKOP_APPLY_RESULT_FILE"
  [ -z "$reason" ] || [ "$reason" = uci_unavailable ]
}
