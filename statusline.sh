#!/bin/bash
# Claude Code Enhanced Status Line (low-fork edition, 2026-11-05)
# Cross-platform: macOS / Linux / Windows (Git Bash) / WSL
# Based on: https://dev.classmethod.jp/articles/less-than-greater-than-claude-code/
# Line 1: Model | Context | In/Cache/Out | Remaining | ETA | Compression
# Line 2: Burn rate | real Anthropic rate limits (5h / 7d windows)
#
# Requires Claude Code v2.1.132+ (context_window.total_input_tokens = current
# context occupancy, current_usage breakdown available; rate_limits present
# for subscription/Pro/Max sessions).
#
# Why this shape: on Windows (Git Bash / cygwin) every fork is expensive and
# a fork interrupted mid-handshake leaves an orphan bash stuck forever
# (1 thread, 0 CPU). The previous version forked 40-50 times per render and
# leaked ~100 orphans/day. This version forks exactly once (the jq call):
#   - stdin is read with the `read` builtin (with a timeout, never hangs)
#   - time is taken / formatted with printf '%(...)T' (builtin)
#   - all arithmetic and formatting happen inside the single jq program
#   - state is read/written with builtins, one file per session
#     (the old shared .sl_*.json files mixed numbers across sessions)

# jq may live in ~/bin, or in Scoop's shims on Windows (Git Bash does not always have them on PATH)
export PATH="$HOME/bin:$HOME/scoop/shims:$PATH"

STATE_DIR="$HOME/.claude/.sl"
US=$'\x1f'   # field separator: non-whitespace, so empty fields survive `read`

IFS= read -r -d '' -t 5 input
printf -v now '%(%s)T' -1

# --- Per-session state: "<start_ts> <cum_tokens> <last_occupancy> <compress_count>"
sid="unknown"
if [[ $input =~ \"session_id\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]]; then
  sid="${BASH_REMATCH[1]//[^A-Za-z0-9_-]/}"
fi
state_file="$STATE_DIR/$sid"
[[ -d $STATE_DIR ]] || mkdir -p "$STATE_DIR"

has=0 st_start=0 st_cum=0 st_tok=0 st_cnt=0
if [[ -f $state_file ]] && read -r a b c d < "$state_file" \
   && [[ "$a $b $c $d" =~ ^[0-9]+\ [0-9]+\ [0-9]+\ [0-9]+$ ]]; then
  has=1 st_start=$a st_cum=$b st_tok=$c st_cnt=$d
fi

# --- One jq call does everything. total_input_tokens is occupancy, not a
# cumulative counter, so consumption = sum of positive occupancy deltas.
# A large occupancy drop within the same session is a compaction.
out=$(jq -r \
  --argjson now "$now" --argjson has "$has" \
  --argjson start "$st_start" --argjson cum "$st_cum" \
  --argjson tok "$st_tok" --argjson cnt "$st_cnt" '
  def f1: (. * 10 | round) as $x | "\(($x / 10) | floor).\($x % 10)";
  def fmt: if . >= 1000000 then (. / 1000000 | f1) + "M"
           elif . >= 1000 then (. / 1000 | f1) + "k"
           else tostring end;
  def rep($n): if $n > 0 then . * $n else "" end;
  def color: if . >= 90 then "🔴" elif . >= 75 then "🟠"
             elif . >= 50 then "🟡" else "🟢" end;

  # used_percentage counts against the auto-compact window (400k by default on
  # a 1M model), not against context_window_size, and the window itself is not
  # passed. So work it out: the percentage is rounded, which leaves a range of
  # windows; take the model limit if it is in the range, else the roundest number.
  def window($cur; $pct; $ctx):
    if $pct <= 0 or $cur <= 0 then $ctx
    else ($cur * 100 / ($pct + 0.5)) as $lo
         | ($cur * 100 / ($pct - 0.5)) as $hi
         | if $ctx <= $hi then $ctx
           else ([(100000, 50000, 10000, 1000) as $step
                  | (($cur * 100 / $pct / $step | round) * $step)
                  | select(. >= $lo and . <= $hi)]
                 | first) // ($cur * 100 / $pct | round)
           end
    end;

  (.context_window.context_window_size // 200000) as $model_ctx
  | (.context_window.total_input_tokens // 0) as $cur
  | (.context_window.used_percentage // ($cur * 100 / $model_ctx) | round) as $pct
  | window($cur; $pct; $model_ctx) as $ctx
  | ([$ctx - $cur, 0] | max) as $rem
  | (if $has == 1 then
       ($cur - $tok) as $d
       | if $d >= 0 then {s: $start, cum: ($cum + $d), cnt: $cnt}
         else ([($tok / 5 | floor), 10000] | max) as $th
              | {s: $start, cum: $cum,
                 cnt: (if (0 - $d) >= $th then $cnt + 1 else $cnt end)}
         end
     else {s: $now, cum: $cur, cnt: 0} end) as $st
  | ($now - $st.s) as $el
  | (if $el > 10 and $st.cum > 0 then ($st.cum * 60 / $el | round) else 0 end) as $br
  | (if $br > 0 then ($rem * 60 / $br | round) else -1 end) as $eta
  | ([($pct / 10 | floor), 10] | min) as $fill
  | (.rate_limits.five_hour // {}) as $r5
  | (.rate_limits.seven_day // {}) as $r7
  | [
      "\($st.s) \($st.cum) \($cur) \($st.cnt)",
      ((.model.display_name // "Unknown")
       + (if ((.effort.level // "") | length) > 0
          then "｜" + (.effort.level | (.[0:1] | ascii_upcase) + .[1:])
          else "" end)),
      ($cur | fmt), ($ctx | fmt),
      (("█" | rep($fill)) + ("░" | rep(10 - $fill))),
      ($pct | tostring),
      (if $pct >= 90 then "🔴 Critical" elif $pct >= 70 then "🟠 Warning"
       elif $pct >= 50 then "🟡 Caution" else "🟢 Good" end),
      (.context_window.current_usage.input_tokens // 0 | fmt),
      (.context_window.current_usage.cache_read_input_tokens // 0 | fmt),
      (.context_window.current_usage.output_tokens // 0 | fmt),
      ($rem | fmt),
      (if $eta < 0 then "--"
       elif $eta >= 3600 then ($eta / 3600 | f1) + "h"
       elif $eta >= 60 then ($eta / 60 | round | tostring) + "min"
       else "\($eta)s" end),
      ($st.cnt | tostring),
      (if $br > 0 then ($br | fmt) + "/min" else "--" end),
      (($r5.used_percentage // -1) as $p | if $p >= 0 then "\($p | color) \($p)%" else "--" end),
      ($r5.resets_at // 0 | tostring),
      (($r7.used_percentage // -1) as $p | if $p >= 0 then "\($p | color) \($p)%" else "--" end),
      ($r7.resets_at // 0 | tostring)
    ] | join("\u001f")
' <<< "$input")

IFS="$US" read -r state model cur ctx bar pct perf cu_in cu_cache cu_out \
  rem eta cnt burn rl5 rl5_reset rl7 rl7_reset <<< "$out"

[[ -n $state ]] && printf '%s\n' "$state" > "$state_file"

# Reset time: local "MM/DD HH:MM" via the printf builtin (no date fork)
fmt_reset() {
  local -n _dst=$1
  _dst=""
  if [[ $2 =~ ^[0-9]+$ ]] && (( $2 > 0 )); then
    printf -v _dst ' (%(%m/%d %H:%M)T)' "$2"
  fi
}
r5="" r7=""
[[ $rl5 != "--" ]] && fmt_reset r5 "$rl5_reset"
[[ $rl7 != "--" ]] && fmt_reset r7 "$rl7_reset"

# Output (2 lines)
# ⬇/⚡/⬆ = latest API call: fresh input / cache read / output
# ⏱5h / 📅7d = real Anthropic rate-limit windows (subscription sessions)
printf "🤖 %s │ 📊 %s/%s %s %s%% %s │ ⬇ %s ⚡ %s ⬆ %s │ 💡 残%s │ ⏳ ~%s │ 🔄 %s回\n🔥 %s │ ⏱ 5h:%s │ 📅 7d:%s" \
  "${model:-Unknown}" "${cur:-0}" "${ctx:-0}" "$bar" "${pct:-0}" "$perf" \
  "${cu_in:-0}" "${cu_cache:-0}" "${cu_out:-0}" "${rem:-0}" "${eta:---}" "${cnt:-0}" \
  "${burn:---}" "${rl5:---}$r5" "${rl7:---}$r7"
