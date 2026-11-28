import Accelerate
import Foundation
import SQLite3
import Testing

@Suite("Native macOS 15 SQLite3 FTS5 + Accelerate vDSP SIMD Smoke Tests")
struct SQLiteFTS5AndSIMDSmokeTests {
    @Test("System libsqlite3 supports WAL mode, ENABLE_FTS5, and BM25 ranked search")
    func systemSQLiteFTS5SmokeTest() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oln-sqlite-smoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let dbPath = tempDir.appendingPathComponent("smoke.sqlite").path

        var db: OpaquePointer?
        let openRC = sqlite3_open(dbPath, &db)
        #expect(openRC == SQLITE_OK)
        let handle = try #require(db)
        defer { sqlite3_close(handle) }

        // 0. Verify WAL mode activates on disk
        var walStmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(handle, "PRAGMA journal_mode=WAL;", -1, &walStmt, nil) == SQLITE_OK)
        #expect(sqlite3_step(walStmt) == SQLITE_ROW)
        let walMode = sqlite3_column_text(walStmt, 0).map { String(cString: $0) }
        sqlite3_finalize(walStmt)
        #expect(walMode?.lowercased() == "wal")

        // 1. Verify ENABLE_FTS5 compile option is baked into macOS system libsqlite3
        var fts5Enabled = false
        var optStmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(handle, "PRAGMA compile_options;", -1, &optStmt, nil) == SQLITE_OK)
        while sqlite3_step(optStmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(optStmt, 0) {
                if String(cString: cStr) == "ENABLE_FTS5" {
                    fts5Enabled = true
                }
            }
        }
        sqlite3_finalize(optStmt)
        #expect(fts5Enabled, "macOS system libsqlite3 must have ENABLE_FTS5 compiled in")

        // 2. Create FTS5 virtual table and insert chunks
        let createSQL = """
        CREATE VIRTUAL TABLE chunks_fts USING fts5(
            chunk_id UNINDEXED,
            heading_path,
            body,
            tokenize='porter unicode61'
        );
        INSERT INTO chunks_fts(chunk_id, heading_path, body) VALUES
            ('C1', 'Actors > Reentrancy', 'Swift actors are reentrant across await suspension points.'),
            ('C2', 'SQLite > WAL', 'Write-ahead logging enables concurrent readers alongside a single writer.'),
            ('C3', 'FSRS > Stability', 'Memory stability S represents the interval in days for 90 percent retrievability.');
        """
        var errMsg: UnsafeMutablePointer<CChar>?
        let execRC = sqlite3_exec(handle, createSQL, nil, nil, &errMsg)
        if let errMsg {
            let msg = String(cString: errMsg)
            sqlite3_free(errMsg)
            Issue.record("sqlite3_exec failed: \(msg)")
        }
        #expect(execRC == SQLITE_OK)

        // 3. Query via FTS5 MATCH + bm25() ranking
        var queryStmt: OpaquePointer?
        let querySQL = """
        SELECT chunk_id, bm25(chunks_fts) AS rank
        FROM chunks_fts
        WHERE chunks_fts MATCH 'reentrant OR suspension'
        ORDER BY rank ASC;
        """
        #expect(sqlite3_prepare_v2(handle, querySQL, -1, &queryStmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(queryStmt) }

        var matchedIDs: [String] = []
        while sqlite3_step(queryStmt) == SQLITE_ROW {
            if let idPtr = sqlite3_column_text(queryStmt, 0) {
                matchedIDs.append(String(cString: idPtr))
            }
        }
        #expect(matchedIDs == ["C1"])
    }

    @Test("Accelerate vDSP computes exact 384-d SIMD cosine similarities at sub-millisecond speed")
    func accelerateVDSPSIMDSmokeTest() {
        let dim = 384
        var a = [Float](repeating: 0, count: dim)
        var b = [Float](repeating: 0, count: dim)
        var ortho = [Float](repeating: 0, count: dim)

        for i in 0..<dim {
            a[i] = (i % 2 == 0) ? 1.0 : 0.0
            b[i] = a[i]
            ortho[i] = (i % 2 == 1) ? 1.0 : 0.0
        }

        func normalize(_ v: [Float]) -> [Float] {
            var sumSq: Float = 0
            vDSP_svesq(v, 1, &sumSq, vDSP_Length(v.count))
            var norm = sqrt(sumSq)
            var out = [Float](repeating: 0, count: v.count)
            vDSP_vsdiv(v, 1, &norm, &out, 1, vDSP_Length(v.count))
            return out
        }

        let na = normalize(a)
        let nb = normalize(b)
        let no = normalize(ortho)

        var simIdentical: Float = 0
        vDSP_dotpr(na, 1, nb, 1, &simIdentical, vDSP_Length(dim))
        #expect(abs(simIdentical - 1.0) < 0.0001)

        var simOrtho: Float = 0
        vDSP_dotpr(na, 1, no, 1, &simOrtho, vDSP_Length(dim))
        #expect(abs(simOrtho) < 0.0001)

        // Benchmark 5,000 vector dot-products on Apple Silicon AMX/NEON (must finish well under 50 ms)
        let start = ContinuousClock.now
        var acc: Float = 0
        for _ in 0..<5_000 {
            var dot: Float = 0
            vDSP_dotpr(na, 1, nb, 1, &dot, vDSP_Length(dim))
            acc += dot
        }
        let elapsed = ContinuousClock.now - start
        #expect(acc > 4_999.0)
        #expect(elapsed < .milliseconds(50))
    }
}
