#!/bin/bash
set -euo pipefail

profile="$(echo "${ITHERIS_DEPLOYMENT_PROFILE:-dev}" | tr '[:upper:]' '[:lower:]')"

info() { echo "[provider-health] $*"; }

main() {
  info "profile=${profile}"
  info "Operating in local-only mode - no external provider health checks performed"
}

main "$@"
