import XCTest
@testable import SplashMonitor

final class ModelUpdateCheckerTests: XCTestCase {

    func testExtractSnapshotShaFromModelJsonPath() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("model-update-test-\(UUID().uuidString)")
        let resolvedEntry = dir.appendingPathComponent(".resolved/abc123")
        try FileManager.default.createDirectory(at: resolvedEntry, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let modelJson = """
        {
          "model": "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit",
          "files": {
            "config.json": {
              "path": "/Users/test/.cache/huggingface/hub/models--AtomicChat--Qwen4-35B-A3B-Uncensored-MLX-AD-4bit/snapshots/eb5bbd49cd6fdd1474395e621c7ef3856ee22d3d/config.json"
            }
          }
        }
        """
        try modelJson.write(to: resolvedEntry.appendingPathComponent("model.json"), atomically: true, encoding: .utf8)

        let info = ModelUpdateChecker.localSnapshotInfo(
            for: "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit",
            modelsDirectory: dir
        )
        XCTAssertEqual(info.commitSha, "eb5bbd49cd6fdd1474395e621c7ef3856ee22d3d")
        XCTAssertNotNil(info.installedAt)
    }

    func testFindNewerAuthorRepoMatchesFamilyAndFormatAfterInstallDate() {
        let installDate = Date(timeIntervalSince1970: 1_797_000_000)
        let candidates: [(id: String, lastModified: String?)] = [
            ("AtomicChat/Other-7B-GGUF", "2026-12-29T10:00:00.000Z"),
            ("AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit", "2026-12-10T10:00:00.000Z"),
            ("AtomicChat/Qwen4-35B-A3B-Uncensored-v2-MLX-4bit", "2026-12-28T12:00:00.000Z")
        ]

        let newer = ModelUpdateChecker.findNewerAuthorRepo(
            for: "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit",
            localDate: installDate,
            candidates: candidates
        )
        XCTAssertEqual(newer?.id, "AtomicChat/Qwen4-35B-A3B-Uncensored-v2-MLX-4bit")
    }

    func testModelUpdateInfoFlagsCommitAndNewerRepo() {
        let same = ModelUpdateInfo(
            repoId: "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit",
            localCommitSha: "abc1234",
            remoteCommitSha: "abc1234",
            remoteLastModified: nil
        )
        XCTAssertFalse(same.hasAnyUpdate)

        let updated = ModelUpdateInfo(
            repoId: "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit",
            localCommitSha: "abc1234",
            remoteCommitSha: "def5678",
            remoteLastModified: "2026-12-28T10:00:00Z",
            newerRepoId: "AtomicChat/Qwen4-35B-A3B-Uncensored-v2-MLX-4bit"
        )
        XCTAssertTrue(updated.hasInPlaceUpdate)
        XCTAssertTrue(updated.hasNewerRepo)
        XCTAssertTrue(updated.hasAnyUpdate)
        XCTAssertEqual(updated.notesURL?.absoluteString, "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-v2-MLX-4bit")

        let commitOnly = ModelUpdateInfo(
            repoId: "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit",
            localCommitSha: "abc1234",
            remoteCommitSha: "def5678",
            remoteLastModified: nil
        )
        XCTAssertEqual(commitOnly.notesURL?.absoluteString, "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit/commits/main")
    }

    @MainActor
    func testSyncCodexEnvironmentAlignsContextWindowAndCompactLimit() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-sync-test-\(UUID().uuidString)")
        let codexDir = dir.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let initialToml = """
        model = "gpt-6-sol"
        model_provider = "splash"
        model_context_window = 1048576
        model_auto_compact_token_limit = 2000000
        model_post_turn_compact_threshold_percent = 100
        """
        try initialToml.write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)

        let service = SplashService(dataDirectoryRoot: dir, bootstrapNetwork: false)
        service.shellEnvironmentDirectory = dir
        service.maxContext = "256K"
        service.syncCodexEnvironment(model: "AtomicChat/Qwen4-35B-A3B-Uncensored-MLX-AD-4bit", port: 8005)

        let updated = try String(contentsOf: codexDir.appendingPathComponent("config.toml"), encoding: .utf8)
        XCTAssertTrue(updated.contains("model_context_window = 262144"))
        XCTAssertTrue(updated.contains("model_auto_compact_token_limit = 222822"))
        XCTAssertTrue(updated.contains("model_post_turn_compact_threshold_percent = 85"))
    }

    func testParseCommitsJSONStopsAtLocalSha() throws {
        let json = """
        [
          {"id": "newsha1234567", "date": "2026-12-29T10:00:00.000Z", "title": "Improve chat_template", "message": "Fix tool call formatting"},
          {"id": "midsha7654321", "date": "2026-12-25T10:00:00.000Z", "title": "Re-quantize weights", "message": ""},
          {"id": "oldsha0000000", "date": "2026-12-10T10:00:00.000Z", "title": "Initial commit", "message": ""}
        ]
        """.data(using: .utf8)!

        let summary = ModelUpdateChecker.parseCommitsJSON(json, stopAtSha: "oldsha0000000")
        XCTAssertTrue(summary.contains("Improve chat_template"))
        XCTAssertTrue(summary.contains("Fix tool call formatting"))
        XCTAssertTrue(summary.contains("Re-quantize weights"))
        XCTAssertFalse(summary.contains("Initial commit"))
    }
}
