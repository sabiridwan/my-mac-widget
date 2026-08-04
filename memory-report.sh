#!/bin/bash
#
# memory-report.sh — what is actually eating your RAM.
#
#   ./memory-report.sh           one-off report
#   ./memory-report.sh --watch   append a row every 30s to memory-log.tsv
#                                (leave it running, reproduce the spike, Ctrl-C)
#
# No sudo, nothing is killed, nothing leaves your Mac.
#
set -uo pipefail

INTERVAL=30
LOG="$(dirname "$0")/memory-log.tsv"

human() {   # KB -> 1.2G / 340M
  awk -v k="${1:-0}" 'BEGIN { g = k/1048576; if (g >= 1) printf "%.1fG", g; else printf "%.0fM", k/1024 }'
}

# ---------------------------------------------------------------- system totals

system_summary() {
  local psize stats anon purge wired comp total_bytes used_kb total_kb pct level swap
  psize=$(vm_stat | sed -n '1s/.*page size of \([0-9]*\) bytes.*/\1/p')
  psize=${psize:-16384}
  stats=$(vm_stat)

  field() { echo "$stats" | awk -F: -v key="$1" '$1 == key { gsub(/[ .]/, "", $2); print $2 }'; }
  anon=$(field "Anonymous pages");            anon=${anon:-0}
  purge=$(field "Pages purgeable");           purge=${purge:-0}
  wired=$(field "Pages wired down");          wired=${wired:-0}
  comp=$(field "Pages occupied by compressor"); comp=${comp:-0}

  total_bytes=$(sysctl -n hw.memsize)
  total_kb=$(( total_bytes / 1024 ))
  used_kb=$(( (anon - purge + wired + comp) * psize / 1024 ))
  [ "$used_kb" -lt 0 ] && used_kb=0
  pct=$(awk -v u="$used_kb" -v t="$total_kb" 'BEGIN { printf "%.0f", (t>0 ? 100*u/t : 0) }')

  level=$(sysctl -n kern.memorystatus_vm_pressure_level 2>/dev/null || echo "?")
  case "$level" in
    1) level="normal" ;;
    2) level="WARNING — the system is under real pressure" ;;
    4) level="CRITICAL — apps are being asked to free memory" ;;
    *) level="unknown" ;;
  esac

  swap=$(sysctl -n vm.swapusage 2>/dev/null | sed 's/^ *//')

  echo "  Memory used      $(human "$used_kb") of $(human "$total_kb")  (~${pct}%)"
  echo "  Compressed       $(human $(( comp * psize / 1024 )))"
  echo "  Wired            $(human $(( wired * psize / 1024 )))"
  echo "  Pressure         $level"
  echo "  Swap             ${swap:-n/a}"
  echo
  echo "  Note: 'used' being high is normal on macOS. Pressure and swap are the"
  echo "  numbers that tell you whether it's actually hurting."
}

# ------------------------------------------------------- top families by memory

top_families() {
  ps -Ao rss=,comm= | awk '
    {
      rss = $1; $1 = ""
      path = $0; sub(/^ /, "", path)
      n = split(path, parts, "/"); name = parts[n]
      sub(/ Helper.*/, "", name)          # fold "Code Helper (Renderer)" into "Code"
      sub(/ \(.*/,     "", name)
      if (name == "") name = "unknown"
      total[name] += rss
      count[name] += 1
    }
    END { for (n in total) printf "%d\t%d\t%s\n", total[n], count[n], n }
  ' | sort -rn | head -15 | while IFS=$'\t' read -r kb procs name; do
    printf "  %-32s %8s  (%s processes)\n" "$name" "$(human "$kb")" "$procs"
  done
}

# -------------------------------------------- what inside VS Code is so hungry

vscode_breakdown() {
  local found
  found=$(ps -Ao rss=,pid=,command= | grep -iE "Visual Studio Code|Code Helper|/Code$| Code " | grep -v "grep -" || true)
  if [ -z "$found" ]; then
    echo "  (VS Code not running)"
    return
  fi

  echo "$found" | awk '
    {
      rss = $1
      label = "main / window"
      if      (index($0, "extensionHost")      > 0) label = "extension host"
      else if (index($0, "tsserver")           > 0) label = "TypeScript server"
      else if (index($0, "eslintServer")       > 0) label = "ESLint server"
      else if (index($0, "--type=renderer")    > 0) label = "renderer (editor window)"
      else if (index($0, "--type=gpu-process") > 0) label = "GPU"
      else if (index($0, "--type=utility")     > 0) label = "utility"
      else if (index($0, "ptyHost")            > 0) label = "terminal host"
      else if (index($0, "fileWatcher")        > 0) label = "file watcher"
      else if (index($0, "sharedProcess")      > 0) label = "shared process"
      total[label] += rss; count[label] += 1
    }
    END { for (l in total) printf "%d\t%d\t%s\n", total[l], count[l], l }
  ' | sort -rn | while IFS=$'\t' read -r kb procs label; do
    printf "  %-32s %8s  (%s)\n" "$label" "$(human "$kb")" "$procs"
  done

  echo
  echo "  Biggest individual VS Code processes:"
  echo "$found" | sort -rn | head -6 | while read -r kb pid rest; do
    printf "    %8s  pid %-7s %s\n" "$(human "$kb")" "$pid" "$(echo "$rest" | cut -c1-90)"
  done
}

# ---------------------------------------------- playwright / headless browsers

browsers() {
  local found orphans total
  found=$(ps -Ao rss=,pid=,ppid=,command= \
          | grep -iE "ms-playwright|headless_shell|Chrome for Testing|playwright.*chromium" \
          | grep -v "grep -" || true)

  if [ -z "$found" ]; then
    echo "  No Playwright / headless browser processes running right now."
    return
  fi

  total=$(echo "$found" | awk '{ s += $1 } END { print s+0 }')
  orphans=$(echo "$found" | awk '$3 == 1 { n += 1 } END { print n+0 }')

  echo "  $(echo "$found" | wc -l | tr -d ' ') processes, $(human "$total") total"
  echo "  $orphans of them are ORPHANED (parent pid 1 — whatever launched them is gone)"
  echo
  echo "$found" | sort -rn | head -8 | while read -r kb pid ppid rest; do
    printf "    %8s  pid %-7s ppid %-7s %s\n" "$(human "$kb")" "$pid" "$ppid" "$(echo "$rest" | cut -c1-70)"
  done
  echo
  echo "  Orphaned headless browsers are safe to kill — they hold no user data:"
  echo "    pkill -f ms-playwright"
}

# -------------------------------------------------- big node / python / mcp bits

servers() {
  local found
  found=$(ps -Ao rss=,pid=,ppid=,command= \
          | awk '$1 > 204800' \
          | grep -iE "node|python|deno|bun|mcp|ruby|java" \
          | grep -v "grep -" || true)
  if [ -z "$found" ]; then
    echo "  Nothing over 200M."
    return
  fi
  echo "$found" | sort -rn | head -10 | while read -r kb pid ppid rest; do
    printf "  %8s  pid %-7s ppid %-7s %s\n" "$(human "$kb")" "$pid" "$ppid" "$(echo "$rest" | cut -c1-80)"
  done
}

# ------------------------------------------------------------------- watch mode

watch_mode() {
  if [ ! -f "$LOG" ]; then
    printf "time\tused_pct\tused\tpressure\tswap_used\ttop5\n" > "$LOG"
  fi
  echo "Logging every ${INTERVAL}s to $LOG"
  echo "Reproduce the spike, then Ctrl-C and send me the file."
  echo

  while true; do
    local psize stats anon purge wired comp used_kb total_kb pct level swap top
    psize=$(vm_stat | sed -n '1s/.*page size of \([0-9]*\) bytes.*/\1/p'); psize=${psize:-16384}
    stats=$(vm_stat)
    field() { echo "$stats" | awk -F: -v key="$1" '$1 == key { gsub(/[ .]/, "", $2); print $2 }'; }
    anon=$(field "Anonymous pages"); purge=$(field "Pages purgeable")
    wired=$(field "Pages wired down"); comp=$(field "Pages occupied by compressor")
    total_kb=$(( $(sysctl -n hw.memsize) / 1024 ))
    used_kb=$(( ( ${anon:-0} - ${purge:-0} + ${wired:-0} + ${comp:-0} ) * psize / 1024 ))
    [ "$used_kb" -lt 0 ] && used_kb=0
    pct=$(awk -v u="$used_kb" -v t="$total_kb" 'BEGIN { printf "%.0f", (t>0 ? 100*u/t : 0) }')
    level=$(sysctl -n kern.memorystatus_vm_pressure_level 2>/dev/null || echo "?")
    swap=$(sysctl -n vm.swapusage 2>/dev/null | awk '{ for (i=1;i<=NF;i++) if ($i=="used") { print $(i+2); exit } }')

    top=$(ps -Ao rss=,comm= | awk '
      { rss=$1; $1=""; p=$0; sub(/^ /,"",p); n=split(p,a,"/"); nm=a[n]
        sub(/ Helper.*/,"",nm); sub(/ \(.*/,"",nm); t[nm]+=rss }
      END { for (n in t) printf "%d\t%s\n", t[n], n }' \
      | sort -rn | head -5 \
      | awk -F'\t' '{ printf "%s=%.1fG ", $2, $1/1048576 }')

    printf "%s\t%s\t%s\t%s\t%s\t%s\n" "$(date '+%H:%M:%S')" "$pct" "$(human "$used_kb")" "$level" "${swap:-?}" "$top" >> "$LOG"
    printf "%s  %3s%%  %-8s  pressure=%s  %s\n" "$(date '+%H:%M:%S')" "$pct" "$(human "$used_kb")" "$level" "$top"
    sleep "$INTERVAL"
  done
}

# ------------------------------------------------------------------------- main

if [ "${1:-}" = "--watch" ]; then
  watch_mode
  exit 0
fi

echo "=============================================================="
echo " MEMORY REPORT — $(date '+%Y-%m-%d %H:%M:%S')"
echo "=============================================================="
echo
echo "SYSTEM"
system_summary
echo
echo "TOP 15 BY MEMORY (helpers folded into their parent app)"
top_families
echo
echo "INSIDE VS CODE"
vscode_breakdown
echo
echo "PLAYWRIGHT / HEADLESS BROWSERS"
browsers
echo
echo "LANGUAGE SERVERS, MCP SERVERS AND OTHER RUNTIMES (over 200M)"
servers
echo
echo "--------------------------------------------------------------"
echo "To catch a 60GB spike as it happens:  ./memory-report.sh --watch"
echo "--------------------------------------------------------------"
