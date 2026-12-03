#!/usr/bin/env bash
set -euo pipefail

E2E_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${E2E_DIR}/.." && pwd)"

TIER="all"
VERBOSE=false

usage() {
    cat <<'EOF'
Usage: ./E2E/run_e2e.sh [--tier <1|2|3|4|all>] [--verbose] [--help]

Options:
  --tier <1|2|3|4|all>   Run a specific E2E test tier or all tiers (default: all)
  --verbose              Print full swift test output while running
  -h, --help             Show this help message and exit

Exit Status:
  0  All executed tests passed (0 failures) and per-tier minimum case thresholds were met
  1  Preflight failure, test failure, or threshold violation
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --tier)
            if [[ $# -lt 2 ]]; then
                echo "Error: --tier requires an argument (1|2|3|4|all)." >&2
                exit 1
            fi
            TIER="$2"
            shift 2
            ;;
        --tier=*)
            TIER="${1#*=}"
            shift
            ;;
        --verbose)
            VERBOSE=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown argument '$1'." >&2
            usage >&2
            exit 1
            ;;
    esac
done

case "${TIER}" in
    1|2|3|4|all) ;;
    *)
        echo "Error: Invalid --tier value '${TIER}'. Expected 1, 2, 3, 4, or all." >&2
        exit 1
        ;;
esac

# Preflight 1: Strictly zero @testable import anywhere in E2E/
echo "==> [Preflight] Verifying zero '@testable import' in ${E2E_DIR}..."
TESTABLE_MATCHES=""
if command -v rg >/dev/null 2>&1; then
    TESTABLE_MATCHES="$(rg -n "@testable[[:space:]]+import" "${E2E_DIR}/Sources" "${E2E_DIR}/Tests" 2>/dev/null || true)"
else
    TESTABLE_MATCHES="$(grep -rnE "@testable[[:space:]]+import" "${E2E_DIR}/Sources" "${E2E_DIR}/Tests" 2>/dev/null || true)"
fi

if [[ -n "${TESTABLE_MATCHES}" ]]; then
    echo "Error: Opaque-box violation — '@testable import' found in E2E/:" >&2
    echo "${TESTABLE_MATCHES}" >&2
    exit 1
fi

# Preflight 2: Ensure root Package.swift exists
if [[ ! -f "${REPO_ROOT}/Package.swift" ]]; then
    echo "Error: Root Package.swift not found at ${REPO_ROOT}/Package.swift." >&2
    exit 1
fi

# Isolated runtime environment for all E2E tests
TMP_ROOT="$(mktemp -d "${E2E_DIR}/.e2e-tmp.XXXXXX" 2>/dev/null || mktemp -d)"
cleanup() {
    rm -rf "${TMP_ROOT}"
}
trap cleanup EXIT

export ANYTHING_E2E_REPO_ROOT="${REPO_ROOT}"
export ANYTHING_SETTINGS_PATH="${TMP_ROOT}/settings.json"
export ANYTHING_INDEX_SNAPSHOT_PATH="${TMP_ROOT}/index-snapshot.json"

declare -a TIERS_TO_RUN=()
if [[ "${TIER}" == "all" ]]; then
    TIERS_TO_RUN=(1 2 3 4)
else
    TIERS_TO_RUN=("${TIER}")
fi

min_threshold_for_tier() {
    case "$1" in
        1) echo 70 ;;
        2) echo 70 ;;
        3) echo 14 ;;
        4) echo 7 ;;
        *) echo 0 ;;
    esac
}

tier_label() {
    case "$1" in
        1) echo "Tier 1 (Feature)" ;;
        2) echo "Tier 2 (Boundary)" ;;
        3) echo "Tier 3 (Combination)" ;;
        4) echo "Tier 4 (Scenario)" ;;
        *) echo "Tier $1" ;;
    esac
}

TOTAL_EXECUTED=0
TOTAL_FAILED=0
OVERALL_OK=true
SUMMARY_ROWS=()

for t in "${TIERS_TO_RUN[@]}"; do
    FILTER="Tier${t}_"
    LOG_FILE="${TMP_ROOT}/tier${t}.log"
    MIN_REQ="$(min_threshold_for_tier "${t}")"
    LABEL="$(tier_label "${t}")"

    echo "==> Running ${LABEL} (filter: ${FILTER}, min cases: ${MIN_REQ})..."
    set +e
    if [[ "${VERBOSE}" == "true" ]]; then
        swift test --package-path "${E2E_DIR}" --filter "${FILTER}" 2>&1 | tee "${LOG_FILE}"
        SWIFT_EXIT=${PIPESTATUS[0]}
    else
        swift test --package-path "${E2E_DIR}" --filter "${FILTER}" >"${LOG_FILE}" 2>&1
        SWIFT_EXIT=$?
    fi
    set -e

    # Parse XCTest summary lines (sum across "Test Suite '<Target>' ... Executed N tests, with M failures")
    # Note: XCTest prints "Executed N tests, with M failures" for each case, suite, and "All tests" / "Selected tests".
    # Extract the "Test Suite 'All tests'" or "Test Suite 'Selected tests'" line if present, or fall back to summing "Test Suite 'Tier..." lines.
    PARSED_COUNTS="$(python3 - "${LOG_FILE}" <<'PY'
import re
import sys

log_path = sys.argv[1]
text = open(log_path, "r", encoding="utf-8", errors="replace").read()

all_tests_matches = re.findall(
    r"Test Suite '(?:All|Selected) tests'[^\n]*\n\s*Executed (\d+) tests?, with (\d+) failures?",
    text,
)
if all_tests_matches:
    executed = sum(int(m[0]) for m in all_tests_matches)
    failed = sum(int(m[1]) for m in all_tests_matches)
else:
    # Fallback: match SwiftPM / XCTest "Executed N tests, with M failures" on Test Suite lines excluding test cases
    suite_matches = re.findall(
        r"Test Suite 'Tier\d+[^']*Tests\.xctest'[^\n]*\n\s*Executed (\d+) tests?, with (\d+) failures?",
        text,
    )
    if suite_matches:
        executed = sum(int(m[0]) for m in suite_matches)
        failed = sum(int(m[1]) for m in suite_matches)
    else:
        executed = 0
        failed = 0

print(f"{executed} {failed}")
PY
)"
    EXECUTED="$(awk '{print $1}' <<<"${PARSED_COUNTS}")"
    FAILED="$(awk '{print $2}' <<<"${PARSED_COUNTS}")"

    if [[ "${VERBOSE}" != "true" ]] && [[ ${SWIFT_EXIT} -ne 0 || ${FAILED} -gt 0 || ${EXECUTED} -lt ${MIN_REQ} ]]; then
        echo "--- ${LABEL} output (tail 80 lines) ---" >&2
        tail -n 80 "${LOG_FILE}" >&2 || true
        echo "----------------------------------------" >&2
    fi

    STATUS="PASS"
    if [[ ${SWIFT_EXIT} -ne 0 ]] || [[ ${FAILED} -ne 0 ]] || [[ ${EXECUTED} -lt ${MIN_REQ} ]]; then
        STATUS="FAIL"
        OVERALL_OK=false
    fi

    TOTAL_EXECUTED=$((TOTAL_EXECUTED + EXECUTED))
    TOTAL_FAILED=$((TOTAL_FAILED + FAILED))
    SUMMARY_ROWS+=("$(printf "%-22s | %8d | %6d | %8d | %s" "${LABEL}" "${EXECUTED}" "${FAILED}" "${MIN_REQ}" "${STATUS}")")
done

echo ""
echo "==================== Anything E2E Summary ===================="
printf "%-22s | %8s | %6s | %8s | %s\n" "Tier" "Executed" "Failed" "MinReq" "Status"
echo "-----------------------+----------+--------+----------+-------"
for row in "${SUMMARY_ROWS[@]}"; do
    echo "${row}"
done
echo "-----------------------+----------+--------+----------+-------"
printf "%-22s | %8d | %6d | %8s | %s\n" "TOTAL" "${TOTAL_EXECUTED}" "${TOTAL_FAILED}" "-" "$( [[ "${OVERALL_OK}" == "true" ]] && echo "PASS" || echo "FAIL" )"
echo "=================================================================="

if [[ "${OVERALL_OK}" != "true" ]]; then
    exit 1
fi
exit 0
