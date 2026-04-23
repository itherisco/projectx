#!/usr/bin/env python3
import json
import re
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
SCORECARD = ROOT / "docs" / "operations" / "AI_READINESS_SCORECARD.md"
EVAL_REPORT = ROOT / "test_results" / "evaluation_report.json"
TEST_REPORT = ROOT / "test_results" / "test_report.json"


def fail(message: str) -> None:
    print(f"[readiness-gates][ERROR] {message}")
    sys.exit(1)


def parse_scorecard_rows(text: str):
    rows = []
    for line in text.splitlines():
        if not line.startswith("|"):
            continue
        if "MVP-Critical" in line or "---" in line:
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) < 6:
            continue
        # Section, Item, MVP-Critical, Score, Owner, Evidence
        if not cells[3].isdigit():
            continue
        rows.append(
            {
                "section": cells[0],
                "item": cells[1],
                "mvp_critical": cells[2].lower(),
                "score": int(cells[3]),
                "owner": cells[4],
                "evidence": cells[5],
            }
        )
    return rows


def check_scorecard() -> None:
    if not SCORECARD.exists():
        fail(f"missing scorecard: {SCORECARD}")
    text = SCORECARD.read_text(encoding="utf-8")
    rows = parse_scorecard_rows(text)
    if len(rows) < 20:
        fail("scorecard item-level register appears incomplete")

    for row in rows:
        if row["mvp_critical"] in {"yes", "true"} and row["score"] == 0:
            fail(f"MVP-critical row has score 0: {row['section']} / {row['item']}")
        if row["owner"] == "":
            fail(f"owner missing for row: {row['section']} / {row['item']}")
        if row["evidence"] == "":
            fail(f"evidence missing for row: {row['section']} / {row['item']}")


def check_eval_report() -> None:
    if not EVAL_REPORT.exists():
        fail(f"missing evaluation report: {EVAL_REPORT}")
    data = json.loads(EVAL_REPORT.read_text(encoding="utf-8"))
    required_top = [
        "evaluation_metadata",
        "overall_verdict",
        "feature_to_test_mapping",
        "issues_list",
        "security_privacy_assessment",
        "performance_metrics",
    ]
    for key in required_top:
        if key not in data:
            fail(f"evaluation report missing key: {key}")

    metadata = data["evaluation_metadata"]
    ts = metadata.get("evaluation_timestamp", "")
    # RFC3339-like check
    if not re.match(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}", ts):
        fail("evaluation_timestamp is not RFC3339-like")

    verdict = data["overall_verdict"]
    blocking_issues = verdict.get("blocking_issues")
    if not isinstance(blocking_issues, int):
        fail("overall_verdict.blocking_issues must be integer")

    high_issues = [
        i for i in data.get("issues_list", []) if str(i.get("severity", "")).upper() == "HIGH"
    ]
    if len(high_issues) > 0 and blocking_issues <= 0:
        fail("high severity issues present but blocking_issues is not positive")


def check_test_report() -> None:
    if not TEST_REPORT.exists():
        fail(f"missing test report: {TEST_REPORT}")
    data = json.loads(TEST_REPORT.read_text(encoding="utf-8"))
    summary = data.get("summary", {})
    total = int(summary.get("total_tests", 0))
    passed = int(summary.get("passed", 0))
    failed = int(summary.get("failed", 0))
    skipped = int(summary.get("skipped", 0))
    reported_sum = passed + failed + skipped

    results = data.get("test_results", [])
    actual_total = len(results)
    if total > 0 and actual_total != total:
        fail(f"test_report mismatch: total_tests={total} but entries={actual_total}")

    if actual_total > 0 and reported_sum == 0:
        fail("test_report summary counters are zero while test_results has entries")


def main() -> None:
    check_scorecard()
    check_eval_report()
    check_test_report()
    print("[readiness-gates] validation passed")


if __name__ == "__main__":
    main()
