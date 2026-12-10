#!/usr/bin/env bash
# Forced command for the GitHub Actions SSH key. In ~/.ssh/authorized_keys on the server:
#   restrict,command="/opt/fieldops/bin/ci-deploy.sh" ssh-ed25519 AAAA... github-actions-deploy@fieldops
# Whatever the client asks to run, this key can only do: deploy <40-character commit SHA>
set -euo pipefail
read -r action sha extra <<<"${SSH_ORIGINAL_COMMAND:-}"
if [ "${action:-}" = deploy ] && [[ "${sha:-}" =~ ^[0-9a-f]{40}$ ]] && [ -z "${extra:-}" ]; then
  exec /opt/fieldops/bin/deploy.sh "$sha"
fi
echo "rejected: this key may only run 'deploy <commit-sha>'" >&2
exit 2
