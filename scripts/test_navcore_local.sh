#!/bin/bash
# Runs the NavCore tests on a Mac that has only Apple's Command Line Tools (no Xcode, so no XCTest).
# scripts/localtest/XCTest.swift stands in for the parts of XCTest the tests use.
#   scripts/test_navcore_local.sh            every test
#   scripts/test_navcore_local.sh Story      only test classes whose name contains "Story"
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; FILTER="${1:-}"
OUT="${NAVCORE_TEST_DIR:-${TMPDIR:-/tmp}/navcore-local-test}"; mkdir -p "$OUT/xct"; cd "$OUT"
SRC="$ROOT/NavCore/Sources/NavCore"; TESTS="$ROOT/NavCore/Tests/NavCoreTests"
xcrun swiftc -swift-version 5 -emit-library -emit-module -module-name XCTest "$ROOT/scripts/localtest/XCTest.swift" \
  -o xct/libXCTest.dylib -emit-module-path xct/XCTest.swiftmodule -Xlinker -install_name -Xlinker @rpath/libXCTest.dylib
find "$SRC" -name '*.swift' -print0 | xargs -0 xcrun swiftc -O -swift-version 5 -enable-testing -parse-as-library -emit-library -emit-module \
  -module-name NavCore -o libNavCore.dylib -emit-module-path NavCore.swiftmodule -Xlinker -install_name -Xlinker @rpath/libNavCore.dylib
cat > shim.swift <<S
import Foundation
extension Bundle { static var module: Bundle { Bundle(path: "$TESTS")! } }
S
python3 - "$TESTS" "$FILTER" > run.swift <<'P'
import pathlib, re, sys
print("import Foundation\nimport XCTest\n@main struct Run { static func main() {\nsetvbuf(stdout, nil, _IOLBF, 0)")
for f in sorted(pathlib.Path(sys.argv[1]).glob("*.swift")):
    parts = re.split(r"final class (\w+)\s*:\s*XCTestCase", f.read_text())
    for name, body in zip(parts[1::2], parts[2::2]):
        if sys.argv[2] not in name: continue
        for t in re.findall(r"\n    func (test\w+)\(\)", body):
            n = f"{name}.{t}"
            print(f'do {{ let b = failures.count; try {name}().{t}(); print(failures.count == b ? "ok   {n}" : "FAIL {n}") }}'
                  f' catch is XCTSkip {{ print("skip {n}") }} catch {{ failures.append("{n} threw \\(error)"); print("FAIL {n} threw", error) }}')
print('for f in failures { print("  " + f) }\nprint(failures.isEmpty ? "ALL PASSED" : "FAILURES: \\(failures.count)")\nexit(failures.isEmpty ? 0 : 1)\n} }')
P
xcrun swiftc -O -enable-testing -swift-version 5 -suppress-warnings -parse-as-library -I. -Ixct -L. -Lxct -lNavCore -lXCTest -Xlinker -rpath -Xlinker "$OUT" -Xlinker -rpath -Xlinker "$OUT/xct" \
  shim.swift "$TESTS"/*.swift run.swift -o run-tests
./run-tests
