#!/bin/sh

refresh_latency_cache() {
  require_jq || return 1
  init_storage_files

  if ! has_podkop_cmd; then
    printf '%s\n' '{}' > "$LATENCY_FILE"
    log_msg "podkop command not found, latency cache cleared"
    return 0
  fi

  save_latency_json() {
    printf '%s' "$1" | jq '
      if type == "object" then
        with_entries(.value |= (if type == "number" then . else (try tonumber catch .) end))
      else
        .
      end
    ' > "$LATENCY_FILE"
  }

  merge_latency_result() {
    tag="$1"
    delay="$2"
    source_file="$3"
    next_file="$(mktemp)"
    jq --arg tag "$tag" --argjson latency "$delay" '. + {($tag): $latency}' "$source_file" > "$next_file"
    mv "$next_file" "$source_file"
  }

  merge_batch_results() {
    target_file="$1"
    result_dir="$2"
    changed=0

    for result_file in "$result_dir"/*; do
      [ -f "$result_file" ] || continue
      tag="$(cut -f1 "$result_file" 2>/dev/null || true)"
      delay="$(cut -f2 "$result_file" 2>/dev/null || true)"
      [ -n "${tag:-}" ] || {
        rm -f "$result_file"
        continue
      }
      [ -n "${delay:-}" ] || {
        rm -f "$result_file"
        continue
      }
      merge_latency_result "$tag" "$delay" "$target_file"
      rm -f "$result_file"
      changed=1
    done

    [ "$changed" -eq 1 ] && cp "$target_file" "$LATENCY_FILE"
  }

  podkop_section_name="$(get_podkop_section_name)"
  raw_output="$(
    /usr/bin/podkop clash_api get_group_latency "${podkop_section_name}-urltest-out" 10000 2>/dev/null \
      || podkop clash_api get_group_latency "${podkop_section_name}-urltest-out" 10000 2>/dev/null \
      || /usr/bin/podkop clash_api get_group_latency "${podkop_section_name}-out" 10000 2>/dev/null \
      || podkop clash_api get_group_latency "${podkop_section_name}-out" 10000 2>/dev/null \
      || true
  )"

  tmp_file="$(mktemp)"
  printf '%s\n' '{}' > "$tmp_file"

  if printf '%s' "$raw_output" | jq -e 'type == "object" and length > 0' >/dev/null 2>&1; then
    printf '%s' "$raw_output" | jq '
      if type == "object" then
        with_entries(.value |= (if type == "number" then . else (try tonumber catch .) end))
      else
        .
      end
    ' > "$tmp_file"
    cp "$tmp_file" "$LATENCY_FILE"
  fi

  tags="$(
    jq -r '.enabled_servers[]? | .tag // empty' "$PODKOP_FILE" 2>/dev/null || true
  )"
  [ -n "${tags:-}" ] || {
    cp "$tmp_file" "$LATENCY_FILE"
    rm -f "$tmp_file"
    log_msg "latency data unavailable: no enabled tags"
    return 0
  }

  tmp_dir="$(mktemp -d)"
  batch_count=0
  batch_limit=12

  for tag in $tags; do
    if jq -e --arg tag "$tag" 'has($tag)' "$tmp_file" >/dev/null 2>&1; then
      continue
    fi

    (
      response="$(podkop_exec clash_api get_proxy_latency "$tag" 10000 2>/dev/null || true)"
      delay="$(printf '%s' "$response" | jq -r '.delay // empty' 2>/dev/null || true)"
      [ -n "${delay:-}" ] || exit 0
      printf '%s\t%s\n' "$tag" "$delay" > "$tmp_dir/$tag"
    ) &
    batch_count=$((batch_count + 1))
    if [ "$batch_count" -ge "$batch_limit" ]; then
      wait
      merge_batch_results "$tmp_file" "$tmp_dir"
      batch_count=0
    fi
  done
  wait
  merge_batch_results "$tmp_file" "$tmp_dir"
  mv "$tmp_file" "$LATENCY_FILE"
  rm -rf "$tmp_dir"
}

select_best_server() {
  require_jq || return 1
  init_storage_files

  refresh_latency_cache >/dev/null 2>&1 || true

  best_id="$(
    jq -r --slurpfile latency "$LATENCY_FILE" --slurpfile podkop "$PODKOP_FILE" '
      [
        .servers[] as $server
        | ($podkop[0].enabled_servers // [] | map(select(.id == $server.id)) | first) as $enabled
        | select($enabled != null)
        | select(($latency[0][$enabled.tag] // null) != null)
        | {
            id: $server.id,
            latency: ($latency[0][$enabled.tag] | tonumber)
          }
      ]
      | sort_by(.latency)
      | .[0].id // empty
    ' "$PARSED_FILE"
  )"

  [ -n "${best_id:-}" ] || {
    log_msg "no latency-backed server available"
    return 1
  }

  set_active_server "$best_id"
  log_msg "selected best server: $best_id"
}
