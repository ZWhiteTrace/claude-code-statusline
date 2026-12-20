#!/bin/bash
# Claude Code Statusline v2 — auto-adapts for cloud (Claude) vs local (Ollama)
# Git file stats cached to /tmp to avoid slow git calls in large repos

# Force UTF-8 locale so ${#var} and wc -m count codepoints (not bytes)
export LC_ALL="${LC_ALL:-en_US.UTF-8}" LANG="${LANG:-en_US.UTF-8}"

input=$(cat)

# === Extract all fields in ONE jq call (vs 20+ before) ===
# Uses @sh to emit shell-escaped assignments, then eval into current shell.
# Safe because input is trusted (Claude Code's own JSON), and @sh escapes values.
JQ_OUT=$(echo "$input" | jq -r '@sh "
MODEL=\(.model.display_name // .model.id // "?")
VERSION=\(.version // "")
AGENT=\(.agent.name // "")
WORKTREE_NAME=\(.worktree.name // "")
WORKTREE_BRANCH=\(.worktree.branch // "")
CTX_PCT=\((.context_window.used_percentage // 0) | floor)
LINES_ADD=\(.cost.total_lines_added // 0)
LINES_DEL=\(.cost.total_lines_removed // 0)
CWD=\(.workspace.current_dir // "")
CACHE_CREATE=\(.context_window.current_usage.cache_creation_input_tokens // 0)
CACHE_READ=\(.context_window.current_usage.cache_read_input_tokens // 0)
INPUT_TOKENS=\(.context_window.current_usage.input_tokens // 0)
OUT_TOKENS=\(.context_window.current_usage.output_tokens // 0)
TOTAL_IN=\(.context_window.total_input_tokens // 0)
TOTAL_OUT=\(.context_window.total_output_tokens // 0)
FIVE_H_PCT=\(.rate_limits.five_hour.used_percentage // "")
FIVE_H_RESET=\(.rate_limits.five_hour.resets_at // "")
SEVEN_D_PCT=\(.rate_limits.seven_day.used_percentage // "")
SEVEN_D_RESET=\(.rate_limits.seven_day.resets_at // "")
COST=\(.cost.total_cost_usd // 0)
DURATION_MS=\(.cost.total_duration_ms // 0)
API_DURATION_MS=\(.cost.total_api_duration_ms // 0)
SPEND_PCT=\(.rate_limits.spend_limit.used_percentage // "")
SPEND_RESET=\(.rate_limits.spend_limit.resets_at // "")
EXCEEDS_200K=\(.exceeds_200k_tokens // false)
EFFORT=\(.effort.level // "")
FAST_MODE=\(.fast_mode // false)
THINKING=\(if .thinking.enabled == false then "false" else "true" end)
REPO_NAME=\(.workspace.repo.name // "")
GIT_WORKTREE=\(.workspace.git_worktree // "")
PR_NUM=\(if (.pr.number // 0) > 0 then (.pr.number | tostring) else "" end)
PR_STATE=\(.pr.review_state // "")
PR_KIND=\(.pr.kind // "")
PC_PRESENT=\(if .prompt_cache then 1 else 0 end)
PC_OBSERVED=\(.prompt_cache.caching_observed // false)
PC_WARM=\(.prompt_cache.warm // false)
PC_TTL=\(.prompt_cache.ttl // "")
PC_EXPIRES=\(.prompt_cache.expires_at // "")
PC_HIT=\(if .prompt_cache.hit_ratio == null then "" else (.prompt_cache.hit_ratio * 100 | floor) end)
PC_MISSES=\(.prompt_cache.misses // 0)
PC_REBUILDS=\(.prompt_cache.expected_rebuilds // 0)
PC_RECACHE=\(.prompt_cache.recache_tokens_if_cold // "")
PC_CAUSE=\((try (.prompt_cache.last_miss_cause.causes) catch null) | if type == "array" then join(",") else "" end)
"' 2>&1)
JQ_EXIT=$?

# Debug mode: STATUSLINE_DEBUG=1 prints jq output to stderr
[ -n "$STATUSLINE_DEBUG" ] && echo "---JQ OUTPUT---" >&2 && echo "$JQ_OUT" >&2 && echo "---" >&2

# Fallback: if jq failed, print minimal error line instead of broken statusline
if [ $JQ_EXIT -ne 0 ]; then
  echo "[statusline jq error] ${JQ_OUT:0:120}"
  exit 0
fi

eval "$JQ_OUT"

# === Colors ===
# Real ESC bytes, not the literal two-character sequence "\033". With the literal
# form every line had to be emitted through `echo -e` / `printf %b`, and those
# also expand escapes inside payload-supplied strings. A git worktree directory
# named `aa\nbb` then split line 4 into two and broke the exactly-four-lines
# contract; `aa\cbb` truncated the output entirely. (git rejects such *branch*
# names, but a worktree directory name allows them.)
RST=$'\033[0m'; DIM=$'\033[2m'
GRN=$'\033[32m'; YLW=$'\033[33m'; RED=$'\033[31m'; CYN=$'\033[36m'; MAG=$'\033[35m'

# === Helper: context bar ===
bar() {
  local pct=$1 width=5
  local filled=$(( pct * width / 100 ))
  local empty=$(( width - filled ))
  local b=""
  for ((i=0; i<filled; i++)); do b+="█"; done
  for ((i=0; i<empty; i++)); do b+="░"; done
  echo "$b"
}

# === Helper: format duration ===
fmt_dur() {
  local sec=$(( $1 / 1000 ))
  if [ $sec -lt 60 ]; then echo "${sec}s"
  elif [ $sec -lt 3600 ]; then echo "$(( sec / 60 ))m$(( sec % 60 ))s"
  elif [ $sec -lt 86400 ]; then echo "$(( sec / 3600 ))h$(( sec % 3600 / 60 ))m"
  else echo "$(( sec / 86400 ))d$(( sec % 86400 / 3600 ))h"
  fi
}

# === Helper: format reset countdown ===
fmt_reset() {
  local reset_epoch=$1
  [ -z "$reset_epoch" ] || [ "$reset_epoch" = "null" ] && { echo "?"; return; }
  local diff=$(( reset_epoch - $(date +%s) ))
  [ $diff -le 0 ] && { echo "now"; return; }
  if [ $diff -lt 3600 ]; then echo "$(( diff / 60 ))m"
  elif [ $diff -lt 86400 ]; then echo "$(( diff / 3600 ))h$(( diff % 3600 / 60 ))m"
  else echo "$(( diff / 86400 ))d$(( diff % 86400 / 3600 ))h"
  fi
}

# === Helper: color by percentage (returns colored string) ===
cpct() {
  local pct=$1 c
  if   [ "$pct" -ge 80 ]; then c=$RED
  elif [ "$pct" -ge 50 ]; then c=$YLW
  else c=$GRN
  fi
  # Colour goes through %s, never into the format string: a format string built
  # from data is a bug waiting for the first value containing a percent sign.
  printf '%s%s%%%s' "$c" "$pct" "$RST"
}

# === Helper: truncate long branch name (keeps prefix + suffix) ===
trunc_branch() {
  local b="$1" max=${2:-24}
  local len=${#b}
  [ $len -le $max ] && { echo "$b"; return; }
  if [[ "$b" == */* ]]; then
    local prefix="${b%%/*}"
    local rest="${b#*/}"
    local tail_len=$(( max - ${#prefix} - 2 ))
    if [ $tail_len -gt 5 ]; then
      echo "${prefix}/…${rest: -$tail_len}"
      return
    fi
  fi
  local head_len=$(( max / 2 ))
  local tail_len=$(( max - head_len - 1 ))
  echo "${b:0:$head_len}…${b: -$tail_len}"
}

# === Helper: truncate long repo name (middle ellipsis) ===
trunc_repo() {
  local r="$1" max=${2:-20}
  local len=${#r}
  [ $len -le $max ] && { echo "$r"; return; }
  local head_len=$(( max / 2 ))
  local tail_len=$(( max - head_len - 1 ))
  echo "${r:0:$head_len}…${r: -$tail_len}"
}

# === Helper: compact model name (Opus 4.6 (1M) -> O4.6·1M) ===
compact_model() {
  local m="$1" ctx=""
  [[ "$m" == *"(1M)"* ]] && ctx="·1M"
  if [[ "$m" =~ ^([A-Za-z])[A-Za-z]+\ ([0-9.]+) ]]; then
    echo "${BASH_REMATCH[1]}${BASH_REMATCH[2]}${ctx}"
  else
    echo "$m"
  fi
}

# === Helper: visible length (strip ANSI, count codepoints + wide-char compensation) ===
# Wide (2 display columns, 1 codepoint) chars that the builders emit THEMSELVES.
# visible_len and clamp_line both read this list, so those two cannot disagree.
#
# It does NOT cover wide characters arriving in payload strings — a repo, branch,
# worktree or agent name in CJK is counted as one column per character and the
# line overruns silently (measured: a 9-character Chinese repo name overshoots by
# 5 columns). Handling that needs a real East Asian Width table rather than a
# glyph list, which is why the subagent status line hands its measuring to perl.
# skipped: full East Asian Width handling here, add when a repo/branch/worktree
# name in CJK actually causes a visible wrap — the cost is a perl fork on a hot
# path, and this user's repo and branch names are ASCII.
#
# The literals below are checked: ⚡ U+26A1 and 🌿 U+1F33F are the only EAW=W
# glyphs the builders produce. ✓ ✗ ⟳ ░ are Neutral; █ │ · … → are Ambiguous, which
# this script (like the terminals it targets) renders as one column.
WIDE_CHARS='🌿⚡'

visible_len() {
  local s stripped i ch
  s=$(sed $'s/\x1b\\[[0-9;]*m//g' <<<"$1")
  stripped="$s"
  for ((i = 0; i < ${#WIDE_CHARS}; i++)); do
    ch="${WIDE_CHARS:$i:1}"
    stripped="${stripped//"$ch"/}"
  done
  # length + one extra column per wide char
  echo $(( ${#s} + ${#s} - ${#stripped} ))
}

# === Helper: compact effort level (xhigh -> X) ===
compact_effort() {
  case "$1" in
    low)    echo "l" ;;
    medium) echo "m" ;;
    high)   echo "h" ;;
    xhigh)  echo "X" ;;
    max)    echo "M" ;;
    *)      echo "$1" ;;
  esac
}

# === Helper: safety-net truncation when max degradation still overruns budget ===
# Strips ANSI (loses color) and truncates to BUDGET-1 + ellipsis. Prevents
# terminal-side wrap/truncation at the cost of losing color on extreme-narrow panes.
clamp_line() {
  local line=$1 budget=$2
  [ "$budget" -lt 4 ] && { echo "$line"; return; }
  if [ "$(visible_len "$line")" -le "$budget" ]; then
    echo "$line"
    return
  fi
  local plain
  plain=$(sed $'s/\x1b\\[[0-9;]*m//g' <<<"$line")
  # Truncate by DISPLAY width, not by codepoint count. Slicing N codepoints of a
  # string holding W wide chars yields N+W columns, so a codepoint slice sized to
  # the budget still overruns it — by exactly the number of wide chars kept.
  local out="" w=0 ch cw i
  for ((i = 0; i < ${#plain}; i++)); do
    ch="${plain:$i:1}"
    cw=1
    [[ "$WIDE_CHARS" == *"$ch"* ]] && cw=2
    [ $(( w + cw )) -gt $(( budget - 1 )) ] && break
    out+="$ch"
    w=$(( w + cw ))
  done
  echo "${out}…"
}

# === Helper: format token count ===
fmt_tok() {
  local t=$1
  [ -z "$t" ] || [ "$t" = "null" ] || [ "$t" = "0" ] && { echo "0"; return; }
  if [ "$t" -ge 1000000 ]; then printf "%.1fM" "$(echo "scale=1; $t / 1000000" | bc 2>/dev/null)"
  elif [ "$t" -ge 1000 ]; then printf "%.1fK" "$(echo "scale=1; $t / 1000" | bc 2>/dev/null)"
  else echo "$t"
  fi
}

# === Git info (branch + repo = fast, file stats = cached) ===
BRANCH="" REPO="" GIT_STATS=""
if git rev-parse --git-dir > /dev/null 2>&1; then
  BRANCH=$(git branch --show-current 2>/dev/null)
  # workspace.repo.name is parsed by CC from the origin remote — free, no fork.
  # It is absent without an origin remote, so keep the git call as the fallback.
  if [ -n "$REPO_NAME" ]; then
    REPO="$REPO_NAME"
  else
    REPO=$(basename "$(git rev-parse --show-toplevel 2>/dev/null)")
  fi

  # Git file stats: cache for 30 seconds + lock to handle 10+ concurrent sessions
  GIT_HASH=$(echo "$CWD" | md5 -q 2>/dev/null || echo "$CWD" | md5sum 2>/dev/null | cut -d' ' -f1)
  GIT_CACHE="/tmp/claude-statusline-git-${GIT_HASH}"
  GIT_LOCK="/tmp/claude-statusline-git-${GIT_HASH}.lock"
  CACHE_AGE=999
  [ -f "$GIT_CACHE" ] && CACHE_AGE=$(( $(date +%s) - $(stat -f%m "$GIT_CACHE" 2>/dev/null || stat -c%Y "$GIT_CACHE" 2>/dev/null || echo 0) ))

  if [ "$CACHE_AGE" -ge 30 ] && ! [ -f "$GIT_LOCK" ]; then
    # Lock: prevent concurrent git calls from multiple sessions
    touch "$GIT_LOCK" 2>/dev/null
    GIT_M=$(git diff --name-only 2>/dev/null | wc -l | tr -d ' ')
    GIT_A=$(git ls-files --others --exclude-standard 2>/dev/null | wc -l | tr -d ' ')
    # Commits that exist only on this machine. Purely local — it compares two
    # local refs and needs no network, so it is always accurate.
    #
    # Deliberately NOT paired with "behind": origin/* only moves on fetch, pull
    # or push, so a behind count reports the state at the last fetch, not the
    # state now. Displayed permanently it would read as an all-clear the script
    # cannot actually give, and would invite skipping the `git fetch` that the
    # shared-file workflow depends on. Missing information beats false comfort.
    # '@{u}..HEAD' is quoted: unquoted, the braces read as a brace expansion to
    # both the shell's eye and shellcheck's (SC1083).
    GIT_AHEAD=$(git rev-list --count '@{u}..HEAD' 2>/dev/null || echo 0)
    # Cache the NUMBERS, never the rendered string. A cache holding rendered
    # output outlives the code that rendered it: when the colour constants moved
    # from the literal "\033" to real ESC bytes, entries written by the previous
    # version were printed verbatim as `\033[33m1M\033[0m` and measured as seven
    # visible characters each, which pushed line 4 over budget and silently
    # dropped the version segment.
    echo "$GIT_M $GIT_A $GIT_AHEAD" > "$GIT_CACHE"
    rm -f "$GIT_LOCK" 2>/dev/null
  fi

  _gm=""; _ga=""; _gahead=""
  if [ -f "$GIT_CACHE" ]; then
    # A two-field entry is one written before the ahead count existed; the third
    # variable simply stays empty and the segment is skipped.
    read -r _gm _ga _gahead < "$GIT_CACHE" 2>/dev/null
    # Reject anything that is not integers — that is an entry written by the
    # pre-change version, in the rendered-string format.
    case "${_gm}:${_ga}:${_gahead}" in
      *[!0-9:]*) _gm=""; _ga=""; _gahead="" ;;
    esac
  fi
  if [ -n "$_gm" ] && [ "$_gm" -gt 0 ] 2>/dev/null; then
    GIT_STATS="${YLW}${_gm}M${RST}"
  fi
  if [ -n "$_ga" ] && [ "$_ga" -gt 0 ] 2>/dev/null; then
    [ -n "$GIT_STATS" ] && GIT_STATS="${GIT_STATS} "
    GIT_STATS="${GIT_STATS}${GRN}${_ga}A${RST}"
  fi
  # Shown only when non-zero, and absent entirely without an upstream — a repo
  # with no remote at all is a different problem, tracked elsewhere.
  if [ -n "$_gahead" ] && [ "$_gahead" -gt 0 ] 2>/dev/null; then
    [ -n "$GIT_STATS" ] && GIT_STATS="${GIT_STATS} "
    GIT_STATS="${GIT_STATS}${YLW}↑${_gahead}${RST}"
  fi
fi

# === Context colour ===
# Since Claude Code 2.1.336 used_percentage counts against the auto-compact
# window, like /context, not against context_window_size: it says how close
# compaction is. The auto-compact window is not in the payload, and on most 1M
# models it defaults to about 400K, so percentage × window overstates the size
# (measured: 142K tokens read as 35% of 1M). The size comes from
# total_input_tokens, as the changelog advises.
# Both count: 50% / 80% means compaction is near; 300K is where handing off to a
# new session starts to pay, 500K where it clearly does. The more severe of the
# two rules wins. ↻ marks the absolute rule only.
CTX_USED=$TOTAL_IN
if [ "$CTX_USED" -ge 1000 ]; then CTX_TOK="$(( CTX_USED / 1000 ))K"; else CTX_TOK="$CTX_USED"; fi
CTX_SEVERITY=0; CTX_MARK=""
[ "$CTX_PCT" -ge 50 ] && CTX_SEVERITY=1
[ "$CTX_PCT" -ge 80 ] && CTX_SEVERITY=2
if [ "$CTX_USED" -ge 500000 ]; then
  CTX_SEVERITY=2; CTX_MARK="↻"
elif [ "$CTX_USED" -ge 300000 ]; then
  [ "$CTX_SEVERITY" -lt 1 ] && CTX_SEVERITY=1
  CTX_MARK="↻"
fi
case $CTX_SEVERITY in
  2) CTX_COLOR=$RED ;;
  1) CTX_COLOR=$YLW ;;
  *) CTX_COLOR=$GRN ;;
esac
CTX_SEG="${CTX_COLOR}${CTX_PCT}%${CTX_MARK}${RST}"

# === Cache hit rate ===
# Fallback: derived from the LAST response only, and it counts subagent traffic
# the same as main-conversation traffic.
CACHE_TOTAL=$(( CACHE_CREATE + CACHE_READ + INPUT_TOKENS ))
if [ "$CACHE_TOTAL" -gt 0 ]; then CACHE_HIT=$(( CACHE_READ * 100 / CACHE_TOTAL ))
else CACHE_HIT=0
fi
# Preferred: CC's own figure (v2.1.251+). Computed across the whole session and
# scoped to the main conversation, so it tracks actual spend rather than the
# last request's luck. Absent before the first API response of a session.
if [ "$PC_PRESENT" = "1" ] && [ -n "$PC_HIT" ]; then
  CACHE_HIT=$PC_HIT
fi

# === Helper: compact a cache-miss cause name ===
compact_cause() {
  case "${1%%,*}" in
    tools_changed)         echo "tools" ;;
    system_prompt_changed) echo "sysprompt" ;;
    ttl_expired_5m)        echo "ttl5m" ;;
    ttl_expired_1h)        echo "ttl1h" ;;
    likely_server_side)    echo "server" ;;
    *)                     echo "${1%%,*}" ;;
  esac
}

# === API wait percentage ===
API_WAIT_PCT=""
if [ "$DURATION_MS" -gt 0 ] && [ "$API_DURATION_MS" -gt 0 ]; then
  API_WAIT_PCT="$(( API_DURATION_MS * 100 / DURATION_MS ))%"
fi

# ══════════════════════════════════════════════════════════════
# LINE 1: Model + Repo:Branch + Context bar (progressive degradation)
# ══════════════════════════════════════════════════════════════
[ "$STATUSLINE_SHORT_MODEL" = "1" ] && MODEL="${MODEL// context/}"

# Terminal width detection.
#
# Claude Code captures the script's stdout instead of wiring it to the terminal,
# so width probes that go through stdout cannot see the real pane. CC sets
# COLUMNS/LINES itself before each run and the docs name them as the source to
# read, so $COLUMNS is authoritative.
#
# Two probes were removed after measuring a real 2.1.278 payload:
#   - .terminal.width: no such field exists in the payload (confirmed against a
#     live capture and the documented field list). `// 0` made it always 0, so
#     it never won and every run fell through it.
#   - tput cols: ncurses answers from $COLUMNS when it is in the env, so tput
#     just echoes back what we already have — one fork for zero information.
#     Without COLUMNS it would report the non-TTY default instead of the pane.
# `stty size </dev/tty` bypasses the captured stdout and does work in some
# terminals, but measured empty under CC, so it stays only as a fallback and is
# probed lazily — the common path now forks no subprocess at all.
ACTUAL_COLS=0
if [ -n "$COLUMNS" ] && [ "$COLUMNS" -ge 10 ] && [ "$COLUMNS" -le 1000 ] 2>/dev/null; then
  ACTUAL_COLS=$COLUMNS
fi

STTY_COLS=""
STTY_PROBED=""
if [ "$ACTUAL_COLS" = "0" ]; then
  STTY_PROBED=1
  # Wrap in { ... } 2>/dev/null so redirection errors from </dev/tty are swallowed
  # in headless environments (CI, Docker without -t) where /dev/tty is absent.
  STTY_COLS=$({ stty size </dev/tty 2>/dev/null; } 2>/dev/null | awk '{print $2}')
  if [ -n "$STTY_COLS" ] && [ "$STTY_COLS" -ge 10 ] && [ "$STTY_COLS" -le 1000 ] 2>/dev/null; then
    ACTUAL_COLS=$STTY_COLS
  fi
fi

[ "$ACTUAL_COLS" = "0" ] && ACTUAL_COLS=80

# Soft cap via STATUSLINE_MAX_WIDTH (only when actual wider than cap)
if [ -n "$STATUSLINE_MAX_WIDTH" ] && [ "$STATUSLINE_MAX_WIDTH" -gt 0 ] && [ "$ACTUAL_COLS" -gt "$STATUSLINE_MAX_WIDTH" ]; then
  COLS=$STATUSLINE_MAX_WIDTH
else
  COLS=$ACTUAL_COLS
fi

# Chrome padding: CC's statusline render area has L+R padding that eats cols.
# Observed ~4-5 cols eaten (stty reports 39 but render truncates at ~34).
# Tunable via STATUSLINE_CHROME_PAD env.
CHROME_PAD=${STATUSLINE_CHROME_PAD:-5}
BUDGET=$(( COLS - CHROME_PAD ))
L1_BUDGET=$BUDGET

# Diagnosis log (only when STATUSLINE_DEBUG=1) — uses cached probes, no extra subprocess
if [ -n "$STATUSLINE_DEBUG" ]; then
  {
    # STTY_PROBE distinguishes "COLUMNS won, stty never ran" from "stty ran and
    # came back empty" — the previous label printed the same text for both.
    _stty_state="notprobed"
    [ -n "${STTY_PROBED:-}" ] && _stty_state="${STTY_COLS:-empty}"
    echo "$(date +%H:%M:%S) stty=$_stty_state COLUMNS=${COLUMNS:-unset} ACTUAL=$ACTUAL_COLS MAX=${STATUSLINE_MAX_WIDTH:-unset} PAD=$CHROME_PAD -> COLS=$COLS BUDGET=$BUDGET"
  } >> /tmp/statusline-diag.log 2>/dev/null
fi

# === CHROME_PAD calibration mode ===
# CC renders the status line inside a padded box, so the usable width is narrower
# than $COLUMNS by a fixed number of columns. That difference cannot be read from
# the payload, so it has to be measured once per terminal setup.
#
# Usage:  touch ~/.claude/.statusline-ruler   → the status line becomes a ruler
#         read off the last digit still visible, multiply by 10
#         rm ~/.claude/.statusline-ruler      → back to normal
if [ -f "$HOME/.claude/.statusline-ruler" ]; then
  # Marks every 10th column. Past 90 the marks continue as letters rather than
  # wrapping back to 0-9: a bare "2" would be ambiguous between column 20 and
  # column 120, which is exactly the range this measurement cares about.
  _rule=""
  for ((_i = 1; _i <= ACTUAL_COLS; _i++)); do
    if [ $((_i % 10)) -eq 0 ]; then
      _n=$(( _i / 10 ))
      if [ "$_n" -le 9 ]; then
        _rule+="$_n"
      else
        _rule+=$(printf "\\$(printf '%03o' $(( 87 + _n )))")   # 10->a, 11->b, ...
      fi
    else
      _rule+="."
    fi
  done
  # Second ruler, exactly BUDGET wide. Claude Code truncates an over-long line
  # and appends its own ellipsis, so this one ending in "]" rather than in that
  # ellipsis is the proof that the current padding fits.
  _check=""
  for ((_i = 1; _i <= BUDGET - 1; _i++)); do
    if [ $((_i % 10)) -eq 0 ]; then
      _n=$(( _i / 10 ))
      if [ "$_n" -le 9 ]; then _check+="$_n"; else _check+=$(printf "\\$(printf '%03o' $(( 87 + _n )))"); fi
    else
      _check+="="
    fi
  done
  _check+="]"

  echo "$_rule"
  echo "$_check"
  echo "line1 = COLUMNS ($ACTUAL_COLS). Its last visible mark is the real usable width."
  echo "line2 = current BUDGET ($BUDGET). It must end in ] — if it ends in an ellipsis, CHROME_PAD is too small."
  exit 0
fi

# Build L1 at a given degradation level (0=full, 5=most compact).
# Order: least lossy first — strip decorations before sacrificing signal.
#   L1: Ctx label+suffix (pure decoration, no info loss)
#   L2: Branch trunc 24→16 (mid-branch ellipsis, small loss)
#   L3: Effort abbreviated (xhigh → X, small loss)
#   L4: Model compact (Opus 4.6 (1M) → O4.6·1M, medium loss)
#   L5: Drop repo name (can be inferred from CWD, largest loss)
# The 200k marker and the mode flags are never dropped — they are the only
# signals on this line that the rest of the status line cannot imply.
build_l1() {
  local level=$1
  # rmax starts at 32, not at the old fixed 20. That 20 was chosen when the line
  # had ~70 columns to work with; with the budget now measured rather than
  # guessed there is room for a full repository name, and truncating one that
  # fits is the same kind of loss as the hard-coded width cap this replaced.
  # It still drops back to 20 as soon as the ladder starts compressing.
  local m="$MODEL" bmax=24 rmax=32 show_repo=1 ctx_verbose=1 eff_full=1
  [ $level -ge 1 ] && ctx_verbose=0
  [ $level -ge 2 ] && { bmax=16; rmax=20; }
  [ $level -ge 3 ] && eff_full=0
  [ $level -ge 4 ] && m=$(compact_model "$MODEL")
  [ $level -ge 5 ] && show_repo=0

  # Model segment: name + effort + mode flags. A flag is rendered only when the
  # state differs from the default, so an ordinary session spends no columns on
  # them and an unusual one is impossible to miss.
  local mseg="$m"
  if [ -n "$EFFORT" ]; then
    if [ $eff_full -eq 1 ]; then
      mseg="${mseg}${DIM}·${EFFORT}${RST}"
    else
      mseg="${mseg}${DIM}·$(compact_effort "$EFFORT")${RST}"
    fi
  fi
  [ "$FAST_MODE" = "true" ] && mseg="${mseg}${YLW}⚡${RST}"
  # Abbreviated rather than dropped: thinking being off is an unusual state and
  # is worth two columns even on a narrow pane. Left at full width it was the
  # one segment with no rung to shrink it, which forced clamp_line — and that
  # strips the colour off the entire line — at 40 and 41 columns.
  if [ "$THINKING" = "false" ]; then
    if [ $eff_full -eq 1 ]; then
      mseg="${mseg}${DIM}·nothink${RST}"
    else
      mseg="${mseg}${DIM}·nt${RST}"
    fi
  fi

  # Build repo and branch together so dropping the repo does not leave the
  # branch's ":" separator dangling off the model segment ("[O5·X]:main").
  local loc=""
  [ $show_repo -eq 1 ] && [ -n "$REPO" ] && loc="$(trunc_repo "$REPO" "$rmax")"
  if [ -n "$BRANCH" ]; then
    if [ -n "$loc" ]; then
      loc="${loc}${DIM}:$(trunc_branch "$BRANCH" "$bmax")${RST}"
    else
      loc="${DIM}$(trunc_branch "$BRANCH" "$bmax")${RST}"
    fi
  fi

  local L="[${mseg}]"

  # Position matters more than the ladder here. Appending this at the end of the
  # line put it first in the firing line of clamp_line, which cuts from the right
  # — so the marker disappeared exactly when the pane was tightest. Sitting right
  # after the model segment it survives every truncation.
  #
  # NOT a pricing boundary: Claude 4.6 and later bill the whole 1M window at the
  # standard rate ("a 900k-token request is billed at the same per-token rate as
  # a 9k-token request"). It marks the long-context mode — what /usage attributes
  # as the `long_context` behaviour when explaining where plan usage went. A mode
  # indicator, not an alarm, and coloured as one. The percentage cannot reveal it,
  # counting against the auto-compact window, and the token count beside it is
  # the first thing the ladder drops.
  if [ "$EXCEEDS_200K" = "true" ]; then
    if [ $level -ge 6 ]; then
      L="${L} ${YLW}!${RST}"
    else
      L="${L} ${YLW}200k+${RST}"
    fi
  fi

  [ -n "$loc" ] && L="${L} ${loc}"
  if [ $ctx_verbose -eq 1 ]; then
    L="${L} │ Ctx: ${CTX_SEG} $(bar "$CTX_PCT") ${CTX_TOK}"
  else
    L="${L} │ ${CTX_SEG}$(bar "$CTX_PCT")"
  fi
  echo "$L"
}

# Pick lowest degradation level that fits budget
for _level in 0 1 2 3 4 5 6; do
  L1=$(build_l1 $_level)
  LEN=$(visible_len "$L1")
  [ "$LEN" -le "$L1_BUDGET" ] && break
done
L1=$(clamp_line "$L1" "$L1_BUDGET")

# Cost formatting (used on L2)
COST_FMT=$(printf '$%.2f' "$COST")
[ "$COST" = "0" ] || [ "$COST" = "0.0" ] && COST_FMT="${GRN}\$0.00${RST}"

# === Per-model weekly limits and usage credits (not in the payload) ===
# The payload's rate_limits carries five_hour / seven_day / spend_limit only. A
# plan with a per-model weekly allowance (Fable on Max/Ultra, 2026-11) has a second
# weekly limit the payload never mentions: the overall 7d can read well under 100%
# while Fable's own allowance is used up and further Fable requests draw on credits.
# Claude Code keeps the /api/oauth/usage response it fetches in ~/.claude.json as
# cachedUsageUtilization. That is an undocumented internal cache, hence:
#   - any failure (no file, another shape, a jq error) shows nothing extra
#   - the cached account must be the signed-in one, as Claude Code requires
#   - an entry whose resets_at has passed is dropped, like the payload's windows
#   - past USAGE_STALE_AFTER the age is shown, so a figure that stopped updating
#     cannot pass for a live one
# Claude Code only refetches this when something asks for usage — /usage, the
# model picker, an SDK get_usage — not on a timer (measured on 2.1.328: one write
# in 40 idle minutes, and that one was a manual `claude -p /usage`). It also stops
# trusting the cache after an hour for its own decisions. That cutoff is not
# copied here: these windows are fixed weeks, so within one the percentage only
# rises and an old figure is a floor, not an all-clear. It stays, with its age,
# until its window resets. Credits carry no reset time and count per month, so
# those are dropped after USAGE_CREDIT_MAX_AGE instead.
# usage-refresh.sh (in this repo) keeps it fresh on a schedule; it calls no model.
# skipped: CLAUDE_CONFIG_DIR (moves the file), add when someone uses it —
# STATUSLINE_USAGE_FILE points the script at another path meanwhile.
USAGE_FILE="${STATUSLINE_USAGE_FILE:-$HOME/.claude.json}"
USAGE_STALE_AFTER=1200
USAGE_CREDIT_MAX_AGE=86400
USAGE_AGE="" SCOPED="" CREDIT_USED="" CREDIT_LIMIT="" CREDIT_EXP="" CREDIT_CUR=""
if [ -f "$USAGE_FILE" ]; then
  USAGE_OUT=$(jq -r --argjson now "$(date +%s)" --argjson credit_max_age "$USAGE_CREDIT_MAX_AGE" '
    def epoch: if type == "string"
      then (sub("\\.[0-9]+"; "") | sub("(\\+00:00|Z)$"; "Z") | try fromdateiso8601 catch null)
      else null end;
    def obj: if type == "object" then . else {} end;
    def int: if type == "number" then floor else null end;
    (.cachedUsageUtilization | obj) as $c
    | select(($c.fetchedAtMs | type) == "number")
    | select((.oauthAccount | obj | .accountUuid | type) == "string"
             and $c.accountUuid == .oauthAccount.accountUuid)
    | ($now - $c.fetchedAtMs / 1000 | floor) as $age
    | select($age >= 0)
    | ($c.utilization | obj) as $u
    | ([ $u.limits | if type == "array" then .[] else empty end
         | select(type == "object" and .kind == "weekly_scoped" and (.percent | type) == "number")
         | { name: ((.scope | obj | (.model | obj | .display_name) // (.surface | obj | .display_name) // "")
                    | if type == "string" then ascii_downcase | gsub("[^a-z0-9.]"; "") else "" end),
             pct: ([.percent, 0] | max | floor),
             reset: (.resets_at | epoch | int) }
         | select(.reset == null or .reset > $now)
         | "\(if .name == "" then "scoped" else .name end) \(.pct) \(.reset // "")" ]
       | join(";")) as $scoped
    | ($u.spend | obj) as $s
    | ($s.used | obj) as $used | ($s.limit | obj) as $limit
    | (($used.exponent // 2) | int) as $exp
    | (($used.currency // "") | if type == "string" and test("^[A-Z]{3}$") then . else "" end) as $cur
    | (if $age <= $credit_max_age and $s.enabled == true and ($used.amount_minor | type) == "number"
          and ($limit.amount_minor | type) == "number" and $exp != null and $exp >= 0 and $exp <= 4
       then [($used.amount_minor | int), ($limit.amount_minor | int), $exp, $cur]
       else ["", "", "", ""] end) as $credit
    | @sh "USAGE_AGE=\($age)
SCOPED=\($scoped)
CREDIT_USED=\($credit[0])
CREDIT_LIMIT=\($credit[1])
CREDIT_EXP=\($credit[2])
CREDIT_CUR=\($credit[3])"' "$USAGE_FILE" 2>/dev/null) && eval "$USAGE_OUT"
fi

SC_NAMES=() SC_PCTS=() SC_RESETS=()
if [ -n "$SCOPED" ]; then
  IFS=';' read -r -a _sc_entries <<<"$SCOPED"
  for _entry in "${_sc_entries[@]}"; do
    read -r _name _pct _reset <<<"$_entry"
    [[ "$_pct" =~ ^[0-9]+$ ]] || continue
    SC_NAMES+=("$_name"); SC_PCTS+=("$_pct"); SC_RESETS+=("$_reset")
  done
fi

# " (25m)" once a cached figure is older than USAGE_STALE_AFTER seconds, else "".
age_tag() {
  local age=$1 unit
  [[ "$age" =~ ^[0-9]+$ ]] && [ "$age" -gt "$USAGE_STALE_AFTER" ] || return 0
  if   [ "$age" -lt 3600 ];  then unit="$(( age / 60 ))m"
  elif [ "$age" -lt 86400 ]; then unit="$(( age / 3600 ))h"
  else unit="$(( age / 86400 ))d"
  fi
  printf ' %s(%s)%s' "$DIM" "$unit" "$RST"
}
USAGE_AGE_TAG=$(age_tag "$USAGE_AGE")

# Minor units → "12.34" (exponent 2). With $3 = 1 a whole amount drops ".00".
fmt_money() {
  local minor=$1 exp=$2 trim=$3 scale=1 i
  for ((i = 0; i < exp; i++)); do scale=$(( scale * 10 )); done
  local whole=$(( minor / scale )) frac=$(( minor % scale ))
  if [ "$exp" -eq 0 ] || { [ "$trim" = 1 ] && [ "$frac" -eq 0 ]; }; then echo "$whole"; return; fi
  local frac_str="$frac"
  while [ ${#frac_str} -lt "$exp" ]; do frac_str="0${frac_str}"; done
  echo "${whole}.${frac_str}"
}

# Credits are shown once they are in use, or once some window is full — the point
# where the next request on that model starts drawing on them.
CREDIT_SEG=""
if [[ "$CREDIT_USED" =~ ^[0-9]+$ ]] && [[ "$CREDIT_LIMIT" =~ ^[0-9]+$ ]] && [[ "$CREDIT_EXP" =~ ^[0-9]$ ]]; then
  _show_credit=0
  [ "$CREDIT_USED" -gt 0 ] && _show_credit=1
  for _pct in "${SC_PCTS[@]}" "${SEVEN_D_PCT%%.*}" "${FIVE_H_PCT%%.*}"; do
    [[ "$_pct" =~ ^[0-9]+$ ]] && [ "$_pct" -ge 100 ] && _show_credit=1
  done
  if [ $_show_credit -eq 1 ]; then
    _sym='$'; [ -n "$CREDIT_CUR" ] && [ "$CREDIT_CUR" != "USD" ] && _sym="${CREDIT_CUR} "
    _used_pct=0
    [ "$CREDIT_LIMIT" -gt 0 ] && _used_pct=$(( CREDIT_USED * 100 / CREDIT_LIMIT ))
    _c=$GRN  # same thresholds as cpct
    [ "$_used_pct" -ge 50 ] && _c=$YLW
    [ "$_used_pct" -ge 80 ] && _c=$RED
    CREDIT_SEG="credits: ${_c}${_sym}$(fmt_money "$CREDIT_USED" "$CREDIT_EXP" 0)${RST}/${_sym}$(fmt_money "$CREDIT_LIMIT" "$CREDIT_EXP" 1)"
  fi
fi

# === Codex usage (written by usage-refresh.sh, not by Claude Code) ===
# usage-refresh.sh asks `codex app-server` for account/rateLimits/read and keeps
# the windows (used %, length, reset time) and the number of free resets on the
# account. No file — the refresher is not scheduled, or Codex is not installed —
# shows nothing. The same rules as the Claude figures apply: a window past its
# reset is dropped, and past USAGE_STALE_AFTER the age is shown.
CODEX_FILE="${STATUSLINE_CODEX_FILE:-${XDG_CACHE_HOME:-$HOME/.cache}/claude-statusline/codex-rate-limits.json}"
CODEX_AGE="" CODEX_WINDOWS="" CODEX_RESETS=0
if [ -f "$CODEX_FILE" ]; then
  CODEX_OUT=$(jq -r --argjson now "$(date +%s)" '
    def num: type == "number";
    select(type == "object" and (.fetchedAt | num))
    | ($now - .fetchedAt | floor) as $age
    | select($age >= 0)
    | ([ .windows | if type == "array" then .[] else empty end
         | select(type == "object" and (.usedPercent | num) and (.windowMins | num)
                  and (.resetsAt | num) and .windowMins > 0 and .resetsAt > $now)
         | "\(.windowMins | floor) \([.usedPercent, 0] | max | floor) \(.resetsAt | floor)" ]
       | join(";")) as $windows
    | ((.resets | if type == "object" then .available else null end)
       | if num and . > 0 then floor else 0 end) as $resets
    | @sh "CODEX_AGE=\($age)
CODEX_WINDOWS=\($windows)
CODEX_RESETS=\($resets)"' "$CODEX_FILE" 2>/dev/null) && eval "$CODEX_OUT"
fi

# A window's label is its length (5h, 7d); a single window is just "codex".
CX_LABELS=() CX_PCTS=() CX_RESETS=()
if [ -n "$CODEX_WINDOWS" ]; then
  IFS=';' read -r -a _cx_entries <<<"$CODEX_WINDOWS"
  for _entry in "${_cx_entries[@]}"; do
    read -r _mins _pct _reset <<<"$_entry"
    [[ "$_mins" =~ ^[0-9]+$ ]] && [[ "$_pct" =~ ^[0-9]+$ ]] && [[ "$_reset" =~ ^[0-9]+$ ]] || continue
    if   [ $(( _mins % 1440 )) -eq 0 ]; then _label="$(( _mins / 1440 ))d"
    elif [ $(( _mins % 60 )) -eq 0 ];   then _label="$(( _mins / 60 ))h"
    else _label="${_mins}m"
    fi
    CX_LABELS+=("codex ${_label}"); CX_PCTS+=("$_pct"); CX_RESETS+=("$_reset")
  done
  [ ${#CX_LABELS[@]} -eq 1 ] && CX_LABELS[0]="codex"
fi
[[ "$CODEX_RESETS" =~ ^[0-9]+$ ]] || CODEX_RESETS=0
CODEX_AGE_TAG=$(age_tag "$CODEX_AGE")

# === Antigravity (agy) usage: read from the file agy's own status line leaves ===
# agy hands its status-line command a payload carrying the account's quota groups;
# ~/.gemini/antigravity-cli/statusline.py saves each one, atomically, as
# statusline-last.json. That file is the only source, and its mtime is its age.
# 🔴 Never refresh it: no `agy` call, no use of its sign-in, no request to Google —
# not from here, not from usage-refresh.sh, not on a schedule. Antigravity's terms
# forbid reaching the service through third-party software (its FAQ names Claude
# Code), and the account that would be suspended is the one holding the plan. So
# the figures move only while agy itself is open, and nearly always carry an age.
# Weekly groups only: by the time this reads the file a 5-hour window has almost
# always rolled over. Within a week the percentage only rises, so an old figure is
# a floor — except that use from another machine on the account is not in it. A
# group past its reset is dropped. Gemini and Claude (agy's "3p" group, which also
# covers GPT) always show; any other group only once it is in use. Percentages
# round the way agy's own status line does, so the two never disagree.
# Each group carries its own reset countdown. Unlike the percentage it never goes
# stale: it is counted from the reset time in the file, not from when agy wrote it.
# Where two groups of one family merge, it is the countdown of the group shown.
# A file in a shape this no longer reads shows agy✗ rather than going quiet.
# skipped: agy 5-hour windows, add when agy's own status line is not enough to see
# them.
AGY_FILE="${STATUSLINE_AGY_FILE:-$HOME/.gemini/antigravity-cli/statusline-last.json}"
AGY_STATE="" AGY_GROUPS="" AGY_SEG="" AGY_SEG_RESETS=""
if [ -f "$AGY_FILE" ]; then
  AGY_OUT=$(jq -r --argjson now "$(date +%s)" '
    def epoch: if type == "string"
      then (sub("\\.[0-9]+"; "") | sub("(\\+00:00|Z)$"; "Z") | try fromdateiso8601 catch null)
      else null end;
    def family: ascii_downcase
      | if test("argon") then "argon"
        elif test("^3p|claude|anthropic|gpt|openai|third") then "claude"
        elif test("gemini") then "gemini"
        else sub("[-_]?weekly$"; "") | gsub("[^a-z0-9.-]"; "") | if . == "" then "other" else . end
        end;
    if type == "object" and (.quota | type) == "object" then
      [ .quota | to_entries[]
        | select((.key | ascii_downcase | test("week")) and (.value | type) == "object"
                 and (.value.remaining_fraction | type) == "number"
                 and (.value.reset_time | epoch) != null) ] as $weekly
      | if ($weekly | length) == 0 then "AGY_STATE=broken"
        else
          [ $weekly[]
            | select(.value.disabled != true and (.value.reset_time | epoch) > $now)
            | ((1 - .value.remaining_fraction) * 100 | [., 0] | max | [., 100] | min) as $used
            | { name: (.key | family),
                pct: (if $used > 0 and $used < 1 then 1 else ($used + 0.5 | floor) end),
                reset: (.value.reset_time | epoch) } ]
          | group_by(.name) | map(max_by(.pct))
          | map(select(.name == "gemini" or .name == "claude" or .pct > 0))
          | sort_by([(if .name == "gemini" then 0 elif .name == "claude" then 1 else 2 end), .name])
          | map("\(.name) \(.pct) \(.reset)") | join(";")
          | @sh "AGY_STATE=ok
AGY_GROUPS=\(.)"
        end
    else "AGY_STATE=broken" end' "$AGY_FILE" 2>/dev/null)
  [ -n "$AGY_OUT" ] || AGY_OUT="AGY_STATE=broken"
  eval "$AGY_OUT"
  if [ "$AGY_STATE" = broken ]; then
    AGY_SEG="${RED}agy✗${RST}" AGY_SEG_RESETS="${RED}agy✗${RST}"
  elif [ -n "$AGY_GROUPS" ]; then
    _agy_mtime=$(stat -f%m "$AGY_FILE" 2>/dev/null || stat -c%Y "$AGY_FILE" 2>/dev/null)
    _agy_now=$(date +%s)
    # A file stamped in the future has no age to show, like a Codex fetch time there.
    if [[ "$_agy_mtime" =~ ^[0-9]+$ ]] && [ "$_agy_mtime" -le "$_agy_now" ]; then
      IFS=';' read -r -a _agy_entries <<<"$AGY_GROUPS"
      for _entry in "${_agy_entries[@]}"; do
        read -r _name _pct _reset <<<"$_entry"
        [[ "$_pct" =~ ^[0-9]+$ ]] || continue
        if [ -n "$AGY_SEG" ]; then
          AGY_SEG="${AGY_SEG} · " AGY_SEG_RESETS="${AGY_SEG_RESETS} · "
        else
          AGY_SEG="agy: " AGY_SEG_RESETS="agy: "
        fi
        AGY_SEG="${AGY_SEG}${_name} $(cpct "$_pct")"
        AGY_SEG_RESETS="${AGY_SEG_RESETS}${_name} $(cpct "$_pct") ⟳$(fmt_reset "$_reset")"
      done
      if [ -n "$AGY_SEG" ]; then
        _agy_age=$(age_tag $(( _agy_now - _agy_mtime )))
        AGY_SEG="${AGY_SEG}${_agy_age}" AGY_SEG_RESETS="${AGY_SEG_RESETS}${_agy_age}"
      fi
    fi
  fi
fi

# === Did the last usage refresh report a problem? ===
# usage-refresh.sh records each run's outcome, including "the Claude usage cache
# is no longer in a shape this script reads". Without this flag that case is
# silent: the per-model limits just disappear. Shown while the last run, at most
# a day ago, listed a problem; an older record means the refresher stopped
# running, which the age tags already show. The reason is in the file itself.
REFRESH_STATUS_FILE="${STATUSLINE_REFRESH_STATUS_FILE:-${XDG_CACHE_HOME:-$HOME/.cache}/claude-statusline/refresh-status.json}"
REFRESH_FAILED=0
if [ -f "$REFRESH_STATUS_FILE" ]; then
  REFRESH_FAILED=$(jq -r --argjson now "$(date +%s)" '
    if type == "object" and (.checkedAt | type) == "number"
       and ($now - .checkedAt) >= 0 and ($now - .checkedAt) <= 86400
       and (.problems | type) == "array" and (.problems | length) > 0
    then 1 else 0 end' "$REFRESH_STATUS_FILE" 2>/dev/null)
  [ "$REFRESH_FAILED" = 1 ] || REFRESH_FAILED=0
fi

# ══════════════════════════════════════════════════════════════
# LINE 2: Rate limits (cloud) OR Inference speed (local) + Cost
# Progressive degradation:
#   L0: full   L1: drop reset countdowns, Codex reset count / drop API duration
#   L2: drop 7d, spend and credits (cloud only; 5h, per-model limits, Codex stay)
#   L3: drop Codex   L4: only cost (and usage✗ when the last refresh failed)
# agy's usage is tried first on top of L0, with its reset countdowns and then
# without, and is the first thing dropped: its figures are the oldest here and the
# least likely to decide anything.
# A "→reset" hint stays with its window on every rung that shows the window.
# ══════════════════════════════════════════════════════════════
FIVE_INT=${FIVE_H_PCT%%.*}
SEVEN_INT=${SEVEN_D_PCT%%.*}
SPEND_INT=${SPEND_PCT%%.*}

# === "→reset": the point where spending a limit reset pays ===
# A window at RESET_HINT_PCT or more with RESET_HINT_MIN_LEFT or longer until it
# resets on its own leaves that model unusable for a day or more. Earlier, a
# reset refunds less than it could; closer to the natural reset, waiting it out
# costs little. A 5-hour window never qualifies, so only weekly windows carry it.
# Codex reports how many resets the account holds, and none means no hint.
# Claude's count is in no cache this script can read (checked on 2.1.330), so its
# windows show the hint regardless — with none left it still means "switch model".
# An old figure counts as it is: within a window the percentage only rises.
RESET_HINT_PCT=95
RESET_HINT_MIN_LEFT=86400
NOW=$(date +%s)
reset_hint() {
  local pct=$1 reset_epoch=$2
  [[ "$pct" =~ ^[0-9]+$ ]] && [[ "$reset_epoch" =~ ^[0-9]+$ ]] || return 0
  [ "$pct" -ge "$RESET_HINT_PCT" ] && [ $(( reset_epoch - NOW )) -ge "$RESET_HINT_MIN_LEFT" ] || return 0
  printf ' %s→reset%s' "$RED" "$RST"
}
SEVEN_HINT=$(reset_hint "$SEVEN_INT" "$SEVEN_D_RESET")
SC_HINTS=() CX_HINTS=()
for ((i = 0; i < ${#SC_NAMES[@]}; i++)); do
  SC_HINTS+=("$(reset_hint "${SC_PCTS[$i]}" "${SC_RESETS[$i]}")")
done
for ((i = 0; i < ${#CX_LABELS[@]}; i++)); do
  _hint=""
  [ "$CODEX_RESETS" -gt 0 ] && _hint=$(reset_hint "${CX_PCTS[$i]}" "${CX_RESETS[$i]}")
  CX_HINTS+=("$_hint")
done

API_SEC=0
TPS="?"
if [ "$API_DURATION_MS" -gt 0 ]; then
  API_SEC=$(echo "scale=1; $API_DURATION_MS / 1000" | bc 2>/dev/null || echo "0")
  [ "$API_SEC" != "0" ] && [ "$API_SEC" != "0.0" ] && TPS=$(echo "scale=1; $OUT_TOKENS / $API_SEC" | bc 2>/dev/null || echo "?")
fi

build_l2() {
  local level=$1 with_agy=${2:-0}
  if [ $level -ge 4 ]; then
    if [ "$REFRESH_FAILED" = 1 ]; then echo "${RED}usage✗${RST} │ ${COST_FMT}"; else echo "$COST_FMT"; fi
    return
  fi
  local parts=() seg L=""

  # Every window is independently optional, and Claude Code drops one once its
  # resets_at has passed. Gating the whole block on five_hour discarded a
  # seven_day figure that was already parsed — which is exactly the state after
  # a 5-hour window rolls over, i.e. several times a day.
  if [ -n "$FIVE_H_PCT" ]; then
    seg="5h: $(cpct "$FIVE_INT")"
    [ $level -lt 1 ] && seg="${seg} ⟳$(fmt_reset "$FIVE_H_RESET")"
    parts+=("$seg")
  fi
  if [ -n "$SEVEN_D_PCT" ] && [ $level -lt 2 ]; then
    seg="7d: $(cpct "$SEVEN_INT")"
    [ $level -lt 1 ] && seg="${seg} ⟳$(fmt_reset "$SEVEN_D_RESET")"
    parts+=("${seg}${SEVEN_HINT}")
  fi
  if [ -n "$SPEND_PCT" ] && [ $level -lt 2 ]; then
    seg="spend: $(cpct "$SPEND_INT")"
    [ $level -lt 1 ] && seg="${seg} ⟳$(fmt_reset "$SPEND_RESET")"
    parts+=("$seg")
  fi

  # Per-model weekly limits stay through L2, like 5h: on a plan that only reports
  # 7d, dropping them there too would leave no window and fall through to tok/s.
  # The stale-age tag goes on the last of these segments and survives every rung
  # that shows them — dropping it is how an old figure would pass for a live one.
  local usage_segs=() i
  for ((i = 0; i < ${#SC_NAMES[@]}; i++)); do
    seg="${SC_NAMES[$i]}: $(cpct "${SC_PCTS[$i]}")"
    [ $level -lt 1 ] && [ -n "${SC_RESETS[$i]}" ] && seg="${seg} ⟳$(fmt_reset "${SC_RESETS[$i]}")"
    usage_segs+=("${seg}${SC_HINTS[$i]}")
  done
  [ -n "$CREDIT_SEG" ] && [ $level -lt 2 ] && usage_segs+=("$CREDIT_SEG")
  if [ ${#usage_segs[@]} -gt 0 ]; then
    usage_segs[${#usage_segs[@]}-1]="${usage_segs[${#usage_segs[@]}-1]}${USAGE_AGE_TAG}"
    parts+=("${usage_segs[@]}")
  fi

  # Codex comes after every Claude figure and is the last thing dropped before
  # the cost-only rung. Its age tag is its own: a different file, refreshed by a
  # different call, can go stale on its own.
  local codex_segs=() resets_word="resets"
  if [ $level -lt 3 ]; then
    for ((i = 0; i < ${#CX_LABELS[@]}; i++)); do
      seg="${CX_LABELS[$i]}: $(cpct "${CX_PCTS[$i]}")"
      [ $level -lt 1 ] && seg="${seg} ⟳$(fmt_reset "${CX_RESETS[$i]}")"
      codex_segs+=("${seg}${CX_HINTS[$i]}")
    done
  fi
  if [ ${#codex_segs[@]} -gt 0 ]; then
    [ "$CODEX_RESETS" -eq 1 ] && resets_word="reset"
    [ $level -lt 1 ] && [ "$CODEX_RESETS" -gt 0 ] && \
      codex_segs[${#codex_segs[@]}-1]="${codex_segs[${#codex_segs[@]}-1]} · ${CODEX_RESETS} ${resets_word}"
    codex_segs[${#codex_segs[@]}-1]="${codex_segs[${#codex_segs[@]}-1]}${CODEX_AGE_TAG}"
    parts+=("${codex_segs[@]}")
  fi

  if [ ${#parts[@]} -gt 0 ]; then
    for seg in "${parts[@]}"; do
      if [ -n "$L" ]; then L="${L} │ ${seg}"; else L="$seg"; fi
    done
  elif [ "$API_DURATION_MS" -gt 0 ]; then
    # Responses have arrived, but no plan window came with them: an API key, a
    # cloud provider, or an account without the usage scope. Such a session has
    # no limits to show at all, so showing throughput beats a "waiting" that
    # would never resolve.
    L="Speed: ${CYN}${TPS} tok/s${RST}"
    [ $level -lt 1 ] && L="${L} │ API: $(fmt_dur "$API_DURATION_MS")"
  else
    # No responses yet either — genuinely too early to know which case this is.
    L="${DIM}limits: waiting${RST}"
  fi
  # agy is not a Claude plan window either, so it also goes after that decision.
  # with_agy: 2 = with its reset countdowns, 1 = without, 0 = left out.
  if [ -n "$AGY_SEG" ]; then
    case "$with_agy" in
      2) L="${L} │ ${AGY_SEG_RESETS}" ;;
      1) L="${L} │ ${AGY_SEG}" ;;
    esac
  fi
  # After the window/throughput decision, so the flag alone never stands in for
  # a plan window. Kept on every rung, the cost-only one included.
  [ "$REFRESH_FAILED" = 1 ] && L="${L} │ ${RED}usage✗${RST}"
  echo "${L} │ ${COST_FMT}"
}

L2=""
if [ -n "$AGY_SEG" ]; then
  for _agy in 2 1; do
    L2=$(build_l2 0 "$_agy")
    [ "$(visible_len "$L2")" -le "$BUDGET" ] && break
    L2=""
  done
fi
if [ -z "$L2" ]; then
  for _lvl in 0 1 2 3 4; do
    L2=$(build_l2 $_lvl)
    [ "$(visible_len "$L2")" -le "$BUDGET" ] && break
  done
fi
L2=$(clamp_line "$L2" "$BUDGET")

# ══════════════════════════════════════════════════════════════
# LINE 3: Tokens + Cache + API wait
# Progressive degradation:
#   L0: full   L1: drop API wait
#   L2: drop cache r/w detail   L3: drop in/out tokens (cache hit % only)
# ══════════════════════════════════════════════════════════════
build_l3() {
  local level=$1
  local L=""
  # skipped: in: repeats Ctx's token count (total_input_tokens is the current
  # context, not the session's cumulative input), add when line 3 needs the room.
  if [ $level -lt 4 ]; then
    L="${DIM}in:${RST}${CYN}$(fmt_tok "$TOTAL_IN")${RST} ${DIM}out:${RST}${MAG}$(fmt_tok "$TOTAL_OUT")${RST}"
  fi

  local cache_seg="Cache: ${CACHE_HIT}%"
  if [ "$PC_PRESENT" = "1" ]; then
    if [ "$PC_OBSERVED" != "true" ]; then
      cache_seg="Cache: ${DIM}not reported${RST}"
    elif [ "$PC_WARM" = "true" ]; then
      # A 5m TTL on a subscription means the session is drawing on usage credits
      # (the subscription TTL is 1h). It silently multiplies re-cache cost, so it
      # gets a colour rather than being one more dim token.
      local ttl_c="$GRN"
      [ "$PC_TTL" = "5m" ] && ttl_c="$RED"
      cache_seg="${cache_seg} ${ttl_c}${PC_TTL}${RST}"
      [ $level -lt 3 ] && [ -n "$PC_EXPIRES" ] && \
        cache_seg="${cache_seg}${DIM}⟳$(fmt_reset "$PC_EXPIRES")${RST}"
    else
      cache_seg="${cache_seg} ${RED}COLD${RST}"
    fi
  else
    cache_seg="${cache_seg} hit"
    [ $level -lt 2 ] && cache_seg="${cache_seg} ${DIM}(r:$(fmt_tok "$CACHE_READ") w:$(fmt_tok "$CACHE_CREATE"))${RST}"
  fi
  if [ -n "$L" ]; then L="${L} │ ${cache_seg}"; else L="$cache_seg"; fi

  # Misses and their diagnosed cause. Shown only when non-zero: a healthy session
  # says nothing, so anything here is worth reading.
  if [ "$PC_PRESENT" = "1" ] && [ $level -lt 3 ]; then
    if [ "$PC_MISSES" != "0" ]; then
      local ms="${YLW}miss:${PC_MISSES}${RST}"
      [ -n "$PC_CAUSE" ] && ms="${ms}${DIM}($(compact_cause "$PC_CAUSE"))${RST}"
      L="${L} │ ${ms}"
    fi
    [ "$PC_REBUILDS" != "0" ] && L="${L} ${DIM}rb:${PC_REBUILDS}${RST}"
  fi

  # What the next request re-caches if the cache goes cold first — the size of
  # the bill for walking away from the terminal.
  if [ "$PC_PRESENT" = "1" ] && [ $level -lt 2 ] && \
     [ -n "$PC_RECACHE" ] && [ "$PC_RECACHE" != "0" ]; then
    L="${L} │ ${DIM}cold:$(fmt_tok "$PC_RECACHE")${RST}"
  fi

  [ $level -lt 1 ] && [ -n "$API_WAIT_PCT" ] && L="${L} │ ${DIM}API${RST} ${API_WAIT_PCT}"
  echo "$L"
}

for _lvl in 0 1 2 3 4; do
  L3=$(build_l3 $_lvl)
  [ "$(visible_len "$L3")" -le "$BUDGET" ] && break
done
L3=$(clamp_line "$L3" "$BUDGET")

# ══════════════════════════════════════════════════════════════
# LINE 4: Session + Lines + Git + Worktree + Agent + Version
# Progressive degradation (drop least important first):
#   L0: full   L1: drop version   L2: drop session duration
#   L3: drop agent   L4: drop worktree
#   Git stats + lines +/- always shown (if present) — highest signal
# ══════════════════════════════════════════════════════════════
build_l4() {
  local level=$1
  local show_ver=1 show_session=1 show_agent=1 show_wt=1
  [ $level -ge 1 ] && show_ver=0
  [ $level -ge 2 ] && show_session=0
  [ $level -ge 3 ] && show_agent=0
  [ $level -ge 4 ] && show_wt=0

  local parts=()
  [ $show_session -eq 1 ] && parts+=("Session: $(fmt_dur "$DURATION_MS")")
  if [ "$LINES_ADD" != "0" ] || [ "$LINES_DEL" != "0" ]; then
    parts+=("${GRN}+${LINES_ADD}${RST}/${RED}-${LINES_DEL}${RST}")
  fi
  [ -n "$GIT_STATS" ] && parts+=("$GIT_STATS")

  # Open PR / MR for this branch. Never dropped: it is the only place the status
  # line can say the branch is already approved or already has changes requested.
  if [ -n "$PR_NUM" ]; then
    local pr_sigil="#"
    [ "$PR_KIND" = "mr" ] && pr_sigil="!"
    local pr_seg="${pr_sigil}${PR_NUM}"
    case "$PR_STATE" in
      approved)          pr_seg="${GRN}${pr_seg}✓${RST}" ;;
      changes_requested) pr_seg="${RED}${pr_seg}✗${RST}" ;;
      draft)             pr_seg="${DIM}${pr_seg}·draft${RST}" ;;
      *)                 pr_seg="${YLW}${pr_seg}${RST}" ;;
    esac
    parts+=("$pr_seg")
  fi

  if [ $show_wt -eq 1 ]; then
    if [ -n "$WORKTREE_NAME" ]; then
      parts+=("${CYN}🌿${WORKTREE_NAME}${RST}${DIM}:${WORKTREE_BRANCH}${RST}")
    elif [ -n "$GIT_WORKTREE" ]; then
      # Any linked git worktree, not just a CC worktree session.
      parts+=("${CYN}🌿${GIT_WORKTREE}${RST}")
    fi
  fi
  [ $show_agent -eq 1 ] && [ -n "$AGENT" ] && parts+=("${MAG}${AGENT}${RST}")
  [ $show_ver -eq 1 ] && [ -n "$VERSION" ] && parts+=("${DIM}v${VERSION}${RST}")

  local L=""
  if [ ${#parts[@]} -gt 0 ]; then
    for p in "${parts[@]}"; do
      if [ -n "$L" ]; then L="${L} │ ${p}"; else L="$p"; fi
    done
  fi
  echo "$L"
}

for _lvl in 0 1 2 3 4; do
  L4=$(build_l4 $_lvl)
  [ "$(visible_len "$L4")" -le "$BUDGET" ] && break
done
L4=$(clamp_line "$L4" "$BUDGET")

# === Output ===
# printf '%s\n', never `echo -e`: the lines carry payload-supplied strings and
# %s expands nothing in them. See the note on the colour definitions.
printf '%s\n' "$L1" "$L2" "$L3" "$L4"
