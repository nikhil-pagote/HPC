#!/bin/bash
# PostToolUse hook — fires after a Bash tool call.
# Detects sbatch commands and shows the queue after submission.

CMD=$(echo "$CLAUDE_TOOL_INPUT" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get('command', ''))
except Exception:
    print('')
" 2>/dev/null)

if echo "$CMD" | grep -q "sbatch"; then
    sleep 1
    echo ""
    echo "── Queue after submission ────────────────────────────────────────"
    podman exec slurmctld squeue 2>/dev/null || echo "  (controller not running)"
    echo "──────────────────────────────────────────────────────────────────"
    echo ""
fi
