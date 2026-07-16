#!/bin/sh
set -eu

PYTHON=${PYTHON:-python}

json_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/[[:cntrl:]]//g'
}

RUNNING=1
PID=123
CORE_VERSION='1.13.14'
RUNTIME_STATUS=running
MODE_STATE=china_direct
HEALTH_STATE=normal
NETWORK_STATE='attached-tcp-only:br0'
NODE_COUNT=7
LAST_ERROR='test "quoted" value\path'
INNER_RESPONSE="{\"running\":${RUNNING},\"pid\":\"$(json_escape "${PID}")\",\"core_version\":\"$(json_escape "${CORE_VERSION}")\",\"runtime_status\":\"$(json_escape "${RUNTIME_STATUS}")\",\"mode\":\"$(json_escape "${MODE_STATE}")\",\"health\":\"$(json_escape "${HEALTH_STATE}")\",\"network\":\"$(json_escape "${NETWORK_STATE}")\",\"node_count\":${NODE_COUNT},\"last_error\":\"$(json_escape "${LAST_ERROR}")\"}"
RESPONSE=$(printf '%s' "${INNER_RESPONSE}" | sed 's/\\/\\\\/g; s/"/\\"/g; s/[[:cntrl:]]//g')

printf '{"result": "%s"}' "${RESPONSE}" | "${PYTHON}" -c '
import json, sys
outer = json.load(sys.stdin)
inner = json.loads(outer["result"])
assert inner["running"] == 1
assert inner["mode"] == "china_direct"
assert inner["health"] == "normal"
assert inner["network"] == "attached-tcp-only:br0"
assert inner["node_count"] == 7
assert inner["last_error"] == "test \"quoted\" value\\path"
print("OK: rogsoft nested status JSON is valid")
'
