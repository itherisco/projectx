#!/bin/bash
set -euo pipefail

required_runs="${1:-5}"
repo="${GITHUB_REPOSITORY:-}"
token="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
branch="${2:-main}"
workflow_name="${3:-CI}"

if [ -z "${repo}" ]; then
  echo "GITHUB_REPOSITORY is required (e.g. owner/repo)" >&2
  exit 1
fi
if [ -z "${token}" ]; then
  echo "GITHUB_TOKEN or GH_TOKEN is required" >&2
  exit 1
fi

api="https://api.github.com/repos/${repo}/actions/runs?branch=${branch}&status=completed&per_page=20"
json="$(curl -sS -H "Authorization: Bearer ${token}" -H "Accept: application/vnd.github+json" "${api}")"

conclusions="$(python3 -c '
import json, sys
required = int(sys.argv[1])
workflow_name = sys.argv[2]
data = json.load(sys.stdin)
runs = data.get("workflow_runs", [])
selected = []
for r in runs:
    if r.get("name") == workflow_name:
        selected.append(r.get("conclusion", ""))
    if len(selected) >= required:
        break
print("\n".join(selected))
' "$required_runs" "$workflow_name" <<<"${json}")"

count="$(echo "${conclusions}" | sed '/^$/d' | wc -l | tr -d ' ')"
if [ "${count}" -lt "${required_runs}" ]; then
  echo "Not enough completed ${workflow_name} runs on ${branch}: got ${count}, need ${required_runs}" >&2
  exit 1
fi

if echo "${conclusions}" | sed '/^$/d' | grep -v '^success$' >/dev/null 2>&1; then
  echo "Consecutive green check failed. Last ${required_runs} ${workflow_name} conclusions:" >&2
  echo "${conclusions}" >&2
  exit 1
fi

echo "Consecutive green check passed (${required_runs}/${required_runs}) for ${workflow_name} on ${branch}"
