#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

required_files=(
  "${ROOT_DIR}/docs/operations/AI_READINESS_SCORECARD.md"
  "${ROOT_DIR}/docs/operations/CITATION_RESPONSE_CONTRACT.md"
  "${ROOT_DIR}/docs/security/COMPLIANCE_CONTROL_MATRIX.md"
  "${ROOT_DIR}/docs/operations/SLO_AND_ALERTING.md"
  "${ROOT_DIR}/docs/operations/ROLLOUT_GOVERNANCE.md"
  "${ROOT_DIR}/docs/operations/MVP_SCOPE_PACKAGE.md"
  "${ROOT_DIR}/docs/operations/RISK_REGISTER.md"
  "${ROOT_DIR}/docs/operations/DATA_GOVERNANCE_AND_PROVENANCE.md"
  "${ROOT_DIR}/docs/operations/PROMPT_MODEL_CHANGE_CONTROL.md"
  "${ROOT_DIR}/docs/operations/UX_HITL_SPEC.md"
  "${ROOT_DIR}/docs/operations/EVALUATION_REPORTING_CONTRACT.md"
  "${ROOT_DIR}/docs/operations/TOOL_ACTION_SAFETY_CONTRACT.md"
  "${ROOT_DIR}/docs/operations/PILOT_EXECUTION_AND_GO_NO_GO.md"
)

for file in "${required_files[@]}"; do
  if [ ! -f "${file}" ]; then
    echo "[ai-readiness][ERROR] missing required file: ${file}"
    exit 1
  fi
done

if ! grep -Eq "confidence|sources|retrieved_at|fallback_used" "${ROOT_DIR}/adaptive-kernel/kernel/ipc/ChatProtocol.jl"; then
  echo "[ai-readiness][ERROR] citation/confidence fields missing in ChatProtocol"
  exit 1
fi

if ! grep -Eq "confidence|sources|fallback_used" "${ROOT_DIR}/itheris-daemon/src/ipc_server.rs"; then
  echo "[ai-readiness][ERROR] citation/confidence fields missing in ipc_server"
  exit 1
fi

if ! grep -q "hmac_sha256" "${ROOT_DIR}/adaptive-kernel/kernel/trust/FlowIntegrity.jl"; then
  echo "[ai-readiness][ERROR] FlowIntegrity is not using HMAC helper"
  exit 1
fi

if ! grep -q "flow_token required for high-risk IPC actions" "${ROOT_DIR}/itheris-daemon/src/ipc_server.rs"; then
  echo "[ai-readiness][ERROR] strict approval gate for high-risk IPC actions not found"
  exit 1
fi

if ! grep -q "audit chain verification" "${ROOT_DIR}/scripts/release_hardening_validation.sh"; then
  echo "[ai-readiness][ERROR] audit chain verification stage missing from release hardening"
  exit 1
fi

if ! grep -q "runtime isolation verification" "${ROOT_DIR}/scripts/release_hardening_validation.sh"; then
  echo "[ai-readiness][ERROR] runtime isolation verification stage missing from release hardening"
  exit 1
fi

if [ ! -f "${ROOT_DIR}/adaptive-kernel/tests/test_runtime_isolation_verification.jl" ]; then
  echo "[ai-readiness][ERROR] runtime isolation verification test missing"
  exit 1
fi

if ! grep -q "MVP-Critical" "${ROOT_DIR}/docs/operations/AI_READINESS_SCORECARD.md"; then
  echo "[ai-readiness][ERROR] scorecard missing MVP-critical owner view"
  exit 1
fi

if ! grep -q "Residual Risk Acceptance Rules" "${ROOT_DIR}/docs/operations/RISK_REGISTER.md"; then
  echo "[ai-readiness][ERROR] risk register residual risk policy missing"
  exit 1
fi

if ! grep -q "Freshness SLA" "${ROOT_DIR}/docs/operations/DATA_GOVERNANCE_AND_PROVENANCE.md"; then
  echo "[ai-readiness][ERROR] data governance freshness SLA missing"
  exit 1
fi

if ! grep -q "Required Change Package" "${ROOT_DIR}/docs/operations/PROMPT_MODEL_CHANGE_CONTROL.md"; then
  echo "[ai-readiness][ERROR] prompt/model change control package missing"
  exit 1
fi

if ! grep -q "Approval Workflow Requirements" "${ROOT_DIR}/docs/operations/UX_HITL_SPEC.md"; then
  echo "[ai-readiness][ERROR] UX/HITL approval workflow section missing"
  exit 1
fi

if ! grep -q "Idempotency and Retry Requirements" "${ROOT_DIR}/docs/operations/TOOL_ACTION_SAFETY_CONTRACT.md"; then
  echo "[ai-readiness][ERROR] tool action safety contract missing idempotency/retry controls"
  exit 1
fi

if ! grep -q "Required Top-Level Fields" "${ROOT_DIR}/docs/operations/EVALUATION_REPORTING_CONTRACT.md"; then
  echo "[ai-readiness][ERROR] evaluation reporting contract requirements missing"
  exit 1
fi

if ! grep -q "Broad Rollout Go/No-Go Checklist" "${ROOT_DIR}/docs/operations/PILOT_EXECUTION_AND_GO_NO_GO.md"; then
  echo "[ai-readiness][ERROR] pilot/go-no-go checklist missing"
  exit 1
fi

if ! grep -Eq "\"evaluation_metadata\"|\"overall_verdict\"|\"feature_to_test_mapping\"" "${ROOT_DIR}/test_results/evaluation_report.json"; then
  echo "[ai-readiness][ERROR] evaluation report missing required top-level fields"
  exit 1
fi

python3 "${ROOT_DIR}/scripts/check_readiness_gates.py"

echo "[ai-readiness] validation passed"

