#!/bin/bash
# ============================================================
# OpenClaw Gateway Watchdog v1.0
# Lightweight health monitor + auto-recovery + Feishu alerts
#
# Inspired by:
#   - bkochavy/openclaw-watchdog (Telegram rescue mode)
#   - ibadukefan/openclaw-watchdog (memory leak detection)
#   - clinchcc/openclaw-watchdog (rollback mechanism)
#
# Install: ./scripts/install-watchdog.sh
# ============================================================

set -euo pipefail

# --- Config ---
CHECK_INTERVAL=300          # 5 minutes
MAX_FAILURES=2              # trigger recovery after 2 consecutive failures
MAX_RESTARTS=3              # max restart attempts per incident
MEMORY_WARNING_MB=600       # RSS warning threshold
MEMORY_CRITICAL_MB=800      # RSS critical threshold
MEMORY_LEAK_MB=50           # growth in 10 min = leak
RESPONSE_TIMEOUT_S=10       # health endpoint timeout
QUIET_START=23              # quiet hours start
QUIET_END=8                 # quiet hours end
COOLDOWN_S=1800             # 30 min cooldown between incidents

# --- Paths ---
WATCHDOG_DIR="${HOME}/.openclaw/watchdog"
STATE_FILE="${WATCHDOG_DIR}/state.json"
LOG_FILE="${WATCHDOG_DIR}/watchdog.log"
RECOVERY_LOG="${HOME}/.openclaw/workspace/memory/recovery-log.md"
OPENCLAW_BIN="$(command -v openclaw || echo '/opt/homebrew/bin/openclaw')"

# --- Init ---
mkdir -p "${WATCHDOG_DIR}"
mkdir -p "$(dirname "${RECOVERY_LOG}")"

if [[ ! -f "${STATE_FILE}" ]]; then
  cat > "${STATE_FILE}" << 'EOF'
{
  "consecutive_failures": 0,
  "restart_attempts": 0,
  "last_incident": 0,
  "last_memory_mb": 0,
  "memory_check_time": 0,
  "status": "unknown"
}
EOF
fi

# --- Helpers ---
log() {
  local ts
  ts=$(date '+%Y-%m-%d %H:%M:%S')
  echo "[${ts}] $1" >> "${LOG_FILE}"
  if [[ -f "${LOG_FILE}" ]]; then
    local size
    size=$(stat -f%z "${LOG_FILE}" 2>/dev/null || stat -c%s "${LOG_FILE}" 2>/dev/null || echo 0)
    if [[ ${size} -gt 5242880 ]]; then
      mv "${LOG_FILE}" "${LOG_FILE}.old"
    fi
  fi
}

read_state() {
  python3 -c "import json; print(json.load(open('${STATE_FILE}'))['$1'])" 2>/dev/null || echo "0"
}

write_state() {
  python3 -c "
import json
s = json.load(open('${STATE_FILE}'))
s['$1'] = $2
json.dump(s, open('${STATE_FILE}', 'w'), indent=2)
" 2>/dev/null
}

is_quiet_hours() {
  local hour
  hour=$(date '+%H' | sed 's/^0//')
  if [[ ${QUIET_START} -gt ${QUIET_END} ]]; then
    [[ ${hour} -ge ${QUIET_START} || ${hour} -lt ${QUIET_END} ]]
  else
    [[ ${hour} -ge ${QUIET_START} && ${hour} -lt ${QUIET_END} ]]
  fi
}

notify() {
  local level="$1" message="$2"
  if [[ "${level}" != "critical" ]] && is_quiet_hours; then
    log "QUIET: suppressed ${level} alert"
    return
  fi
  if "${OPENCLAW_BIN}" message send --message "${message}" 2>/dev/null; then
    log "NOTIFY: sent via openclaw"
  else
    log "NOTIFY: send failed (gateway down?)"
  fi
}

# --- Health Checks ---
check_gateway_process() {
  "${OPENCLAW_BIN}" gateway status 2>&1 | grep -q "running"
}

check_gateway_health() {
  local port
  port=$(grep -o '"port":[[:space:]]*[0-9]*' "${HOME}/.openclaw/openclaw.json" 2>/dev/null | grep -o '[0-9]*' || echo "18789")
  local start end elapsed http_code
  start=$(python3 -c "import time; print(int(time.time()*1000))")
  http_code=$(curl -s -o /dev/null -w "%{http_code}" --max-time "${RESPONSE_TIMEOUT_S}" "http://localhost:${port}/health" 2>/dev/null || echo "000")
  end=$(python3 -c "import time; print(int(time.time()*1000))")
  elapsed=$((end - start))

  if [[ "${http_code}" == "200" ]]; then
    if [[ ${elapsed} -gt 5000 ]]; then
      log "WARN: /health responded in ${elapsed}ms (slow)"
      notify "warning" "⚠️ Gateway 响应缓慢: ${elapsed}ms"
    fi
    return 0
  fi
  log "FAIL: /health returned ${http_code} (${elapsed}ms)"
  return 1
}

check_memory() {
  local pid rss_kb rss_mb
  pid=$("${OPENCLAW_BIN}" gateway status 2>&1 | grep -o 'pid [0-9]*' | grep -o '[0-9]*' || echo "")
  [[ -z "${pid}" ]] && return

  rss_kb=$(ps -o rss= -p "${pid}" 2>/dev/null | tr -d ' ' || echo "0")
  rss_mb=$((rss_kb / 1024))

  local prev_mb prev_time now
  prev_mb=$(read_state "last_memory_mb")
  prev_time=$(read_state "memory_check_time")
  now=$(date +%s)

  if [[ ${prev_time} -gt 0 ]] && [[ $((now - prev_time)) -le 600 ]]; then
    local growth=$((rss_mb - prev_mb))
    if [[ ${growth} -gt ${MEMORY_LEAK_MB} ]]; then
      log "ALERT: memory leak +${growth}MB in $((now - prev_time))s (${prev_mb}→${rss_mb}MB)"
      notify "warning" "🧠 内存泄漏: +${growth}MB (${rss_mb}MB total)"
    fi
  fi

  write_state "last_memory_mb" "${rss_mb}"
  write_state "memory_check_time" "${now}"

  if [[ ${rss_mb} -gt ${MEMORY_CRITICAL_MB} ]]; then
    log "CRITICAL: memory ${rss_mb}MB > ${MEMORY_CRITICAL_MB}MB"
    notify "critical" "🔴 Gateway 内存严重: ${rss_mb}MB"
  elif [[ ${rss_mb} -gt ${MEMORY_WARNING_MB} ]]; then
    log "WARN: memory ${rss_mb}MB > ${MEMORY_WARNING_MB}MB"
  fi
}

# --- Recovery ---
log_recovery() {
  local method="$1" result="$2" ts
  ts=$(date '+%Y-%m-%d %H:%M:%S')
  cat >> "${RECOVERY_LOG}" << EOF

## ${ts} — Recovery ${result}
- Method: ${method}
- Consecutive failures: $(read_state "consecutive_failures")
- Restart attempt: $(read_state "restart_attempts")/${MAX_RESTARTS}
EOF
}

recover() {
  local attempts now last_incident
  attempts=$(read_state "restart_attempts")
  now=$(date +%s)
  last_incident=$(read_state "last_incident")

  if [[ $((now - last_incident)) -lt ${COOLDOWN_S} ]] && [[ ${last_incident} -gt 0 ]]; then
    log "COOLDOWN: skipping (${COOLDOWN_S}s)"
    return 1
  fi

  if [[ ${attempts} -ge ${MAX_RESTARTS} ]]; then
    log "EXHAUSTED: ${attempts}/${MAX_RESTARTS} attempts"
    notify "critical" "🚨 Gateway 恢复失败 (${attempts}次)。需要手动干预。"
    write_state "last_incident" "${now}"
    write_state "restart_attempts" "0"
    return 1
  fi

  local attempt=$((attempts + 1))
  write_state "restart_attempts" "${attempt}"
  write_state "last_incident" "${now}"
  log "RECOVER: attempt ${attempt}/${MAX_RESTARTS}"
  notify "critical" "🔧 Gateway 恢复中 (第${attempt}次)..."

  # Step 1: Graceful restart
  log "RECOVER: openclaw gateway restart"
  "${OPENCLAW_BIN}" gateway restart 2>>"${LOG_FILE}" || true
  sleep 5
  if check_gateway_process; then
    log "RECOVER: graceful restart OK"
    notify "info" "🟢 Gateway 已恢复 (graceful)"
    write_state "restart_attempts" "0"
    write_state "consecutive_failures" "0"
    write_state "status" "\"healthy\""
    log_recovery "graceful_restart" "success"
    return 0
  fi

  # Step 2: launchctl hard restart
  log "RECOVER: launchctl kickstart"
  launchctl kickstart -k "gui/$(id -u)/ai.openclaw.gateway" 2>/dev/null || true
  sleep 8
  if check_gateway_process; then
    log "RECOVER: launchctl OK"
    notify "info" "🟢 Gateway 已恢复 (launchctl)"
    write_state "restart_attempts" "0"
    write_state "consecutive_failures" "0"
    write_state "status" "\"healthy\""
    log_recovery "launchctl_restart" "success"
    return 0
  fi

  # Step 3: Clear jiti cache + start
  log "RECOVER: clear jiti + start"
  rm -rf /tmp/jiti/
  "${OPENCLAW_BIN}" gateway start 2>>"${LOG_FILE}" || true
  sleep 8
  if check_gateway_process; then
    log "RECOVER: cache clear + start OK"
    notify "info" "🟢 Gateway 已恢复 (cache clear)"
    write_state "restart_attempts" "0"
    write_state "consecutive_failures" "0"
    write_state "status" "\"healthy\""
    log_recovery "cache_clear_restart" "success"
    return 0
  fi

  log "RECOVER: attempt ${attempt} failed"
  log_recovery "attempt_${attempt}" "failed"
  return 1
}

# --- Main ---
main() {
  log "START: watchdog v1.0 (interval=${CHECK_INTERVAL}s, max_failures=${MAX_FAILURES})"

  while true; do
    local healthy=true

    if ! check_gateway_process; then
      log "FAIL: process not running"
      healthy=false
    fi

    if ${healthy} && ! check_gateway_health; then
      healthy=false
    fi

    ${healthy} && check_memory

    if ${healthy}; then
      local prev
      prev=$(read_state "consecutive_failures")
      [[ ${prev} -gt 0 ]] && log "OK: recovered from ${prev} failures"
      write_state "consecutive_failures" "0"
      write_state "status" "\"healthy\""
    else
      local failures
      failures=$(read_state "consecutive_failures")
      failures=$((failures + 1))
      write_state "consecutive_failures" "${failures}"
      write_state "status" "\"unhealthy\""
      log "FAIL: consecutive=${failures}/${MAX_FAILURES}"
      [[ ${failures} -ge ${MAX_FAILURES} ]] && recover
    fi

    sleep "${CHECK_INTERVAL}"
  done
}

main "$@"
