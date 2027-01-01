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

# Парсер работает в дочерней оболочке, поэтому настройки должны переживать её завершение.
config_get() {
  case "$2" in
    active_server_id|selection_mode) cat "$work/$2" ;;
    *) echo "$3" ;;
  esac
}
config_set() {
  [ "${fail_option:-}" != "$2" ] || return 1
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
init_storage_files

jq -n '
  def server($i):
    {protocol:"vless", settings:{vnext:[{address:"node\($i).example",port:443,users:[{id:"test"}]}]}};
  [range(30) as $i | {remarks:"P\($i)",outbounds:[server($i%5)]}]
  | .[0].outbounds += .[0].outbounds
' > "$RAW_FILE"
parse_subscription
jq -e '.count == 30 and ([.servers[].name] | unique | length) == 30
  and ([.servers[].url] | unique | length) == 5' "$PARSED_FILE" >/dev/null

jq -n '{links:[range(7) | "vless://test@node\(.).example:443#N\(.%4)"],
  subscriptionUrl:"https://example.invalid/"}' > "$RAW_FILE"
parse_subscription
print_status > "$work/status"
jq -e '.supported_count == 7 and (.servers | length) == 7
  and ([.servers[].url] | unique | length) == 7' "$work/status" >/dev/null
jq -r '.links[], .links[0], "happ://example#X", "vless://test@example:443#Fastest",
  "vless://test@example:443#Support:123"' "$RAW_FILE" > "$work/plain"
jq -c '.links |= map(split("#")[0])' "$RAW_FILE" > "$work/compact"
cp "$work/compact" "$RAW_FILE"
parse_subscription
jq -e '.count == 7 and all(.servers[]; .name == "vless" and .unsupported == false)' "$PARSED_FILE" >/dev/null

cp "$work/plain" "$RAW_FILE"
parse_subscription
jq -e --slurpfile status "$work/status" '
  [.servers[].link] == [$status[0].servers[].link]' "$PARSED_FILE" >/dev/null

jq -n '
  def server($i;$net):
    {protocol:"vless",settings:{vnext:[{address:"node\($i).example",port:443,users:[{id:"test"}]}]},
     streamSettings:{network:$net}};
  [{remarks:"Same",outbounds:[server(1;"ws"),server(2;"tcp"),server(2;"tcp")]},
   {remarks:"Same",outbounds:[server(3;"grpc"),(server(4;"tcp") + {tag:"fallback-1"})]},
   {remarks:"Fastest",outbounds:[server(5;"tcp")]}]
' > "$RAW_FILE"
parse_subscription
jq -e '[.servers[].transport] == ["tcp","grpc"] and
  [.servers[].name] == ["Same","Same"]' "$PARSED_FILE" >/dev/null

cat > "$RAW_FILE" <<'LINKS'
vless://test@a.example:443#A
vless://test@b.example:443#Old
LINKS
parse_subscription
set_server_group srv-1 red
set_server_excluded srv-1 true
set_server_group srv-2 blue
set_active_server srv-2
cat > "$RAW_FILE" <<'LINKS'
vless://test@b.example:443#New
vless://test@a.example:443#B
vless://test@a.example:443#A
vless://test@a.example:443#B
LINKS
parse_subscription
jq -e '[.servers[] | [.name,.group,.excluded]] ==
  [["A","red",true],["B","default",false],["New","blue",false]]' "$PARSED_FILE" >/dev/null
[ "$(config_get main active_server_id)" = srv-3 ]
set_server_group srv-2 green
set_active_server srv-2
cp "$PARSED_FILE" "$work/before"
parse_subscription
jq -e --slurpfile before "$work/before" '.servers == $before[0].servers' "$PARSED_FILE" >/dev/null
sync_podkop_export > "$work/export"
jq -e --slurpfile parsed "$PARSED_FILE" '
  .active_server_id == "srv-2" and .podkop_node == "main-1-out"
  and .source.server.name == "B"
  and [.enabled_servers[].link] == [$parsed[0].servers[1:][].link]
  and [.enabled_servers[] | [.id,.original_tag,.tag]] ==
    [["srv-2","main-2-out","main-1-out"],["srv-3","main-3-out","main-2-out"]]
' "$work/export" >/dev/null
set_server_excluded srv-1 false
write_podkop_apply_script > "$work/plan"
jq -e '.enabled_count == 3 and .podkop_node == "main-2-out"' "$work/plan" >/dev/null
jq -r '.servers[].url' "$PARSED_FILE" > "$work/expected"
awk -F"'" '/list urltest_proxy_links/ {print $2}' "$PODKOP_UCI_SNIPPET_FILE" > "$work/actual"
[ "$(cat "$work/expected")" = "$(cat "$work/actual")" ]

import_profiles() {
  printf '%s\n' "$@" > "$RAW_FILE"
  parse_subscription
}

a='vless://test@shared.example:443#A'
b='vless://test@shared.example:443#B'
c='vless://test@z.example:443#C'

check_exclusions() {
  import_profiles "$a" "$b" "$c"
  set_server_excluded srv-1 true
  import_profiles "$b" "$c"
  import_profiles "$c"
  import_profiles "$b" "$c"
  jq -e '.servers[0].name == "B" and .servers[0].excluded == false' "$PARSED_FILE" >/dev/null
  import_profiles "$c"
  import_profiles "$a" "$b" "$c"
  for method in disabled enabled; do
    case "$method" in
      disabled) set_disabled_server_ids srv-1 ;;
      enabled) set_enabled_servers_map '{"srv-1":false,"srv-2":true,"srv-3":true}' ;;
    esac
    jq -e --arg url "${a%%#*}" '. == [{url:$url,name:"A"}]' "$EXCLUDED_FILE" >/dev/null
    import_profiles "$c"
    import_profiles "$a" "$b" "$c"
    jq -e '[.servers[].excluded] == [true,false,false]' "$PARSED_FILE" >/dev/null
  done
}

check_legacy_exclusions() {
  import_profiles "$a" "$c"
  set_server_excluded srv-1 true
  printf '["%s"]\n' "${a%%#*}" > "$EXCLUDED_FILE"
  import_profiles "$a" "$b" "$c"
  jq -e '[.servers[].excluded] == [true,false,false]' "$PARSED_FILE" >/dev/null
  import_profiles "$b" "$c"
  import_profiles "$c"
  import_profiles "$b" "$c"
  jq -e '.servers[0].name == "B" and .servers[0].excluded == false' "$PARSED_FILE" >/dev/null
  import_profiles "$a" "$b" "$c"
  jq -e '[.servers[].excluded] == [true,false,false]' "$PARSED_FILE" >/dev/null
}

check_excluded_rename() {
  import_profiles "$a" "$c"
  set_server_excluded srv-1 true
  import_profiles "$b" "$c"
  jq -e --arg url "${b%%#*}" '. == [{url:$url,name:"B"}]' "$EXCLUDED_FILE" >/dev/null
  import_profiles "$c"
  import_profiles "$b" "$c"
  jq -e '.servers[0].excluded == true' "$PARSED_FILE" >/dev/null
  import_profiles "$a" "$b" "$c"
  jq -e '[.servers[].excluded] == [false,true,false]' "$PARSED_FILE" >/dev/null
}

check_corrupt_servers() {
  printf '["%s"]\n' "${a%%#*}" > "$EXCLUDED_FILE"
  printf '{"servers":' > "$PARSED_FILE"
  import_profiles "$a" "$c"
  jq -e '[.servers[].excluded] == [true,false]' "$PARSED_FILE" >/dev/null
}

check_corrupt_exclusions() {
  import_profiles "$a" "$c"
  set_server_group srv-1 red
  printf '[' > "$EXCLUDED_FILE"
  import_profiles "$a" "$b" "$c"
  jq -e '.count == 3 and .servers[0].group == "red" and .servers[1].excluded == false' "$PARSED_FILE" >/dev/null
}

check_renumbering() {
  import_profiles "$a" "$b" "$c"
  set_active_server srv-2
  import_profiles "$b" "$c"
  sync_podkop_export >/dev/null
  print_status > "$work/status"
  jq -e '.configured_active_server_id == "srv-1" and .selected.name == "B"
    and .selected == (.servers[0] | del(.runtime_tag,.latency))
    and .exported.server == .selected' "$work/status" >/dev/null
}

check_removal() {
  import_profiles "$a" "$b" "$c"
  set_active_server srv-2
  set_selection_mode manual
  import_profiles "$a" "$c"
  sync_podkop_export >/dev/null
  print_status > "$work/status"
  jq -e '.configured_active_server_id == "" and .selected == {}
    and .configured_selection_mode == "auto" and .podkop.podkop_node == "main-urltest-out"' "$work/status" >/dev/null
}

check_publish_failure() (
  import_profiles "$c"
  set_active_server srv-1
  set_selection_mode manual
  cp "$PARSED_FILE" "$work/prior"
  cp "$STATE_FILE" "$work/prior-state"
  for fail_option in active_server_id selection_mode; do
    if [ "$fail_option" = active_server_id ]; then
      printf '%s\n' "$a" "$c" > "$RAW_FILE"
    else
      printf '%s\n' "$a" > "$RAW_FILE"
    fi
    if parse_subscription; then exit 1; fi
    [ "$(cat "$PARSED_FILE")" = "$(cat "$work/prior")" ]
    [ "$(cat "$STATE_FILE")" = "$(cat "$work/prior-state")" ]
    [ "$(config_get main active_server_id)" = srv-1 ]
    [ "$(config_get main selection_mode)" = manual ]
  done
  unset fail_option
  import_profiles "$a" "$c"
  [ "$(config_get main active_server_id)" = srv-2 ]
)

check_migration_failure() (
  import_profiles "$a" "$c"
  set_server_excluded srv-1 true
  prior="$(cat "$PARSED_FILE")"
  excluded="$(cat "$EXCLUDED_FILE")"
  printf '%s\n' "$b" "$c" > "$RAW_FILE"
  jq() {
    if [ "$1" = -e ] && [ "${3:-}" = updated_at ]; then return 5; fi
    command jq "$@"
  }
  if parse_subscription; then exit 1; fi
  [ "$(cat "$PARSED_FILE")" = "$prior" ]
  [ "$(cat "$EXCLUDED_FILE")" = "$excluded" ]
)

check_exclusions
check_legacy_exclusions
check_excluded_rename
check_corrupt_servers
check_corrupt_exclusions
check_renumbering
check_removal
check_publish_failure
check_migration_failure
echo 'Проверки импорта подписки пройдены'
