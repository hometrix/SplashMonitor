import XCTest
@testable import SplashMonitor

@MainActor
final class ServerOptionsTests: XCTestCase {
    
    private let testPort = 58921
    
    private func makeService(directory: URL) -> (SplashService, Box<String?>) {
        let capturedCommand = Box<String?>(nil)
        let service = SplashService(transport: StubStatusTransport(),
                                    terminator: RecordingServerTerminator(),
                                    pollInterval: 60,
                                    dataDirectoryRoot: directory,
                                    bootstrapNetwork: false)
        service.shellEnvironmentDirectory = directory
        service.skipPortConflictCheck = true
        service.isSplashInstalled = true
        service.serverLaunchOverride = { cmd, _, _ in
            capturedCommand.value = cmd
        }
        return (service, capturedCommand)
    }
    
    private func waitForCommand(_ box: Box<String?>, attempts: Int = 30) async throws -> String? {
        for _ in 0..<attempts {
            if let val = box.value { return val }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return box.value
    }
    
    func testDefaultServerLaunchBindsToLocalhostAndOmitsMaxContext() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.listenOnAllInterfaces = false
        service.maxContext = "auto"
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        
        // Dar tiempo al Task detached en startServer
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command was captured in serverLaunchOverride")
            return
        }
        
        XCTAssertTrue(cmd.contains("--host \"127.0.0.1\""), "Debe enlazar a localhost por defecto: \(cmd)")
        XCTAssertFalse(cmd.contains("--host \"0.0.0.0\""), "No debe enlazar a 0.0.0.0 por defecto: \(cmd)")
        XCTAssertFalse(cmd.contains("--max-context"), "No debe inyectar --max-context si está en auto: \(cmd)")
        XCTAssertTrue(cmd.contains("Solo localhost"), "El banner debe indicar localhost: \(cmd)")
    }
    
    func testServerLaunchWithAllInterfacesBindsToZeroZeroZeroZero() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.listenOnAllInterfaces = true
        service.maxContext = "auto"
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command was captured in serverLaunchOverride")
            return
        }
        
        XCTAssertTrue(cmd.contains("--host \"0.0.0.0\""), "Debe enlazar a 0.0.0.0 cuando listenOnAllInterfaces es true: \(cmd)")
        XCTAssertFalse(cmd.contains("--host \"127.0.0.1\""), "No debe contener 127.0.0.1 en las opciones del CLI: \(cmd)")
        XCTAssertTrue(cmd.contains("Toda la red local / LAN"), "El banner debe indicar LAN: \(cmd)")
    }
    
    func testServerLaunchWithCustomMaxContextInjectsFlag() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.listenOnAllInterfaces = false
        service.maxContext = "64K"
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command was captured in serverLaunchOverride")
            return
        }
        
        XCTAssertTrue(cmd.contains("--max-context \"64K\""), "Debe inyectar --max-context \"64K\": \(cmd)")
        XCTAssertTrue(cmd.contains("🧠 Contexto: 64K"), "El banner debe mostrar 64K: \(cmd)")
    }
    
    func testServerLaunchSanitizesMalformedContextValue() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.listenOnAllInterfaces = false
        service.maxContext = "32K; rm -rf /"
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command was captured in serverLaunchOverride")
            return
        }
        
        XCTAssertFalse(cmd.contains("rm -rf"), "No debe contener comandos inyectados: \(cmd)")
        XCTAssertFalse(cmd.contains("--max-context"), "Debe omitir el flag ante caracteres sospechosos: \(cmd)")
    }
    
    func testPreferredHostOrIPReflectsListenOnAllInterfaces() throws {
        let dir = try TempDirectory()
        let (service, _) = makeService(directory: dir.url)
        
        service.allowedHosts = ""
        service.listenOnAllInterfaces = false
        XCTAssertEqual(service.preferredHostOrIP, "127.0.0.1")
        
        service.listenOnAllInterfaces = true
        if let ip = service.localNetworkIP {
            XCTAssertEqual(service.preferredHostOrIP, ip)
        } else {
            XCTAssertEqual(service.preferredHostOrIP, "127.0.0.1")
        }
        
        service.allowedHosts = "midominio.duckdns.org"
        XCTAssertEqual(service.preferredHostOrIP, "midominio.duckdns.org")
    }
    
    func testLanClientAppCategoryProperties() {
        let app = ConnectedApp(
            pid: 91234,
            name: "Cliente LAN (192.168.1.120)",
            category: .lanClient,
            connectionCount: 2,
            remoteAddress: "192.168.1.120:54321"
        )
        XCTAssertEqual(app.category, .lanClient)
        XCTAssertEqual(app.category.iconName, "network")
        XCTAssertEqual(app.category.localizedName(isSpanish: true), "Cliente Remoto / Red LAN")
        XCTAssertEqual(app.category.localizedName(isSpanish: false), "Remote Client / LAN Network")
    }
    
    func testServerLaunchWithAllowedHostsInjectsFlags() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.listenOnAllInterfaces = true
        service.allowedHosts = "midominio.duckdns.org, mimac.local; test.com"
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command captured")
            return
        }
        
        XCTAssertTrue(cmd.contains("--allowed-host \"midominio.duckdns.org\""), "Debe inyectar el host permitido: \(cmd)")
        XCTAssertTrue(cmd.contains("--allowed-host \"mimac.local\""), "Debe inyectar mimac.local: \(cmd)")
        XCTAssertTrue(cmd.contains("--allowed-host \"test.com\""), "Debe inyectar test.com: \(cmd)")
        XCTAssertTrue(cmd.contains("🛡️ Dominios:"), "El banner debe incluir la sección de dominios: \(cmd)")
    }
    
    func testServerLaunchInjectsAllowedOriginFlags() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.allowedOrigins = "*"
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        
        guard let cmd = try await waitForCommand(capturedCommand) else {
            XCTFail("No command captured")
            return
        }
        
        XCTAssertTrue(cmd.contains("--allowed-origin \"*\""), "Debe inyectar --allowed-origin \"*\": \(cmd)")
        XCTAssertTrue(cmd.contains("🌍 Orígenes:"), "El banner debe incluir la sección de orígenes: \(cmd)")
    }
    
    func testServerLaunchInjectsClaudeCodeAndCoworkModelAliases() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command captured")
            return
        }
        
        // Verifica que se inyectan los alias requeridos por la pestaña Code (Codex / CCD)
        XCTAssertTrue(cmd.contains("--served-model-name \"claude-sonnet-4-6\""), "Debe inyectar claude-sonnet-4-6 para la pestaña Code: \(cmd)")
        XCTAssertTrue(cmd.contains("--served-model-name \"claude-sonnet-5\""), "Debe inyectar claude-sonnet-5: \(cmd)")
        XCTAssertTrue(cmd.contains("--served-model-name \"claude-haiku-4-5-20251001\""), "Debe inyectar haiku-4-5-20251001: \(cmd)")
        XCTAssertTrue(cmd.contains("--served-model-name \"claude-3-7-sonnet-20250219\""), "Debe inyectar 3-7-sonnet: \(cmd)")
        XCTAssertTrue(cmd.contains("--served-model-name \"claude-sonnet-4-5\""), "Debe inyectar sonnet-4-5 para Cowork: \(cmd)")
        // Verifica alias para ChatGPT / OpenAI y Codex
        XCTAssertTrue(cmd.contains("--served-model-name \"gpt-4o\""), "Debe inyectar gpt-4o para ChatGPT Desktop: \(cmd)")
        XCTAssertTrue(cmd.contains("--served-model-name \"codex\""), "Debe inyectar codex: \(cmd)")
    }
    
    func testServerLaunchInjectsLanguageOnlyFlag() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        
        // Sin flag activo
        service.languageOnly = false
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmdNormal = capturedCommand.value else {
            XCTFail("No command captured")
            return
        }
        XCTAssertFalse(cmdNormal.contains("--language-only"), "No debe inyectar --language-only si está desactivado")
        XCTAssertTrue(cmdNormal.contains("👁️ Modalidad: Multimodal (Texto y Visión)"))
        
        // Con flag activo
        service.isStartingServer = false
        service.languageOnly = true
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmdLangOnly = capturedCommand.value else {
            XCTFail("No command captured")
            return
        }
        XCTAssertTrue(cmdLangOnly.contains("--language-only"), "Debe inyectar --language-only cuando está activado: \(cmdLangOnly)")
        XCTAssertTrue(cmdLangOnly.contains("👁️ Modalidad: Solo Texto / Código (--language-only)"))
    }
    
    func testServerLaunchWithModelVariant() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        
        // Modelo con variante GGUF (peculiar-ragdoll/Tiel-Coder-35B-A3B-GGUF-MTP:UD-Q4_K_XL)
        let variantModel = "peculiar-ragdoll/Tiel-Coder-35B-A3B-GGUF-MTP:UD-Q4_K_XL"
        service.startServer(model: variantModel, port: testPort)
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command captured para modelo con variante")
            return
        }
        
        XCTAssertTrue(cmd.contains("--model \"\(variantModel)\""), "Debe interpolar el modelo completo con su variante: \(cmd)")
        XCTAssertTrue(cmd.contains("📦 Modelo:   \(variantModel)"), "El banner debe incluir la variante: \(cmd)")
        XCTAssertNil(service.lastError, "No debe registrar error de validación para un modelo con variante")
    }
    
    func testServerLaunchWithCustomServerFlagsInjectsTokens() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.customServerFlags = "--no-webui --max-cache-disk 50GB"
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command captured")
            return
        }
        
        XCTAssertTrue(cmd.contains("--no-webui"), "Debe inyectar el flag --no-webui: \(cmd)")
        XCTAssertTrue(cmd.contains("--max-cache-disk 50GB"), "Debe inyectar --max-cache-disk 50GB: \(cmd)")
        XCTAssertTrue(cmd.contains("🛠️ Flags CLI:  --no-webui --max-cache-disk 50GB"), "El banner debe mostrar los flags: \(cmd)")
    }
    
    func testServerLaunchSanitizesMaliciousCustomFlags() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.customServerFlags = "--no-webui ; rm -rf /"
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command captured")
            return
        }
        
        XCTAssertFalse(cmd.contains("rm -rf"), "No debe inyectar comandos maliciosos: \(cmd)")
        XCTAssertFalse(cmd.contains("--no-webui"), "Debe descartar toda la cadena de flags si contiene metacaracteres peligrosos: \(cmd)")
    }
    
    func testServerLaunchAppendsPerModelFlagsForThatModel() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        let model = "incoai/Qwen3.6-35B-A3B-Splash"
        service.customServerFlags = "--no-webui"
        service.setModelServerFlags("--mmproj /tmp/mmproj.gguf", for: model)
        defer {
            service.customServerFlags = ""
            service.setModelServerFlags("", for: model)
        }
        
        service.startServer(model: model, port: testPort)
        
        guard let cmd = try await waitForCommand(capturedCommand) else {
            XCTFail("No command captured")
            return
        }
        
        XCTAssertTrue(cmd.contains("--no-webui --mmproj /tmp/mmproj.gguf"), "Los flags del modelo van tras los globales: \(cmd)")
    }
    
    func testServerLaunchOmitsPerModelFlagsOfOtherModels() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        let other = "incoai/Qwen3.6-35B-A3B-Splash"
        service.setModelServerFlags("--mmproj /tmp/mmproj.gguf", for: other)
        defer { service.setModelServerFlags("", for: other) }
        
        service.startServer(model: "incoai/Qwen3.8-27B-Splash", port: testPort)
        
        guard let cmd = try await waitForCommand(capturedCommand) else {
            XCTFail("No command captured")
            return
        }
        
        XCTAssertFalse(cmd.contains("--mmproj"), "No debe aplicar flags de otro modelo: \(cmd)")
    }
    
    func testServerLaunchSanitizesMaliciousPerModelFlags() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        let model = "incoai/Qwen3.6-35B-A3B-Splash"
        service.setModelServerFlags("--no-webui ; rm -rf /", for: model)
        defer { service.setModelServerFlags("", for: model) }
        
        service.startServer(model: model, port: testPort)
        
        guard let cmd = try await waitForCommand(capturedCommand) else {
            XCTFail("No command captured")
            return
        }
        
        XCTAssertFalse(cmd.contains("rm -rf"), "No debe inyectar comandos maliciosos: \(cmd)")
    }
    
    func testServerLaunchWithIdleReleaseAndMaxMemory() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.idleRelease = "2m"
        service.maxMemory = "24G"
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command captured")
            return
        }
        
        XCTAssertTrue(cmd.contains("--idle-release \"2m\""), "Debe inyectar --idle-release 2m: \(cmd)")
        XCTAssertTrue(cmd.contains("--max-memory \"24G\""), "Debe inyectar --max-memory 24G: \(cmd)")
        XCTAssertTrue(cmd.contains("⏳ Inactividad: 2m"), "El banner debe reflejar inactividad: \(cmd)")
        XCTAssertTrue(cmd.contains("💾 Límite RAM: 24G"), "El banner debe reflejar el límite de memoria: \(cmd)")
    }
    
    func testServerLaunchWithSplash132Features() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.stateFormat = "bf16"
        service.thinkingTokenBudget = "8K"
        service.persistentCache = true
        
        service.startServer(model: "nvidia/Qwen3.8-27B-NVFP4", port: testPort)
        try await Task.sleep(nanoseconds: 80_000_000)
        
        guard let cmd = capturedCommand.value else {
            XCTFail("No command captured")
            return
        }
        
        XCTAssertTrue(cmd.contains("--state-format \"bf16\""), "Debe inyectar --state-format bf16: \(cmd)")
        XCTAssertTrue(cmd.contains("--thinking-token-budget \"8000\""), "Debe inyectar --thinking-token-budget 8000: \(cmd)")
        XCTAssertTrue(cmd.contains("--persistent-cache"), "Debe inyectar --persistent-cache: \(cmd)")
        XCTAssertTrue(cmd.contains("⚡️ Estado GDN: BF16 (-50% RAM)"), "El banner debe incluir el estado GDN: \(cmd)")
        XCTAssertTrue(cmd.contains("💭 Thinking:  8K"), "El banner debe incluir el thinking token budget: \(cmd)")
        XCTAssertTrue(cmd.contains("💾 Caché SSD:  Persistente activada"), "El banner debe indicar caché persistente: \(cmd)")
    }
    
    func testRestoreOptimalProfileSetsAllParametersAndPersistsToUserDefaults() async throws {
        let dir = try TempDirectory()
        let (service, _) = makeService(directory: dir.url)
        
        // Mutar a valores distintos para comprobar la restauración
        service.stateFormat = "fp32"
        service.thinkingTokenBudget = "auto"
        service.persistentCache = false
        service.maxContext = "16K"
        service.idleRelease = "1m"
        service.languageOnly = true
        service.maxMemory = "16G"
        service.lastUsedPort = 9999
        service.listenOnAllInterfaces = false
        service.allowedHosts = "otro.dominio.org"
        service.allowedOrigins = "http://localhost:3000"
        service.autoReleaseOnMemoryPressure = false
        service.refreshInterval = 4.0
        service.runInBackground = false
        
        service.restoreOptimalProfile()
        
        // Validar propiedades en SplashService
        XCTAssertEqual(service.stateFormat, "bf16")
        XCTAssertEqual(service.thinkingTokenBudget, "8K")
        XCTAssertTrue(service.persistentCache)
        XCTAssertEqual(service.kvFormat, "nvfp4")
        XCTAssertEqual(service.defaultReasoningEffort, "low")
        XCTAssertEqual(service.samplingPreset, SamplingPreset.thinkingPrecise.rawValue)
        XCTAssertEqual(service.samplingTemperature, 0.6)
        XCTAssertEqual(service.maxContext, "128K")
        XCTAssertEqual(service.idleRelease, "off")
        XCTAssertFalse(service.languageOnly)
        XCTAssertEqual(service.maxMemory, "auto")
        XCTAssertEqual(service.verifyRows, "auto")
        XCTAssertEqual(service.expertMemory, "auto")
        XCTAssertEqual(service.lastUsedPort, 8005)
        XCTAssertTrue(service.listenOnAllInterfaces)
        XCTAssertEqual(service.allowedHosts, "jmgrepdevsrl.duckdns.org")
        XCTAssertEqual(service.allowedOrigins, "*")
        XCTAssertTrue(service.autoReleaseOnMemoryPressure)
        XCTAssertEqual(service.refreshInterval, 1.5)
        XCTAssertTrue(service.runInBackground)
        
        // Validar persistencia en UserDefaults
        let defaults = UserDefaults.standard
        XCTAssertEqual(defaults.string(forKey: "stateFormat"), "bf16")
        XCTAssertEqual(defaults.string(forKey: "thinkingTokenBudget"), "8K")
        XCTAssertTrue(defaults.bool(forKey: "persistentCache"))
        XCTAssertEqual(defaults.string(forKey: "maxContext"), "128K")
        XCTAssertEqual(defaults.string(forKey: "idleRelease"), "off")
        XCTAssertFalse(defaults.bool(forKey: "languageOnly"))
        XCTAssertEqual(defaults.string(forKey: "maxMemory"), "auto")
        XCTAssertEqual(defaults.string(forKey: "verifyRows"), "auto")
        XCTAssertEqual(defaults.string(forKey: "expertMemory"), "auto")
        XCTAssertEqual(defaults.integer(forKey: "lastUsedPort"), 8005)
        XCTAssertTrue(defaults.bool(forKey: "listenOnAllInterfaces"))
        XCTAssertEqual(defaults.string(forKey: "allowedHosts"), "jmgrepdevsrl.duckdns.org")
        XCTAssertEqual(defaults.string(forKey: "allowedOrigins"), "*")
        XCTAssertTrue(defaults.bool(forKey: "showMenuBarIcon"))
        XCTAssertTrue(defaults.bool(forKey: "autoReleaseOnMemoryPressure"))
        XCTAssertEqual(defaults.double(forKey: "refreshInterval"), 1.5)
        XCTAssertTrue(defaults.bool(forKey: "runInBackground"))
    }
    
    func testServerLaunchWithSplash140Features() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.maxContext = "1M"
        service.verifyRows = "all"
        service.expertMemory = "12G"
        
        service.startServer(model: "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:Q2_0", port: testPort)
        
        guard let cmd = try await waitForCommand(capturedCommand) else {
            XCTFail("No command captured")
            return
        }
        
        XCTAssertTrue(cmd.contains("--max-context \"1M\""), "Debe inyectar --max-context 1M: \(cmd)")
        XCTAssertTrue(cmd.contains("--verify-rows \"all\""), "Debe inyectar --verify-rows all: \(cmd)")
        XCTAssertTrue(cmd.contains("--expert-memory \"12g\""), "Debe inyectar --expert-memory 12g: \(cmd)")
        XCTAssertTrue(cmd.contains("🎯 Verificación: Todas las filas (--verify-rows all)"), "El banner debe incluir la verificación: \(cmd)")
        XCTAssertTrue(cmd.contains("🧠 Memoria Expertos MoE: 12g"), "El banner debe incluir la memoria de expertos: \(cmd)")
    }

    func testServerLaunchWithKvFormatNvfp4AndReasoningEffortLow() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.kvFormat = "nvfp4"
        service.defaultReasoningEffort = "low"

        service.startServer(model: "mlx-community/Qwen4-35B-A3B-4bit", port: testPort)

        guard let cmd = try await waitForCommand(capturedCommand) else {
            XCTFail("No command captured")
            return
        }

        XCTAssertTrue(cmd.contains("--kv-format \"nvfp4\""), "Debe inyectar --kv-format nvfp4: \(cmd)")
        XCTAssertTrue(cmd.contains("--default-reasoning-effort \"low\""), "Debe inyectar --default-reasoning-effort low: \(cmd)")
    }
    
    func testServerLaunchFiltersOutFilePathsFromServedModelNameAliases() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        
        // Simular modelos instalados que contienen rutas de archivo .gguf o delimitadores no válidos (Issue #8)
        service.installedModels = [
            InstalledSplashModel(
                repoId: "/Users/test/.cache/huggingface/hub/models--ukisai--Swift/Swift-1.5-Qwen3.8-27B-GSQ-RCO-IQ3_S.gguf",
                localPath: URL(fileURLWithPath: "/tmp/fake.gguf"),
                diskSizeBytes: 1024,
                isCurrentlyActive: false
            ),
            InstalledSplashModel(
                repoId: "valid-org/valid-model",
                localPath: URL(fileURLWithPath: "/tmp/valid"),
                diskSizeBytes: 1024,
                isCurrentlyActive: false
            ),
            InstalledSplashModel(
                repoId: "~/Desktop/some_model.gguf",
                localPath: URL(fileURLWithPath: "/tmp/desk.gguf"),
                diskSizeBytes: 1024,
                isCurrentlyActive: false
            )
        ]
        
        service.startServer(model: "incoai/Qwen3.6-35B-A3B-Splash", port: testPort)
        
        guard let cmd = try await waitForCommand(capturedCommand) else {
            XCTFail("No command captured")
            return
        }
        
        // No debe contener rutas de archivo como alias de modelo
        XCTAssertFalse(cmd.contains("--served-model-name \"/Users/"), "No debe inyectar rutas absolutas en --served-model-name: \(cmd)")
        XCTAssertFalse(cmd.contains(".gguf\""), "No debe inyectar extensiones .gguf en --served-model-name: \(cmd)")
        XCTAssertFalse(cmd.contains("--served-model-name \"~/"), "No debe inyectar rutas con tilde en --served-model-name: \(cmd)")
        
        // Pero sí debe incluir los modelos con alias válidos
        XCTAssertTrue(cmd.contains("--served-model-name \"valid-org/valid-model\""), "Debe conservar modelos con formato de repo válido: \(cmd)")
    }

    func testAgentLaunchScriptBodyUsesActiveKeyAndUnsetsWhenEmpty() throws {
        let dir = try TempDirectory()
        let (service, _) = makeService(directory: dir.url)

        service.serverApiKey = ""
        service.activeServerApiKey = ""
        let emptyBody = service.agentLaunchScriptBody(agent: "hermes", port: 8005, splashPath: "/opt/homebrew/bin/splash")
        XCTAssertTrue(emptyBody.contains("unset SPLASH_API_KEY"), "Debe limpiar SPLASH_API_KEY cuando está vacía")

        service.serverApiKey = "sk-splash-new-pending"
        service.activeServerApiKey = "sk-splash-running-active"
        service.isRunning = true
        XCTAssertTrue(service.hasPendingApiKeyChange)
        let activeBody = service.agentLaunchScriptBody(agent: "hermes", port: 8005, splashPath: "/opt/homebrew/bin/splash")
        XCTAssertTrue(activeBody.contains("export SPLASH_API_KEY=\"sk-splash-running-active\""), "Debe usar activeServerApiKey mientras el servidor corre")
        XCTAssertFalse(activeBody.contains("sk-splash-new-pending"))
    }

    func testSplashApiKeySyncUpdatesHermesProfileIdempotently() throws {
        let dir = try TempDirectory()
        let profileDir = dir.url.appendingPathComponent(".hermes/profiles/splash-8005")
        try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)
        let envURL = profileDir.appendingPathComponent(".env")
        try "# Hermes config\nOTHER_VAR=keep_me\n# SPLASH_API_KEY=\n".write(to: envURL, atomically: true, encoding: .utf8)

        XCTAssertTrue(SplashApiKeySync.syncHermesProfileEnv(port: 8005, apiKey: "sk-splash-abc123", homeDirectory: dir.url))
        XCTAssertTrue(SplashApiKeySync.syncHermesProfileEnv(port: 8005, apiKey: "sk-splash-xyz789", homeDirectory: dir.url))

        let content = try String(contentsOf: envURL, encoding: .utf8)
        XCTAssertTrue(content.contains("OTHER_VAR=keep_me"))
        XCTAssertTrue(content.contains("SPLASH_API_KEY=sk-splash-xyz789"))
        XCTAssertEqual(content.components(separatedBy: "SPLASH_API_KEY=").count - 1, 1)
    }

    func testSplashApiKeySyncWritesShellEnvAndZshrcIdempotently() throws {
        let dir = try TempDirectory()
        XCTAssertTrue(SplashApiKeySync.writeSplashShellEnv(apiKey: "sk-splash-shell1", homeDirectory: dir.url))
        let envContent = try String(contentsOf: dir.url.appendingPathComponent(".config/splash/env"), encoding: .utf8)
        XCTAssertTrue(envContent.contains("export SPLASH_API_KEY=\"sk-splash-shell1\""))

        XCTAssertTrue(SplashApiKeySync.writeSplashShellEnv(apiKey: "", homeDirectory: dir.url))
        let clearedContent = try String(contentsOf: dir.url.appendingPathComponent(".config/splash/env"), encoding: .utf8)
        XCTAssertTrue(clearedContent.contains("unset SPLASH_API_KEY"))

        let rcURL = dir.url.appendingPathComponent(".zshrc")
        try "export PATH=\"$HOME/bin:$PATH\"\n".write(to: rcURL, atomically: true, encoding: .utf8)
        XCTAssertTrue(SplashApiKeySync.ensureShellRcSourcesSplashEnv(rcURL: rcURL))
        XCTAssertTrue(SplashApiKeySync.ensureShellRcSourcesSplashEnv(rcURL: rcURL))
        let rcContent = try String(contentsOf: rcURL, encoding: .utf8)
        XCTAssertEqual(rcContent.components(separatedBy: "# >>> splash-monitor-env >>>").count - 1, 1)
    }

    func testParseApiKeyFromStartScript() {
        let script = """
        #!/bin/bash
        "/opt/homebrew/bin/splash" serve --model "foo/bar" --port "8005" --api-key "sk-splash-parsed123" --kv-format "nvfp4"
        """
        XCTAssertEqual(SplashApiKeySync.parseApiKeyFromStartScript(script), "sk-splash-parsed123")
        XCTAssertNil(SplashApiKeySync.parseApiKeyFromStartScript("\"/opt/homebrew/bin/splash\" serve --port \"8005\""))
    }

    func testStartServerIgnoresConcurrentCallWhileStarting() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.isRunning = true

        service.startServer(model: "mlx-community/Qwen4-35B-A3B-4bit", port: testPort)
        XCTAssertTrue(service.isStartingServer, "Debe marcar isStartingServer al iniciar")
        XCTAssertFalse(service.isRunning, "Debe resetear isRunning antes de reiniciar")

        // Segunda llamada inmediata mientras ya está iniciando: debe ignorarse
        service.startServer(model: "Birdlex/Qwen4-35B-A3B-CyberSec-Agent-v1-MLX-4bit", port: testPort)
        XCTAssertEqual(service.startingModelId, "mlx-community/Qwen4-35B-A3B-4bit")

        guard let cmd = try await waitForCommand(capturedCommand) else {
            XCTFail("No command captured")
            return
        }
        XCTAssertTrue(cmd.contains("mlx-community/Qwen4-35B-A3B-4bit"))
        XCTAssertFalse(cmd.contains("Birdlex/Qwen4-35B-A3B-CyberSec-Agent-v1-MLX-4bit"))
    }

    func testServerLaunchWithSplash193Features() async throws {
        let dir = try TempDirectory()
        let (service, capturedCommand) = makeService(directory: dir.url)
        service.kvFormat = "q4_gs32_zpf16"
        service.activations = "bf16"
        service.expertFileCache = "on"

        service.startServer(model: "meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K", port: testPort)

        guard let cmd = try await waitForCommand(capturedCommand) else {
            XCTFail("No command captured")
            return
        }

        XCTAssertTrue(cmd.contains("--kv-format \"q4_gs32_zpf16\""), "Debe inyectar --kv-format q4_gs32_zpf16: \(cmd)")
        XCTAssertTrue(cmd.contains("--activations \"bf16\""), "Debe inyectar --activations bf16: \(cmd)")
        XCTAssertTrue(cmd.contains("--expert-file-cache \"on\""), "Debe inyectar --expert-file-cache on: \(cmd)")
    }
}

/// Helper para capturar valores dentro de closures concurrentes en tests
private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}
