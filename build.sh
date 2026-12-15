#!/usr/bin/env bash
#
# Builds and tests every Riffle implementation in this repository:
#
#   java     the reference implementation: one ./mvnw clean verify, which compiles, runs the unit
#            tests and both conformance suites (ConformanceTest, SchemaConformanceTest), and
#            checks Spotless, Javadoc and the JaCoCo coverage floors. The summary reports the unit
#            tests and the conformance suites separately, from Maven's test reports.
#   python   the port in ports/python: both conformance suites, then its own unit tests (pytest)
#
# Every selected step runs even when an earlier one fails. A summary lists each result, and the
# exit status is 0 only when every one passed (2 for a usage error).
#
# Environment:
#   JAVA_HOME   the JDK the Maven wrapper uses (default: the java on PATH)
#   PYTHON      the interpreter for the Python port (default: python3)

set -uo pipefail

usage() {
    cat <<'EOF'
Usage: ./build.sh [--offline] [--java-only | --python-only] [-h | --help]

  --offline      run Maven offline (-o), using only the local repository
  --java-only    build and test only the Java reference implementation
  --python-only  test only the Python port
  -h, --help     show this help

Environment: JAVA_HOME selects the JDK, PYTHON the Python interpreter (default python3).
EOF
}

offline=false
run_java=true
run_python=true
while (($#)); do
    case "$1" in
        --offline) offline=true ;;
        --java-only) run_python=false ;;
        --python-only) run_java=false ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            echo "build.sh: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done
if ! $run_java && ! $run_python; then
    echo "build.sh: --java-only and --python-only cannot be combined" >&2
    exit 2
fi

cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

python=${PYTHON:-python3}
# Keep the port's directory free of __pycache__ (it is ignored by Git, but nothing needs it).
export PYTHONDONTWRITEBYTECODE=1

results=()
failed=0

# record PASSED NAME DETAIL adds a summary line; PASSED is true or false.
record() {
    if $1; then
        results+=("PASS  $2 [$3]")
    else
        results+=("FAIL  $2 [$3]")
        failed=1
    fi
}

# run_step NAME COMMAND... runs COMMAND and records whether it passed.
run_step() {
    local name=$1
    shift
    printf '\n==> %s\n' "$name"
    local start=$SECONDS
    if "$@"; then
        record true "$name" "$((SECONDS - start))s"
    else
        record false "$name" "$((SECONDS - start))s"
    fi
}

reports=target/surefire-reports
conformance_suites=(io.github.dhoard.riffle.ConformanceTest io.github.dhoard.riffle.SchemaConformanceTest)

java_build() {
    local args=(-B -ntp)
    if $offline; then
        args+=(-o)
    fi
    # Reports from an earlier run must never stand in for this one, even if Maven fails to start.
    rm -rf "$reports"
    ./mvnw "${args[@]}" clean verify
}

# suite_attr NAME FILE prints a numeric attribute of the <testsuite> element of a Surefire report.
suite_attr() {
    sed -n "s/.*<testsuite [^>]*[[:space:]]$1=\"\([0-9]*\)\".*/\1/p" "$2" | head -n 1
}

# report_java_tests records the unit tests and the conformance suites as separate results.
report_java_tests() {
    local unit=(0 0 0 0) conformance=(0 0 0 0) found=() file name counts i
    for file in "$reports"/TEST-*.xml; do
        [[ -e $file ]] || continue
        name=$(sed -n 's/.*<testsuite [^>]*[[:space:]]name="\([^"]*\)".*/\1/p' "$file" | head -n 1)
        counts=("$(suite_attr tests "$file")" "$(suite_attr failures "$file")"
            "$(suite_attr errors "$file")" "$(suite_attr skipped "$file")")
        if [[ " ${conformance_suites[*]} " == *" $name "* ]]; then
            found+=("$name")
            for i in 0 1 2 3; do conformance[i]=$((conformance[i] + ${counts[i]:-0})); done
        else
            for i in 0 1 2 3; do unit[i]=$((unit[i] + ${counts[i]:-0})); done
        fi
    done
    record_tests "java: unit tests" "${unit[@]}" 1
    record_tests "java: conformance suites (language, schema)" "${conformance[@]}" \
        $((${#found[@]} == ${#conformance_suites[@]}))
}

# record_tests NAME TESTS FAILURES ERRORS SKIPPED COMPLETE records one group of Java tests.
record_tests() {
    local name=$1 tests=$2 failures=$3 errors=$4 skipped=$5 complete=$6 detail
    if ((tests == 0)); then
        record false "$name" "no test reports in $reports"
        return
    fi
    detail="$tests tests, $failures failed, $errors errors, $skipped skipped"
    if ((!complete)); then
        record false "$name" "$detail; a suite's report is missing"
    else
        record "$( ((failures + errors == 0)) && echo true || echo false)" "$name" "$detail"
    fi
}

# port ARGS... runs the Python interpreter inside ports/python.
port() {
    if ! command -v "$python" >/dev/null 2>&1; then
        echo "build.sh: Python interpreter not found: $python (set PYTHON to choose another)" >&2
        return 1
    fi
    (cd ports/python && "$python" "$@")
}

port_unit_tests() {
    if command -v "$python" >/dev/null 2>&1 && ! "$python" -c 'import pytest' >/dev/null 2>&1; then
        echo "build.sh: pytest is not installed for $python; install it, for example: $python -m pip install pytest" >&2
        return 1
    fi
    port -m pytest -q -p no:cacheprovider tests
}

if $run_java; then
    run_step "java: ./mvnw clean verify (build, tests, Spotless, Javadoc, coverage)" java_build
    report_java_tests
fi
if $run_python; then
    run_step "python: unit tests (pytest)" port_unit_tests
    run_step "python: language conformance suite" port run_conformance.py
    run_step "python: schema conformance suite" port run_schema_conformance.py
fi

printf '\n==> Summary\n'
printf '  %s\n' "${results[@]}"
if ((failed)); then
    echo "BUILD FAILED"
    exit 1
fi
echo "BUILD SUCCEEDED"
