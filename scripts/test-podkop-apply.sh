#!/bin/sh
set -eu

# Службы и UCI подменяются только внутри одноразового контейнера.
root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
image="${OPENWRT_TEST_IMAGE:-}"
if [ -z "$image" ]; then
  image="$(docker build -q - <<'EOF'
FROM openwrt/rootfs:armsr-armv8-25.12.7
RUN apk update && apk add jq
EOF
)"
fi

docker run --rm -i --network none --tmpfs /tmp:exec --entrypoint /bin/ash \
  -v "$root/packages/obhodiq/files/usr/lib/obhodiq:/usr/lib/obhodiq:ro" \
  -v "$root/packages/obhodiq/files/usr/bin/obhodiq:/tmp/cli:ro" \
  "$image" -s <<'TEST'
set -eu
. /usr/lib/obhodiq/common.sh
. /usr/lib/obhodiq/storage.sh
. /usr/lib/obhodiq/subscription.sh
init_storage_files
echo 'config section main' >/etc/config/podkop
echo 'config section main' >/etc/config/obhodiq
ln -s /bin/busybox /tmp/sing-box
cat >/etc/init.d/podkop <<'EOF'
#!/bin/ash
echo "$1" >>/tmp/events
[ ! -f /tmp/fail ] || exit 1
killall sing-box 2>/dev/null || true
echo main-urltest-out >/tmp/selected
(exec -a sleep /tmp/sing-box 180) &
sleep 1
EOF
cat >/usr/bin/podkop <<'EOF'
#!/bin/sh
echo "$*" >>/tmp/live
if [ "$2" = set_group_proxy ] && [ -f /tmp/live-fail ]; then
  echo '{"success":false}'
  exit 1
fi
if [ "$2" = get_proxies ]; then
  jq -n --arg now "$(cat /tmp/selected)" '{proxies:{"main-out":{now:$now}}}'
else
  printf '%s\n' "$4" >/tmp/selected
  echo '{"success":true}'
fi
EOF
cat >/usr/bin/obhodiq <<'EOF'
#!/bin/sh
[ "$1" = refresh-latency ] || exec /bin/ash /tmp/cli "$@"
echo "$*" >>/tmp/live
EOF
chmod +x /etc/init.d/podkop /usr/bin/podkop /usr/bin/obhodiq
servers() {
  jq -n '$ARGS.positional | to_entries | {servers:map({id:("srv-"+(.key|tostring)),url:.value})}' --args "$@" >"$PARSED_FILE"
}
snapshot() {
  pidof sing-box
  ls -i /etc/config/podkop
  sha256sum /etc/config/podkop
  wc -l </tmp/events
}
apply() { apply_podkop_config >/dev/null; }
changed() {
  before="$(pidof sing-box)"
  servers "$@"
  apply
  [ "$before" != "$(pidof sing-box)" ]
  podkop_config_matches podkop.main "$(printf '%s\n' "$@")"
  echo "OK $case_name"
}
a="vless://a.example#one two's"
b='vless://b.example#$(touch /tmp/unsafe)'
c='vless://c.example?x=3&y=4'
servers "$a" "$b"
apply
base="$(snapshot)"
apply
"$PODKOP_APPLY_FILE" >/dev/null
[ ! -e /tmp/unsafe ]
[ "$base" = "$(snapshot)" ]
if grep -q set_group_proxy /tmp/live; then exit 1; fi
jq -e '.applied and .live_apply.skipped' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
echo "OK repeat and generated script"
uci set obhodiq.main.selection_mode=manual
uci set obhodiq.main.active_server_id=srv-1
apply
grep -q 'set_group_proxy main-out main-2-out' /tmp/live
uci set obhodiq.main.selection_mode=auto
apply
[ "$base" = "$(snapshot)" ]
[ "$(grep -c set_group_proxy /tmp/live)" = 2 ]
sleep 1
[ "$(grep -c refresh-latency /tmp/live)" = 5 ]
echo "OK manual auto latency"
echo main-1-out >/tmp/selected
apply
[ "$(cat /tmp/selected)" = main-urltest-out ]
[ "$(grep -c set_group_proxy /tmp/live)" = 3 ]
echo "OK restore external selection"

uci set obhodiq.main.selection_mode=manual
apply
[ "$(cat /tmp/selected)" = main-2-out ]
puts="$(grep -c set_group_proxy /tmp/live)"
apply
[ "$(grep -c set_group_proxy /tmp/live)" = "$puts" ]
echo "OK repeated manual selection"

(
  jq() {
    if [ "${2:-}" = '.active_tag // empty' ]; then return 5; fi
    command jq "$@"
  }
  if apply; then exit 1; fi
  command jq -e '.applied == false and .reason == "prepare_failed"' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
)
[ "$(cat /tmp/selected)" = main-2-out ]
[ "$(grep -c set_group_proxy /tmp/live)" = "$puts" ]
[ "$base" = "$(snapshot)" ]
uci set obhodiq.main.selection_mode=auto
apply
echo "OK failed tag extraction"
case_name=add changed "$a" "$b" "$c"
case_name=reorder changed "$b" "$a" "$c"
case_name=remove changed "$b" "$a"
case_name=replace changed "$b" "$c"
base="$(snapshot)"
servers
if apply; then exit 1; fi
jq -e '.applied == false and .reason == "no_enabled_servers"' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
[ "$base" = "$(snapshot)" ]
echo "OK empty"

# Запускаем копию скрипта, созданную до изменения списка.
cp "$PODKOP_APPLY_FILE" /tmp/old-apply
servers "$a"
before="$(wc -l </tmp/events)"
ash /tmp/old-apply >/dev/null &
job=$!
apply
wait "$job"
[ "$(wc -l </tmp/events)" -eq "$((before + 1))" ]
podkop_config_matches podkop.main "$a"
echo "OK concurrent"

uci set podkop.main.proxy_string=wrong
uci commit podkop
uci delete podkop.main.proxy_string
pending="$(uci changes podkop)"
if apply; then exit 1; fi
jq -e '.reason == "uci_pending"' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
[ "$(uci changes podkop)" = "$pending" ]
uci revert podkop.main.proxy_string
apply
echo "OK pending deletion"

echo main-1-out >/tmp/selected
touch /tmp/live-fail
base="$(snapshot)"
if apply; then exit 1; fi
jq -e '.applied == false and .uci_applied and .live_apply.success == false' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
rm /tmp/live-fail
apply
jq -e '.applied and .live_apply.success' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
[ "$base" = "$(snapshot)" ]
echo "OK selection retry"
killall sing-box
sleep 1
apply
pidof sing-box >/dev/null
echo "OK stopped"
touch /tmp/fail
servers "$b"
if apply; then exit 1; fi
jq -e '.applied == false and .uci_applied and .reason == "reload_failed"' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
rm /tmp/fail
before="$(pidof sing-box)"
apply
[ "$before" != "$(pidof sing-box)" ]
echo "OK retry"
for opt in connection_type proxy_config_type proxy_string; do
  uci set "podkop.main.$opt=wrong"
  uci commit podkop
  case_name="$opt" changed "$b"
done
# Старый экспорт не должен подменять результат текущего вызова при чтении с диска.
(
  cp "$PODKOP_FILE" /tmp/old-podkop
  cp "$EXPORT_FILE" /tmp/old-active
  servers "$c"
  cat() {
    case "${1:-}" in
      "$PODKOP_FILE") command cat /tmp/old-podkop ;;
      "$EXPORT_FILE") command cat /tmp/old-active ;;
      *) command cat "$@" ;;
    esac
  }
  apply
  podkop_config_matches podkop.main "$c"
  jq -e --arg url "$c" '.source.server.url == $url and [.enabled_servers[].url] == [$url]' "$PODKOP_FILE" >/dev/null
  jq -e --arg url "$c" '.server.url == $url' "$EXPORT_FILE" >/dev/null
)
echo "OK export snapshot"

(
  exec 9>"$RUNTIME_DIR/apply.lock"
  flock 9
  for cmd in sync-podkop export-active; do
    if PODKOP_LOCK_TIMEOUT=1 /usr/bin/obhodiq "$cmd" >/dev/null; then exit 1; fi
  done
)
/usr/bin/obhodiq sync-podkop | jq -e --arg url "$c" '.source.server.url == $url' >/dev/null
/usr/bin/obhodiq export-active | jq -e --arg url "$c" '.server.url == $url' >/dev/null
echo "OK concurrent export lock"

(
  exec 9>"$RUNTIME_DIR/apply.lock"
  flock 9
  if PODKOP_LOCK_TIMEOUT=1 apply; then exit 1; fi
)
apply
echo "OK lock timeout"

base="$(snapshot)"
echo '{' >"$PARSED_FILE"
if apply 2>/dev/null; then exit 1; fi
[ "$base" = "$(snapshot)" ]
jq -e '.applied == false' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
echo "OK corrupt input"

assert_rejected_links() {
  if apply; then exit 1; fi
  jq -e '.applied == false and .uci_applied == false and .reason == "prepare_failed"' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
  [ "$base" = "$(snapshot)" ]
  [ -z "$(uci changes podkop)" ]
}

servers "$a" "$c"
for result in 5 0; do
  (
    jq() {
      if [ "${2:-}" = '.enabled_servers[]? | .url' ]; then
        command jq -r '.enabled_servers[0].url'
        return "$result"
      fi
      command jq "$@"
    }
    assert_rejected_links
  )
  echo "OK partial link output (exit $result)"
done

for invalid in '{}' '{"url":null}' '{"url":42}' '{"url":""}' '{"url":"   "}' '{"url":"vless://"}' '{"url":"https://example.org"}' '{"url":"vless://example.org\n"}'; do
  jq -n --arg url "$c" --argjson invalid "$invalid" '{servers:[{id:"srv-0",url:$url},$invalid]}' >"$PARSED_FILE"
  assert_rejected_links
done
echo "OK invalid active links"

jq -n --arg url "$c" '{servers:[{id:"srv-0",url:$url},{excluded:true},{unsupported:true},{transport:"xhttp"}]}' >"$PARSED_FILE"
apply
jq -e '.applied and .enabled_count == 1' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
podkop_config_matches podkop.main "$c"
echo "OK active links only"

cat >/usr/bin/curl <<'EOF'
#!/bin/ash
while [ "$#" -gt 0 ]; do
  case "$1" in
    -D) shift; echo 'HTTP/1.1 200 OK' >"$1" ;;
    -o) shift; cp /tmp/response "$1" ;;
  esac
  shift
done
if [ -f /tmp/truncated ]; then
  echo failed >>/tmp/attempts
  echo sensitive-test-url >&2
  exit 18
fi
EOF
chmod +x /usr/bin/curl
uci set obhodiq.main.subscription_url=https://subscription.example
printf '%s\n' 'vless://a.example:443#alpha' 'vless://b.example:443#beta' >/tmp/response
/usr/bin/obhodiq refresh-apply >/dev/null
jq -e '.applied and .enabled_count == 2' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
base="$(snapshot)"
parsed="$(sha256sum "$PARSED_FILE" "$RAW_FILE" "$HEADER_FILE")"
touch /tmp/truncated
sed -i '2d' /tmp/response
if /usr/bin/obhodiq refresh-apply >/tmp/fetch-log 2>&1; then exit 1; fi
if grep -q sensitive-test-url /tmp/fetch-log "$ERROR_FILE"; then exit 1; fi
[ "$(wc -l </tmp/attempts)" -eq 3 ]
[ "$parsed" = "$(sha256sum "$PARSED_FILE" "$RAW_FILE" "$HEADER_FILE")" ]
[ "$base" = "$(snapshot)" ]
grep -q 'curl 18' "$ERROR_FILE"
rm /tmp/truncated
/usr/bin/obhodiq refresh-apply >/dev/null
jq -e '.applied and .enabled_count == 1' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
echo "OK truncated download and retry"

mkdir /tmp/fault
cat >/tmp/fault/jq <<'EOF'
#!/bin/ash
if [ "$1" = -n ] && [ "${4:-}" = srv-2 ]; then exit 5; fi
exec /usr/bin/jq "$@"
EOF
chmod +x /tmp/fault/jq
base="$(snapshot)"
parsed="$(sha256sum "$PARSED_FILE")"
printf '%s\n' 'vless://c.example:443#gamma' 'vless://d.example:443#delta' >/tmp/response
if PATH="/tmp/fault:$PATH" /usr/bin/obhodiq refresh-apply >/dev/null; then exit 1; fi
[ "$base" = "$(snapshot)" ]
[ "$parsed" = "$(sha256sum "$PARSED_FILE")" ]
/usr/bin/obhodiq refresh-apply >/dev/null
jq -e '.applied and .enabled_count == 2' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
echo "OK parser failure and retry"
TEST
