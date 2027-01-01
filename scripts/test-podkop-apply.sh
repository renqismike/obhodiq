#!/bin/sh
set -eu

# Службы и UCI подменяются только внутри одноразового контейнера.
root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
image="${OPENWRT_TEST_IMAGE:-}"
if [ -z "$image" ]; then
  image="$(docker build -q - <<'EOF'
FROM openwrt/rootfs:armsr-armv8-25.12.7
RUN apk update && apk add jq coreutils-timeout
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
command -v timeout >/dev/null
init_storage_files
echo 'config section main' >/etc/config/podkop
echo 'config section main' >/etc/config/obhodiq
ln -s /bin/busybox /tmp/sing-box
cat >/etc/init.d/podkop <<'EOF'
#!/bin/ash
echo "$1" >>/tmp/events
[ ! -f /tmp/hang-service ] || sleep 30
[ ! -f /tmp/fail ] || exit 1
if [ -f /tmp/before-restart ]; then
  ash /tmp/commit-other
  exit 1
fi
killall sing-box 2>/dev/null || true
echo main-urltest-out >/tmp/selected
(exec -a sleep /tmp/sing-box 180) &
sleep 1
[ ! -f /tmp/after-reload ] || ash /tmp/commit-other
EOF
cat >/usr/bin/podkop <<'EOF'
#!/bin/sh
echo "$*" >>/tmp/live
[ ! -f "/tmp/hang-$2" ] || sleep 30
if [ "$2" = set_group_proxy ] && [ -f /tmp/live-fail ]; then
  echo '{"success":false}'
  exit 1
fi
if [ -f "/tmp/conflict-$2" ]; then ash /tmp/commit-other || exit 1; fi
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
cat >/tmp/uci-fail <<'EOF'
#!/bin/sh
case "${6:-}" in
  set) [ ! -f /tmp/hang-uci ] || sleep 30 ;;
  commit) [ ! -f /tmp/fail-commit ] || exit 1 ;;
  add_list)
    if [ -f /tmp/first-link ]; then
      uci show podkop >/tmp/during
      exit 1
    fi
    touch /tmp/first-link ;;
esac
exec /sbin/uci "$@"
EOF
chmod +x /tmp/uci-fail
base="$(snapshot)"
uci show podkop >/tmp/before
pending="$(uci changes podkop)"
servers "$a" "$c"
if UCI_BIN=/tmp/uci-fail apply; then exit 1; fi
[ "$(cat /tmp/before)" = "$(cat /tmp/during)" ]
[ "$(cat /tmp/before)" = "$(uci show podkop)" ]
[ "$(uci changes podkop)" = "$pending" ]
[ "$base" = "$(snapshot)" ]
echo "OK partial write isolated"

uci set podkop.main.external=pending
if apply; then exit 1; fi
jq -e '.reason == "uci_pending"' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
[ "$(uci get podkop.main.external)" = pending ]
[ "$base" = "$(snapshot)" ]
uci revert podkop.main.external
echo "OK unrelated pending changes"

rm -f /tmp/first-link
started="$(date +%s)"
touch /tmp/hang-uci
if UCI_BIN=/tmp/uci-fail PODKOP_UCI_TIMEOUT=1 apply; then exit 1; fi
rm /tmp/hang-uci
[ "$(( $(date +%s) - started ))" -lt 10 ]
jq -e '.reason == "uci_timeout"' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
[ -z "$(uci changes podkop)" ]
[ "$base" = "$(snapshot)" ]
echo "OK UCI timeout"

touch /tmp/fail-commit
servers "$a"
if UCI_BIN=/tmp/uci-fail apply; then exit 1; fi
jq -e '.applied == false and .uci_applied == false' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
[ -z "$(uci changes podkop)" ]
[ "$base" = "$(snapshot)" ]
[ -z "$(find /etc/config -name '.obhodiq.*')" ]
[ -z "$(find "$RUNTIME_DIR" -name 'uci.*')" ]
apply
podkop_config_matches podkop.main "$a"
echo "OK commit retry"

cat >/tmp/uci-race <<'EOF'
#!/bin/ash
if [ "${6:-}" = commit ]; then
  uci set podkop.main.external=unsaved
  /sbin/uci "$@" || exit 1
  uci set podkop.main.proxy_string=later
  exit 0
fi
exec /sbin/uci "$@"
EOF
chmod +x /tmp/uci-race
servers "$c"
before="$(wc -l </tmp/events)"
if UCI_BIN=/tmp/uci-race apply; then exit 1; fi
jq -e '.reason == "uci_pending" and .uci_applied == false' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
[ "$(uci get podkop.main.external)" = unsaved ]
[ "$(uci get podkop.main.proxy_string)" = later ]
if grep -qE 'external|proxy_string' /etc/config/podkop; then exit 1; fi
[ "$(wc -l </tmp/events)" = "$before" ]
uci revert podkop.main.external
uci revert podkop.main.proxy_string
apply
podkop_config_matches podkop.main "$c"
echo "OK concurrent edits during commit"

cat >/tmp/commit-other <<'EOF'
#!/bin/ash
set -e
uci delete podkop.main.urltest_proxy_links
uci add_list podkop.main.urltest_proxy_links=vless://other.example
uci commit podkop
EOF
cat >/tmp/uci-commit <<'EOF'
#!/bin/ash
if [ "${6:-}" = commit ]; then
  if [ -f /tmp/early ]; then
    ash /tmp/commit-other || exit 1
    exec /sbin/uci "$@"
  fi
  /sbin/uci "$@" || exit 1
  exec ash /tmp/commit-other
fi
exec /sbin/uci "$@"
EOF
chmod +x /tmp/uci-commit
check_conflict() {
  jq -e '.reason == "uci_conflict" and .applied == false and .uci_applied == false' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
  [ ! -e "$RUNTIME_DIR/podkop-applied" ]
  [ "$(uci get podkop.main.urltest_proxy_links)" = vless://other.example ]
  [ "$(wc -l </tmp/live)" = "$live_before" ]
}
servers "$a"
sleep 1
live_before="$(wc -l </tmp/live)"
before="$(wc -l </tmp/events)"
if UCI_BIN=/tmp/uci-commit apply; then exit 1; fi
check_conflict
[ "$(wc -l </tmp/events)" = "$before" ]
apply
podkop_config_matches podkop.main "$a"
echo "OK concurrent commit before reload"

touch /tmp/early
servers "$b"
sleep 1
live_before="$(wc -l </tmp/live)"
if UCI_BIN=/tmp/uci-commit apply; then exit 1; fi
check_conflict
rm /tmp/early
apply
podkop_config_matches podkop.main "$b"
echo "OK concurrent commit before local commit"

for action in get_proxies set_group_proxy; do
  echo main-1-out >/tmp/selected
  puts="$(grep -c set_group_proxy /tmp/live)"
  touch "/tmp/conflict-$action"
  if apply; then exit 1; fi
  rm "/tmp/conflict-$action"
  jq -e '.reason == "uci_conflict" and .applied == false' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
  [ ! -e "$RUNTIME_DIR/podkop-applied" ]
  if [ "$action" = get_proxies ]; then
    [ "$(grep -c set_group_proxy /tmp/live)" = "$puts" ]
  fi
  apply
  podkop_config_matches podkop.main "$b"
  echo "OK concurrent commit during $action"
done

for point in before-restart after-reload; do
  servers "$b" "$c"
  sleep 1
  live_before="$(wc -l </tmp/live)"
  before="$(wc -l </tmp/events)"
  touch "/tmp/$point"
  if apply; then exit 1; fi
  rm "/tmp/$point"
  check_conflict
  [ "$(wc -l </tmp/events)" -eq "$((before + 1))" ]
  apply
  podkop_config_matches podkop.main "$(printf '%s\n' "$b" "$c")"
  echo "OK concurrent commit $point"
  servers "$a"
  apply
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

cat >/tmp/uci-read <<'EOF'
#!/bin/ash
if [ "$3" = "$HANG_KEY" ]; then
  [ ! -f /tmp/read-error ] || exit 1
  [ "$HANG_KEY" != podkop.main ] || [ "$2" != show ] || sleep 30
  [ "$2" != get ] || sleep 30
fi
exec /sbin/uci "$@"
EOF
chmod +x /tmp/uci-read
uci set podkop.main.proxy_string=wrong
uci commit podkop
base="$(snapshot)"
touch /tmp/read-error
if HANG_KEY=podkop.main UCI_BIN=/tmp/uci-read apply; then exit 1; fi
jq -e '.reason == "uci_failed"' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
[ "$base" = "$(snapshot)" ]
rm /tmp/read-error
echo "OK section read error"
for key in podkop.main obhodiq.main.enabled obhodiq.main.active_server_id obhodiq.main.selection_mode obhodiq.main.podkop_section_name; do
  export HANG_KEY="$key"
  if UCI_BIN=/tmp/uci-read PODKOP_UCI_TIMEOUT=1 apply; then exit 1; fi
  jq -e '.applied == false and .reason == "uci_timeout"' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
  [ "$base" = "$(snapshot)" ]
  echo "OK read timeout $key"
done
PODKOP_LOCK_TIMEOUT=1 apply
podkop_config_matches podkop.main "$c"


(
  exec 9>"$RUNTIME_DIR/apply.lock"
  flock 9
  for limit in 0 1; do
    status=0
    PODKOP_LOCK_TIMEOUT="$limit" timeout 5 /usr/bin/obhodiq apply-podkop >/dev/null 9>&- || status=$?
    [ "$status" = 1 ]
  done
)
apply
echo "OK lock timeout"

for action in get_proxies set_group_proxy; do
  echo main-1-out >/tmp/selected
  touch "/tmp/hang-$action"
  if PODKOP_API_TIMEOUT=1 apply; then exit 1; fi
  jq -e '.reason == "api_timeout" and .uci_applied' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
  rm "/tmp/hang-$action"
  PODKOP_LOCK_TIMEOUT=1 apply
  echo "OK timeout $action"
done
servers "$b"
touch /tmp/hang-service
if PODKOP_SERVICE_TIMEOUT=1 apply; then exit 1; fi
jq -e '.reason == "reload_failed" and .uci_applied' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
rm /tmp/hang-service
PODKOP_LOCK_TIMEOUT=1 apply
podkop_config_matches podkop.main "$b"
echo "OK service timeout"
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
if [ "$1" = -n ] && [ "${6:-}" = name ] && [ "${7:-}" = delta ]; then exit 5; fi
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

# Проверяем весь путь от JSON до UCI, включая смену номера и пустой экспорт.
jq -n '[{remarks:"A",outbounds:[{protocol:"vless",
  settings:{vnext:[{address:"node.example",port:443,users:[{id:"test"}]}]},
  streamSettings:{security:"tls",tlsSettings:{fingerprint:"chrome"}}}]}]' >/tmp/response
/usr/bin/obhodiq refresh-apply >/dev/null
/usr/bin/obhodiq set-active srv-1 >/dev/null
/usr/bin/obhodiq set-mode manual >/dev/null
jq '.[0].outbounds[0].streamSettings.tlsSettings.fingerprint = "firefox"
  | . + [ (.[0] | .remarks="B" | .outbounds[0].settings.vnext[0].address="a.example") ]' /tmp/response >/tmp/next
mv /tmp/next /tmp/response
/usr/bin/obhodiq refresh-apply >/dev/null
[ "$(uci get obhodiq.main.active_server_id)" = srv-2 ]
[ "$(uci get obhodiq.main.selection_mode)" = manual ]
[ "$(cat /tmp/selected)" = main-2-out ]
jq -e '.name == "A" and .id == "srv-2" and (.url | endswith("&fp=firefox"))' "$STATE_FILE" >/dev/null
base="$(snapshot)"
jq 'map(.outbounds[0].streamSettings.tlsSettings.verifyPeerCertByName="verify.example")' /tmp/response >/tmp/next
mv /tmp/next /tmp/response
if /usr/bin/obhodiq refresh-apply >/dev/null; then exit 1; fi
[ "$(snapshot)" = "$base" ]
[ "$(uci get obhodiq.main.selection_mode)" = auto ]
jq -e '.enabled_servers == [] and .source.server == null' "$PODKOP_FILE" >/dev/null
jq -e '.reason == "no_enabled_servers" and .uci_applied == false' "$PODKOP_APPLY_RESULT_FILE" >/dev/null
echo "OK TLS selection and blocked update"
TEST
