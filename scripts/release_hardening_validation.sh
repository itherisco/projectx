#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${ROOT}/release_validation"
mkdir -p "${OUT_DIR}"
source "${ROOT}/scripts/itheris_env_defaults.sh"
DEBUG_LOG_PATH="/home/badra/projectx/.cursor/debug-5b0013.log"

debug_log() {
  local run_id="$1"
  local hypothesis_id="$2"
  local location="$3"
  local message="$4"
  local data="$5"
  # #region agent log
  printf '{"sessionId":"5b0013","runId":"%s","hypothesisId":"%s","location":"%s","message":"%s","data":%s,"timestamp":%s}\n' \
    "${run_id}" "${hypothesis_id}" "${location}" "${message}" "${data}" "$(date +%s%3N)" >> "${DEBUG_LOG_PATH}"
  # #endregion
}

run_with_eagain_retry() {
  local label="$1"
  local output_file="$2"
  shift 2
  local attempt=1
  local max_attempts=3

  while [ "${attempt}" -le "${max_attempts}" ]; do
    debug_log "post-fix" "H6" "scripts/release_hardening_validation.sh:run_with_eagain_retry" \
      "Starting command attempt" "{\"label\":\"${label}\",\"attempt\":${attempt},\"max_attempts\":${max_attempts}}"
    set +e
    "$@" > >(tee "${output_file}") 2>&1
    local rc=$?
    set -e

    local saw_eagain=false
    if grep -q "Resource temporarily unavailable (os error 11)" "${output_file}"; then
      saw_eagain=true
    fi

    debug_log "post-fix" "H6" "scripts/release_hardening_validation.sh:run_with_eagain_retry" \
      "Finished command attempt" "{\"label\":\"${label}\",\"attempt\":${attempt},\"rc\":${rc},\"saw_eagain\":${saw_eagain}}"

    if [ "${rc}" -eq 0 ]; then
      return 0
    fi

    if [ "${saw_eagain}" != "true" ] || [ "${attempt}" -ge "${max_attempts}" ]; then
      return "${rc}"
    fi

    echo "[release-validation] ${label} hit transient os error 11; retrying (${attempt}/${max_attempts})"
    attempt=$((attempt + 1))
  done
}

run_stage() {
  local label="$1"
  local output_file="$2"
  shift 2
  debug_log "post-fix" "H7" "scripts/release_hardening_validation.sh:run_stage" "Stage start" "{\"label\":\"${label}\",\"output\":\"${output_file}\"}"
  if run_with_eagain_retry "${label}" "${output_file}" "$@"; then
    debug_log "post-fix" "H7" "scripts/release_hardening_validation.sh:run_stage" "Stage success" "{\"label\":\"${label}\"}"
    return 0
  else
    local rc=$?
    debug_log "post-fix" "H7" "scripts/release_hardening_validation.sh:run_stage" "Stage failure" "{\"label\":\"${label}\",\"rc\":${rc}}"
    echo "[release-validation][ERROR] stage failed: ${label} (rc=${rc})"
    return "${rc}"
  fi
}

echo "[release-validation] starting"
debug_log "post-fix" "H6" "scripts/release_hardening_validation.sh:main" "Release validation started" "{\"out_dir\":\"${OUT_DIR}\"}"

echo "[release-validation] startup + IPC validation"
run_stage "startup + IPC validation" "${OUT_DIR}/startup_validation.log" bash "${ROOT}/scripts/test_startup_validation.sh"

echo "[release-validation] ai readiness controls validation"
run_stage "ai readiness controls validation" "${OUT_DIR}/ai_readiness_validation.log" bash "${ROOT}/scripts/validate_ai_readiness.sh"

echo "[release-validation] strict confirmation policy check"
if [ "${ITHERIS_STRICT_CONFIRMATION:-1}" != "1" ] && [ "${ITHERIS_STRICT_CONFIRMATION:-}" != "true" ]; then
  echo "ITHERIS_STRICT_CONFIRMATION must be enabled for release validation" | tee "${OUT_DIR}/strict_confirmation.log"
  exit 1
fi
echo "strict confirmation enabled" | tee "${OUT_DIR}/strict_confirmation.log"

echo "[release-validation] security + regression sweep"
run_stage "security + regression sweep" "${OUT_DIR}/security_regression.log" bash "${ROOT}/scripts/test_itheris_integration.sh"

echo "[release-validation] hardening regression tests"
run_stage "hardening regression tests" "${OUT_DIR}/hardening_regression.log" julia --project="${ROOT}/adaptive-kernel" "${ROOT}/adaptive-kernel/tests/test_p0_p2_hardening.jl"

echo "[release-validation] runtime isolation verification"
run_stage "runtime isolation verification" "${OUT_DIR}/runtime_isolation_verification.log" julia --project="${ROOT}/adaptive-kernel" "${ROOT}/adaptive-kernel/tests/test_runtime_isolation_verification.jl"

echo "[release-validation] libitheris resolver shim"
run_stage "libitheris resolver shim" "${OUT_DIR}/libitheris_resolver_shim.log" julia --project="${ROOT}/adaptive-kernel" "${ROOT}/adaptive-kernel/tests/test_libitheris_resolver_shim.jl"

echo "[release-validation] trust->confirmation->audit integration"
run_stage "trust->confirmation->audit integration" "${OUT_DIR}/trust_audit_integration.log" julia --project="${ROOT}/adaptive-kernel" "${ROOT}/adaptive-kernel/tests/test_trust_audit_integration.jl"

echo "[release-validation] rust secure confirmation tests"
run_with_eagain_retry \
  "rust secure confirmation tests" \
  "${OUT_DIR}/rust_secure_confirmation_tests.log" \
  bash -c "cd \"${ROOT}/itheris-daemon\" && CARGO_BUILD_JOBS=1 RUST_TEST_THREADS=1 cargo test secure_confirmation -- --nocapture"

echo "[release-validation] tui policy tests"
run_stage \
  "tui policy tests" \
  "${OUT_DIR}/tui_policy_tests.log" \
  bash -c "cd \"${ROOT}/tui\" && CARGO_BUILD_JOBS=1 RUST_TEST_THREADS=1 cargo test --bin itheris-tui -- --nocapture"

echo "[release-validation] desktop launch unit tests"
run_stage "desktop launch unit tests" "${OUT_DIR}/desktop_ui_unit_tests.log" python3 -m unittest "${ROOT}/tests/desktop_app/test_launch_test_unit.py"

echo "[release-validation] audit chain verification"
AUDIT_CHAIN_FILE="${OUT_DIR}/audit_chain_events.log"
JARVIS_EVENT_LOG_KEY="${JARVIS_EVENT_LOG_KEY:-release-hardening-key}" ADAPTIVE_KERNEL_EVENT_LOG="${AUDIT_CHAIN_FILE}" \
  julia --project="${ROOT}/adaptive-kernel" -e 'include("'"${ROOT}"'/adaptive-kernel/src/Persistence/Persistence.jl"); using .Persistence; Persistence.save_event(Dict("type"=>"state_dump","data"=>Dict("phase"=>"release"))); Persistence.save_audit_event("RELEASE_VALIDATION"; actor="release_script", trust_level="TRUST_LIMITED", decision="CHECK", details=Dict{String,Any}("stage"=>"audit_chain"));' >/dev/null
JARVIS_EVENT_LOG_KEY="${JARVIS_EVENT_LOG_KEY:-release-hardening-key}" ADAPTIVE_KERNEL_EVENT_LOG="${AUDIT_CHAIN_FILE}" \
  run_stage "audit chain verification" "${OUT_DIR}/audit_chain.log" julia --project="${ROOT}/adaptive-kernel" "${ROOT}/scripts/check_audit_chain.jl"

echo "[release-validation] generating summary"
cat > "${OUT_DIR}/summary.txt" <<EOF
Release hardening validation completed.
- startup_validation: PASS
- ai_readiness_validation: PASS
- security_regression: PASS
- hardening_regression: PASS
- runtime_isolation_verification: PASS
- libitheris_resolver_shim: PASS
- trust_audit_integration: PASS
- rust_secure_confirmation_tests: PASS
- tui_policy_tests: PASS
- desktop_ui_unit_tests: PASS
- audit_chain: PASS
- timestamp: $(date -Iseconds)
EOF

echo "[release-validation] complete: ${OUT_DIR}/summary.txt"
