#!/bin/bash
# PostToolUse hook — fires after Edit or Write tool calls.
# Warns when files that require an image rebuild are modified.

FILE=$(echo "$CLAUDE_TOOL_INPUT" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get('file_path', ''))
except Exception:
    print('')
" 2>/dev/null)

if echo "$FILE" | grep -qE '(config/.*\.conf|Dockerfile\.slurm|scripts/docker-entrypoint\.sh)'; then
    echo ""
    echo "┌─ REBUILD REQUIRED ──────────────────────────────────────────┐"
    echo "│ Modified: $FILE"
    echo "│ Config/Dockerfile changes are baked into the image.         │"
    echo "│ Rebuild: podman build -t slurm-lab:latest -f Dockerfile.slurm ."
    echo "│ Restart: ./build.sh restart                                 │"
    echo "└─────────────────────────────────────────────────────────────┘"
    echo ""
fi
