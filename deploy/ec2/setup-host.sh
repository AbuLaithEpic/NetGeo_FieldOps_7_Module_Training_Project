#!/usr/bin/env bash
# One-time, re-runnable preparation of an Ubuntu EC2 host for the FieldOps training API.
# Run as a sudo-capable user (e.g. ubuntu) from this directory:  ./setup-host.sh
# Secrets are generated on the host into /etc/fieldops/fieldops.env and never printed.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
BASE=/opt/fieldops
ENV_FILE=/etc/fieldops/fieldops.env
PROJECT_CODE="${PROJECT_CODE:-SAFWA}"
AWS_REGION="${AWS_REGION:-ap-southeast-5}"
DEPLOYER="$(id -un)"

log() { echo "== $*"; }

log "swap"
if ! swapon --show | grep -q /swapfile; then
  sudo fallocate -l 1G /swapfile
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null
  sudo swapon /swapfile
fi
grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null

log "packages"
pkgs="git curl python3-venv postgresql nginx"
command -v npm >/dev/null || pkgs="$pkgs nodejs npm"
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $pkgs >/dev/null

log "service user and directories"
id fieldops >/dev/null 2>&1 || sudo useradd --system --home-dir /nonexistent --shell /usr/sbin/nologin fieldops
sudo install -d -o "$DEPLOYER" -g "$DEPLOYER" -m 755 "$BASE" "$BASE/releases" "$BASE/bin"
sudo install -d -o root -g fieldops -m 750 /etc/fieldops

log "postgresql low-memory config"
PGVER="$(ls /etc/postgresql | sort -V | tail -1)"
sudo install -m 644 "$HERE/postgres-lowmem.conf" "/etc/postgresql/$PGVER/main/conf.d/fieldops-lowmem.conf"
sudo systemctl restart postgresql

log "database and runtime secrets"
if ! sudo test -f "$ENV_FILE"; then
  gen() { python3 -c "import secrets; print(secrets.token_urlsafe($1))"; }
  DB_PASS="$(gen 24)"
  sudo -u postgres psql -qtAc "SELECT 1 FROM pg_roles WHERE rolname='fieldops'" | grep -q 1 \
    || sudo -u postgres psql -qc "CREATE ROLE fieldops LOGIN"
  printf "ALTER ROLE fieldops PASSWORD '%s';\n" "$DB_PASS" | sudo -u postgres psql -q
  sudo -u postgres psql -qtAc "SELECT 1 FROM pg_database WHERE datname='fieldops'" | grep -q 1 \
    || sudo -u postgres createdb -O fieldops fieldops
  umask 077
  sudo tee "$ENV_FILE" >/dev/null <<EOF
# FieldOps runtime configuration (training staging). Not in Git. RELEASE_VERSION comes from each release.
PROJECT_CODE=$PROJECT_CODE
APP_ENV=staging
DATABASE_URL=postgresql+psycopg://fieldops:$DB_PASS@127.0.0.1:5432/fieldops
APP_SECRET=$(gen 48)
# Web and API share one origin through nginx, so no CORS origins are needed.
CORS_ORIGINS=
AWS_REGION=$AWS_REGION
S3_EVIDENCE_BUCKET=
SES_FROM_EMAIL=
SES_ALERT_TO_EMAIL=
SEED_DEMO=true
DEMO_DISPATCHER_PASSWORD=$(gen 12)
DEMO_TECH_PASSWORD=$(gen 12)
TRAINING_READINESS_FAIL=false
TRAINING_DELAY_MS=0
EOF
  sudo chown root:fieldops "$ENV_FILE"
  sudo chmod 640 "$ENV_FILE"
else
  echo "   $ENV_FILE exists, leaving it unchanged"
fi

log "systemd unit"
sudo install -m 644 "$HERE/fieldops-api.service" /etc/systemd/system/fieldops-api.service
sudo systemctl daemon-reload
sudo systemctl enable fieldops-api >/dev/null 2>&1

log "nginx site"
sudo install -m 644 "$HERE/fieldops-proxy.conf" /etc/nginx/fieldops-proxy.conf
sudo install -m 644 "$HERE/nginx-fieldops.conf" /etc/nginx/sites-available/fieldops
sudo ln -sfn /etc/nginx/sites-available/fieldops /etc/nginx/sites-enabled/fieldops
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t -q
sudo systemctl reload nginx

log "deploy scripts -> $BASE/bin"
install -m 755 "$HERE/deploy.sh" "$HERE/rollback.sh" "$HERE/ci-deploy.sh" "$BASE/bin/"

log "done. Next: $BASE/bin/deploy.sh main"
