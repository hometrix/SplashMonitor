import XCTest
@testable import SplashMonitor

final class AgentLaunchTests: XCTestCase {
    
    @MainActor
    func testSupportedAgentsIncludesClaudeCowork() {
        XCTAssertTrue(SplashService.supportedAgents.contains("claude-cowork"), "supportedAgents debe incluir 'claude-cowork'")
        XCTAssertTrue(SplashService.supportedAgents.contains("claude"))
        XCTAssertTrue(SplashService.supportedAgents.contains("opencode"))
        XCTAssertTrue(SplashService.supportedAgents.contains("codex"))
        XCTAssertTrue(SplashService.supportedAgents.contains("hermes"))
        XCTAssertTrue(SplashService.supportedAgents.contains("chatgpt"), "supportedAgents debe incluir 'chatgpt'")
        XCTAssertTrue(SplashService.supportedAgents.contains("pi"), "supportedAgents debe incluir 'pi' (Splash 1.3.1)")
        XCTAssertTrue(SplashService.supportedAgents.contains("dsh"), "supportedAgents debe incluir 'dsh' (DeepSeek Harness)")
    }
    
    @MainActor
    func testAgentInstallURLForClaudeCowork() {
        let service = SplashService()
        let url = service.agentInstallURL(agent: "claude-cowork")
        XCTAssertEqual(url.absoluteString, "https://claude.ai/download")
    }
    
    @MainActor
    func testAgentInstallURLForPi() {
        let service = SplashService()
        let url = service.agentInstallURL(agent: "pi")
        XCTAssertEqual(url.absoluteString, "https://pi.dev/")
    }
    
    @MainActor
    func testAgentInstallURLForChatGPT() {
        let service = SplashService()
        let url = service.agentInstallURL(agent: "chatgpt")
        XCTAssertEqual(url.absoluteString, "https://openai.com/chatgpt/download/")
    }
    
    @MainActor
    func testAgentInstallURLForDeepSeekHarness() {
        let service = SplashService()
        let url = service.agentInstallURL(agent: "dsh")
        XCTAssertEqual(url.absoluteString, "https://github.com/deepseek-ai/deepseek-harness")
    }
    
    @MainActor
    func testIsAgentInstalledDoesNotCrashForClaudeCowork() {
        let service = SplashService()
        // No debe lanzar excepciones ni provocar cuelgues
        _ = service.isAgentInstalled(agent: "claude-cowork")
    }
    
    @MainActor
    func testIsAgentInstalledDoesNotCrashForChatGPT() {
        let service = SplashService()
        _ = service.isAgentInstalled(agent: "chatgpt")
    }
    
    @MainActor
    func testIsAgentInstalledDoesNotCrashForDeepSeekHarness() {
        let service = SplashService()
        _ = service.isAgentInstalled(agent: "dsh")
    }
    
    @MainActor
    func testIsAgentInstalledDetectsDeepSeekHarnessAppIfPresent() {
        let service = SplashService()
        if FileManager.default.fileExists(atPath: "/Applications/DeepSeek Harness.app") {
            XCTAssertTrue(service.isAgentInstalled(agent: "dsh"), "Debe detectar /Applications/DeepSeek Harness.app cuando está instalada")
        }
    }

    @MainActor
    func testAgentLaunchScriptPropagatesApiKeyWhenConfigured() {
        let service = SplashService()
        let original = service.serverApiKey
        defer { service.serverApiKey = original }

        service.serverApiKey = "sk-splash-abc123;rm -rf"
        XCTAssertEqual(service.sanitizedApiKey, "sk-splash-abc123rm-rf")
        XCTAssertEqual(service.effectiveClientApiKey, "sk-splash-abc123rm-rf")

        let script = service.agentLaunchScriptBody(agent: "hermes", port: 8005, splashPath: "/opt/homebrew/bin/splash")
        XCTAssertTrue(script.contains("export SPLASH_API_KEY=\"sk-splash-abc123rm-rf\""))
        XCTAssertTrue(script.contains("export OPENAI_API_KEY=\"sk-splash-abc123rm-rf\""))
        XCTAssertTrue(script.contains("export ANTHROPIC_AUTH_TOKEN=\"sk-splash-abc123rm-rf\""))
        XCTAssertTrue(script.contains("exec \"/opt/homebrew/bin/splash\" \"hermes\" --port \"8005\""))

        service.serverApiKey = ""
        XCTAssertEqual(service.effectiveClientApiKey, "splash")
        let openScript = service.agentLaunchScriptBody(agent: "claude", port: 8005, splashPath: "/opt/homebrew/bin/splash")
        XCTAssertFalse(openScript.contains("export SPLASH_API_KEY"))
        XCTAssertTrue(openScript.contains("unset SPLASH_API_KEY"))
        XCTAssertTrue(openScript.contains("export ANTHROPIC_AUTH_TOKEN=\"splash\""))
    }
}
