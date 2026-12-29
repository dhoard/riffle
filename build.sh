#!/usr/bin/env bash
#
# Builds and tests the Riffle repository. Every selected step runs even when an
# earlier one fails; the summary lists each result and the exit status is 0 only
# when every selected step passed (2 for a usage error).
#
# Environment:
#   JAVA_HOME  the JDK the Maven wrapper uses in implementations/java (default: java on PATH)
#   PYTHON     the Python interpreter for the Python module and shared checks (default: python3)
#   Go and Rust honor their standard toolchain environment conventions.
#   NODE       the Node.js executable for the TypeScript module (default: node); npm is taken from PATH
#   DOTNET     the .NET SDK executable for the C# module (default: dotnet)
#   NUGET_OFFLINE_FEED  local NuGet feed for --offline C# restore (default: $HOME/.nuget/packages)
#   ZIG        the Zig compiler for the Zig module (default: zig)
#   LUA        the Lua interpreter for the Lua module (default: lua)
#
# Shared checks and packaging inspection use python3 (standard library) even when
# a selector other than --python-only is chosen; document this as common tooling.

set -uo pipefail

usage() {
    cat <<'USAGE'
Usage: ./build.sh [--offline] [--java-only | --python-only | --go-only | --rust-only | --typescript-only | --csharp-only | --zig-only | --lua-only] [-h | --help]

  (no selector)   build and test all eight implementations plus shared checks
  --java-only     build and test only the Java implementation
  --python-only   test only the Python implementation
  --go-only       build and test only the Go implementation
  --rust-only     build and test only the Rust implementation
  --typescript-only
                  build and test only the TypeScript implementation
  --csharp-only   build and test only the C# implementation
  --zig-only      format, build, and test only the Zig implementation
  --lua-only      syntax-check and test only the Lua implementation
  --offline       use only locally available tools and cached dependencies
  -h, --help      show this help

Environment: JAVA_HOME selects the JDK; PYTHON selects the Python interpreter
(default python3); NODE selects the Node.js executable (default node); DOTNET
selects the .NET SDK executable (default dotnet); NUGET_OFFLINE_FEED selects the
local NuGet feed used by --offline for C#; ZIG selects the Zig compiler (default zig);
LUA selects the Lua interpreter (default lua). Shared checks and package inspection
use python3.
USAGE
}

offline=false
selector=""
while (($#)); do
    case "$1" in
        --offline) offline=true ;;
        --java-only | --python-only | --go-only | --rust-only | --typescript-only | --csharp-only | --zig-only | --lua-only)
            if [[ -n $selector && $selector != "$1" ]]; then
                echo "build.sh: only one --*-only selector may be given" >&2
                usage >&2
                exit 2
            fi
            selector=$1
            ;;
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

# Every step writes shared build outputs under the checkout (Maven target/,
# Python build/, Go coverage.out, Cargo target/, TypeScript dist/), so serialize concurrent
# invocations of the same build script instead of letting them corrupt each
# other's state. flock releases automatically if the process exits.
if command -v flock >/dev/null 2>&1; then
    exec 9<"${BASH_SOURCE[0]}" || exit 1
    if ! flock -n 9; then
        echo "build.sh: waiting for another build of this checkout to finish..." >&2
        flock 9 || exit 1
    fi
fi

cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
root=$PWD
python=${PYTHON:-python3}
export PYTHONDONTWRITEBYTECODE=1

run_java=false
run_python=false
run_go=false
run_rust=false
run_typescript=false
run_csharp=false
run_zig=false
run_lua=false
run_shared=false
case "$selector" in
    "") run_java=true; run_python=true; run_go=true; run_rust=true; run_typescript=true; run_csharp=true; run_zig=true; run_lua=true; run_shared=true ;;
    --java-only) run_java=true ;;
    --python-only) run_python=true ;;
    --go-only) run_go=true ;;
    --rust-only) run_rust=true ;;
    --typescript-only) run_typescript=true ;;
    --csharp-only) run_csharp=true ;;
    --zig-only) run_zig=true ;;
    --lua-only) run_lua=true ;;
esac

results=()
failed=0

record() {
    if $1; then
        results+=("PASS  $2 [$3]")
    else
        results+=("FAIL  $2 [$3]")
        failed=1
    fi
}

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

# run_step_captured NAME COMMAND... runs COMMAND with output shown and captures
# conformance summary lines in the record detail.
run_step_captured() {
    local name=$1
    shift
    printf '\n==> %s\n' "$name"
    local start=$SECONDS
    local log
    log=$(mktemp "${TMPDIR:-/tmp}/riffle-build-captured.XXXXXX") || {
        echo "build.sh: could not create a temporary log file" >&2
        record false "$name" "could not create a temporary log file"
        return
    }
    local ok=true
    "$@" >"$log" 2>&1 || ok=false
    cat "$log"
    local detail="$((SECONDS - start))s"
    local counts
    counts=$(grep -oE '(language|schema) conformance: [0-9]+/[0-9]+ passed' "$log" | paste -sd ';' - || true)
    rm -f "$log"
    if [[ -n $counts ]]; then
        detail="$counts; $detail"
    fi
    record "$ok" "$name" "$detail"
}

require_command() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "build.sh: required command not found: $1${2:+ ($2)}" >&2
        return 1
    fi
}

# ------------------------------------------------------------------------------------------------
# Shared checks

check_license_copies() {
    "$python" - "$root" <<'PY'
import os
import sys
root = sys.argv[1]
source = os.path.join(root, "LICENSE")
with open(source, "rb") as fh:
    expected = fh.read()
paths = [
    "implementations/java/README.md",  # existence sanity for layout
    "implementations/python/LICENSE",
    "implementations/go/LICENSE",
    "implementations/rust/LICENSE",
    "implementations/typescript/LICENSE",
    "implementations/csharp/LICENSE",
    "implementations/zig/LICENSE",
    "implementations/lua/LICENSE",
]
for rel in paths[1:]:
    path = os.path.join(root, rel)
    if not os.path.isfile(path):
        print(f"missing license copy: {rel}", file=sys.stderr)
        sys.exit(1)
    with open(path, "rb") as fh:
        if fh.read() != expected:
            print(f"license copy differs from root LICENSE: {rel}", file=sys.stderr)
            sys.exit(1)
print(f"license: {len(paths) - 1} package copies match LICENSE")
PY
}

if $run_shared; then
    run_step "shared: meta-schema copies match SCHEMA_SPEC.md §15" \
        "$python" scripts/check-meta-schema.py
    run_step "shared: meta-schema check self-test" \
        "$python" scripts/check-meta-schema.py --self-test
    run_step "shared: Unicode 17.0.0 category tables match their data file" \
        "$python" scripts/generate-unicode-categories.py --check
    run_step "shared: package license copies match LICENSE" check_license_copies
fi

# ------------------------------------------------------------------------------------------------
# Java

reports="target/surefire-reports"
conformance_suites=(io.github.dhoard.riffle.ConformanceTest io.github.dhoard.riffle.SchemaConformanceTest)

java_build() {
    local args=(-B -ntp)
    if $offline; then
        args+=(-o)
    fi
    rm -rf "implementations/java/$reports"
    (cd implementations/java && ./mvnw "${args[@]}" clean verify)
}

suite_attr() {
    sed -n "s/.*<testsuite [^>]*[[:space:]]$1=\"\([0-9]*\)\".*/\1/p" "$2" | head -n 1
}

record_tests() {
    local name=$1 tests=$2 failures=$3 errors=$4 skipped=$5 complete=$6 detail
    if ((tests == 0)); then
        record false "$name" "no test reports in implementations/java/$reports"
        return
    fi
    detail="$tests tests, $failures failed, $errors errors, $skipped skipped"
    if ((!complete)); then
        record false "$name" "$detail; a suite's report is missing"
    else
        record "$( ((failures + errors == 0)) && echo true || echo false)" "$name" "$detail"
    fi
}

report_java_tests() {
    local unit=(0 0 0 0) conformance=(0 0 0 0) found=() file name counts i
    local dir="implementations/java/$reports"
    for file in "$dir"/TEST-*.xml; do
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

java_package_check() {
    "$python" - "$root" <<'PY'
import glob
import os
import sys
import zipfile

root = sys.argv[1]
jars = [p for p in glob.glob(os.path.join(root, "implementations/java/target/*.jar"))
        if not p.endswith(("-sources.jar", "-javadoc.jar"))]
if len(jars) != 1:
    print(f"expected one main JAR, found {jars}", file=sys.stderr)
    sys.exit(1)
jar = jars[0]
with open(os.path.join(root, "LICENSE"), "rb") as fh:
    license_bytes = fh.read()
with open(os.path.join(root, "conformance/schema/meta-schema.riffle"), "rb") as fh:
    meta_bytes = fh.read()
with zipfile.ZipFile(jar) as zf:
    names = set(zf.namelist())
    if "META-INF/LICENSE" not in names:
        print("JAR is missing META-INF/LICENSE", file=sys.stderr)
        sys.exit(1)
    if zf.read("META-INF/LICENSE") != license_bytes:
        print("JAR META-INF/LICENSE differs from root LICENSE", file=sys.stderr)
        sys.exit(1)
    resource = "io/github/dhoard/riffle/meta-schema.riffle"
    if resource not in names:
        print("JAR is missing the embedded meta-schema resource", file=sys.stderr)
        sys.exit(1)
    if zf.read(resource) != meta_bytes:
        print("JAR meta-schema differs from the shared corpus", file=sys.stderr)
        sys.exit(1)
print(f"java: {os.path.basename(jar)} contains META-INF/LICENSE and the embedded meta-schema")
PY
}

java_jar_smoke() {
    local java_bin="java" javac_bin="javac"
    if [[ -n ${JAVA_HOME:-} ]]; then
        java_bin="$JAVA_HOME/bin/java"
        javac_bin="$JAVA_HOME/bin/javac"
    fi
    if [[ ! -x $javac_bin ]] && ! command -v "$javac_bin" >/dev/null 2>&1; then
        echo "build.sh: javac not found (needed for the Java JAR smoke test)" >&2
        return 1
    fi
    local jar=""
    local candidate
    for candidate in implementations/java/target/*.jar; do
        [[ -e $candidate ]] || continue
        case "$candidate" in
            *-sources.jar | *-javadoc.jar) continue ;;
        esac
        jar=$candidate
    done
    if [[ -z $jar ]]; then
        echo "build.sh: no main Java JAR found for the smoke test" >&2
        return 1
    fi
    local tmp
    tmp=$(mktemp -d) || return 1
    cat >"$tmp/Smoke.java" <<'JAVA'
import io.github.dhoard.riffle.Riffle;
import io.github.dhoard.riffle.RiffleNull;
import io.github.dhoard.riffle.RiffleObject;
import io.github.dhoard.riffle.RiffleProblem;
import io.github.dhoard.riffle.RiffleSchema;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.List;

public final class Smoke {
    public static void main(String[] args) throws Exception {
        String text = "port = 8080\nnullable ~\n";
        RiffleObject doc = Riffle.parseOne(text);
        if (!Riffle.writeOne(doc).equals(text)) {
            throw new RuntimeException("canonical write mismatch");
        }
        if (!doc.getString("port").equals("8080")) {
            throw new RuntimeException("string access mismatch");
        }
        if (!(doc.get("nullable") instanceof RiffleNull)) {
            throw new RuntimeException("explicit null mismatch");
        }
        String meta;
        try (InputStream in = Riffle.class.getResourceAsStream("/io/github/dhoard/riffle/meta-schema.riffle")) {
            if (in == null) {
                throw new RuntimeException("missing embedded meta-schema resource");
            }
            meta = new String(in.readAllBytes(), StandardCharsets.UTF_8);
        }
        RiffleSchema schema = RiffleSchema.parse(meta);
        RiffleObject metaDoc = Riffle.parseOne(meta);
        List<RiffleProblem> problems = schema.validate(metaDoc);
        if (!problems.isEmpty()) {
            throw new RuntimeException("meta-schema self-validation failed: " + problems);
        }
        System.out.println("java: JAR smoke test passed");
    }
}
JAVA
    local rc=0
    "$javac_bin" -cp "$jar" -d "$tmp" "$tmp/Smoke.java" && "$java_bin" -cp "$jar:$tmp" Smoke || rc=$?
    rm -rf "$tmp"
    return $rc
}

if $run_java; then
    run_step "java: ./mvnw clean verify (build, tests, Spotless, Javadoc, coverage)" java_build
    report_java_tests
    run_step "java: package contents (license and embedded meta-schema)" java_package_check
    run_step "java: JAR smoke test (parse, write, embedded meta-schema)" java_jar_smoke
fi

# ------------------------------------------------------------------------------------------------
# Python

python_run() {
    if ! command -v "$python" >/dev/null 2>&1; then
        echo "build.sh: Python interpreter not found: $python (set PYTHON to choose another)" >&2
        return 1
    fi
    (cd implementations/python && "$python" "$@")
}

python_unit_tests() {
    if ! command -v "$python" >/dev/null 2>&1; then
        echo "build.sh: Python interpreter not found: $python" >&2
        return 1
    fi
    if ! "$python" -c 'import pytest' >/dev/null 2>&1; then
        echo "build.sh: pytest is not installed for $python; install it, for example: $python -m pip install pytest" >&2
        return 1
    fi
    (cd implementations/python && "$python" -m pytest -q -p no:cacheprovider tests)
}

# The Python coverage floor (statements and branches combined, unit tests plus both conformance
# runners); the module measured 96% when the floor was set.
python_coverage_floor=94

python_coverage() {
    if ! command -v "$python" >/dev/null 2>&1; then
        echo "build.sh: Python interpreter not found: $python" >&2
        return 1
    fi
    if ! "$python" -c 'import coverage, pytest' >/dev/null 2>&1; then
        echo "build.sh: coverage and pytest are needed for $python; install them, for example: $python -m pip install coverage pytest" >&2
        return 1
    fi
    local tmp
    tmp=$(mktemp -d) || return 1
    (
        set -e
        cd implementations/python
        export COVERAGE_FILE="$tmp/.coverage"
        "$python" -m coverage run --branch --source=riffle -m pytest -q -p no:cacheprovider tests >/dev/null
        "$python" -m coverage run --branch --source=riffle -a run_conformance.py >/dev/null
        "$python" -m coverage run --branch --source=riffle -a run_schema_conformance.py >/dev/null
        "$python" -m coverage report --fail-under="$python_coverage_floor" | tail -n 1
        echo "python: coverage floor ${python_coverage_floor}% (statements and branches)"
    )
    local rc=$?
    rm -rf "$tmp"
    return $rc
}

python_package_smoke() {
    if ! command -v "$python" >/dev/null 2>&1; then
        echo "build.sh: Python interpreter not found: $python" >&2
        return 1
    fi
    if ! "$python" -m build --version >/dev/null 2>&1; then
        echo "build.sh: the Python 'build' package is not installed for $python" >&2
        return 1
    fi
    local tmp
    tmp=$(mktemp -d) || return 1
    (
        set -e
        cd implementations/python
        env -u PYTHONDONTWRITEBYTECODE "$python" -m build --no-isolation --outdir "$tmp/dist" . >/dev/null
        "$python" - "$tmp/dist" <<'PY'
import glob
import os
import sys
import tarfile
import zipfile

dist = sys.argv[1]
wheels = glob.glob(os.path.join(dist, "*.whl"))
sdists = glob.glob(os.path.join(dist, "*.tar.gz"))
if len(wheels) != 1 or len(sdists) != 1:
    raise SystemExit(f"expected one wheel and one sdist, found {wheels} {sdists}")
with zipfile.ZipFile(wheels[0]) as zf:
    names = set(zf.namelist())
    for required in ["riffle/__init__.py", "riffle/meta-schema.riffle"]:
        if required not in names:
            raise SystemExit(f"wheel is missing {required}")
    if not any(n.endswith("/licenses/LICENSE") or n == "riffle-0.1.0.dist-info/LICENSE" for n in names):
        raise SystemExit("wheel is missing the MIT license")
    if any("conformance/" in n or "snapshots/" in n for n in names):
        raise SystemExit("wheel includes repository corpus or snapshot files")
with tarfile.open(sdists[0]) as tf:
    names = tf.getnames()
    if not any(n.endswith("/riffle/meta-schema.riffle") for n in names):
        raise SystemExit("sdist is missing the meta-schema")
    if not any(n.endswith("/LICENSE") for n in names):
        raise SystemExit("sdist is missing the MIT license")
    if any("/conformance/" in n or "/research/" in n for n in names):
        raise SystemExit("sdist includes repository corpus or research files")
    if any("/tests/" in n for n in names):
        raise SystemExit("sdist includes repository-only tests")
PY
        "$python" -m venv "$tmp/venv"
        "$tmp/venv/bin/python" -m pip install --no-index --no-deps --quiet "$tmp"/dist/*.whl
        cat > "$tmp/check.py" <<'PY'
import os
import sys
import riffle

assert os.path.abspath(riffle.__file__).startswith(os.path.abspath(sys.prefix)), riffle.__file__
doc = riffle.parse_one(b"port = 8080\nnullable ~\n")
assert riffle.write_one(doc) == b"port = 8080\nnullable ~\n"
assert riffle.as_int64(riffle.get(doc, "/port")) == 8080
assert riffle.is_null(riffle.get(doc, "/nullable"))
schema = riffle.load_schema(riffle.META_SCHEMA_TEXT.encode("utf-8"))
meta = riffle.parse_one(riffle.META_SCHEMA_TEXT.encode("utf-8"))
assert schema.validate(meta) == []
print("python: installed wheel smoke test passed")
PY
        (cd "$tmp" && "$tmp/venv/bin/python" "$tmp/check.py")
    )
    local rc=$?
    rm -rf "$tmp"
    rm -rf implementations/python/build implementations/python/riffle.egg-info
    return $rc
}

if $run_python; then
    run_step "python: unit tests (pytest)" python_unit_tests
    run_step_captured "python: language conformance suite" \
        python_run run_conformance.py
    run_step_captured "python: schema conformance suite" \
        python_run run_schema_conformance.py
    run_step "python: coverage with floor (unit tests and both runners)" python_coverage
    if $offline; then
        printf '\n==> python: package smoke skipped in offline mode (no package installation)\n'
    else
        run_step "python: package build and isolated wheel smoke test" python_package_smoke
    fi
fi

# ------------------------------------------------------------------------------------------------
# Go

go_env=()
if $offline; then
    go_env=(GOPROXY=off GOSUMDB=off GOTOOLCHAIN=local)
fi

go_run() {
    if ! command -v go >/dev/null 2>&1; then
        echo "build.sh: Go toolchain not found" >&2
        return 1
    fi
    (cd implementations/go && env "${go_env[@]}" "$@")
}

go_format_check() {
    if ! command -v gofmt >/dev/null 2>&1; then
        echo "build.sh: gofmt not found" >&2
        return 1
    fi
    local out
    out=$(cd implementations/go && find . -name '*.go' -not -path './target/*' -print0 | xargs -0 gofmt -l)
    if [[ -n $out ]]; then
        echo "gofmt found unformatted files:"
        echo "$out"
        return 1
    fi
    echo "gofmt: clean"
}

# The Go statement-coverage floor; the module measured 92.8% when the floor was set.
go_coverage_floor=90

go_coverage() {
    if ! command -v go >/dev/null 2>&1; then
        echo "build.sh: Go toolchain not found" >&2
        return 1
    fi
    rm -f implementations/go/coverage.out
    (
        cd implementations/go &&
            env "${go_env[@]}" go test -count=1 -coverprofile=coverage.out ./... &&
            go tool cover -func=coverage.out | tail -n 1 | awk -v floor="$go_coverage_floor" '{
                total = $NF
                sub(/%$/, "", total)
                printf "go: statement coverage %s%% (floor %s%%)\n", total, floor
                if (total + 0 < floor + 0) {
                    print "go: statement coverage is below the floor" > "/dev/stderr"
                    exit 1
                }
            }'
    )
    local rc=$?
    rm -f implementations/go/coverage.out
    return $rc
}

go_consumer_smoke() {
    if ! command -v go >/dev/null 2>&1; then
        echo "build.sh: Go toolchain not found" >&2
        return 1
    fi
    local tmp
    tmp=$(mktemp -d) || return 1
    cat >"$tmp/go.mod" <<MOD
module riffleconsumer

go 1.23

require github.com/dhoard/riffle/implementations/go v0.0.0

replace github.com/dhoard/riffle/implementations/go => $root/implementations/go
MOD
    cat >"$tmp/main.go" <<'GO'
package main

import (
	"fmt"

	riffle "github.com/dhoard/riffle/implementations/go"
)

func main() {
	doc, err := riffle.ParseOne([]byte("port = 8080\nnullable ~\n"))
	if err != nil {
		panic(err)
	}
	out, err := riffle.WriteOne(doc)
	if err != nil {
		panic(err)
	}
	if string(out) != "port = 8080\nnullable ~\n" {
		panic("canonical output mismatch")
	}
	port, err := riffle.Get(doc, "/port")
	if err != nil {
		panic(err)
	}
	if n, err := port.AsInt64(); err != nil || n != 8080 {
		panic("integer interpretation failed")
	}
	schema, err := riffle.LoadSchema(riffle.MetaSchema())
	if err != nil {
		panic(err)
	}
	meta, err := riffle.ParseOne(riffle.MetaSchema())
	if err != nil {
		panic(err)
	}
	if problems := schema.Validate(meta); len(problems) != 0 {
		panic(fmt.Sprintf("meta-schema self-validation failed: %v", problems))
	}
	fmt.Println("go: standalone consumer smoke test passed")
}
GO
    local rc=0
    (cd "$tmp" && env "${go_env[@]}" go run .) || rc=$?
    rm -rf "$tmp"
    return $rc
}

if $run_go; then
    run_step "go: gofmt check" go_format_check
    run_step "go: go vet ./..." go_run go vet ./...
    run_step "go: go build ./..." go_run go build ./...
    run_step "go: unit and runner tests" go_run go test -count=1 -skip '^(TestLanguageConformance|TestSchemaConformance)$' ./...
    run_step_captured "go: language conformance suite" \
        go_run go test -count=1 -v -run '^TestLanguageConformance$' ./...
    run_step_captured "go: schema conformance suite" \
        go_run go test -count=1 -v -run '^TestSchemaConformance$' ./...
    run_step "go: race tests (go test -race ./...)" go_run go test -count=1 -race ./...
    run_step "go: coverage report with floor" go_coverage
    run_step "go: standalone consumer smoke test" go_consumer_smoke
fi

# ------------------------------------------------------------------------------------------------
# Rust

cargo_flags=()
if $offline; then
    cargo_flags=(--offline)
fi

rust_run() {
    if ! command -v cargo >/dev/null 2>&1; then
        echo "build.sh: Rust toolchain not found (cargo)" >&2
        return 1
    fi
    (cd implementations/rust && cargo "${cargo_flags[@]}" "$@")
}

# The Rust line-coverage floor (library, unit, integration, and conformance tests, measured with
# cargo-llvm-cov); the crate measured 92.9% when the floor was set.
rust_coverage_floor=90

rust_coverage() {
    if ! command -v cargo >/dev/null 2>&1; then
        echo "build.sh: Rust toolchain not found (cargo)" >&2
        return 1
    fi
    if ! cargo llvm-cov --version >/dev/null 2>&1; then
        echo "build.sh: cargo-llvm-cov is not installed; install it with: rustup component add llvm-tools-preview && cargo install cargo-llvm-cov --locked" >&2
        return 1
    fi
    local out rc=0
    out=$(rust_run llvm-cov --locked --summary-only --fail-under-lines "$rust_coverage_floor" 2>&1) || rc=$?
    grep -E '^TOTAL|^error[:[]' <<<"$out"
    echo "rust: line coverage floor ${rust_coverage_floor}%"
    if ((rc != 0)); then
        echo "rust: coverage failed or is below the floor" >&2
    fi
    return "$rc"
}

rust_consumer_smoke() {
    if ! command -v cargo >/dev/null 2>&1; then
        echo "build.sh: Rust toolchain not found (cargo)" >&2
        return 1
    fi
    local tmp
    tmp=$(mktemp -d) || return 1
    cat >"$tmp/Cargo.toml" <<TOML
[package]
name = "riffle-consumer"
version = "0.0.0"
edition = "2021"

[dependencies]
riffle = { path = "$root/implementations/rust" }
TOML
    mkdir -p "$tmp/src"
    cat >"$tmp/src/main.rs" <<'RS'
use riffle::{parse_one, write_one, Schema};

fn main() {
    let doc = parse_one(b"port = 8080\nnullable ~\n").expect("parse");
    assert_eq!(write_one(&doc).expect("write"), b"port = 8080\nnullable ~\n");
    assert_eq!(doc.get("/port").expect("get").as_i64().expect("int"), 8080);
    assert_eq!(doc.get("/nullable").expect("get").kind(), riffle::Kind::Null);
    let schema = Schema::load(riffle::META_SCHEMA_TEXT.as_bytes()).expect("load meta-schema");
    let meta = parse_one(riffle::META_SCHEMA_TEXT.as_bytes()).expect("parse meta-schema");
    assert!(schema.validate(&meta).is_empty());
    println!("rust: standalone consumer smoke test passed");
}
RS
    local rc=0
    (cd "$tmp" && cargo "${cargo_flags[@]}" run --quiet) || rc=$?
    rm -rf "$tmp"
    return $rc
}

rust_package_check() {
    local crate="implementations/rust/target/package-verify/package/riffle-0.1.0.crate"
    if [[ ! -f $crate ]]; then
        echo "build.sh: missing packaged crate $crate" >&2
        return 1
    fi
    local listing
    listing=$(tar -tzf "$crate")
    for required in "riffle-0.1.0/src/meta-schema.riffle" "riffle-0.1.0/LICENSE" "riffle-0.1.0/README.md"; do
        if ! grep -qx "$required" <<<"$listing"; then
            echo "build.sh: packaged crate is missing $required" >&2
            return 1
        fi
    done
    if grep -qE 'tests/(language_conformance|schema_conformance|runner_self_tests|support)' <<<"$listing"; then
        echo "build.sh: packaged crate includes repository-only conformance tests" >&2
        return 1
    fi
    echo "rust: packaged crate contains library sources, embedded meta-schema, README and LICENSE"
}

if $run_rust; then
    run_step "rust: cargo fmt --all -- --check" rust_run fmt --all -- --check
    run_step "rust: cargo clippy --locked --all-targets -- -D warnings" \
        rust_run clippy --locked --all-targets -- -D warnings
    run_step "rust: cargo build --locked" rust_run build --locked
    run_step "rust: unit tests (cargo test --locked --lib)" rust_run test --locked --lib
    run_step "rust: doctests (cargo test --locked --doc)" rust_run test --locked --doc
    run_step "rust: unit and contract tests" \
        rust_run test --locked --test implementation --test introducers --test streams \
            --test runner_self_tests --test spec_contract --test pattern_contract \
            --test schema_contract --test extra_contract
    run_step_captured "rust: language conformance suite" \
        rust_run test --locked --test language_conformance -- --nocapture
    run_step_captured "rust: schema conformance suite" \
        rust_run test --locked --test schema_conformance -- --nocapture
    run_step "rust: coverage with floor (cargo llvm-cov)" rust_coverage
    run_step "rust: rustdoc with warnings denied" \
        env RUSTDOCFLAGS="-D warnings" cargo "${cargo_flags[@]}" doc --locked --no-deps --manifest-path implementations/rust/Cargo.toml
    run_step "rust: cargo package --locked (verification build)" \
        rust_run package --locked --allow-dirty --quiet --target-dir target/package-verify
    run_step "rust: packaged crate contents" rust_package_check
    run_step "rust: standalone consumer smoke test" rust_consumer_smoke
fi

# ------------------------------------------------------------------------------------------------
# TypeScript

node=${NODE:-node}

ts_run() {
    if ! command -v "$node" >/dev/null 2>&1; then
        echo "build.sh: Node.js not found: $node (set NODE to choose another)" >&2
        return 1
    fi
    if ! command -v npm >/dev/null 2>&1; then
        echo "build.sh: npm not found" >&2
        return 1
    fi
    (cd implementations/typescript && "$@")
}

ts_install() {
    local args=(ci --no-audit --no-fund)
    if $offline; then
        args+=(--offline)
    fi
    ts_run npm "${args[@]}"
}

ts_consumer_smoke() {
    if ! command -v npm >/dev/null 2>&1; then
        echo "build.sh: npm not found" >&2
        return 1
    fi
    local tmp
    tmp=$(mktemp -d) || return 1
    (
        set -e
        cd implementations/typescript
        npm pack --silent --ignore-scripts --pack-destination "$tmp" >/dev/null
        cd "$tmp"
        tarball=$(ls riffle-*.tgz)
        listing=$(tar -tzf "$tarball")
        for required in package/package.json package/LICENSE package/README.md package/src/meta-schema.riffle \
            package/dist/src/index.js package/dist/src/index.d.ts package/dist/src/generated/meta-schema-text.js; do
            if ! grep -qx "$required" <<<"$listing"; then
                echo "build.sh: packed tarball is missing $required" >&2
                exit 1
            fi
        done
        if grep -qE '^package/(dist/test|test|node_modules|scripts)/' <<<"$listing"; then
            echo "build.sh: packed tarball includes repository-only files" >&2
            exit 1
        fi
        mkdir consumer
        cd consumer
        printf '{"name":"riffle-consumer","version":"0.0.0","private":true,"type":"module"}\n' >package.json
        npm install --silent --no-audit --no-fund --offline "../$tarball" >/dev/null
        cat >check.mjs <<'JS'
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { META_SCHEMA_TEXT, RiffleSchema, parseOne, writeOne } from "riffle";

const doc = parseOne("port = 8080\nnullable ~\n");
if (writeOne(doc) !== "port = 8080\nnullable ~\n") throw new Error("canonical write mismatch");
if (doc.get("/port").asInt64() !== 8080n) throw new Error("integer interpretation failed");
if (!doc.get("/nullable").isNull()) throw new Error("explicit null mismatch");
const published = readFileSync(createRequire(import.meta.url).resolve("riffle/meta-schema.riffle"), "utf-8");
if (published !== META_SCHEMA_TEXT) throw new Error("embedded meta-schema differs from the packaged copy");
const schema = RiffleSchema.load(META_SCHEMA_TEXT);
const problems = schema.validate(parseOne(META_SCHEMA_TEXT));
if (problems.length !== 0) throw new Error(`meta-schema self-validation failed: ${problems.join("; ")}`);
console.log("typescript: packed tarball consumer smoke test passed");
JS
        "$node" check.mjs
    )
    local rc=$?
    rm -rf "$tmp"
    return $rc
}

if $run_typescript; then
    run_step "typescript: npm ci (pinned dev tools, no runtime dependencies)" ts_install
    run_step "typescript: build (tsc strict, embedded meta-schema)" ts_run npm run --silent build
    run_step "typescript: unit tests with coverage floors (node --test)" ts_run npm run --silent coverage
    run_step_captured "typescript: language conformance suite" \
        ts_run "$node" dist/test/run-conformance.js
    run_step_captured "typescript: schema conformance suite" \
        ts_run "$node" dist/test/run-schema-conformance.js
    run_step "typescript: packed tarball contents and consumer smoke test" ts_consumer_smoke
fi


# ------------------------------------------------------------------------------------------------
# C#

dotnet_bin=${DOTNET:-dotnet}

cs_run() {
    if ! command -v "$dotnet_bin" >/dev/null 2>&1; then
        echo "build.sh: .NET SDK not found: $dotnet_bin (set DOTNET to choose another)" >&2
        return 1
    fi
    (cd implementations/csharp && env DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 \
        DOTNET_CLI_DO_NOT_USE_MSBUILD_SERVER=1 MSBUILDDISABLENODEREUSE=1 UseSharedCompilation=false \
        "$dotnet_bin" "$@" 9>&-)
}

cs_restore() {
    if ! command -v "$dotnet_bin" >/dev/null 2>&1; then
        echo "build.sh: .NET SDK not found: $dotnet_bin (set DOTNET to choose another)" >&2
        return 1
    fi
    if $offline; then
        local feed="${NUGET_OFFLINE_FEED:-$HOME/.nuget/packages}"
        if [[ ! -d $feed ]]; then
            echo "build.sh: offline NuGet feed not found: $feed (pre-populate it or set NUGET_OFFLINE_FEED)" >&2
            return 1
        fi
        local config
        config=$(mktemp "${TMPDIR:-/tmp}/riffle-nuget-offline.XXXXXX") || return 1
        cat >"$config" <<XML
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
    <add key="riffle-offline" value="$feed" />
  </packageSources>
</configuration>
XML
        local rc=0
        cs_run restore Riffle.sln --locked-mode --configfile "$config" -p:NuGetAudit=false || rc=$?
        rm -f "$config"
        return "$rc"
    fi
    cs_run restore Riffle.sln --locked-mode
}

# The C# line-coverage floor for the handwritten Riffle library, excluding the generated Unicode
# table; the library measured 97.7% when the floor was set. Both runners run in-process from the
# test project, and the separate runner commands verify the command-line output and exit codes.
csharp_coverage_floor=90

cs_test() {
    cs_run test tests/Riffle.Tests/Riffle.Tests.csproj -c Release --no-build --no-restore \
        -p:CollectCoverage=true \
        -p:Threshold="$csharp_coverage_floor" \
        -p:ThresholdType=line \
        '-p:Include=[Riffle]*' \
        '-p:ExcludeByFile=**/Generated/UnicodeCategories.g.cs'
}

cs_package_check() {
    "$python" - "$root" <<'PY'
import os
import sys
import xml.etree.ElementTree as ET
import zipfile

root = sys.argv[1]
package = os.path.join(root, "implementations/csharp/artifacts/packages/Dhoard.Riffle.0.1.0.nupkg")
if not os.path.isfile(package):
    print(f"missing package: {package}", file=sys.stderr)
    sys.exit(1)
with open(os.path.join(root, "LICENSE"), "rb") as fh:
    license_bytes = fh.read()
with open(os.path.join(root, "conformance/schema/meta-schema.riffle"), "rb") as fh:
    meta_bytes = fh.read()
required = [
    "lib/net10.0/Riffle.dll",
    "lib/net10.0/Riffle.xml",
    "README.md",
    "LICENSE",
    "meta-schema.riffle",
    "Dhoard.Riffle.nuspec",
]
with zipfile.ZipFile(package) as zf:
    names = set(zf.namelist())
    for name in required:
        if name not in names:
            print(f"package is missing {name}", file=sys.stderr)
            sys.exit(1)
    if zf.read("LICENSE") != license_bytes:
        print("package LICENSE differs from root LICENSE", file=sys.stderr)
        sys.exit(1)
    if zf.read("meta-schema.riffle") != meta_bytes:
        print("package meta-schema differs from the shared corpus", file=sys.stderr)
        sys.exit(1)
    for name in names:
        if (
            name.startswith(("tests/", "test/", "conformance/", "obj/", "bin/", "artifacts/"))
            or name.endswith((".cs", ".pdb", ".csproj"))
            or "/obj/" in name
            or "/bin/" in name
        ):
            print(f"package includes repository-only or intermediate file: {name}", file=sys.stderr)
            sys.exit(1)
    nuspec = ET.fromstring(zf.read("Dhoard.Riffle.nuspec"))

    def local(element):
        return element.tag.rsplit("}", 1)[-1]

    metadata = next((child for child in nuspec if local(child) == "metadata"), None)
    if metadata is None:
        print("package nuspec has no metadata", file=sys.stderr)
        sys.exit(1)
    values = {local(child): (child.text or "") for child in metadata}
    package_id = values.get("id")
    version = values.get("version")
    if package_id != "Dhoard.Riffle" or version != "0.1.0":
        print(f"unexpected package identity {package_id} {version}", file=sys.stderr)
        sys.exit(1)
    if any(local(element) == "dependency" for element in nuspec.iter()):
        print("package declares runtime or test dependencies", file=sys.stderr)
        sys.exit(1)
print("csharp: package contains the DLL, API XML, README, MIT license, and published meta-schema")
PY
}

cs_consumer_smoke() {
    if ! command -v "$dotnet_bin" >/dev/null 2>&1; then
        echo "build.sh: .NET SDK not found: $dotnet_bin" >&2
        return 1
    fi
    local tmp
    tmp=$(mktemp -d) || return 1
    (
        set -e
        cd implementations/csharp
        rm -rf artifacts/packages
        env DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 \
            DOTNET_CLI_DO_NOT_USE_MSBUILD_SERVER=1 MSBUILDDISABLENODEREUSE=1 UseSharedCompilation=false \
            "$dotnet_bin" pack src/Riffle/Riffle.csproj -c Release --no-build --no-restore \
            -o artifacts/packages >/dev/null 9>&-
        mkdir -p "$tmp/consumer"
        cat >"$tmp/consumer/NuGet.config" <<XML
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
    <add key="riffle-package" value="$root/implementations/csharp/artifacts/packages" />
  </packageSources>
</configuration>
XML
        cat >"$tmp/consumer/consumer.csproj" <<'CSPROJ'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net10.0</TargetFramework>
    <Nullable>enable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Dhoard.Riffle" Version="0.1.0" />
  </ItemGroup>
</Project>
CSPROJ
        cat >"$tmp/consumer/Program.cs" <<'CS'
using System.Text;
using Riffle;

RiffleMap document = RiffleCodec.ParseOne(Encoding.UTF8.GetBytes("port = 8080\nnullable ~\n"));
if (RiffleCodec.WriteOne(document) != "port = 8080\nnullable ~\n")
{
    throw new InvalidOperationException("canonical write mismatch");
}
if (document.Get("/port").AsInt64() != 8080)
{
    throw new InvalidOperationException("integer access mismatch");
}
if (!document.Get("/nullable").IsNull())
{
    throw new InvalidOperationException("explicit null mismatch");
}
RiffleSchema schema = RiffleSchema.Load("""
    riffleSchema = 0.1.0
    root {
        type = map
        keys {
            port {
                type = integer
                min = 1
                max = 65535
            }
            nullable {
                type = null
            }
            label {
                type = string
                optional = true
                default = service
            }
        }
    }
    """);
RiffleMap filled = schema.ApplyDefaults(document);
if (RiffleCodec.WriteOne(filled) != "port = 8080\nnullable ~\nlabel = service\n")
{
    throw new InvalidOperationException("defaults mismatch");
}
RiffleSchema meta = RiffleSchema.Load(RiffleSchema.MetaSchemaText);
RiffleMap metaDocument = RiffleCodec.ParseOne(RiffleSchema.MetaSchemaText);
if (meta.Validate(metaDocument).Count != 0)
{
    throw new InvalidOperationException("meta-schema self-validation failed");
}
Console.WriteLine("csharp: package consumer smoke test passed");
CS
        local cache="$tmp/packages"
        mkdir -p "$cache"
        env DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 NUGET_PACKAGES="$cache" \
            DOTNET_CLI_DO_NOT_USE_MSBUILD_SERVER=1 MSBUILDDISABLENODEREUSE=1 UseSharedCompilation=false \
            "$dotnet_bin" restore "$tmp/consumer/consumer.csproj" \
            --configfile "$tmp/consumer/NuGet.config" -p:NuGetAudit=false >/dev/null 9>&-
        env DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 NUGET_PACKAGES="$cache" \
            DOTNET_CLI_DO_NOT_USE_MSBUILD_SERVER=1 MSBUILDDISABLENODEREUSE=1 UseSharedCompilation=false \
            "$dotnet_bin" run --project "$tmp/consumer/consumer.csproj" -c Release --no-restore 9>&-
    )
    local rc=$?
    rm -rf "$tmp"
    return $rc
}

if $run_csharp; then
    run_step "csharp: dotnet --version (module global.json)" cs_run --version
    run_step "csharp: restore Riffle.sln --locked-mode" cs_restore
    run_step "csharp: build Riffle.sln -c Release (warnings as errors)" \
        cs_run build Riffle.sln -c Release --no-restore -warnaserror
    run_step "csharp: dotnet format --verify-no-changes" \
        cs_run format Riffle.sln --verify-no-changes --no-restore
    run_step "csharp: unit tests with coverage floor (90% line, handwritten library)" cs_test
    run_step_captured "csharp: language conformance suite" \
        cs_run run --project tests/Riffle.Conformance -c Release --no-build --no-restore -- language ../../conformance
    run_step_captured "csharp: schema conformance suite" \
        cs_run run --project tests/Riffle.Conformance -c Release --no-build --no-restore -- schema ../../conformance/schema
    run_step "csharp: conformance runner self-test (exit 0, 1, 2)" \
        cs_run run --project tests/Riffle.Conformance -c Release --no-build --no-restore -- selftest
    run_step "csharp: package contents and isolated NuGet consumer smoke test" cs_consumer_smoke
    run_step "csharp: package contents (DLL, XML docs, README, license, meta-schema)" cs_package_check
fi


# ------------------------------------------------------------------------------------------------
# Zig

zig_bin=${ZIG:-zig}

zig_run() {
    if ! command -v "$zig_bin" >/dev/null 2>&1; then
        echo "build.sh: Zig compiler not found: $zig_bin (set ZIG to choose another)" >&2
        return 1
    fi
    (cd implementations/zig && "$zig_bin" "$@")
}

zig_format_check() {
    if ! command -v "$zig_bin" >/dev/null 2>&1; then
        echo "build.sh: Zig compiler not found: $zig_bin" >&2
        return 1
    fi
    local out
    out=$(cd implementations/zig && "$zig_bin" fmt --check src build.zig 2>&1)
    local rc=$?
    if ((rc != 0)) || [[ -n $out ]]; then
        echo "zig fmt found unformatted files:"
        echo "$out"
        return 1
    fi
    echo "zig fmt: clean"
}

if $run_zig; then
    run_step "zig: zig fmt --check src build.zig" zig_format_check
    run_step "zig: unit and contract tests (zig build test)" zig_run build test
    run_step_captured "zig: language conformance suite" zig_run build run-conformance
    run_step_captured "zig: schema conformance suite" zig_run build run-schema-conformance
    run_step "zig: install runner executables (zig build)" zig_run build
fi

# ------------------------------------------------------------------------------------------------
# Lua

lua_bin=${LUA:-lua}

lua_run() {
    if ! command -v "$lua_bin" >/dev/null 2>&1; then
        echo "build.sh: Lua interpreter not found: $lua_bin (set LUA to choose another)" >&2
        return 1
    fi
    (cd implementations/lua && "$lua_bin" "$@")
}

lua_syntax_check() {
    if ! command -v "$lua_bin" >/dev/null 2>&1; then
        echo "build.sh: Lua interpreter not found: $lua_bin" >&2
        return 1
    fi
    (
        cd implementations/lua || exit 1
        export LUA_FILES
        LUA_FILES=$(printf '%s\n' riffle/*.lua run_conformance.lua run_schema_conformance.lua tests/run_tests.lua)
        "$lua_bin" -e 'for f in string.gmatch(os.getenv("LUA_FILES"), "%S+") do local chunk, err = loadfile(f); if not chunk then io.stderr:write(tostring(err), "\n"); os.exit(1) end end; print("lua: syntax check passed")'
    )
}

if $run_lua; then
    run_step "lua: syntax check" lua_syntax_check
    run_step "lua: unit and contract tests" lua_run tests/run_tests.lua
    run_step_captured "lua: language conformance suite" lua_run run_conformance.lua
    run_step_captured "lua: schema conformance suite" lua_run run_schema_conformance.lua
fi

printf '\n==> Summary\n'
printf '  %s\n' "${results[@]}"
if ((failed)); then
    echo "BUILD FAILED"
    exit 1
fi
echo "BUILD SUCCEEDED"
