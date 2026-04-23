# Evaluation Reporting Contract

## Objective

Ensure evaluation outputs are consistent, machine-checkable, and gate-ready across CI and release workflows.

## Required Top-Level Fields

- `evaluation_metadata`
- `overall_verdict`
- `feature_to_test_mapping`
- `issues_list`
- `security_privacy_assessment`
- `performance_metrics`

## Minimum Verdict Fields

- `overall_status`
- `production_readiness`
- `confidence_level`
- `blocking_issues`

## Consistency Rules

- `production_readiness` must align with `blocking_issues` and issue severities.
- Every `HIGH` severity issue must have mitigation or explicit risk acceptance.
- `evaluation_timestamp` must be RFC3339.
- Paths in reports must reference current repository layout.

## Validation Hook

- `scripts/validate_ai_readiness.sh` verifies contract presence and required keys.
