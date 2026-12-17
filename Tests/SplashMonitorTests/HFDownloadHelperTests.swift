import XCTest
@testable import SplashMonitor

final class HFDownloadHelperTests: XCTestCase {

    func testResolveTokenPrefersEnvThenCacheThenZshrc() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hf-token-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let zshrc = dir.appendingPathComponent(".zshrc")
        try """
        export HF_TOKEN="hf_firstOldToken12345"
        export HF_TOKEN="hf_latestZshrcToken999"
        """.write(to: zshrc, atomically: true, encoding: .utf8)

        // 1. Falls back to .zshrc (last token)
        XCTAssertEqual(
            HFDownloadHelper.resolveToken(environment: [:], homeDirectory: dir),
            "hf_latestZshrcToken999"
        )

        // 2. Cache token takes precedence over .zshrc
        XCTAssertTrue(HFDownloadHelper.saveToken("hf_cacheToken777", homeDirectory: dir))
        XCTAssertEqual(
            HFDownloadHelper.resolveToken(environment: [:], homeDirectory: dir),
            "hf_cacheToken777"
        )

        // 3. Environment variable takes precedence over cache
        XCTAssertEqual(
            HFDownloadHelper.resolveToken(environment: ["HF_TOKEN": "hf_envToken555"], homeDirectory: dir),
            "hf_envToken555"
        )
    }

    func testSaveAndClearTokenWithSecurePermissions() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hf-save-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertTrue(HFDownloadHelper.saveToken("  hf_secureToken123  \n", homeDirectory: dir))
        let tokenURL = dir.appendingPathComponent(".cache/huggingface/token")
        XCTAssertEqual(try String(contentsOf: tokenURL, encoding: .utf8), "hf_secureToken123")
        let attrs = try FileManager.default.attributesOfItem(atPath: tokenURL.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        XCTAssertTrue(HFDownloadHelper.saveToken("", homeDirectory: dir))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tokenURL.path))
    }

    func testIsRateLimitErrorDetects429AndCloudFront() {
        XCTAssertTrue(HFDownloadHelper.isRateLimitError(in: [
            "error: cannot resolve repo: 429 Too Many Requests for url: https://huggingface.co/api/models/foo"
        ]))
        XCTAssertTrue(HFDownloadHelper.isRateLimitError(in: [
            "x-cache: Error from cloudfront"
        ]))
        XCTAssertFalse(HFDownloadHelper.isRateLimitError(in: [
            "Downloading model-00001-of-00007.safetensors: 100%"
        ]))
    }

    func testSanitizedProxyURLAcceptsValidAndRejectsShellInjection() {
        XCTAssertEqual(HFDownloadHelper.sanitizedProxyURL("socks5h://127.0.0.1:1080"), "socks5h://127.0.0.1:1080")
        XCTAssertEqual(HFDownloadHelper.sanitizedProxyURL(" http://proxy.local:8080 "), "http://proxy.local:8080")
        XCTAssertNil(HFDownloadHelper.sanitizedProxyURL(""))
        XCTAssertNil(HFDownloadHelper.sanitizedProxyURL("ftp://evil.com:21"))
        XCTAssertNil(HFDownloadHelper.sanitizedProxyURL("http://127.0.0.1:8080; rm -rf /"))
        XCTAssertNil(HFDownloadHelper.sanitizedProxyURL("socks5h://127.0.0.1:1080$(whoami)"))
    }
}
