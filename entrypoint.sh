#!/usr/bin/env bash
set -uo pipefail

say()  { printf '[%s] %s\n' "$1" "$2"; }
note() { printf '[log] %s\n' "$*"; }

TARGET="${TARGET:-}"
MODE="${MODE:-quick}"
OUT_DIR="${OUT_DIR:-/tmp/reports}"
WORKERS="${WORKERS:-20}"
RATE_LIMIT="${RATE_LIMIT:-10}"
DELAY="${DELAY:-0}"
MIN_CONFIDENCE="${MIN_CONFIDENCE:-high}"
POC_TYPES="${POC_TYPES:-v}"
WAF_BYPASS="${WAF_BYPASS:-auto}"
WAF_EVASION="${WAF_EVASION:-true}"
FORCE_WAF="${FORCE_WAF:-}"
BLIND_URL="${BLIND_URL:-}"
CUSTOM_PAYLOADS="${CUSTOM_PAYLOADS:-}"
SCAN_TIMEOUT="${SCAN_TIMEOUT:-0}"
KEEP_ALIVE="${KEEP_ALIVE:-true}"
RUN_INTERVAL_MIN="${RUN_INTERVAL_MIN:-0}"

TG_BOT_TOKEN="${TG_BOT_TOKEN:-}"
TG_CHAT_ID="${TG_CHAT_ID:-}"
TG_LEVEL="${TG_LEVEL:-crit}"
TG_MAX_PER_RUN="${TG_MAX_PER_RUN:-25}"
TG_SILENT="${TG_SILENT:-true}"
TG_SUMMARY="${TG_SUMMARY:-true}"
TG_TEST="${TG_TEST:-false}"
TG_STATE_DIR="${TG_STATE_DIR:-$OUT_DIR}"
TG_DEDUP_FILE="$TG_STATE_DIR/tg-sent.txt"
TG_SENT=0

# ---------- Telegram ----------
tg_on() { [ -n "$TG_BOT_TOKEN" ] && [ -n "$TG_CHAT_ID" ]; }
esc()   { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

tg_api() {
  local method="$1"; shift
  curl -sS -m 20 -X POST "https://api.telegram.org/bot${TG_BOT_TOKEN}/${method}" "$@"
}

tg_send() {
  local text="$1"
  [ "${#text}" -gt 3800 ] && text="${text:0:3800}…"
  local args=(-d "chat_id=${TG_CHAT_ID}" -d "parse_mode=HTML" -d "disable_web_page_preview=true")
  [ "$TG_SILENT" = "true" ] && args+=(-d "disable_notification=true")
  args+=(--data-urlencode "text=${text}")

  local resp
  resp="$(tg_api sendMessage "${args[@]}" 2>&1)" || true
  if printf '%s' "$resp" | grep -q '"error_code":429'; then
    local ra
    ra="$(printf '%s' "$resp" | jq -r '.parameters.retry_after // 5' 2>/dev/null || echo 5)"
    sleep "$ra"
    tg_api sendMessage "${args[@]}" >/dev/null 2>&1 || true
  elif printf '%s' "$resp" | grep -q '"ok":false'; then
    say TGERR "kirim gagal: $(printf '%s' "$resp" | jq -r '.description // "?"' 2>/dev/null)"
  fi
}

tg_want() {
  case "$TG_LEVEL" in
    all) return 0 ;;
    crit)    [ "$1" = "V" ] ;;
    reflect) [ "$1" = "V" ] || [ "$1" = "R" ] ;;
    ast)     [ "$1" = "V" ] || [ "$1" = "A" ] ;;
    *) false ;;
  esac
}

tg_handle() {
  local tag="$1" json="$2"
  tg_on || return 0
  [ "$TG_SENT" -ge "$TG_MAX_PER_RUN" ] && return 0

  local ty url param pay ev key
  ty="$(jq -r '.type // "?"' <<<"$json" 2>/dev/null || echo '?')"
  tg_want "$ty" || return 0

  key="$(printf '%s' "$json" | jq -r '[.type,.url,.param,.payload]|join("|")' 2>/dev/null | sha1sum | cut -d' ' -f1)"
  if [ -f "$TG_DEDUP_FILE" ] && grep -qxF "$key" "$TG_DEDUP_FILE" 2>/dev/null; then
    return 0
  fi
  mkdir -p "$TG_STATE_DIR"
  printf '%s\n' "$key" >> "$TG_DEDUP_FILE"
  tail -n 5000 "$TG_DEDUP_FILE" > "$TG_DEDUP_FILE.tmp" 2>/dev/null && mv "$TG_DEDUP_FILE.tmp" "$TG_DEDUP_FILE"

  url="$(jq -r '.url // .target // "-"' <<<"$json" 2>/dev/null)"
  param="$(jq -r '.param // .parameter // "-"' <<<"$json" 2>/dev/null)"
  pay="$(jq -r '.payload // "-"' <<<"$json" 2>/dev/null)"
  ev="$(jq -r '.evidence // "-"' <<<"$json" 2>/dev/null)"

  local head
  case "$ty" in
    V) head="🔴 <b>XSS TERVERIFIKASI</b>" ;;
    R) head="🟡 <b>XSS terpantul (perlu verifikasi manual)</b>" ;;
    A) head="🟠 <b>Dugaan DOM XSS (AST)</b>" ;;
    *) head="⚪ <b>Temuan ${ty}</b>" ;;
  esac

  tg_send "${head}
<b>Target:</b> <code>$(esc "$url")</code>
<b>Parameter:</b> <code>$(esc "$param")</code>
<b>Payload:</b> <code>$(esc "$pay")</code>
<b>Bukti:</b> <code>$(esc "$ev")</code>"

  TG_SENT=$((TG_SENT + 1))
  sleep 0.4
}

# ---------- validasi ----------
REPO_TARGETS="${REPO_TARGETS:-/app/targets.txt}"

if [ -z "$TARGET" ] && [ ! -s "$REPO_TARGETS" ]; then
  say CRIT "Tidak ada target: isi TARGET atau commit targets.txt ke repo."
  exit 2
fi

mkdir -p "$OUT_DIR"
TARGETS_FILE=/tmp/targets.txt
: > "$TARGETS_FILE"

if [ -n "$TARGET" ]; then
  if [[ "$TARGET" =~ ^https?:// ]] && [[ "$TARGET" == *.txt ]]; then
    curl -fsSL "$TARGET" -o "$TARGETS_FILE" || { say CRIT "gagal ambil $TARGET"; exit 2; }
  else
    printf '%s' "$TARGET" | tr ',;' '\n' \
      | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$' > "$TARGETS_FILE"
  fi
  say INFO "sumber target: variable TARGET"
else
  grep -vE '^\s*(#|$)' "$REPO_TARGETS" | sed 's/[[:space:]]*$//' > "$TARGETS_FILE"
  say INFO "sumber target: $REPO_TARGETS (repo)"
fi

say INFO "targets=$(wc -l < "$TARGETS_FILE") mode=$MODE waf_bypass=$WAF_BYPASS min_conf=$MIN_CONFIDENCE"

if tg_on; then
  say TG "notifier aktif, level=$TG_LEVEL cap=$TG_MAX_PER_RUN"
  [ "$TG_TEST" = "true" ] && tg_send "✅ Notifier terhubung. Scan siap dijalankan."
fi

ARGS=(scan -i file "$TARGETS_FILE" -f jsonl
      --only-poc "$POC_TYPES" --min-confidence "$MIN_CONFIDENCE"
      --workers "$WORKERS" --rate-limit "$RATE_LIMIT" --delay "$DELAY"
      --waf-bypass "$WAF_BYPASS" --poc-type plain --no-color)

[ "$WAF_EVASION" = "true" ] && ARGS+=(--waf-evasion)
[ -n "$FORCE_WAF" ]         && ARGS+=(--force-waf "$FORCE_WAF")
[ "$SCAN_TIMEOUT" != "0" ]  && ARGS+=(--scan-timeout "$SCAN_TIMEOUT")

[ -n "${COOKIE:-}" ] && ARGS+=(--cookies "$COOKIE")
if [ -n "${HEADERS:-}" ]; then
  while IFS= read -r h; do [ -n "$h" ] && ARGS+=(-H "$h"); done \
    < <(printf '%s' "$HEADERS" | tr '|' '\n')
fi

case "$MODE" in
  quick) ;;
  deep)  ARGS+=(--deep-scan) ;;
  blind) ARGS+=(--deep-scan) ;;
  full)  ARGS+=(--deep-scan --sxss --analyze-external-js --detect-outdated-libs --hpp \
                --remote-payloads portswigger,payloadbox --remote-wordlists burp,assetnote) ;;
  *) say WARN "MODE tidak dikenal: $MODE" ;;
esac

if [ -n "$BLIND_URL" ]; then
  ARGS+=(-b "$BLIND_URL")
elif [ "$MODE" = "blind" ]; then
  ARGS+=(--blind-oob --blind-oob-wait 90)
fi

if [ -n "$CUSTOM_PAYLOADS" ]; then
  if [[ "$CUSTOM_PAYLOADS" =~ ^https?:// ]]; then
    curl -fsSL "$CUSTOM_PAYLOADS" -o /tmp/custom.txt && ARGS+=(--custom-payload /tmp/custom.txt)
  else
    ARGS+=(--custom-payload "$CUSTOM_PAYLOADS")
  fi
fi

run_once() {
  local ts raw rc line
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  raw="$OUT_DIR/report-$ts.jsonl"
  TG_SENT=0

  say START "scan mulai $ts"

  dalfox "${ARGS[@]}" -o "$raw" 2>&1 | sed -u 's/^/[log] /'
  rc="${PIPESTATUS[0]}"

  if [ -s "$raw" ]; then
    while IFS= read -r line; do
      printf '%s\n' "$line"
      case "$line" in
        "[CRIT]"*|"[REFLECT]"*|"[AST]"*|"[INFO]"*)
          tg_handle "$(printf '%s' "$line" | sed -n 's/^\[[A-Z]*\] [^ ]* //p')" \
                    "$(printf '%s' "$line" | sed 's/^\[[^]]*\] [^ ]* //')" ;;
      esac
    done < <(jq -c --arg t "$ts" '
      (.type // "?" | ascii_upcase) as $ty
      | "[" + (if $ty=="V" then "CRIT" elif $ty=="R" then "REFLECT" elif $ty=="A" then "AST" else "INFO" end)
        + "] " + $t + " " + (tojson)
    ' "$raw")

    say SUMMARY "$(jq -s 'group_by(.type // "?") | map({(.[0].type // "?"): length}) | add' "$raw" | tr -d '\n ')"

    if tg_on && [ "$TG_SUMMARY" = "true" ]; then
      tg_send "📊 <b>Ringkasan scan</b>
Target: $(wc -l < "$TARGETS_FILE") URL
Temuan: $(jq -s 'length' "$raw")
Dikirim ke chat: ${TG_SENT}/${TG_MAX_PER_RUN}
Waktu: ${ts}"
    fi
  fi

  case "$rc" in
    0) say DONE "selesai, tidak ada temuan" ;;
    1) say CRIT "selesai, ADA TEMUAN — filter dengan grep '^\\[CRIT\\]'" ;;
    *) say ERROR "selesai dengan error rc=$rc" ;;
  esac
}

while :; do
  run_once
  if [ "$RUN_INTERVAL_MIN" -gt 0 ] 2>/dev/null; then
    say WAIT "tidur ${RUN_INTERVAL_MIN}m sebelum putaran berikutnya"
    sleep $(( RUN_INTERVAL_MIN * 60 ))
  else
    [ "$KEEP_ALIVE" = "true" ] || break
    say WAIT "scan selesai, container ditahan agar log tetap bisa dibaca"
    sleep infinity
  fi
done
