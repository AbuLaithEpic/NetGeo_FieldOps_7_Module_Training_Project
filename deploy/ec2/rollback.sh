#!/usr/bin/env bash
# Make the previous release (or a given SHA) live again, with the same health check as deploy.sh.
# Usage: rollback.sh [sha]
# Note: this restores code only. It does not undo database schema changes.
set -euo pipefail
BASE=/opt/fieldops
TARGET="${1:-$(basename "$(readlink -f "$BASE/previous" 2>/dev/null || true)")}"
[ -n "$TARGET" ] && [ "$TARGET" != previous ] || { echo "no previous release recorded; pass a SHA"; exit 1; }
ACTION=ROLLBACK exec "$BASE/bin/deploy.sh" "$TARGET"
