#!/usr/bin/env bash
set -euo pipefail

echo "=== S0-Env: macOS 15 Local Capabilities Check ==="
echo "Host: $(sw_vers -productName) $(sw_vers -productVersion) ($(sw_vers -buildVersion)), arch=$(uname -m), chip=$(sysctl -n machdep.cpu.brand_string)"
echo "RAM_GB: $(( $(sysctl -n hw.memsize) / 1024 / 1024 / 1024 ))"
echo "Swift: $(swift --version | head -n 1)"
echo "SQLite3: $(sqlite3 --version)"
echo "SQLite3 FTS5/JSON/RTREE/MATH:"
sqlite3 :memory: "PRAGMA compile_options;" | grep -iE 'ENABLE_FTS5|ENABLE_FTS4|ENABLE_RTREE|ENABLE_MATH|ENABLE_JSON|ENABLE_DBSTAT'

echo ""
echo "=== Swift 6.1.2 CLT Framework Link & Runtime Smoke Test ==="
TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT
cat << 'EOF' > "$TMPD/check_frameworks.swift"
import Foundation
import NaturalLanguage
import CoreML
import PDFKit
import Vision
import Accelerate
import SQLite3

let tagger = NLTagger(tagSchemes: [.lexicalClass])
tagger.string = "Apple Silicon runs CoreML, Vision, PDFKit, NaturalLanguage, and Accelerate."
let cfg = MLModelConfiguration()
let pdf = PDFDocument()
let req = VNRecognizeTextRequest()
var a: [Float] = [1, 2, 3]
var b: [Float] = [4, 5, 6]
var dot: Float = 0
vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))

var db: OpaquePointer?
let rcOpen = sqlite3_open(":memory:", &db)
var stmt: OpaquePointer?
let rcPrep = sqlite3_prepare_v2(db, "CREATE VIRTUAL TABLE docs_fts USING fts5(title, body);", -1, &stmt, nil)
let rcStep = sqlite3_step(stmt)
sqlite3_finalize(stmt)
sqlite3_close(db)

print("PASS: NaturalLanguage=\(tagger.string != nil) CoreML_computeUnits=\(cfg.computeUnits.rawValue) PDFKit_pages=\(pdf.pageCount) Vision_level=\(req.recognitionLevel.rawValue) Accelerate_dot=\(dot) SQLite3_ver=\(String(cString: sqlite3_libversion())) FTS5_ok=\(rcOpen == SQLITE_OK && rcPrep == SQLITE_OK && rcStep == SQLITE_DONE)")
EOF
swiftc "$TMPD/check_frameworks.swift" -o "$TMPD/check_frameworks" -lsqlite3
"$TMPD/check_frameworks"

echo ""
echo "=== CLI Auth Probes ==="
echo -n "agy ($(agy --version)): "
if AGY_OUT="$(agy models 2>&1)"; then
  COUNT="$(printf '%s\n' "$AGY_OUT" | grep -E '^[a-z0-9][a-z0-9.-]+[[:space:]]+' | wc -l | tr -d ' ')"
  echo "AUTHENTICATED (${COUNT} live models)"
else
  echo "FAILED"
fi

echo -n "claude ($(claude --version)): "
CLAUDE_AUTH="$(claude auth status --json 2>&1 || true)"
echo "$CLAUDE_AUTH" | tr -d '\r\n'
echo ""
