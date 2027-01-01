#!/bin/sh
set -eu

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
LIB_DIR="$ROOT_DIR/packages/obhodiq/files/usr/lib/obhodiq"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
DATA_DIR="$work/data"
RUNTIME_DIR="$work/run"
. "$LIB_DIR/common.sh"
. "$LIB_DIR/storage.sh"
. "$LIB_DIR/subscription.sh"
. "$LIB_DIR/ping.sh"

# Парсер работает в дочерней оболочке, поэтому настройки должны переживать её завершение.
config_get() {
  case "$2" in
    active_server_id|selection_mode) cat "$work/$2" ;;
    *) echo "$3" ;;
  esac
}
config_set() {
  case "$2" in
    active_server_id|selection_mode) printf '%s\n' "$3" > "$work/$2" ;;
    *) return 1 ;;
  esac
}
config_set main active_server_id ''
config_set main selection_mode manual
if ! command -v flock >/dev/null; then
  flock() { :; }
fi
has_podkop_cmd() { return 1; }
has_podkop_service() { return 1; }
refresh_latency_cache() { :; }
UCI_BIN="$work/uci"
cat > "$UCI_BIN" <<'MOCK'
#!/bin/sh
echo "$2" >> "$(dirname "$0")/commands"
MOCK
chmod +x "$UCI_BIN"
init_storage_files

profiles() {
  jq -n "$1"' | map(. as $tls | {remarks:($tls.name // "Узел"),outbounds:[{
    protocol:"vless",settings:{vnext:[{address:"node.example",port:443,users:[{id:"synthetic-id"}]}]},
    streamSettings:{network:"tcp",security:"tls",tlsSettings:({serverName:"sni.example"} + $tls)}
  }]})' > "$RAW_FILE"
}

profiles '[{pinnedPeerCertSha256:("ab"*32),fingerprint:"chrome",alpn:["h2","http/1.1"]}]'
parse_subscription
sync_podkop_export >/dev/null
jq -e '.enabled_servers == [] and .source.server == null' "$PODKOP_FILE" >/dev/null

jq '.[0].outbounds[0] |= (.StreamSettings = .streamSettings | del(.streamSettings))' "$RAW_FILE" > "$work/case"
cp "$work/case" "$RAW_FILE"
parse_subscription
jq -e '.servers[0].unsupported and .servers[0].excluded' "$PARSED_FILE" >/dev/null

jq '.[0] as $base | [
  ($base | .outbounds[0].streamSettings = {security:"tls"}),
  ($base | .outbounds[0].StreamSettings.tlsSettings = false),
  ($base | .outbounds[0].StreamSettings.TLSSettings = {}),
  ($base | .outbounds[0].StreamSettings.tlsSettings.PinnedPeerCertSha256 = "")
]' "$work/case" > "$RAW_FILE"
parse_subscription
jq -e '.count == 4 and all(.servers[]; .unsupported and .excluded)' "$PARSED_FILE" >/dev/null

# Генерация объекта через jq скрыла бы повторяющиеся ключи до входа в парсер.
cat > "$RAW_FILE" <<'JSON'
{"remarks":"Повтор","outbounds":[
  {"protocol":"vless","settings":{"vnext":[{"address":"a.example","port":443,"users":[{"id":"test"}]}]},
   "streamSettings":{"security":"tls","tlsSettings":{"verifyPeerCertByName":"verify.example"},"tlsSettings":{"alpn":["h2"]}}},
  {"protocol":"vless","settings":{"vnext":[{"address":"b.example","port":443,"users":[{"id":"test"}]}]},
   "streamSettings":{"security":"tls","tlsSettings":{"verifyPeerCertByName":"verify.example","verifyPeerCertByName":null}}},
  {"protocol":"vless","settings":{"vnext":[{"address":"c.example","port":443,"users":[{"id":"test"}]}]},
   "streamSettings":{"security":"tls","tlsSettings":{"pinnedPeerCertSha256":"ab"}},"streamSettings":{"security":"tls"}}
]}
JSON
parse_subscription
sync_podkop_export >/dev/null
jq -e '.count == 3 and all(.servers[]; .unsupported and .excluded and .url == "")' "$PARSED_FILE" >/dev/null
jq -e '.enabled_servers == []' "$PODKOP_FILE" >/dev/null

# Коллизия в одном профиле не должна блокировать соседний с тем же индексом outbound.
printf '[' > "$work/array"
cat "$RAW_FILE" >> "$work/array"
printf ',' >> "$work/array"
profiles '[{fingerprint:"ios"}]'
jq '.[0]' "$RAW_FILE" >> "$work/array"
printf ']' >> "$work/array"
cp "$work/array" "$RAW_FILE"
parse_subscription
sync_podkop_export >/dev/null
jq -e '(.enabled_servers | length) == 1 and .enabled_servers[0].name == "Узел"' "$PODKOP_FILE" >/dev/null

# Повтор всего массива может скрыть TLS даже при разных наборах полей outbound.
for key in outbounds Outbounds; do
  cat > "$RAW_FILE" <<JSON
{"remarks":"Повтор массива",
 "$key":[{"protocol":"vless","streamSettings":{"security":"tls","tlsSettings":{"verifyPeerCertByName":"check.example"}}}],
 "outbounds":[{"protocol":"vless","settings":{"vnext":[{"address":"node.example","port":443,"users":[{"id":"test"}]}]}}]}
JSON
  parse_subscription
  sync_podkop_export >/dev/null
  jq -e '.count == 1 and .servers[0].unsupported and .servers[0].excluded' "$PARSED_FILE" >/dev/null
  jq -e '.enabled_servers == []' "$PODKOP_FILE" >/dev/null
done

# После обновления с версии без fp/alpn отключённый узел не должен включиться.
profiles '[{}]'
parse_subscription
set_server_group srv-1 old
set_server_excluded srv-1 true
profiles '[{fingerprint:"chrome",alpn:["h2"]}]'
parse_subscription
jq -e '.servers[0].excluded and .servers[0].group == "old"' "$PARSED_FILE" >/dev/null
for options in '{"fingerprint":"firefox","alpn":["h2"]}' '{"fingerprint":"firefox","alpn":["http/1.1"]}' '{"alpn":["http/1.1"]}' '{}'; do
  profiles "[$options]"
  parse_subscription
  sync_podkop_export >/dev/null
  jq -e '.servers[0].excluded and .servers[0].group == "old"' "$PARSED_FILE" >/dev/null
  jq -e '.enabled_servers == []' "$PODKOP_FILE" >/dev/null
done
set_server_excluded srv-1 false

# При неоднозначности наследуем настройки только по точному URI.
profiles '[{name:"А",fingerprint:"chrome"},{name:"Б",fingerprint:"ios"}]'
parse_subscription
jq -e 'all(.servers[]; .group == "default")' "$PARSED_FILE" >/dev/null
set_server_group srv-1 first
set_server_excluded srv-1 true
profiles '[{name:"А",fingerprint:"chrome"},{name:"Б",fingerprint:"firefox"}]'
parse_subscription
jq -e '.servers[0].excluded and .servers[0].group == "first" and
  (.servers[1].excluded | not) and .servers[1].group == "default"' "$PARSED_FILE" >/dev/null
profiles '[{fingerprint:"edge"}]'
parse_subscription
jq -e '.servers[0].group == "default" and (.servers[0].excluded | not)' "$PARSED_FILE" >/dev/null
set_server_excluded srv-1 false

# Неизвестный тип проверки нельзя трактовать как её отсутствие.
profiles '[
  {pinnedPeerCertSha256:("ab"*32),verifyPeerCertByName:"a.example,b.example"},
  {verifyPeerCertByName:"verify.example"},
  {PinnedPeerCertSHA256:"broken"},
  {pinnedPeerCertSha256:false},
  {pinnedPeerCertSha256:[]},
  {verifyPeerCertByName:{}},
  {verifyPeerCertByName:42},
  {fingerprint:"unknown"},
  {fingerprint:["chrome"]},
  {alpn:["h2",false]},
  {alpn:["h2&insecure=1"]},
  {alpn:"h2,,http/1.1"}
]'
parse_subscription
print_status > "$work/status"
jq -e '.unsupported_count == 12 and .enabled_count == 0
  and all(.servers[]; .unsupported and .excluded and .runtime_tag == null
    and .url == "" and .link == "" and (.unsupported_reason | length > 0))
  and (.servers[0].unsupported_reason | contains("закрепление") and contains("имени"))
  and (.servers[1].unsupported_reason | contains("имени"))' "$work/status" >/dev/null

profiles '[{}, {name:"Пустой",pinnedPeerCertSha256:"",verifyPeerCertByName:"",alpn:[],fingerprint:""},
  {name:"Строка",alpn:"http/1.1,h2",fingerprint:"Firefox"}]'
jq '.[1].outbounds[0].settings.vnext[0].address = "empty.example"' "$RAW_FILE" > "$work/plain"
cp "$work/plain" "$RAW_FILE"
parse_subscription
jq -e '.count == 3 and all(.servers[]; .unsupported == false)
  and any(.servers[]; .url | endswith("&fp=firefox&alpn=http%2F1.1%2Ch2"))' "$PARSED_FILE" >/dev/null

# Совпадают и адрес, и название, и все доступные Podkop параметры.
profiles '[{fingerprint:"chrome",alpn:["h2","http/1.1"]}]'
jq '.[0] as $plain | [$plain,
  ($plain | .outbounds[0].streamSettings.tlsSettings.verifyPeerCertByName = "verify.example"),
  ($plain | .remarks = "Reality" | .outbounds[0].streamSettings +=
    {security:"reality",realitySettings:{serverName:"real.example",fingerprint:"ios",publicKey:"key",shortId:"12"}})]' "$RAW_FILE" > "$work/mixed"
cp "$work/mixed" "$RAW_FILE"
parse_subscription
parse_subscription
jq -e '.count == 3 and .servers[2].unsupported' "$PARSED_FILE" >/dev/null
if set_active_server srv-3; then exit 1; fi
set_server_excluded srv-3 false
jq -e '.servers[2].excluded' "$PARSED_FILE" >/dev/null
set_enabled_servers_map '{"srv-3":true}'
set_disabled_server_ids ''
write_podkop_apply_script >/dev/null
jq -e '(.enabled_servers | length) == 2 and
  any(.enabled_servers[]; .url | endswith("&sni=sni.example&fp=chrome&alpn=h2%2Chttp%2F1.1")) and
  any(.enabled_servers[]; .url | endswith("&sni=real.example&fp=ios&pbk=key&sid=12"))' "$PODKOP_FILE" >/dev/null
[ "$(grep -c urltest_proxy_links "$PODKOP_UCI_SNIPPET_FILE")" = 2 ]

if [ -n "${PODKOP_LIB:-}" ]; then
  (
    . "$PODKOP_LIB/sing_box_config_facade.sh"
    for scheme in tls reality; do
      uri="$(jq -r --arg scheme "$scheme" '.enabled_servers[].url | select(contains("security="+$scheme))' "$PODKOP_FILE")"
      sing_box_cf_add_proxy_outbound '{"outbounds":[]}' main "$uri" 0 > "$work/$scheme"
    done
    jq -e '.outbounds[0].tls | .enabled and (.insecure != true) and .utls.fingerprint == "chrome"
      and .alpn == ["h2","http/1.1"] and .server_name == "sni.example"' "$work/tls" >/dev/null
    jq -e '.outbounds[0].tls | .reality.public_key == "key" and .reality.short_id == "12"
      and .utls.fingerprint == "ios" and .alpn == null' "$work/reality" >/dev/null
  )
fi

# У разных профилей с общим URI исключение и ручной выбор привязаны к имени.
profiles '[{name:"A",fingerprint:"chrome"},{name:"B",fingerprint:"chrome"}]'
parse_subscription
set_server_excluded srv-1 true
set_active_server srv-2
set_selection_mode manual
profiles '[{name:"B",fingerprint:"safari"},{name:"A",fingerprint:"safari"}]'
parse_subscription
jq -e '.count == 2 and [.servers[].excluded] == [true,false]' "$PARSED_FILE" >/dev/null
jq -e '.source.server.name == "B" and .podkop_node == "main-1-out"' "$PODKOP_FILE" >/dev/null
jq -e 'length == 1 and .[0].name == "A" and (.[0].url | endswith("&fp=safari"))' "$EXCLUDED_FILE" >/dev/null
set_server_excluded srv-1 false

# После пересортировки номер выбранного узла может занять другой сервер.
profiles '[{name:"А",fingerprint:"chrome"},{name:"Б",fingerprint:"ios"}]'
parse_subscription
set_active_server srv-1
set_selection_mode manual
profiles '[{name:"А",fingerprint:"safari"},{name:"Б",fingerprint:"ios"}]'
parse_subscription
[ -z "$(config_get main active_server_id)" ] && [ "$(config_get main selection_mode)" = auto ] || exit 1
jq -e '. == {}' "$STATE_FILE" >/dev/null
write_podkop_apply_script >/dev/null
jq -e '.podkop_node == "main-urltest-out"' "$PODKOP_FILE" >/dev/null

# Точный URI при смене позиции должен получить новый id и тег.
set_active_server srv-1
set_selection_mode manual
profiles '[{name:"А",fingerprint:"chrome"},{name:"Б",fingerprint:"ios"}]'
parse_subscription
[ "$(config_get main active_server_id)" = srv-2 ] && [ "$(config_get main selection_mode)" = manual ] || exit 1
jq -e '.id == "srv-2" and .name == "Б"' "$STATE_FILE" >/dev/null
write_podkop_apply_script >/dev/null
jq -e '.podkop_node == "main-2-out"' "$PODKOP_FILE" >/dev/null

# Ограниченный сосед не мешает восстановлению единственного доступного TLS-узла.
profiles '[{name:"А",fingerprint:"chrome"},{name:"Б",verifyPeerCertByName:"verify.example"}]'
parse_subscription
[ -z "$(config_get main active_server_id)" ] && [ "$(config_get main selection_mode)" = auto ] || exit 1
set_active_server srv-1
set_selection_mode manual
profiles '[{name:"А",fingerprint:"firefox",alpn:["h2"]},{name:"Б",verifyPeerCertByName:"verify.example"}]'
parse_subscription
[ "$(config_get main active_server_id)" = srv-1 ] && [ "$(config_get main selection_mode)" = manual ] || exit 1
jq -e '.name == "А" and (.url | endswith("&fp=firefox&alpn=h2"))' "$STATE_FILE" >/dev/null
jq -e '.source.server.name == "А" and .selection_mode == "manual" and .podkop_node == "main-1-out"' "$PODKOP_FILE" >/dev/null

profiles '[{}]'
parse_subscription
set_active_server srv-1
set_selection_mode manual
write_podkop_apply_script >/dev/null
profiles '[{pinnedPeerCertSha256:("ab"*32)}]'
parse_subscription
[ -z "$(config_get main active_server_id)" ] && [ "$(config_get main selection_mode)" = auto ] || exit 1
jq -e '. == {}' "$STATE_FILE" >/dev/null
jq -e '.server == null and .active_server_id == ""' "$EXPORT_FILE" >/dev/null
jq -e '.enabled_servers == [] and .podkop_node == ""' "$PODKOP_FILE" >/dev/null
if grep -q urltest_proxy_links "$PODKOP_UCI_SNIPPET_FILE"; then exit 1; fi
echo '{"enabled_servers":[{"id":"srv-1","tag":"old"}]}' > "$PODKOP_FILE"
echo '{"old":1}' > "$LATENCY_FILE"
if select_best_server; then exit 1; fi
: > "$work/commands"
if apply_podkop_config >/dev/null; then exit 1; fi
[ ! -s "$work/commands" ]
jq -e '.enabled_count == 0 and .desired_proxy == "" and .reason == "no_enabled_servers"
  and (.applied | not) and (.uci_applied | not)' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
echo 'Проверки импорта TLS пройдены'
