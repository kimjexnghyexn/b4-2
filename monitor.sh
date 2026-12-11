#!/bin/bash
# ============================================================
# monitor.sh - agent-leak-app 프로세스 관제 (B4-2)
#   ./monitor.sh      : 2초마다 측정 (기본값)
#   ./monitor.sh 5    : 5초마다 측정
#   앱이 뜰 때까지 기다렸다가 측정하고, 앱이 사라지면 기록 후 종료
# ============================================================

AGENT_LOG_DIR="${AGENT_LOG_DIR:-/var/log/agent-app}"
APP_NAME="agent-leak-app"
LOG_FILE="$AGENT_LOG_DIR/monitor.log"
INTERVAL="${1:-2}"

SEEN=0
echo "===== MONITOR START (every ${INTERVAL}s) =====" | tee -a "$LOG_FILE"

while true; do
    NOW=$(date '+%Y-%m-%d %H:%M:%S')
    PID=$(pgrep -n -f "$APP_NAME")

    if [ -z "$PID" ]; then
        if [ "$SEEN" -eq 0 ]; then
            echo "[$NOW] waiting for $APP_NAME..."
        else
            echo "[$NOW] PROCESS GONE" | tee -a "$LOG_FILE"
            exit 1
        fi
    else
        SEEN=1
        CPU=$(top -b -n 2 -d 0.5 -p "$PID" | tail -n 1 | awk '{ print $9 }')
        RSS_KB=$(ps -p "$PID" -o rss= | tr -d ' ')
        if [ -n "$RSS_KB" ]; then
            echo "[$NOW] PID:$PID CPU:${CPU}% MEM:$((RSS_KB / 1024))MB" | tee -a "$LOG_FILE"
        fi
    fi

    sleep "$INTERVAL"
done