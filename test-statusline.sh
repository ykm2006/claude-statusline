#!/bin/bash
# Ad-hoc test harness for statusline.sh
# Simulates a sequence of renders with a fake HOME so real ~/.claude is untouched.
# State is one file per session: ~/.claude/.sl/<session_id>
#   "<start_ts> <cum_tokens> <last_occupancy> <compress_count>"
set -u
SCRIPT="$(cd "$(dirname "$0")" && pwd)/statusline.sh"
export HOME="$(mktemp -d)"
mkdir -p "$HOME/.claude"
fail=0

# WINDOW = the model's context window, COMPACT = the auto-compact window that used_percentage counts against
WINDOW=200000 COMPACT=200000
render() { # render <sid> <total_input> <in> <out> <cache_read> [effort]
  jq -n --arg sid "$1" --argjson ti "$2" --argjson in "$3" --argjson out "$4" --argjson cr "$5" --arg eff "${6-high}" --argjson w "$WINDOW" --argjson c "$COMPACT" '{
    session_id: $sid,
    model: { id: "claude-opus-4-8", display_name: "Opus 4.8" },
    context_window: {
      total_input_tokens: $ti,
      total_output_tokens: $out,
      context_window_size: $w,
      used_percentage: (if $c == 0 then null else ($ti * 100 / $c | round) end),
      remaining_percentage: (if $c == 0 then null else (100 - ($ti * 100 / $c | round)) end),
      current_usage: {
        input_tokens: $in, output_tokens: $out,
        cache_creation_input_tokens: 0, cache_read_input_tokens: $cr
      }
    },
    rate_limits: {
      five_hour: { used_percentage: 4, resets_at: 1780908600 },
      seven_day: { used_percentage: 25, resets_at: 1781100000 }
    }
  } + (if $eff == "" then {} else {effort: {level: $eff}} end)' | bash "$SCRIPT"
  echo ""
}

state() { # state <sid>
  local a b c d
  read -r a b c d < "$HOME/.claude/.sl/$1"
  echo "  cum=$b compress=$d"
}

check() { # check <label> <actual> <expected>
  if [[ $2 == "$3" ]]; then echo "  ok: $1"; else echo "  FAIL: $1 (got '$2', want '$3')"; fail=1; fi
}

field() { # field <sid> <n>: nth field (1 start, 2 cum, 3 tok, 4 cnt)
  awk -v n="$2" '{print $n}' "$HOME/.claude/.sl/$1"
}

echo "=== 1. new session A, used=50k (expect cum=50000, compress=0) ==="
render sessA 50000 1000 500 49000; state sessA
check cum "$(field sessA 2)" 50000; check compress "$(field sessA 4)" 0

echo "=== 2. session A grows to 80k (expect cum=80000) ==="
render sessA 80000 2000 1500 78000; state sessA
check cum "$(field sessA 2)" 80000

echo "=== 3. session A compaction to 30k (expect cum=80000, compress=1) ==="
render sessA 30000 500 200 29500; state sessA
check cum "$(field sessA 2)" 80000; check compress "$(field sessA 4)" 1

echo "=== 4. session A grows to 45k (expect cum=95000, compress=1) ==="
render sessA 45000 1000 800 44000; state sessA
check cum "$(field sessA 2)" 95000; check compress "$(field sessA 4)" 1

echo "=== 5. burn rate: backdate session start by 600s (expect a /min value) ==="
read -r ts cum tok cnt < "$HOME/.claude/.sl/sessA"
printf '%d %d %d %d\n' $((ts - 600)) "$cum" "$tok" "$cnt" > "$HOME/.claude/.sl/sessA"
out=$(render sessA 45000 1000 800 44000); echo "$out"
[[ $out == *"/min"* ]] && echo "  ok: burn rate shown" || { echo "  FAIL: burn rate missing"; fail=1; }

echo "=== 6. new session B, used=10k (expect cum=10000, compress=0; sessions are independent) ==="
render sessB 10000 800 300 9200; state sessB
check cum "$(field sessB 2)" 10000; check compress "$(field sessB 4)" 0
check "sessA untouched" "$(field sessA 2)" 95000

echo "=== 7. small rewind within session B: 10k -> 9k (expect NO compress, cum stays 10000) ==="
render sessB 9000 100 50 8900; state sessB
check cum "$(field sessB 2)" 10000; check compress "$(field sessB 4)" 0

echo "=== 8. effort shown after the model name (none -> model name only) ==="
out=$(render sessC 1000 100 50 900 high); echo "$out"
[[ $out == *"Opus 4.8｜High"* ]] && echo "  ok: effort shown" || { echo "  FAIL: effort missing"; fail=1; }
out=$(render sessD 1000 100 50 900 ""); echo "$out"
[[ $out == *"Opus 4.8 │"* ]] && echo "  ok: no effort -> model only" || { echo "  FAIL: unexpected effort"; fail=1; }

echo "=== 9. auto-compact window below the model limit (1M model, 400k window) ==="
has() { [[ $2 == *"$3"* ]] && echo "  ok: $1" || { echo "  FAIL: $1 (want '$3')"; fail=1; }; }
WINDOW=1000000 COMPACT=400000
out=$(render sessE 364300 2 283 363100); echo "$out"
has "limit" "$out" "364.3k/400.0k"; has "percentage" "$out" " 91% 🔴 Critical"; has "remaining" "$out" "残35.7k"
out=$(render sessF 35000 2 283 34000); has "limit early in a session" "$out" "35.0k/400.0k"
COMPACT=550000; out=$(render sessG 300000 2 283 299000); has "another window" "$out" "300.0k/550.0k"
COMPACT=1000000; out=$(render sessH 364300 2 283 363100); has "full window" "$out" "364.3k/1.0M"; has "full percentage" "$out" " 36% 🟢 Good"

echo "=== 10. no used_percentage (start of a session, just after a compaction) -> the model limit ==="
COMPACT=0; out=$(render sessI 0 0 0 0); has "zero" "$out" "0/1.0M"
out=$(render sessJ 364300 2 283 363100); has "percentage from the model limit" "$out" " 36% 🟢 Good"

rm -rf "$HOME"
if (( fail )); then echo "FAILED"; exit 1; else echo "ALL OK"; fi
