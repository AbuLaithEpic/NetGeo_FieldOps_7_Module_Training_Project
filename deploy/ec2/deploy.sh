#!/usr/bin/env bash
# Build a git ref of FieldOps into /opt/fieldops/releases/<sha>, make it live, and health-check it.
# If the new release is not ready, the previous release is restored automatically.
# Usage: deploy.sh [git-ref]   (default: main; a branch, tag or commit SHA)
set -euo pipefail

REF="${1:-main}"
ACTION="${ACTION:-DEPLOY}"
BASE=/opt/fieldops
REPO_URL="${REPO_URL:-git@github.com:AbuLaithEpic/NetGeo_FieldOps_7_Module_Training_Project.git}"
MIRROR="$BASE/repo.git"
ENV_FILE=/etc/fieldops/fieldops.env
KEEP_RELEASES=5
HEALTH_URL=http://127.0.0.1/health/ready   # through nginx, so the whole path is tested

log()    { echo "[$(date -u +%FT%TZ)] $*"; }
record() { echo "$(date -u +%FT%TZ) $*" >> "$BASE/deploy.log"; }

exec 9>"$BASE/.deploy.lock"
flock -n 9 || { log "another deploy is already running"; exit 1; }

# Fetch (a rollback to a cached SHA still works if GitHub is unreachable)
[ -d "$MIRROR" ] || git clone --quiet --mirror "$REPO_URL" "$MIRROR"
git --git-dir="$MIRROR" remote update --prune >/dev/null 2>&1 || log "WARNING: fetch failed, using cached refs"
SHA="$(git --git-dir="$MIRROR" rev-parse --verify --quiet "$REF^{commit}")" || { log "unknown ref: $REF"; exit 1; }
SHORT="${SHA:0:7}"
REL="$BASE/releases/$SHA"
CURRENT="$(readlink -f "$BASE/current" 2>/dev/null || true)"

if [ "$CURRENT" = "$REL" ] && [ "${FORCE:-0}" != 1 ]; then
  log "$SHORT is already live (FORCE=1 to redeploy)"; exit 0
fi

# Build (skipped when this SHA was built before)
if [ ! -f "$REL/.complete" ]; then
  log "building $SHORT"
  rm -rf "$REL"; mkdir -p "$REL"
  git --git-dir="$MIRROR" archive "$SHA" backend web | tar -x -C "$REL"
  python3 -m venv "$REL/backend/.venv"
  "$REL/backend/.venv/bin/pip" install --quiet --no-cache-dir --disable-pip-version-check -r "$REL/backend/requirements.txt"
  ( cd "$REL/web" \
    && npm ci --no-audit --no-fund --loglevel=error \
    && VITE_API_BASE_URL=/ npm run build --silent \
    && rm -rf node_modules )
  echo "RELEASE_VERSION=$SHORT" > "$REL/release.env"
  touch "$REL/.complete"
fi

# Schema bootstrap (idempotent: creates missing tables, seeds demo users only into an empty DB)
log "database bootstrap"
sudo -u fieldops env PYTHONDONTWRITEBYTECODE=1 bash -c \
  "set -a; . '$ENV_FILE'; . '$REL/release.env'; set +a; cd '$REL/backend' && exec .venv/bin/python -m app.init_db"

switch_to() { ln -sfn "$1" "$BASE/.current.tmp" && mv -Tf "$BASE/.current.tmp" "$BASE/current"; }
healthy() {
  local body
  for _ in $(seq 1 30); do
    if body="$(curl -fsS -m 3 "$HEALTH_URL" 2>/dev/null)" && grep -q "\"release\":\"$1\"" <<<"$body"; then
      echo "$body"; return 0
    fi
    sleep 2
  done
  return 1
}

if [ -n "$CURRENT" ]; then ln -sfn "$CURRENT" "$BASE/.previous.tmp" && mv -Tf "$BASE/.previous.tmp" "$BASE/previous"; fi
log "switching live release to $SHORT"
switch_to "$REL"
sudo systemctl restart fieldops-api

if healthy "$SHORT"; then
  record "$ACTION ok $SHORT ref=$REF"
  log "live: $SHORT"
else
  log "health check FAILED for $SHORT"
  sudo journalctl -u fieldops-api -n 25 --no-pager || true
  if [ -n "$CURRENT" ]; then
    PREV_SHORT="$(basename "$CURRENT" | cut -c1-7)"
    switch_to "$CURRENT"
    sudo systemctl restart fieldops-api
    if healthy "$PREV_SHORT" >/dev/null; then log "auto-rolled back to $PREV_SHORT"; else log "WARNING: $PREV_SHORT is not healthy either"; fi
    record "$ACTION FAILED $SHORT ref=$REF -> auto-rollback $PREV_SHORT"
  else
    record "$ACTION FAILED $SHORT ref=$REF (no previous release)"
  fi
  exit 1
fi

# Keep the newest releases, never removing current or previous
keep=" $(readlink -f "$BASE/current") $(readlink -f "$BASE/previous" 2>/dev/null || true) "
ls -1dt "$BASE"/releases/*/ 2>/dev/null | sed 's#/$##' | tail -n +$((KEEP_RELEASES + 1)) | while read -r d; do
  case "$keep" in *" $d "*) ;; *) rm -rf "$d"; log "pruned $(basename "$d" | cut -c1-7)";; esac
done
