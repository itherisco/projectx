#!/bin/bash
set -euo pipefail

profile="$(echo "${ITHERIS_DEPLOYMENT_PROFILE:-dev}" | tr '[:upper:]' '[:lower:]')"
timeout_secs="${ITHERIS_PROVIDER_HEALTH_TIMEOUT:-8}"

info() { echo "[provider-health] $*"; }
fail() { echo "[provider-health][ERROR] $*" >&2; exit 1; }

check_openai() {
  [ -n "${OPENAI_API_KEY:-}" ] || fail "OPENAI_API_KEY is missing"
  local code
  code="$(curl -sS -o /tmp/openai_health.json -w "%{http_code}" \
    --max-time "${timeout_secs}" \
    -H "Authorization: Bearer ${OPENAI_API_KEY}" \
    "https://api.openai.com/v1/models")" || fail "OpenAI health request failed"
  [ "${code}" = "200" ] || fail "OpenAI health check returned HTTP ${code}"
  info "OpenAI health check passed"
}

check_elevenlabs() {
  [ -n "${ELEVENLABS_API_KEY:-}" ] || fail "ELEVENLABS_API_KEY is missing"
  local code
  code="$(curl -sS -o /tmp/elevenlabs_health.json -w "%{http_code}" \
    --max-time "${timeout_secs}" \
    -H "xi-api-key: ${ELEVENLABS_API_KEY}" \
    "https://api.elevenlabs.io/v1/voices")" || fail "ElevenLabs health request failed"
  [ "${code}" = "200" ] || fail "ElevenLabs health check returned HTTP ${code}"
  info "ElevenLabs health check passed"
}

main() {
  info "profile=${profile}"
  case "${profile}" in
    dev)
      info "Skipping provider health checks in dev profile"
      ;;
    stage)
      check_openai
      ;;
    prod)
      check_openai
      check_elevenlabs
      ;;
    *)
      fail "Invalid ITHERIS_DEPLOYMENT_PROFILE: ${profile}"
      ;;
  esac
}

main "$@"
