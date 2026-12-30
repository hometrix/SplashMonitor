import Foundation
import Combine
import SwiftUI
import AppKit
import Security

// MARK: - Port Conflict Model

public struct PortConflictInfo: Identifiable, Equatable {
    public var id: String { "\(port)-\(pid)" }
    public let port: Int
    public let processName: String
    public let pid: Int32
    public let suggestedPort: Int
    
    public init(port: Int, processName: String, pid: Int32, suggestedPort: Int) {
        self.port = port
        self.processName = processName
        self.pid = pid
        self.suggestedPort = suggestedPort
    }
}

@MainActor
public class SplashService: ObservableObject {
    public static let shared = SplashService()

    // MARK: - Dependencias inyectables (pruebas y sustitución)
    /// Transporte HTTP para `/status`. Sustituible para probar el ciclo de sondeo sin motor.
    public let transport: StatusTransport
    /// Operaciones destructivas sobre procesos. Las pruebas inyectan un doble que no
    /// envía señales reales.
    public let terminator: ServerTerminating
    /// Intervalo base de sondeo. Las pruebas lo amplían para no depender del reloj.
    public let pollInterval: TimeInterval
    /// Raíz de datos de la app. `nil` = `~/Library/Application Support/Splash`.
    public let dataDirectoryRoot: URL?
    /// Sustituto del lanzamiento real del motor (escritura de `.command` + `/bin/bash`).
    public var serverLaunchOverride: ((_ command: String, _ logFile: URL?, _ background: Bool) -> Void)?
    /// Sustituto de la escritura en el `~/.zshrc` del usuario.
    public var shellWriteOverride: ((_ contents: String, _ url: URL) -> Void)?
    /// Directorio donde vive `~/.splash_monitor_env`. `nil` = directorio personal real.
    /// Las pruebas lo apuntan a un directorio temporal para no escribir en el HOME.
    public var shellEnvironmentDirectory: URL?
    /// Omite la comprobación previa de conflictos de puerto (pruebas herméticas:
    /// evita abrir un socket real y depender del estado de la máquina).
    public var skipPortConflictCheck: Bool = false
    
    // MARK: - Published State
    @Published public var isRunning: Bool = false
    @Published public var activePid: Int? = nil
    @Published public var activePort: Int = 8000
    @Published public var portConflict: PortConflictInfo? = nil
    @Published public var activeModel: String = "Ninguno"
    @Published public var status: SplashStatus? = nil
    @Published public var lastError: String? = nil
    
    /// Rastreo de transiciones de estado para notificaciones del sistema macOS
    private var previousRunningState: Bool? = nil
    
    // Dependencies & CLI state
    @Published public var isSplashInstalled: Bool = false
    @Published public var splashVersion: String? = nil
    @Published public var hasHomebrew: Bool = false
    @Published public var isInstallingDependency: Bool = false
    @Published public var dependencyInstallLogs: [String] = []
    @Published public var dependencyInstallSuccess: Bool? = nil
    
    // Model lists
    @Published public var installedModels: [InstalledSplashModel] = []
    @Published public var availableOnlineModels: [HuggingFaceModelItem] = []
    @Published public var isLoadingOnlineModels: Bool = false
    @Published public var selectedModelForLaunch: String = "incoai/Qwen3.6-35B-A3B-Splash"
    
    // Model Installation state & metrics
    @Published public var isInstalling: Bool = false
    @Published public var installingModelId: String? = nil
    @Published public var installLogs: [String] = []
    @Published public var installSuccess: Bool? = nil
    @Published public var downloadSpeedMBs: Double = 0.0
    @Published public var downloadedBytes: Int64 = 0
    @Published public var totalExpectedBytes: Int64 = 0
    @Published public var downloadProgressFraction: Double? = nil
    @Published public var downloadPhase: String = ""
    
    // Server Launching state
    @Published public var isStartingServer: Bool = false
    @Published public var startingModelId: String? = nil
    
    // Performance history for graphing
    @Published public var speedHistory: [Double] = []
    
    // Settings
    @AppStorage("refreshInterval") public var refreshInterval: Double = 1.5
    @AppStorage("menuBarDisplayMode") public var menuBarDisplayMode: String = "speed" // "icon", "speed", "tokens", "model"
    @AppStorage("runInBackground") public var runInBackground: Bool = true
    @AppStorage("lastUsedPort") public var lastUsedPort: Int = 8000
    @AppStorage("listenOnAllInterfaces") public var listenOnAllInterfaces: Bool = false
    @AppStorage("maxContext") public var maxContext: String = "auto"
    @AppStorage("idleRelease") public var idleRelease: String = "10m"
    @AppStorage("maxMemory") public var maxMemory: String = "auto"
    @AppStorage("autoReleaseOnMemoryPressure") public var autoReleaseOnMemoryPressure: Bool = true
    @AppStorage("allowedHosts") public var allowedHosts: String = ""
    @AppStorage("allowedOrigins") public var allowedOrigins: String = "*"
    @AppStorage("serverApiKey") public var serverApiKey: String = ""
    @AppStorage("autoSyncShellEnv") public var autoSyncShellEnv: Bool = true
    @AppStorage("hfDownloadProxy") public var hfDownloadProxy: String = ""
    @Published public var activeServerApiKey: String = ""
    @Published public var apiKeyLaunchWarning: String? = nil
    @Published public var hasHuggingFaceToken: Bool = false
    @Published public var lastInstallErrorWasRateLimit: Bool = false
    @Published public var lastFailedInstallRepoId: String? = nil
    @Published public var lastFailedInstallLanguageOnly: Bool = false
    @Published public var modelUpdates: [String: ModelUpdateInfo] = [:]
    @Published public var isCheckingModelUpdates: Bool = false
    @AppStorage("lastModelUpdateCheckTimestamp") public var lastModelUpdateCheckTimestamp: Double = 0
    @AppStorage("notifiedModelUpdateSignatures") public var notifiedModelUpdateSignatures: String = ""
    @AppStorage("cachedModelUpdatesJSON") public var cachedModelUpdatesJSON: String = "{}"
    @AppStorage("languageOnly") public var languageOnly: Bool = false
    @AppStorage("customServerFlags") public var customServerFlags: String = ""
    /// JSON `{"<id de modelo>": "<flags>"}`; ver `PerModelServerFlags`.
    @AppStorage("perModelServerFlags") public var perModelServerFlags: String = "{}"
    
    // Splash 1.3.2+ Settings
    @AppStorage("stateFormat") public var stateFormat: String = "fp32" // "fp32" | "bf16"
    @AppStorage("thinkingTokenBudget") public var thinkingTokenBudget: String = "auto" // "auto", "2K", "4K", "8K", "16K", "32K", "off" (-1)
    @AppStorage("persistentCache") public var persistentCache: Bool = false
    
    // Splash 1.4.0+ Settings
    @AppStorage("verifyRows") public var verifyRows: String = "auto" // "auto" | "all"
    @AppStorage("expertMemory") public var expertMemory: String = "auto" // "auto", "off", "4G", "8G", "12G", "16G", "24G"

    // Splash 1.8.x Qwen4 Optimal Settings (--kv-format, --default-reasoning-effort)
    @AppStorage("kvFormat") public var kvFormat: String = "auto" // "auto", "nvfp4", "int8", "bf16", "q4_gs32_zpf16"
    @AppStorage("defaultReasoningEffort") public var defaultReasoningEffort: String = "auto" // "auto", "none", "low", "high", "xhigh"

    // Splash 1.9.x Settings (--activations, --expert-file-cache)
    @AppStorage("activations") public var activations: String = "auto" // "auto" | "bf16"
    @AppStorage("expertFileCache") public var expertFileCache: String = "off" // "off" | "on"

    // Splash 1.7.x Sampling Defaults (--sampling-default)
    @AppStorage("samplingPreset") public var samplingPreset: String = SamplingPreset.automatic.rawValue
    @AppStorage("samplingTemperature") public var samplingTemperature: Double = 0.6
    @AppStorage("samplingTopP") public var samplingTopP: Double = 0.95
    @AppStorage("samplingTopK") public var samplingTopK: Int = 20
    @AppStorage("samplingMinP") public var samplingMinP: Double = 0.0
    @AppStorage("samplingPresencePenalty") public var samplingPresencePenalty: Double = 0.0

    public var currentSamplingValues: SamplingValues? {
        guard samplingPreset != SamplingPreset.automatic.rawValue else { return nil }
        return SamplingValues.clamped(
            temperature: samplingTemperature,
            topP: samplingTopP,
            topK: samplingTopK,
            minP: samplingMinP,
            presencePenalty: samplingPresencePenalty
        )
    }

    public var sanitizedApiKey: String {
        serverApiKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
    }

    /// Clave real que deben usar los clientes: si el servidor está activo, usa la
    /// clave con la que arrancó (`activeServerApiKey`) para evitar errores 401 por
    /// cambios pendientes en el campo de texto.
    public var runtimeClientApiKey: String {
        isRunning ? activeServerApiKey : sanitizedApiKey
    }

    public var hasPendingApiKeyChange: Bool {
        isRunning && sanitizedApiKey != activeServerApiKey
    }

    public var effectiveClientApiKey: String {
        let key = runtimeClientApiKey
        return key.isEmpty ? "splash" : key
    }

    public static func generateRandomApiKey(byteCount: Int = 24) -> String {
        var bytes = [UInt8](repeating: 0, count: max(16, byteCount))
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return "sk-splash-" + bytes.map { String(format: "%02x", $0) }.joined()
        }
        return "sk-splash-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    public func generateAndSetApiKey() -> String {
        let key = Self.generateRandomApiKey()
        self.serverApiKey = key
        if !isRunning {
            syncApiKeyToClients(apiKey: key, port: activePort)
        }
        return key
    }

    /// Sincroniza la API Key hacia `~/.hermes/profiles/splash-<port>/.env` y
    /// `~/.config/splash/env` (y `~/.zshrc` si `autoSyncShellEnv` está activo).
    public func syncApiKeyToClients(apiKey: String, port: Int) {
        guard dataDirectoryRoot == nil else { return }
        _ = SplashApiKeySync.syncHermesProfileEnv(port: port, apiKey: apiKey)
        _ = SplashApiKeySync.writeSplashShellEnv(apiKey: apiKey)
        if autoSyncShellEnv {
            _ = SplashApiKeySync.ensureShellRcSourcesSplashEnv()
        }
    }

    /// Verifica si existe un token de Hugging Face (entorno, caché o `~/.zshrc`).
    public func refreshHuggingFaceTokenStatus() {
        hasHuggingFaceToken = HFDownloadHelper.resolveToken() != nil
    }

    /// Guarda o elimina `~/.cache/huggingface/token` y actualiza el estado en la UI.
    @discardableResult
    public func saveHuggingFaceToken(_ token: String) -> Bool {
        let ok = HFDownloadHelper.saveToken(token)
        refreshHuggingFaceTokenStatus()
        return ok
    }

    /// Verifica si el servidor activo en `port` acepta `apiKey` (detecta 401 antes de abrir Terminal).
    public static func verifyServerAuth(port: Int, apiKey: String) async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/v1/models") else { return true }
        var req = URLRequest(url: url, timeoutInterval: 1.5)
        if !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
                return false
            }
            return true
        } catch {
            return true
        }
    }

    public func applySamplingPreset(_ preset: SamplingPreset) {
        samplingPreset = preset.rawValue
        if let values = preset.defaultValues {
            samplingTemperature = values.temperature
            samplingTopP = values.topP
            samplingTopK = values.topK
            samplingMinP = values.minP
            samplingPresencePenalty = values.presencePenalty
        }
    }
    
    // MARK: - Perfil de Configuración Óptima (Apple Silicon M4 Max / 64 GB)
    
    /// Restaura la configuración óptima de alto rendimiento para Apple Silicon M4 Max (64 GB de RAM)
    /// alineada con scripts/apply_local_profile.sh.
    public func restoreOptimalProfile() {
        objectWillChange.send()
        
        // 1. Motor de Inferencia y Splash 1.3.2
        self.stateFormat = "bf16"
        self.thinkingTokenBudget = "8K"
        self.persistentCache = true
        self.maxContext = "128K"
        self.idleRelease = "off"
        self.languageOnly = false
        self.maxMemory = "auto"
        self.verifyRows = "auto"
        self.expertMemory = "auto"
        self.kvFormat = "nvfp4"
        self.defaultReasoningEffort = "low"
        self.applySamplingPreset(.thinkingPrecise)
        
        // 2. Red, Puerto y Dominios
        self.lastUsedPort = 8005
        self.listenOnAllInterfaces = true
        self.allowedHosts = "jmgrepdevsrl.duckdns.org"
        self.allowedOrigins = "*"
        
        // 3. Monitor y Sistema
        self.autoReleaseOnMemoryPressure = true
        self.refreshInterval = 1.5
        self.runInBackground = true
        
        // Persistir directamente en UserDefaults para sincronización con scripts y reinicios
        let defaults = UserDefaults.standard
        defaults.set("bf16", forKey: "stateFormat")
        defaults.set("8K", forKey: "thinkingTokenBudget")
        defaults.set(true, forKey: "persistentCache")
        defaults.set("128K", forKey: "maxContext")
        defaults.set("off", forKey: "idleRelease")
        defaults.set(false, forKey: "languageOnly")
        defaults.set("auto", forKey: "maxMemory")
        defaults.set("auto", forKey: "verifyRows")
        defaults.set("auto", forKey: "expertMemory")
        defaults.set("nvfp4", forKey: "kvFormat")
        defaults.set("low", forKey: "defaultReasoningEffort")
        defaults.set(SamplingPreset.thinkingPrecise.rawValue, forKey: "samplingPreset")
        defaults.set(0.6, forKey: "samplingTemperature")
        defaults.set(0.95, forKey: "samplingTopP")
        defaults.set(20, forKey: "samplingTopK")
        defaults.set(0.0, forKey: "samplingMinP")
        defaults.set(0.0, forKey: "samplingPresencePenalty")
        defaults.set(8005, forKey: "lastUsedPort")
        defaults.set(true, forKey: "listenOnAllInterfaces")
        defaults.set("jmgrepdevsrl.duckdns.org", forKey: "allowedHosts")
        defaults.set("*", forKey: "allowedOrigins")
        defaults.set(true, forKey: "showMenuBarIcon")
        defaults.set(true, forKey: "autoReleaseOnMemoryPressure")
        defaults.set(1.5, forKey: "refreshInterval")
        defaults.set(true, forKey: "runInBackground")
    }
    
    /// Nivel actual de presión de memoria del sistema macOS.
    @Published public var systemMemoryPressure: SystemMemoryPressureLevel = .normal
    /// Mensaje informativo cuando la memoria se ha liberado por presión o manualmente.
    @Published public var memoryReliefNotice: String? = nil
    
    /// Dirección IPv4 primaria en la red de área local (ej. "192.168.1.49").
    public var localNetworkIP: String? {
        NetworkInterfaceHelper.primaryLocalIPv4()
    }
    
    /// Host o IP preferida para clientes e integraciones según la configuración activa.
    /// Si `listenOnAllInterfaces` está activo, prioriza el primer dominio permitido configurado
    /// (ej. DDNS como midominio.duckdns.org) o la IP en la red LAN.
    /// En caso contrario, devuelve `127.0.0.1`.
    public var preferredHostOrIP: String {
        if listenOnAllInterfaces {
            let userHosts = allowedHosts
                .components(separatedBy: CharacterSet(charactersIn: ",; \n\t"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if let primaryDomain = userHosts.first {
                return primaryDomain
            }
            if let ip = localNetworkIP {
                return ip
            }
        }
        return "127.0.0.1"
    }
    
    // Update check (Splash Monitor App)
    @Published public var hasUpdate: Bool = false
    @Published public var latestVersion: String? = nil
    @Published public var latestReleaseURL: String? = nil
    public let currentVersion = SplashVersion.current
    private let githubRepo = "hometrix/SplashMonitor"
    
    // Splash CLI Engine Version & Updates (incoai/splash)
    @Published public var installedSplashCliVersion: String = ""
    @Published public var latestSplashCliVersion: String = ""
    @Published public var latestSplashCliReleaseURL: String = "https://github.com/incoai/splash/releases/latest"
    @Published public var hasSplashCliUpdate: Bool = false
    @Published public var isCheckingSplashCliUpdate: Bool = false
    
    // Agent installation cache (checked async, not on main thread)
    @Published public var installedAgents: Set<String> = []
    
    // Connected Applications & Clients
    @Published public var connectedApps: [ConnectedApp] = []
    private var knownClientsSession: [Int32: ConnectedApp] = [:]
    
    // Timers & Processes
    private var timer: Timer?
    private var watchdog: Timer?
    /// Intervalo del vigía de recuperación cuando el servidor está detenido.
    public var watchdogInterval: TimeInterval { max(5.0, pollInterval * 4) }
    /// Contador para no reescanear el directorio de modelos en cada ciclo (P-12).
    private var ticksSinceModelRefresh = 0
    private var sizeCache = ModelSizeCache()
    private var installProcess: Process?
    private var isInstallCancelled: Bool = false
    private var dependencyProcess: Process?
    
    // Paths
    public let dataDirectory: URL
    
    public var modelsDirectory: URL {
        dataDirectory.appendingPathComponent("models")
    }
    
    public var runtimeDirectory: URL {
        dataDirectory.appendingPathComponent("runtime")
    }
    
    /// Ficheros de bloqueo candidatos, en orden de preferencia (P-08).
    /// El motor 1.0.2 escribe `serve-<puerto>.lock`; `serve.lock` se mantiene como
    /// compatibilidad con versiones anteriores y suele llegar vacío.
    public func lockFileURLs(port: Int) -> [URL] {
        ServeLockStore.candidateFileNames(port: port).map { runtimeDirectory.appendingPathComponent($0) }
    }
    
    /// Ruta histórica; se conserva para depuración y para la limpieza de residuos.
    public var lockFileURL: URL {
        runtimeDirectory.appendingPathComponent("serve.lock")
    }
    
    public var serverLogURL: URL {
        dataDirectory.appendingPathComponent("logs/server.log")
    }
    
    public func readRecentServerLogs(lines: Int = 100) -> String {
        guard let data = try? Data(contentsOf: serverLogURL),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        let allLines = text.components(separatedBy: .newlines)
        let slice = allLines.suffix(lines)
        return slice.joined(separator: "\n")
    }
    
    public var brewExecutablePath: String? {
        SplashPaths.firstExisting(SplashPaths.brewExecutableCandidates())
    }
    
    public var splashExecutablePath: String {
        SplashPaths.firstExisting(SplashPaths.splashExecutableCandidates()) ?? "splash"
    }
    
    public var splashPythonPath: String {
        if let stable = SplashPaths.firstExisting(SplashPaths.pythonCandidates(),
                                                  exists: { FileManager.default.fileExists(atPath: $0) }) {
            return stable
        }
        let versions: (String) -> [String]? = { try? FileManager.default.contentsOfDirectory(atPath: $0) }
        if let cellar = SplashPaths.firstCellarCandidate(subpath: "libexec/python/bin/python3", versions: versions) {
            return cellar
        }
        return "/usr/bin/python3"
    }
    
    public var splashModelsScriptPath: String {
        if let stable = SplashPaths.firstExisting(SplashPaths.modelsScriptCandidates(),
                                                  exists: { FileManager.default.fileExists(atPath: $0) }) {
            return stable
        }
        let versions: (String) -> [String]? = { try? FileManager.default.contentsOfDirectory(atPath: $0) }
        return SplashPaths.firstCellarCandidate(subpath: "libexec/install/models.py", versions: versions) ?? ""
    }
    
    public init(transport: StatusTransport = URLSessionStatusTransport(),
                terminator: ServerTerminating = HardenedServerTerminator(),
                pollInterval: TimeInterval? = nil,
                dataDirectoryRoot: URL? = nil,
                bootstrapNetwork: Bool = true) {
        self.transport = transport
        self.terminator = terminator
        self.dataDirectoryRoot = dataDirectoryRoot
        // El intervalo configurable por el usuario (`@AppStorage("refreshInterval")`)
        // sigue gobernando el sondeo; las pruebas inyectan uno propio.
        let storedInterval = UserDefaults.standard.double(forKey: "refreshInterval")
        let baseInterval = storedInterval > 0 ? storedInterval : 1.5
        self.pollInterval = max(0.5, pollInterval ?? baseInterval)
        self.dataDirectory = dataDirectoryRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Splash")

        self.activePort = lastUsedPort
        if dataDirectoryRoot == nil {
            let scriptURL = self.dataDirectory.appendingPathComponent("start_splash.command")
            if let script = try? String(contentsOf: scriptURL, encoding: .utf8),
               let parsedKey = SplashApiKeySync.parseApiKeyFromStartScript(script) {
                self.activeServerApiKey = parsedKey
            } else {
                self.activeServerApiKey = self.sanitizedApiKey
            }
            refreshHuggingFaceTokenStatus()
        } else {
            self.activeServerApiKey = self.sanitizedApiKey
        }
        checkDependencies()
        startPolling()
        refreshInstalledModels()
        if dataDirectoryRoot == nil {
            loadCachedModelUpdates()
        }
        cleanLegacyArtifacts()
        SystemMemoryPressureSentinel.shared.delegate = self
        // `bootstrapNetwork: false` evita tráfico real (Hugging Face, GitHub) en las
        // pruebas y en cualquier integración que necesite un arranque hermético.
        if bootstrapNetwork {
            Task {
                await fetchOnlineModels()
                await checkForUpdate()
                await checkForModelUpdates(force: false)
                refreshAgentAvailability()
            }
        }
    }
    
    // MARK: - Residuos de versiones anteriores (P-17 / H-14)

    /// Elimina restos del *bridge launcher* que se retiró en 1.0.1 pero que sigue en
    /// disco tras actualizar (`~/Library/Application Support/Splash/splash_launcher.py`),
    /// y bloqueos huérfanos del motor.
    public func cleanLegacyArtifacts() {
        let fm = FileManager.default
        let legacyFiles = ["splash_launcher.py"]
        for name in legacyFiles {
            let url = dataDirectory.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }
        cleanStaleLocks()
    }

    /// Borra bloqueos del motor cuyo PID ya no existe y que superan el margen de
    /// arranque (P-08). No toca bloqueos vivos.
    public func cleanStaleLocks() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: runtimeDirectory,
                                                        includingPropertiesForKeys: [.contentModificationDateKey],
                                                        options: [.skipsHiddenFiles]) else { return }
        for url in entries where url.pathExtension == "lock" {
            let attributes = try? fm.attributesOfItem(atPath: url.path)
            let age = -(attributes?[.modificationDate] as? Date ?? .distantPast).timeIntervalSinceNow
            let data = try? Data(contentsOf: url)
            let lock = ServeLockStore.decode(data)
            let alive = lock.map { kill(Int32($0.pid), 0) == 0 } ?? false
            if ServeLockStore.isStale(lock, pidAlive: alive, age: age) {
                try? fm.removeItem(at: url)
            }
        }
        for url in entries where url.lastPathComponent.hasPrefix("serve-") && url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = json["pid"] as? Int, pid > 0 else { continue }
            if kill(Int32(pid), 0) != 0 {
                try? fm.removeItem(at: url)
            }
        }
    }
    
    // MARK: - Dependency Management
    
    public func checkDependencies() {
        self.hasHomebrew = brewExecutablePath != nil
        guard let directPath = SplashPaths.firstExisting(SplashPaths.splashExecutableCandidates()) else {
            self.isSplashInstalled = false
            self.splashVersion = nil
            return
        }
        self.isSplashInstalled = true
        // `splash --version` medido en 30-50 ms (motor 1.0.2, M4 Max): coste acotado.
        let result = CommandRunner.run(directPath, ["--version"])
        let version = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.succeeded, !version.isEmpty {
            let clean = version.replacingOccurrences(of: "Splash ", with: "")
                .replacingOccurrences(of: "splash ", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self.installedSplashCliVersion = clean
            self.splashVersion = "v\(clean)"
        } else {
            self.installedSplashCliVersion = "1.0"
            self.splashVersion = "v1.0"
        }
    }
    
    public func installSplashDependency() {
        guard !isInstallingDependency else { return }
        isInstallingDependency = true
        dependencyInstallLogs = [
            "Iniciando instalación de la dependencia Splash...",
            "Comando: brew install incoai/tap/splash"
        ]
        dependencyInstallSuccess = nil
        
        guard let brewPath = brewExecutablePath else {
            dependencyInstallLogs.append("Error: No se encontró Homebrew instalado en /opt/homebrew/bin/brew o /usr/local/bin/brew.")
            dependencyInstallLogs.append("Por favor instala Homebrew primero desde https://brew.sh")
            isInstallingDependency = false
            dependencyInstallSuccess = false
            return
        }
        
        Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: brewPath)
            proc.arguments = ["install", "incoai/tap/splash"]
            
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            proc.environment = env
            
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            
            let outHandle = pipe.fileHandleForReading
            outHandle.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
                Task { @MainActor in
                    for line in lines {
                        self.dependencyInstallLogs.append(line)
                    }
                }
            }
            
            await MainActor.run {
                self.dependencyProcess = proc
            }
            
            do {
                try proc.run()
                proc.waitUntilExit()
                outHandle.readabilityHandler = nil
                
                let status = proc.terminationStatus
                await MainActor.run {
                    self.dependencyProcess = nil
                    self.isInstallingDependency = false
                    if status == 0 {
                        self.dependencyInstallSuccess = true
                        self.dependencyInstallLogs.append(" Splash se instaló correctamente.")
                        self.checkDependencies()
                        self.refreshInstalledModels()
                    } else {
                        self.dependencyInstallSuccess = false
                        self.dependencyInstallLogs.append(" brew install finalizó con código de error \(status).")
                    }
                }
            } catch {
                await MainActor.run {
                    self.dependencyProcess = nil
                    self.isInstallingDependency = false
                    self.dependencyInstallSuccess = false
                    self.dependencyInstallLogs.append(" Error al ejecutar el instalador: \(error.localizedDescription)")
                }
            }
        }
    }
    
    public func cancelDependencyInstall() {
        dependencyProcess?.terminate()
        dependencyProcess = nil
        isInstallingDependency = false
        dependencyInstallLogs.append(" Proceso de instalación cancelado.")
    }
    
    public func installSplashInTerminal() {
        let cmd = """
        echo "🍺 Instalando Splash Engine via Homebrew..."
        echo ""
        brew install incoai/tap/splash
        echo ""
        echo "Instalación finalizada. Ya puedes cerrar esta ventana."
        """
        runInTerminal(command: cmd, title: "Instalar Splash", scriptFileName: "install_splash.command")
    }
    
    public func upgradeSplashInTerminal() {
        let cmd = """
        echo "🍺 Actualizando Splash Engine via Homebrew..."
        echo ""
        brew update && brew upgrade splash
        echo ""
        echo "Actualización finalizada. Ya puedes cerrar esta ventana."
        """
        runInTerminal(command: cmd, title: "Actualizar Splash", scriptFileName: "upgrade_splash.command")
    }
    
    private func runInTerminal(command: String, title: String, scriptFileName: String) {
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let scriptURL = dataDirectory.appendingPathComponent(scriptFileName)
        let scriptContent = """
        #!/bin/bash
        printf "\\e]0;\(title)\\a"
        export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$HOME/.npm-global/bin:$HOME/.cargo/bin:$HOME/.gemini/bin:$PATH"
        \(command)
        """
        try? scriptContent.write(to: scriptURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", "Terminal", scriptURL.path]
        try? proc.run()
        
        // Also bring Terminal window to foreground
        let actProc = Process()
        actProc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        actProc.arguments = ["-e", "tell application \"Terminal\" to activate"]
        try? actProc.run()
    }
    
    // MARK: - Polling & Status Fetching
    
    public func startPolling() {
        timer?.invalidate()
        watchdog?.invalidate()
        watchdog = nil
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            Task { @MainActor in
                await self.checkServerStatus()
            }
        }
        // Immediate check
        Task { @MainActor in
            await self.checkServerStatus()
        }
    }

    /// `true` mientras el sondeo periódico está vivo (P-02). Expuesto para las pruebas.
    public var isPollingActive: Bool {
        timer?.isValid ?? false
    }
    
    /// `true` mientras el vigía de recuperación está armado. Expuesto para las pruebas.
    public var isWatchdogActive: Bool {
        watchdog?.isValid ?? false
    }

    /// Vigía de recuperación (P-02).
    ///
    /// Defecto corregido: `stopServerAsync()` invalidaba el temporizador y **ninguna ruta
    /// lo recreaba**, de modo que tras pulsar «Detener Servidor» una vez el panel dejaba
    /// de actualizarse durante el resto de la sesión, y un motor arrancado desde la
    /// terminal nunca se detectaba. Ahora, con el servidor detenido, un vigía lento
    /// comprueba el estado y reconstruye el sondeo en cuanto aparece un motor vivo.
    private func ensureWatchdog() {
        guard watchdog == nil else { return }
        watchdog = Timer.scheduledTimer(withTimeInterval: watchdogInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            Task { @MainActor in
                await self.watchdogTick()
            }
        }
    }
    
    /// Un ciclo del vigía: comprueba el estado y reconstruye el sondeo si hay motor.
    /// Expuesto para poder probarlo sin depender del reloj.
    public func watchdogTick() async {
        await checkServerStatus()
        if isRunning { restorePollingAfterDetection() }
    }

    /// Reconstruye el sondeo periódico y apaga el vigía.
    public func restorePollingAfterDetection() {
        watchdog?.invalidate()
        watchdog = nil
        if !isPollingActive { startPolling() }
    }
    
    public func checkServerStatus() async {
        // 1. Resolver el bloqueo del motor (serve-<puerto>.lock y compatibilidad con serve.lock)
        var lockPid: Int? = nil
        var lockPort: Int = self.activePort
        var lockModel: String? = nil
        
        for url in lockCandidateURLs() {
            guard let data = try? Data(contentsOf: url),
                  let lock = ServeLockStore.decode(data), lock.pid > 0 else { continue }
            let alive = kill(Int32(lock.pid), 0) == 0
            if alive {
                lockPid = lock.pid
                lockPort = lock.port
                lockModel = lock.model
                break
            }
            // PID muerto: se limpia solo si ya pasó el margen de arranque (P-08).
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let age = -(attributes?[.modificationDate] as? Date ?? .distantPast).timeIntervalSinceNow
            if ServeLockStore.isStale(lock, pidAlive: false, age: age) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        
        if lockPid != nil {
            self.activePort = lockPort
            if let model = lockModel {
                self.activeModel = model
            }
        }
        self.activePid = lockPid
        
        // 2. Consultar /status a través del transporte inyectable
        if let decoded = await transport.fetchStatus(port: activePort, timeout: 1.0) {
            self.status = decoded
            self.updateDockIconBadge(from: decoded)
            self.isRunning = decoded.ready ?? true
            if let instanceModel = decoded.instance?.model {
                self.activeModel = instanceModel
            }
            if let pid = decoded.instance?.pid {
                self.activePid = pid
            }
            
            // Track decode speed for chart
            let currentSpeed = decoded.metrics?.decodeTokensPerSecond ?? 0.0
            self.speedHistory.append(currentSpeed)
            if self.speedHistory.count > 30 {
                self.speedHistory.removeFirst()
            }
            self.lastError = nil
            
            // Sync shell env if port changed (e.g. after brew upgrade)
            if self.activePort != self.lastUsedPort {
                self.lastUsedPort = self.activePort
                self.syncShellEnvironment(port: self.activePort)
            }
        } else {
            // Fallback: scan flexible de puertos si no hay bloqueo vivo
            if lockPid == nil {
                await scanAndConnectPort()
            } else {
                self.isRunning = false
                self.status = nil
                self.updateDockIconBadge(from: nil)
            }
        }
        
        // Comprobar transiciones de estado para notificaciones macOS
        if let wasRunning = previousRunningState {
            if !wasRunning && self.isRunning {
                NotificationService.shared.notifyServerStarted(model: self.activeModel, port: self.activePort)
            } else if wasRunning && !self.isRunning && !self.isStartingServer {
                NotificationService.shared.notifyServerStopped(reason: self.lastError, isUnexpected: true)
            }
        }
        previousRunningState = self.isRunning
        
        // Scan active connected apps/clients
        await scanConnectedClients()
        
        // 3. Reescaneo del catálogo local: como mucho una vez cada 10 ciclos (P-12).
        //    El tamaño en disco no cambia entre ciclos y resolver 215 ficheros con
        //    symlinks costaba 7,5 ms de E/S síncrona sobre el @MainActor cada 1,5 s.
        ticksSinceModelRefresh += 1
        if ticksSinceModelRefresh >= 10 || installedModels.isEmpty {
            ticksSinceModelRefresh = 0
            refreshInstalledModels()
        }
    }
    
    /// Ficheros de bloqueo a considerar, priorizando el del puerto activo.
    public func lockCandidateURLs() -> [URL] {
        let fm = FileManager.default
        var urls = lockFileURLs(port: activePort)
        if let entries = try? fm.contentsOfDirectory(at: runtimeDirectory,
                                                     includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles]) {
            let discovered = entries
                .filter { $0.lastPathComponent.hasPrefix("serve") && $0.pathExtension == "lock" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
            for url in discovered where !urls.contains(url) {
                urls.append(url)
            }
        }
        return urls
    }
    
    private func scanAndConnectPort() async {
        let portsToTry = [activePort, lastUsedPort, 8000, 8001, 8005, 8008, 8080, 8088, 8888, 9000, 9005]
        var seen = Set<Int>()
        let uniquePorts = portsToTry.filter { seen.insert($0).inserted }
        
        for port in uniquePorts {
            guard let decoded = await transport.fetchStatus(port: port, timeout: 0.8) else { continue }
            self.activePort = port
            self.lastUsedPort = port
            self.syncShellEnvironment(port: port)
            self.status = decoded
            self.updateDockIconBadge(from: decoded)
            self.isRunning = decoded.ready ?? true
            if let instanceModel = decoded.instance?.model {
                self.activeModel = instanceModel
            }
            if let pid = decoded.instance?.pid {
                self.activePid = pid
            }
            return
        }

        // Issue #17: si ningún puerto respondió tras caer el servidor sin lock vivo,
        // limpiar estado y métricas para no quedar mostrando "Idle (Ready)".
        self.isRunning = false
        self.status = nil
        self.activePid = nil
        self.speedHistory.removeAll()
        self.updateDockIconBadge(from: nil)
    }
    
    // MARK: - Local Installed Models
    
    public func refreshInstalledModels() {
        var results: [InstalledSplashModel] = []
        let fm = FileManager.default
        
        guard fm.fileExists(atPath: modelsDirectory.path) else {
            self.installedModels = []
            return
        }
        
        do {
            let owners = try fm.contentsOfDirectory(at: modelsDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            for ownerURL in owners where ownerURL.hasDirectoryPath {
                let owner = ownerURL.lastPathComponent
                let modelURLs = try fm.contentsOfDirectory(at: ownerURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                for modelURL in modelURLs {
                    let modelName = modelURL.lastPathComponent
                    let repoId = "\(owner)/\(modelName)"
                    let isActive = (repoId == self.activeModel && self.isRunning)
                    
                    // Tamaño real resolviendo symlinks, con caché por modelo (P-12).
                    // La clave incluye la fecha de modificación del enlace: al reinstalar
                    // o actualizar un modelo el valor se recalcula solo.
                    let stamp = (try? modelURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate
                    let size = sizeCache.size(repoId: repoId, stamp: stamp) {
                        Self.directorySize(url: modelURL)
                    }
                    
                    results.append(InstalledSplashModel(
                        repoId: repoId,
                        localPath: modelURL,
                        diskSizeBytes: size,
                        isCurrentlyActive: isActive
                    ))
                }
            }
            
            // Escanear también el directorio .resolved de Splash
            // Splash guarda en .resolved los modelos preparados/instalados (incluyendo los que tienen opciones como --language-only o GGUFs)
            let resolvedDirectory = modelsDirectory.appendingPathComponent(".resolved")
            if fm.fileExists(atPath: resolvedDirectory.path),
               let resolvedDirs = try? fm.contentsOfDirectory(at: resolvedDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for resolvedURL in resolvedDirs where resolvedURL.hasDirectoryPath {
                    let modelJsonURL = resolvedURL.appendingPathComponent("model.json")
                    guard fm.fileExists(atPath: modelJsonURL.path),
                          let data = try? Data(contentsOf: modelJsonURL),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let modelId = json["model"] as? String,
                          !modelId.isEmpty else {
                        continue
                    }
                    
                    // Si ya fue encontrado por el escaneo directo de carpetas, continuar
                    if results.contains(where: { $0.repoId == modelId }) {
                        continue
                    }
                    
                    // Crear enlace simbólico de cortesía en models/OWNER/MODEL_NAME si no existe
                    let parts = modelId.split(separator: "/", maxSplits: 1).map { String($0) }
                    if parts.count == 2 {
                        let owner = parts[0]
                        let modelName = parts[1]
                        let ownerDir = modelsDirectory.appendingPathComponent(owner)
                        let targetSymlink = ownerDir.appendingPathComponent(modelName)
                        if !fm.fileExists(atPath: targetSymlink.path) {
                            try? fm.createDirectory(at: ownerDir, withIntermediateDirectories: true)
                            try? fm.createSymbolicLink(at: targetSymlink, withDestinationURL: resolvedURL)
                        }
                    }
                    
                    let isActive = (modelId == self.activeModel && self.isRunning)
                    let stamp = (try? resolvedURL.resourceValues(forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate
                    let size = sizeCache.size(repoId: modelId, stamp: stamp) {
                        Self.directorySize(url: resolvedURL)
                    }
                    
                    results.append(InstalledSplashModel(
                        repoId: modelId,
                        localPath: resolvedURL,
                        diskSizeBytes: size,
                        isCurrentlyActive: isActive
                    ))
                }
            }
        } catch {
            print("Error scanning installed models: \(error)")
        }
        
        self.installedModels = results
        if isRunning && !activeModel.isEmpty && activeModel != "Ninguno" {
            self.selectedModelForLaunch = activeModel
        } else if (self.selectedModelForLaunch.isEmpty || !results.contains(where: { $0.repoId == self.selectedModelForLaunch })),
                  let first = results.first {
            self.selectedModelForLaunch = first.repoId
        }
    }
    
    /// Suma el tamaño real de un árbol resolviendo enlaces simbólicos.
    /// `nonisolated` para poder invocarse desde trabajo en segundo plano.
    nonisolated public static func directorySize(url: URL) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        let resolvedRoot = url.resolvingSymlinksInPath()
        
        guard let enumerator = fm.enumerator(at: resolvedRoot, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        for case let fileURL as URL in enumerator {
            let resolved = fileURL.resolvingSymlinksInPath()
            if let attrs = try? fm.attributesOfItem(atPath: resolved.path),
               let size = attrs[.size] as? Int64 {
                total += size
            }
        }
        return total
    }
    
    public func deleteModel(repoId: String) {
        // El identificador llega de la interfaz y se usa como ruta: sin validar,
        // un valor como `../../..` borraba fuera del directorio de modelos.
        guard ModelIDValidator.isValid(repoId) else {
            self.lastError = "Identificador de modelo no válido: \(repoId)"
            return
        }
        
        let fm = FileManager.default
        let baseRepo = ModelIDValidator.components(from: repoId).map { "\($0.owner)/\($0.repository)" } ?? repoId
        
        if (repoId == activeModel || baseRepo == activeModel) && isRunning {
            stopServer()
        }
        
        // 1. Eliminar symlinks o carpetas en models/OWNER/REPO y models/OWNER/REPO:VARIANT
        let directURL = modelsDirectory.appendingPathComponent(repoId)
        if fm.fileExists(atPath: directURL.path) {
            try? fm.removeItem(at: directURL)
        }
        let baseURL = modelsDirectory.appendingPathComponent(baseRepo)
        if fm.fileExists(atPath: baseURL.path) {
            try? fm.removeItem(at: baseURL)
        }
        
        // 2. Eliminar de models/.resolved cualquier descriptor cuyo model.json apunte a este repoId o baseRepo
        let resolvedDir = modelsDirectory.appendingPathComponent(".resolved")
        if fm.fileExists(atPath: resolvedDir.path),
           let resolvedEntries = try? fm.contentsOfDirectory(at: resolvedDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for dir in resolvedEntries where dir.hasDirectoryPath {
                let jsonURL = dir.appendingPathComponent("model.json")
                if let data = try? Data(contentsOf: jsonURL),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let mid = json["model"] as? String {
                    if mid == repoId || mid == baseRepo {
                        try? fm.removeItem(at: dir)
                    }
                }
            }
        }
        
        // 3. Limpiar enlaces muertos o asociados en models/.selections
        let selectionsDir = modelsDirectory.appendingPathComponent(".selections")
        if fm.fileExists(atPath: selectionsDir.path),
           let selectionEntries = try? fm.contentsOfDirectory(at: selectionsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for sel in selectionEntries {
                let dest = (try? fm.destinationOfSymbolicLink(atPath: sel.path)) ?? ""
                if !fm.fileExists(atPath: sel.resolvingSymlinksInPath().path) || dest.isEmpty {
                    try? fm.removeItem(at: sel)
                }
            }
        }
        
        // 4. Eliminar del caché de Hugging Face si existe (~/.cache/huggingface/hub/models--owner--repo)
        if let comps = ModelIDValidator.components(from: repoId) {
            let hfCacheDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".cache/huggingface/hub")
                .appendingPathComponent("models--\(comps.owner)--\(comps.repository)")
            if fm.fileExists(atPath: hfCacheDir.path) {
                try? fm.removeItem(at: hfCacheDir)
            }
        }
        
        // 5. Limpiar carpeta de owner si quedó vacía (ej. models/HauhauCS/)
        if let comps = ModelIDValidator.components(from: repoId) {
            let ownerDir = modelsDirectory.appendingPathComponent(comps.owner)
            if let contents = try? fm.contentsOfDirectory(at: ownerDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
               contents.isEmpty {
                try? fm.removeItem(at: ownerDir)
            }
        }
        
        sizeCache.invalidate(repoId: repoId)
        sizeCache.invalidate(repoId: baseRepo)
        refreshInstalledModels()
    }
    
    public func openModelInFinder(repoId: String) {
        if let installed = installedModels.first(where: { $0.repoId == repoId }) {
            let target = installed.localPath.resolvingSymlinksInPath()
            if FileManager.default.fileExists(atPath: target.path) {
                NSWorkspace.shared.selectFile(target.path, inFileViewerRootedAtPath: "")
                return
            }
        }
        let symlinkURL = modelsDirectory.appendingPathComponent(repoId)
        let resolved = symlinkURL.resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: resolved.path) {
            NSWorkspace.shared.selectFile(resolved.path, inFileViewerRootedAtPath: "")
        } else if FileManager.default.fileExists(atPath: symlinkURL.path) {
            NSWorkspace.shared.selectFile(symlinkURL.path, inFileViewerRootedAtPath: "")
        } else {
            NSWorkspace.shared.open(modelsDirectory)
        }
    }
    
    // MARK: - Update Checks (Splash Monitor App & Splash CLI Engine)
    
    public func checkForUpdate() async {
        // 1. Splash Monitor App Update
        if let url = URL(string: "https://api.github.com/repos/\(githubRepo)/releases/latest") {
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 5.0
            
            if let (data, _) = try? await URLSession.shared.data(for: request),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let tagName = json["tag_name"] as? String {
                let latest = tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
                if SemanticVersion.isNewer(latest, than: currentVersion) {
                    self.hasUpdate = true
                    self.latestVersion = tagName
                    self.latestReleaseURL = json["html_url"] as? String ?? "https://github.com/\(githubRepo)/releases/latest"
                } else {
                    self.hasUpdate = false
                    self.latestVersion = tagName
                }
            }
        }
        
        // 2. Splash CLI Engine Update (incoai/splash)
        await checkSplashCliUpdate()
    }
    
    /// Detecta la versión actualmente instalada del motor Splash CLI en el sistema (ej. "1.3.1").
    @discardableResult
    public func detectInstalledSplashVersion() -> String {
        guard isSplashInstalled else { return "" }
        let path = splashExecutablePath
        guard !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) else { return "" }
        
        let res = CommandRunner.run(path, ["--version"])
        let trimmed = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        var detected = trimmed
        if trimmed.lowercased().hasPrefix("splash ") {
            detected = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !detected.isEmpty {
            self.installedSplashCliVersion = detected
        }
        return detected
    }
    
    /// Comprueba si existe una versión más reciente del motor oficial Splash CLI en GitHub (incoai/splash).
    public func checkSplashCliUpdate() async {
        guard isSplashInstalled else { return }
        self.isCheckingSplashCliUpdate = true
        
        // 1. Detectar versión local
        let localVersion = detectInstalledSplashVersion()
        if !localVersion.isEmpty {
            self.installedSplashCliVersion = localVersion
        }
        
        // 2. Consultar releases de incoai/splash
        guard let url = URL(string: "https://api.github.com/repos/incoai/splash/releases/latest") else {
            self.isCheckingSplashCliUpdate = false
            return
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 5.0
        
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tagName = json["tag_name"] as? String else {
            self.isCheckingSplashCliUpdate = false
            return
        }
        
        let latestClean = tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
        self.latestSplashCliVersion = latestClean
        if let htmlUrl = json["html_url"] as? String {
            self.latestSplashCliReleaseURL = htmlUrl
        }
        
        // 3. Comparar semánticamente
        if !self.installedSplashCliVersion.isEmpty && SemanticVersion.isNewer(latestClean, than: self.installedSplashCliVersion) {
            self.hasSplashCliUpdate = true
        } else {
            self.hasSplashCliUpdate = false
        }
        self.isCheckingSplashCliUpdate = false
    }
    
    // MARK: - Online Models Catalog (Hugging Face)
    
    /// Restaura las actualizaciones detectadas previamente para que no desaparezcan al reiniciar la app.
    private func loadCachedModelUpdates() {
        guard let data = cachedModelUpdatesJSON.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: ModelUpdateInfo].self, from: data) else {
            return
        }
        var filtered: [String: ModelUpdateInfo] = [:]
        for (repoId, info) in decoded where installedModels.contains(where: { $0.repoId == repoId }) {
            let currentLocalSha = ModelUpdateChecker.localSnapshotInfo(for: repoId, modelsDirectory: modelsDirectory).commitSha
            if let currentLocalSha, let remote = info.remoteCommitSha, currentLocalSha == remote && !info.hasNewerRepo {
                continue
            }
            filtered[repoId] = info
        }
        self.modelUpdates = filtered
    }

    private func saveCachedModelUpdates(_ updates: [String: ModelUpdateInfo]) {
        guard dataDirectoryRoot == nil,
              let data = try? JSONEncoder().encode(updates),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        cachedModelUpdatesJSON = json
    }

    /// Verifica si los modelos instalados tienen commits nuevos o versiones sucesoras en Hugging Face.
    /// En modo automático (`force: false`) respeta un intervalo de 12 horas para evitar límites 429.
    public func checkForModelUpdates(force: Bool = false) async {
        guard !isCheckingModelUpdates else { return }
        let now = Date().timeIntervalSince1970
        if !force && (now - lastModelUpdateCheckTimestamp) < 43_200 {
            return
        }
        let modelsSnapshot = self.installedModels
        guard !modelsSnapshot.isEmpty else { return }

        self.isCheckingModelUpdates = true
        let token = HFDownloadHelper.resolveToken()
        let updates = await ModelUpdateChecker.checkUpdates(
            for: modelsSnapshot,
            modelsDirectory: self.modelsDirectory,
            token: token
        )
        self.modelUpdates = updates
        saveCachedModelUpdates(updates)
        self.lastModelUpdateCheckTimestamp = Date().timeIntervalSince1970
        self.isCheckingModelUpdates = false

        var notified = Set(
            notifiedModelUpdateSignatures
                .split(separator: "\n")
                .map(String.init)
        )
        var added = false
        for (_, info) in updates where info.hasAnyUpdate {
            if !notified.contains(info.signature) {
                notified.insert(info.signature)
                added = true
                let detail = info.hasNewerRepo
                    ? "Nueva versión detectada: \(info.newerRepoId ?? "")"
                    : "Nuevo commit disponible en Hugging Face"
                NotificationService.shared.notifyModelUpdateAvailable(
                    modelName: info.repoId.components(separatedBy: "/").last ?? info.repoId,
                    detail: detail
                )
            }
        }
        if added {
            notifiedModelUpdateSignatures = notified.sorted().joined(separator: "\n")
        }
    }

    public func fetchOnlineModels() async {
        self.isLoadingOnlineModels = true
        var allItems: [String: HuggingFaceModelItem] = [:]
        
        // 1. Fetch official MLX community models (Splash 1.3.1+)
        if let mlxUrl = URL(string: "https://huggingface.co/api/models?author=mlx-community&search=Qwen3") {
            if let (data, _) = try? await URLSession.shared.data(from: mlxUrl),
               let items = try? JSONDecoder().decode([HuggingFaceModelItem].self, from: data) {
                for item in items {
                    let lower = item.id.lowercased()
                    if (lower.contains("27b") || lower.contains("35b")) && (lower.contains("4bit") || lower.contains("8bit") || lower.contains("optiq") || lower.contains("nvfp4") || lower.contains("fp8")) {
                        allItems[item.id] = item
                    }
                }
            }
        }
        
        // 2. Fetch NVIDIA official NVFP4/FP8 models (Splash 1.3.2+)
        if let nvidiaUrl = URL(string: "https://huggingface.co/api/models?author=nvidia&search=Qwen") {
            if let (data, _) = try? await URLSession.shared.data(from: nvidiaUrl),
               let items = try? JSONDecoder().decode([HuggingFaceModelItem].self, from: data) {
                for item in items {
                    let lower = item.id.lowercased()
                    if (lower.contains("27b") || lower.contains("35b")) && (lower.contains("nvfp4") || lower.contains("fp8") || lower.contains("4bit")) {
                        allItems[item.id] = item
                    }
                }
            }
        }
        
        // 3. Fetch models with tag "splash" (excluyendo paquetes viejos y discontinuados -Splash)
        if let splashTagUrl = URL(string: "https://huggingface.co/api/models?filter=splash") {
            if let (data, _) = try? await URLSession.shared.data(from: splashTagUrl),
               let items = try? JSONDecoder().decode([HuggingFaceModelItem].self, from: data) {
                for item in items {
                    if !item.id.hasSuffix("-Splash") {
                        allItems[item.id] = item
                    }
                }
            }
        }
        
        // 4. Fetch Flash-Next models (Splash 1.4.0+)
        // En Splash 1.4.0, Flash-Next solo puede cargarse desde GGUF (con tag de cuantización :VARIANT).
        let officialFlashNextQ2 = HuggingFaceModelItem(
            id: "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:Q2_0",
            likes: 999,
            downloads: 50000,
            tags: ["splash", "flash-next", "gguf", "q2_0"],
            pipelineTag: "text-generation",
            createdAt: "2026-10-18T00:00:00.000Z"
        )
        allItems[officialFlashNextQ2.id] = officialFlashNextQ2

        let officialFlashNextIQ3 = HuggingFaceModelItem(
            id: "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:IQ3_S",
            likes: 850,
            downloads: 32000,
            tags: ["splash", "flash-next", "gguf", "iq3_s"],
            pipelineTag: "text-generation",
            createdAt: "2026-10-18T00:00:00.000Z"
        )
        allItems[officialFlashNextIQ3.id] = officialFlashNextIQ3

        if let flashNextUrl = URL(string: "https://huggingface.co/api/models?search=Flash-Next&sort=downloads") {
            if let (data, _) = try? await URLSession.shared.data(from: flashNextUrl),
               let items = try? JSONDecoder().decode([HuggingFaceModelItem].self, from: data) {
                for item in items {
                    let lower = item.id.lowercased()
                    // Descartar repositorio base de pesos crudos que Splash rechaza explícitamente ("loads from a GGUF only")
                    if lower == "qwen/qwen3.8-flash-next" {
                        continue
                    }
                    if lower.contains("flash-next") && (lower.contains("gguf") || lower.contains("gsq")) {
                        allItems[item.id] = item
                    }
                }
            }
        }

        // 5. Modelos Splash 1.4.1: Ornith-1.5-122B y Flint
        let ornithGGUF = HuggingFaceModelItem(
            id: "unsloth/Ornith-1.5-122B-GGUF:UD-Q4_K_XL",
            likes: 1200,
            downloads: 60000,
            tags: ["splash", "ornith", "gguf", "vision", "q4_k_xl"],
            pipelineTag: "text-generation",
            createdAt: "2026-10-26T00:00:00.000Z"
        )
        allItems[ornithGGUF.id] = ornithGGUF

        let ornithMLX = HuggingFaceModelItem(
            id: "ornith-ai/Ornith-1.5-122B-MLX-4bit",
            likes: 900,
            downloads: 40000,
            tags: ["splash", "ornith", "mlx", "vision", "4bit"],
            pipelineTag: "text-generation",
            createdAt: "2026-10-26T00:00:00.000Z"
        )
        allItems[ornithMLX.id] = ornithMLX

        let flintGGUF = HuggingFaceModelItem(
            id: "unsloth/flint-GGUF:UD-Q4_K_XL",
            likes: 800,
            downloads: 35000,
            tags: ["splash", "flint", "gguf", "moe", "q4_k_xl"],
            pipelineTag: "text-generation",
            createdAt: "2026-10-26T00:00:00.000Z"
        )
        allItems[flintGGUF.id] = flintGGUF

        // 6. Modelos Splash 1.9.x: Muse Glimmer 1.5 y Mistral 5 Nano
        let museGlimmer = HuggingFaceModelItem(
            id: "meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K",
            likes: 1500,
            downloads: 80000,
            tags: ["splash", "muse-glimmer", "gguf", "vision", "video", "1m"],
            pipelineTag: "text-generation",
            createdAt: "2026-12-20T00:00:00.000Z"
        )
        allItems[museGlimmer.id] = museGlimmer

        let mistral5NanoIQ2 = HuggingFaceModelItem(
            id: "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS",
            likes: 1300,
            downloads: 50000,
            tags: ["splash", "mistral-5-nano", "gguf", "moe", "1m"],
            pipelineTag: "text-generation",
            createdAt: "2026-12-28T00:00:00.000Z"
        )
        allItems[mistral5NanoIQ2.id] = mistral5NanoIQ2

        let mistral5NanoIQ3 = HuggingFaceModelItem(
            id: "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ3_XXS",
            likes: 1100,
            downloads: 40000,
            tags: ["splash", "mistral-5-nano", "gguf", "moe", "1m"],
            pipelineTag: "text-generation",
            createdAt: "2026-12-28T00:00:00.000Z"
        )
        allItems[mistral5NanoIQ3.id] = mistral5NanoIQ3

        // Fetch dinámico de Ornith y Flint desde HuggingFace
        for searchTerm in ["Ornith-1.5-122B", "flint-GGUF"] {
            let encoded = searchTerm.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? searchTerm
            if let url = URL(string: "https://huggingface.co/api/models?search=\(encoded)&sort=downloads") {
                if let (data, _) = try? await URLSession.shared.data(from: url),
                   let items = try? JSONDecoder().decode([HuggingFaceModelItem].self, from: data) {
                    for item in items {
                        let lower = item.id.lowercased()
                        if lower.contains("ornith") || lower.contains("flint") {
                            allItems[item.id] = item
                        }
                    }
                }
            }
        }
        
        // Sort: Official first, then likes/name
        let sorted = allItems.values.sorted { m1, m2 in
            if m1.isOfficial != m2.isOfficial {
                return m1.isOfficial && !m2.isOfficial
            }
            return (m1.likes ?? 0) > (m2.likes ?? 0)
        }
        
        self.availableOnlineModels = Array(sorted)
        self.isLoadingOnlineModels = false
    }
    
    public func installModel(repoId: String, languageOnly: Bool? = nil) {
        guard !isInstalling else { return }
        guard ModelIDValidator.isValid(repoId) else {
            self.lastError = ModelIDValidator.rejectionReason(repoId) ?? "Identificador de modelo no válido."
            return
        }
        
        // Soporte y mapeo de Flash-Next: Splash 1.4.0 solo permite cargar Flash-Next desde GGUF con variante (e.g. :Q2_0).
        // Si el usuario solicita el repositorio base de pesos crudos 'Qwen/Qwen3.8-Flash-Next', mapear a la cuantización GGUF oficial.
        let effectiveRepoId = ModelIDValidator.launchModelId(repoId)
        
        isInstalling = true
        isInstallCancelled = false
        installingModelId = effectiveRepoId
        downloadSpeedMBs = 0.0
        downloadedBytes = 0
        totalExpectedBytes = 0
        downloadProgressFraction = nil
        downloadPhase = "Iniciando descarga y preparación..."
        
        let textOnlyKeywords = ["coder", "magicoder", "starcoder", "codellama"]
        let autoLangOnly = textOnlyKeywords.contains { effectiveRepoId.lowercased().contains($0) }
        let initialLangOnly = languageOnly ?? (autoLangOnly ? true : false)
        
        if effectiveRepoId != repoId {
            installLogs = [
                "Iniciando descarga y preparación para \(effectiveRepoId)...",
                "ℹ️ Qwen3.8-Flash-Next requiere formato GGUF en Splash 1.4.0.",
                "🔄 Mapeando automáticamente a la versión oficial cuantizada: \(effectiveRepoId)"
            ]
        } else {
            installLogs = ["Iniciando descarga y preparación para \(repoId)..."]
        }
        if initialLangOnly {
            installLogs.append("ℹ️ Modo solo lenguaje (--language-only) activado.")
        }
        installSuccess = nil
        lastInstallErrorWasRateLimit = false
        
        let modelsPath = modelsDirectory.path
        let scriptPath = splashModelsScriptPath
        let pythonPath = splashPythonPath
        let activeProxy = HFDownloadHelper.sanitizedProxyURL(self.hfDownloadProxy)
        
        Task.detached(priority: .userInitiated) {
            guard !scriptPath.isEmpty, FileManager.default.fileExists(atPath: scriptPath) else {
                await MainActor.run {
                    self.installLogs.append("Error: No se encontró script de instalación en \(scriptPath).")
                    self.installLogs.append("Asegúrate de que Splash esté instalado vía: brew install incoai/tap/splash")
                    self.isInstalling = false
                    self.installSuccess = false
                    self.downloadSpeedMBs = 0.0
                    self.downloadPhase = "Fallo en la instalación"
                }
                return
            }
            
            func runPrepareProcess(withLanguageOnly: Bool) -> (success: Bool, logs: [String]) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: pythonPath)
                var args = ["-u", scriptPath, "--models", modelsPath, "--model", effectiveRepoId]
                if withLanguageOnly {
                    args.append("--language-only")
                }
                args.append("prepare")
                process.arguments = args
                
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                if let resolvedToken = HFDownloadHelper.resolveToken(environment: env) {
                    env["HF_TOKEN"] = resolvedToken
                }
                if let proxy = activeProxy {
                    env["HTTPS_PROXY"] = proxy
                    env["ALL_PROXY"] = proxy
                }
                process.environment = env
                
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                
                final class LogCollector: @unchecked Sendable {
                    private let lock = NSLock()
                    private var logs: [String] = []
                    func append(_ lines: [String]) {
                        lock.lock()
                        logs.append(contentsOf: lines)
                        lock.unlock()
                    }
                    func getLogs() -> [String] {
                        lock.lock()
                        defer { lock.unlock() }
                        return logs
                    }
                }
                
                let collector = LogCollector()
                
                let outHandle = pipe.fileHandleForReading
                outHandle.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else { return }
                    let rawText = String(decoding: data, as: UTF8.self)
                    let rawLines = rawText.components(separatedBy: CharacterSet.newlines)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    
                    guard !rawLines.isEmpty else { return }
                    collector.append(rawLines)
                    
                    Task { @MainActor in
                        for line in rawLines {
                            let clean = line.replacingOccurrences(of: "\\x1b\\[[0-9;]*[a-zA-Z]", with: "", options: .regularExpression)
                            if clean.isEmpty { continue }
                            
                            if clean.contains("Fetching ") && clean.contains("GB") {
                                self.installLogs.append("ℹ️ \(clean)")
                                self.installLogs.append("⏳ Conectando y transfiriendo archivos grandes en paralelo...")
                                
                                if let match = clean.range(of: "[0-9.]+\\s*GB", options: .regularExpression) {
                                    let gbSubstring = clean[match].replacingOccurrences(of: "GB", with: "").trimmingCharacters(in: .whitespaces)
                                    if let gbVal = Double(gbSubstring) {
                                        self.totalExpectedBytes += Int64(gbVal * 1_073_741_824.0)
                                    }
                                }
                                
                                if clean.contains("DFlash2") {
                                    self.downloadPhase = "Descargando acelerador DFlash2..."
                                } else {
                                    self.downloadPhase = "Descargando pesos del modelo..."
                                }
                                continue
                            }
                            
                            if clean.contains("Installing ") && clean.contains("as ") {
                                self.downloadPhase = "Ensamblando y verificando en Splash..."
                                self.downloadProgressFraction = 0.99
                            }
                            
                            let isFileCounter = clean.contains("Fetching ") && clean.contains("%|")
                            let isByteCounter = clean.contains("Downloading bytes") || clean.contains("it/s")
                            
                            if isFileCounter {
                                if let last = self.installLogs.last, last.contains("Fetching ") && last.contains("%|") {
                                    self.installLogs[self.installLogs.count - 1] = clean
                                } else {
                                    self.installLogs.append(clean)
                                }
                            } else if isByteCounter {
                                if let last = self.installLogs.last, (last.contains("Downloading bytes") || last.contains("it/s")) {
                                    self.installLogs[self.installLogs.count - 1] = clean
                                } else {
                                    self.installLogs.append(clean)
                                }
                            } else {
                                self.installLogs.append(clean)
                            }
                        }
                    }
                }
                
                Task { @MainActor in
                    self.installProcess = process
                }
                
                let hubDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub")
                
                func currentHubSize() -> Int64 {
                    guard let enumerator = FileManager.default.enumerator(at: hubDir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
                    var total: Int64 = 0
                    while let fileURL = enumerator.nextObject() as? URL {
                        if let res = try? fileURL.resourceValues(forKeys: [.fileSizeKey]) {
                            total += Int64(res.fileSize ?? 0)
                        }
                    }
                    return total
                }
                
                let initialHubSize = currentHubSize()
                
                final class SpeedTracker: @unchecked Sendable {
                    private let lock = NSLock()
                    private var lastBytes: Int64 = 0
                    private var lastTime = Date()
                    private var smoothedSpeed: Double = 0.0
                    
                    func update(current: Int64) -> Double {
                        lock.lock()
                        defer { lock.unlock() }
                        let now = Date()
                        let dt = now.timeIntervalSince(lastTime)
                        guard dt >= 0.5 else { return smoothedSpeed }
                        let delta = max(0, current - lastBytes)
                        let instantSpeed = Double(delta) / (dt * 1_048_576.0)
                        smoothedSpeed = smoothedSpeed == 0.0 ? instantSpeed : (smoothedSpeed * 0.4 + instantSpeed * 0.6)
                        lastBytes = current
                        lastTime = now
                        return smoothedSpeed
                    }
                }
                
                let speedTracker = SpeedTracker()
                
                let monitorTask = Task.detached(priority: .utility) {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 800_000_000)
                        if Task.isCancelled { break }
                        let currentSize = currentHubSize()
                        let downloaded = max(0, currentSize - initialHubSize)
                        let speed = speedTracker.update(current: downloaded)
                        
                        await MainActor.run {
                            self.downloadedBytes = downloaded
                            self.downloadSpeedMBs = speed
                            if self.totalExpectedBytes > 0 {
                                self.downloadProgressFraction = min(0.99, max(0.01, Double(downloaded) / Double(self.totalExpectedBytes)))
                            }
                        }
                    }
                }
                
                do {
                    try process.run()
                    process.waitUntilExit()
                    monitorTask.cancel()
                    outHandle.readabilityHandler = nil
                    return (process.terminationStatus == 0, collector.getLogs())
                } catch {
                    monitorTask.cancel()
                    outHandle.readabilityHandler = nil
                    return (false, collector.getLogs())
                }
            }
            
            if let proxy = activeProxy {
                let resolvedToken = HFDownloadHelper.resolveToken()
                do {
                    try HFDownloadHelper.downloadLFSBlobsWithSplitProxy(
                        repoId: effectiveRepoId,
                        proxyURL: proxy,
                        token: resolvedToken
                    ) { msg in
                        Task { @MainActor in
                            self.installLogs.append(msg)
                        }
                    }
                } catch {
                    await MainActor.run {
                        self.installLogs.append("⚠️ Aviso en descarga dividida CDN: \(error.localizedDescription). Continuando con Splash prepare...")
                    }
                }
            }

            var (success, logs) = runPrepareProcess(withLanguageOnly: initialLangOnly)
            
            // Auto-fallback: Si falló porque no tiene proyector mmproj y no se había usado languageOnly, reintentar con --language-only
            if !success && !initialLangOnly {
                let joinedLogs = logs.joined(separator: " ").lowercased()
                if joinedLogs.contains("vision projector") || joinedLogs.contains("mmproj") || joinedLogs.contains("--language-only") {
                    await MainActor.run {
                        self.installLogs.append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
                        self.installLogs.append("ℹ️ Detectado modelo sin componentes de visión (mmproj).")
                        self.installLogs.append("🔄 Reintentando preparación automáticamente con --language-only...")
                        self.installLogs.append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
                    }
                    let secondPass = runPrepareProcess(withLanguageOnly: true)
                    success = secondPass.success
                }
            }
            
            let finalSuccess = success
            let finalLogs = logs
            await MainActor.run {
                if self.isInstallCancelled {
                    return
                }
                self.installProcess = nil
                self.isInstalling = false
                self.installSuccess = finalSuccess
                self.downloadSpeedMBs = 0.0
                if !finalSuccess {
                    self.lastInstallErrorWasRateLimit = HFDownloadHelper.isRateLimitError(in: finalLogs)
                    self.lastFailedInstallRepoId = repoId
                    self.lastFailedInstallLanguageOnly = initialLangOnly
                } else {
                    self.lastInstallErrorWasRateLimit = false
                    self.lastFailedInstallRepoId = nil
                }
                if finalSuccess {
                    self.downloadProgressFraction = 1.0
                    self.downloadPhase = "Instalación completada con éxito"
                    self.installLogs.append("✅ Instalación y verificación de \(effectiveRepoId) completada con éxito.")
                    self.refreshInstalledModels()
                } else {
                    self.downloadPhase = "Fallo en la instalación"
                    self.installLogs.append("❌ Error al instalar \(effectiveRepoId).")
                    if self.installLogs.contains(where: { $0.contains("loads from a GGUF only") }) {
                        self.installLogs.append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
                        self.installLogs.append("💡 La arquitectura Qwen3.8-Flash-Next en Splash requiere formato GGUF.")
                        self.installLogs.append("👉 El repositorio base 'Qwen/Qwen3.8-Flash-Next' contiene pesos safetensors incompatibles con Splash.")
                        self.installLogs.append("👉 Instala la cuantización oficial compatible con Splash:")
                        self.installLogs.append("   ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:Q2_0")
                        self.installLogs.append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
                    } else if self.installLogs.contains(where: { $0.contains("gated repo") || $0.contains("Access to model") || $0.contains("403") }) {
                        self.installLogs.append("🔒 Este modelo tiene acceso restringido ('Gated') en Hugging Face.")
                        self.installLogs.append("💡 Muchos modelos protegidos tienen aprobación instantánea ('auto').")
                        self.installLogs.append("👉 Pasos para habilitar la descarga:")
                        self.installLogs.append("   1. Inicia sesión en Hugging Face con tu cuenta.")
                        self.installLogs.append("   2. Visita: https://huggingface.co/\(effectiveRepoId)")
                        self.installLogs.append("   3. Pulsa 'Agree and access repository' (o Aceptar términos).")
                        self.installLogs.append("   4. Regresa a Splash Monitor y haz clic nuevamente en Descargar.")
                    } else if self.installLogs.contains(where: { $0.contains("HTTP Error 500") || $0.contains("Error 502") || $0.contains("Error 503") || $0.contains("Error 504") || $0.contains("check your connection") }) {
                        self.installLogs.append("⚠️ Interrupción temporal en los servidores de Hugging Face o en la red (Error 500 / Timeout).")
                        self.installLogs.append("💾 ¡Los archivos ya transferidos están a salvo en la caché local (~17 GB guardados)!")
                        self.installLogs.append("👉 Solo pulsa 'Descargar' de nuevo; el proceso reanudará al instante solo lo que falta.")
                    }
                }
            }
        }
    }
    
    public func cancelModelInstall() {
        isInstallCancelled = true
        installProcess?.terminate()
        installProcess = nil
        isInstalling = false
        installSuccess = false
        downloadSpeedMBs = 0.0
        downloadProgressFraction = nil
        downloadPhase = "Descarga cancelada por el usuario"
        installLogs.append("⚠️ Descarga cancelada por el usuario.")
    }
    
    // MARK: - Server Control
    
    public func stopServerAsync() async {
        previousRunningState = false
        await terminator.stopEngine(port: activePort, candidatePids: candidateStopPIDs())
        self.isRunning = false
        self.status = nil
        self.updateDockIconBadge(from: nil)
        self.activePid = nil
        self.speedHistory.removeAll()
        timer?.invalidate()
        // P-02: el sondeo no puede quedar muerto. Se deja un vigía lento que detecta
        // cualquier motor que arranque después (desde la app, la terminal o un agente).
        ensureWatchdog()
        cleanStaleLocks()
        try? FileManager.default.removeItem(at: runtimeDirectory.appendingPathComponent("serve-\(activePort).json"))
    }
    
    public func stopServer() {
        Task {
            await stopServerAsync()
        }
    }
    
    /// Detención síncrona para `applicationWillTerminate` (sin async, sin Task).
    /// Solo señaliza procesos verificados como motor (P-01): antes ejecutaba
    /// `pkill -INT -f "splash serve"`, que alcanza cualquier proceso cuya línea de
    /// comandos contenga esa cadena, y después aplicaba `SIGKILL` a todo lo que
    /// `lsof -ti :<puerto>` devolviese, incluidos los clientes conectados.
    /// Lock del motor del puerto activo (no el `serve.lock` compartido por todos los motores).
    private var activePortLockURL: URL {
        runtimeDirectory.appendingPathComponent("serve-\(activePort).lock")
    }
    
    /// PID del motor activo leído del lock en este momento; `activePid` solo se refresca al
    /// sondear y sigue vacío durante el primer segundo tras arrancar.
    private var currentEnginePid: Int? {
        if let lock = ServeLockStore.decode(try? Data(contentsOf: activePortLockURL)), lock.pid > 0 {
            return lock.pid
        }
        return activePid
    }
    
    /// Al salir solo se detiene el motor que arrancó esta app (ver `ServerOwnership`).
    public var shouldStopServerOnQuit: Bool {
        guard let pid = currentEnginePid else { return false }
        let script = dataDirectory.appendingPathComponent("start_splash.command").path
        return ServerOwnership.isLaunchedByApp(pid: pid, scriptPath: script, process: ServerOwnership.psInfo)
    }
    
    /// Detiene solo el motor activo: los motores de otros puertos y sus locks no se tocan.
    public func stopActiveServerSync() {
        guard let pid = currentEnginePid else { return }
        terminator.stopEngineSynchronously(port: activePort, candidatePids: [Int32(pid)])
        try? FileManager.default.removeItem(at: activePortLockURL)
    }
    
    public func stopServerSync() {
        terminator.stopEngineSynchronously(port: activePort, candidatePids: candidateStopPIDs())
        for url in lockFileURLs(port: activePort) where FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }
    
    /// Reset all published state — releases memory
    public func resetState() {
        speedHistory.removeAll()
        status = nil
        isRunning = false
        activePid = nil
        installedModels.removeAll()
        availableOnlineModels.removeAll()
        installedAgents.removeAll()
        connectedApps.removeAll()
        knownClientsSession.removeAll()
        lastError = nil
        isStartingServer = false
        startingModelId = nil
        isInstalling = false
        installingModelId = nil
        installLogs.removeAll()
        installSuccess = nil
        isInstallingDependency = false
        dependencyInstallLogs.removeAll()
        dependencyInstallSuccess = nil
        portConflict = nil
        timer?.invalidate()
        watchdog?.invalidate()
        watchdog = nil
        sizeCache.invalidateAll()
        ticksSinceModelRefresh = 0
    }
    
    /// Detiene el motor del puerto indicado. Delega en el terminador endurecido:
    /// solo escuchas verificadas del motor y escalada INT → TERM → KILL.
    public func killSplashProcesses(port: Int) async {
        await terminator.stopEngine(port: port, candidatePids: candidateStopPIDs())
    }
    
    /// PIDs candidatos a detener: el proceso activo y los declarados por bloqueos vivos.
    /// Nunca se amplía con «todo lo que escuche en el puerto».
    public func candidateStopPIDs() -> [Int32] {
        var pids: [Int32] = []
        if let pid = activePid, pid > 0 { pids.append(Int32(pid)) }
        for url in lockCandidateURLs() {
            guard let lock = ServeLockStore.decode(try? Data(contentsOf: url)), lock.pid > 0 else { continue }
            pids.append(Int32(lock.pid))
        }
        return pids
    }
    
    /// PID declarado por el bloqueo vivo del motor, si existe (P-08).
    public func readLockPid() -> Int? {
        for url in lockCandidateURLs() {
            guard let lock = ServeLockStore.decode(try? Data(contentsOf: url)), lock.pid > 0 else { continue }
            if kill(Int32(lock.pid), 0) == 0 { return lock.pid }
        }
        return nil
    }
    
    public func isPortListening(port: Int) -> Bool {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.stride)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }
        
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.stride))
            }
        }
        return result != 0
    }
    
    public func findSuggestedFreePort(preferred: Int? = nil) -> Int {
        var candidates: [Int] = []
        if let pref = preferred, pref > 1024, pref <= 65535 {
            candidates.append(pref)
        }
        for p in [8000, 8001, 8005, 8008, 8080, 8088, 8888, 9000, 9005] {
            if !candidates.contains(p) {
                candidates.append(p)
            }
        }
        for port in candidates {
            if !isPortListening(port: port) {
                return port
            }
        }
        for p in 8001...8100 {
            if !isPortListening(port: p) {
                return p
            }
        }
        return 8000
    }
    
    public func detectPortConflict(port: Int) -> PortConflictInfo? {
        guard isPortListening(port: port) else { return nil }
        
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        proc.arguments = ["-iTCP:\(port)", "-sTCP:LISTEN", "-t"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try? proc.run()
        proc.waitUntilExit()
        
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let firstLine = output.components(separatedBy: .newlines).first,
              let pid = Int32(firstLine), pid > 0 else {
            return nil
        }
        
        if let currentSplashPid = activePid, Int32(currentSplashPid) == pid {
            return nil
        }
        if let lockPid = readLockPid(), Int32(lockPid) == pid {
            return nil
        }
        
        let psProc = Process()
        psProc.executableURL = URL(fileURLWithPath: "/bin/ps")
        psProc.arguments = ["-p", "\(pid)", "-o", "comm="]
        let psPipe = Pipe()
        psProc.standardOutput = psPipe
        try? psProc.run()
        psProc.waitUntilExit()
        
        let psData = psPipe.fileHandleForReading.readDataToEndOfFile()
        let rawComm = (String(data: psData, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if rawComm.localizedCaseInsensitiveContains("splash") {
            return nil
        }
        
        var friendlyName = (rawComm as NSString).lastPathComponent
        if friendlyName.isEmpty { friendlyName = "Proceso desconocido" }
        
        let suggested = findSuggestedFreePort(preferred: port == 8000 ? 8001 : port + 1)
        return PortConflictInfo(port: port, processName: friendlyName, pid: pid, suggestedPort: suggested)
    }
    
    public func resolvePortConflict(killProcess: Bool) {
        guard let conflict = portConflict else { return }
        let targetPort = conflict.port
        self.portConflict = nil
        if killProcess {
            // Reverificación de identidad antes de señalizar: entre la detección y la
            // confirmación del usuario el PID puede haberse reciclado por otro proceso
            // (incluido el propio motor). `SIGTERM` primero; `SIGKILL` solo si persiste.
            let comm = CommandRunner.run("/bin/ps", ["-p", "\(conflict.pid)", "-o", "comm="])
                .output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !SplashEngineIdentity.isEngineCommand(comm) {
                kill(conflict.pid, SIGTERM)
                usleep(250_000)
                if kill(conflict.pid, 0) == 0 {
                    kill(conflict.pid, SIGKILL)
                }
            }
            startServer(model: selectedModelForLaunch, port: targetPort)
        } else {
            self.isStartingServer = false
            self.startingModelId = nil
        }
    }
    
    public func useSuggestedPort(_ newPort: Int) {
        self.portConflict = nil
        self.activePort = newPort
        startServer(model: selectedModelForLaunch, port: newPort)
    }
    
    /// Flags CLI adicionales guardados para `model`.
    public func modelServerFlags(for model: String) -> String {
        PerModelServerFlags.flags(for: model, in: perModelServerFlags)
    }

    /// Guarda los flags CLI de `model`; una cadena vacía borra la entrada.
    public func setModelServerFlags(_ flags: String, for model: String) {
        perModelServerFlags = PerModelServerFlags.setting(flags, for: model, in: perModelServerFlags)
    }

    public func startServer(model: String, port: Int = 8000) {
        guard !isStartingServer else { return }
        guard isSplashInstalled else {
            installSplashDependency()
            return
        }
        
        // P-03: el identificador de modelo se interpola dentro de un script de shell.
        // Sin validación, un valor con comillas cerraba el entrecomillado y ejecutaba
        // comandos arbitrarios (verificado en la auditoría con un fichero testigo).
        guard let validatedModel = ModelIDValidator.normalized(model) else {
            self.lastError = ModelIDValidator.rejectionReason(model) ?? "Identificador de modelo no válido."
            self.isStartingServer = false
            self.startingModelId = nil
            return
        }
        guard (1...65535).contains(port) else {
            self.lastError = "Puerto fuera de rango: \(port)"
            self.isStartingServer = false
            self.startingModelId = nil
            return
        }
        
        self.activePort = port
        self.lastUsedPort = port
        self.selectedModelForLaunch = model
        
        // 1. Pre-flight check for port conflict with third-party software
        if !skipPortConflictCheck, let conflict = detectPortConflict(port: port) {
            self.portConflict = conflict
            self.isStartingServer = false
            self.startingModelId = nil
            return
        }
        
        self.isStartingServer = true
        self.startingModelId = validatedModel
        self.timer?.invalidate()
        self.previousRunningState = false
        self.isRunning = false
        self.status = nil
        self.activePid = nil
        
        Task {
            // Limpieza de bloqueos muertos antes de arrancar (P-08).
            self.cleanStaleLocks()
            
            // Ensure any existing splash process on this port is cleared
            await killSplashProcesses(port: port)
            self.cleanStaleLocks()
            try? FileManager.default.removeItem(at: self.runtimeDirectory.appendingPathComponent("serve-\(port).json"))
            
            let splashPath = self.splashExecutablePath
            
            // Aliases de modelos Anthropic, OpenAI y de la familia Splash/IncoAI
            let baseModelAliases = [
                // Familia Oficial Splash 1.3.1 / 1.3.2 (NVFP4, FP8, MLX Community y modelos base)
                "nvidia/Qwen3.8-27B-NVFP4",
                "mlx-community/Qwen3.6-35B-A3B-nvfp4",
                "mlx-community/Qwen3.8-27B-nvfp4",
                "Qwen3.8-27B-NVFP4",
                "Qwen3.6-35B-A3B-nvfp4",
                "mlx-community/Qwen3.8-27B-4bit",
                "mlx-community/Qwen3.6-35B-A3B-4bit",
                "mlx-community/Qwen3.8-27B-8bit",
                "Qwen3.8-27B-4bit",
                "Qwen3.6-35B-A3B-4bit",
                // Familia Splash 1.4.0 (Qwen3.8-Flash-Next)
                "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:Q2_0",
                "ISTA-DASLab/Qwen3.8-Flash-Next",
                "Qwen3.8-Flash-Next",
                "Qwen3.8-Flash-Next-GGUF",
                // Familia Splash 1.4.1 — Ornith-1.5-122B (GGUF con visión + MLX)
                "unsloth/Ornith-1.5-122B-GGUF:UD-Q4_K_XL",
                "ornith-ai/Ornith-1.5-122B-MLX-4bit",
                "Ornith-1.5-122B",
                // Familia Splash 1.4.1 — Flint 40B-A2.5B MoE (GGUF, 262K tokens)
                "unsloth/flint-GGUF:UD-Q4_K_XL",
                "incoai/Flint-DFlash2",
                "RecursiveSI/Flint",
                "Flint",
                // Familia IncoAI / Splash (resuelve clientes configurados con modelos nativos de Splash heredados)
                "incoai/Qwen3.6-35B-A3B-Splash",
                "incoai/Qwen3.8-27B-Splash",
                "incoai/Qwen3.5-35B-A3B-Splash",
                "incoai/Qwen2.5-Coder-32B-Instruct",
                "Qwen3.6-35B-A3B-Splash",
                "Qwen3.8-27B-Splash",
                // Familia OpenAI & ChatGPT (Desktop Codex / OWL, Chatbox, Cursor)
                "gpt-6.2-sol",
                "gpt-6.2-astra",
                "gpt-6.2-terra",
                "gpt-6.2-luna",
                "gpt-6.1-sol",
                "gpt-6.1-astra",
                "gpt-6.1-terra",
                "gpt-6.1-luna",
                "gpt-6-sol",
                "gpt-6-astra",
                "gpt-6-terra",
                "gpt-6-luna",
                "gpt-5.6-sol",
                "gpt-5.6-terra",
                "gpt-5.6-luna",
                "gpt-5.5",
                "gpt-5.4",
                "gpt-5.4-mini",
                "gpt-5.3-codex",
                "gpt-5.2",
                "gpt-5.2-codex",
                "gpt-5.1-codex",
                "gpt-5",
                "gpt-5-codex",
                "gpt-5-mini",
                "gpt-daybreak-blue-latest",
                "gpt-daybreak-red-latest",
                "codex-auto-review",
                "codex-mini-latest",
                "gpt-4o",
                "gpt-4o-mini",
                "gpt-4",
                "gpt-4-turbo",
                "gpt-3.5-turbo",
                "o1",
                "o1-preview",
                "o1-mini",
                "o3",
                "o3-mini",
                "o4-mini",
                "codex",
                "chatgpt",
                "default",
                // Familia Sonnet (Pestaña Code / CCD y Cowork)
                "claude-sonnet-4-6",
                "claude-sonnet-5",
                "claude-sonnet-5-5",
                "claude-sonnet-4-5",
                "claude-3-7-sonnet-latest",
                "claude-3-7-sonnet-20250219",
                "claude-3-5-sonnet-latest",
                "claude-3-5-sonnet-20241022",
                "claude-3-5-sonnet-20240620",
                // Familia Haiku
                "claude-haiku-4-5",
                "claude-haiku-4-5-20251001",
                "claude-3-5-haiku-latest",
                "claude-3-5-haiku-20241022",
                "claude-3-haiku-20240307",
                // Familia Opus
                "claude-opus-4-7",
                "claude-opus-5",
                "claude-opus-5-5",
                "claude-3-opus-latest",
                "claude-3-opus-20240229",
                // Familia Fable
                "claude-fable-5",
                "claude-fable-5-1"
            ]
            
            var allAliases = Set(baseModelAliases)
            
            // Agregar TODOS los modelos instalados localmente para que cualquier cliente pueda solicitar cualquiera de ellos sin 404
            for installed in self.installedModels {
                allAliases.insert(installed.repoId)
            }
            
            let codexConfigURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/config.toml")
            if let configData = try? String(contentsOf: codexConfigURL, encoding: .utf8) {
                for line in configData.components(separatedBy: .newlines) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("model") && trimmed.contains("=") && !trimmed.hasPrefix("model_") {
                        let parts = trimmed.split(separator: "=", maxSplits: 1).map { String($0) }
                        if parts.count == 2 {
                            let val = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                            if !val.isEmpty {
                                allAliases.insert(val)
                            }
                        }
                    }
                }
            }
            
            let aliasFlags = allAliases
                .filter { alias in
                    guard alias != validatedModel, !alias.isEmpty else { return false }
                    // Splash CLI requiere: "model alias must be a non-empty name without whitespace or URL delimiters"
                    // Descartar si contiene espacios en blanco
                    if alias.rangeOfCharacter(from: .whitespacesAndNewlines) != nil { return false }
                    // Descartar si es una ruta absoluta a un archivo de disco (/Users/...) o extensión de archivo (.gguf)
                    if alias.hasPrefix("/") || alias.hasPrefix("~") || alias.hasSuffix(".gguf") || alias.hasSuffix(".bin") {
                        return false
                    }
                    // Descartar delimitadores de URL prohibidos por Splash CLI: '?', '#', '@', '\\'
                    let prohibitedDelimiters = CharacterSet(charactersIn: "?#@\\")
                    if alias.rangeOfCharacter(from: prohibitedDelimiters) != nil { return false }
                    // Si contiene '/', debe ser un identificador estándar de repo HuggingFace (exactamente un '/')
                    if alias.contains("/") {
                        let segments = alias.split(separator: "/")
                        if segments.count != 2 || segments[0].isEmpty || segments[1].isEmpty {
                            return false
                        }
                    }
                    return true
                }
                .sorted()
                .map { "--served-model-name \"\($0)\"" }
                .joined(separator: " ")
            
            // Opciones de red, allowed-hosts y contexto (--host, --allowed-host y --max-context)
            let hostFlag = self.listenOnAllInterfaces ? "--host \"0.0.0.0\"" : "--host \"127.0.0.1\""
            
            var allowedHostFlags = ""
            var parsedAllowedHosts: [String] = []
            if self.listenOnAllInterfaces {
                let userHosts = self.allowedHosts
                    .components(separatedBy: CharacterSet(charactersIn: ",; \n\t"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
                
                let hostAllowedChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-_")
                for host in userHosts where host.unicodeScalars.allSatisfy({ hostAllowedChars.contains($0) }) {
                    if !parsedAllowedHosts.contains(host) {
                        parsedAllowedHosts.append(host)
                    }
                }
                
                if !parsedAllowedHosts.isEmpty {
                    allowedHostFlags = parsedAllowedHosts.map { "--allowed-host \"\($0)\"" }.joined(separator: " ")
                }
            }
            
            // Orígenes permitidos (CORS para extensiones de Chrome, web local y webviews: --allowed-origin "*")
            var allowedOriginFlags = ""
            let trimmedOrigin = self.allowedOrigins.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedOrigin.isEmpty {
                if trimmedOrigin == "*" {
                    allowedOriginFlags = "--allowed-origin \"*\""
                } else {
                    let originTokens = trimmedOrigin
                        .components(separatedBy: CharacterSet(charactersIn: ",; \n\t"))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let originAllowedChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.:/-_*")
                    var validOrigins: [String] = []
                    for origin in originTokens where origin.unicodeScalars.allSatisfy({ originAllowedChars.contains($0) }) {
                        if !validOrigins.contains(origin) {
                            validOrigins.append(origin)
                        }
                    }
                    if !validOrigins.isEmpty {
                        allowedOriginFlags = validOrigins.map { "--allowed-origin \"\($0)\"" }.joined(separator: " ")
                    }
                }
            } else {
                allowedOriginFlags = "--allowed-origin \"*\""
            }
            
            var contextFlag = ""
            let trimmedContext = self.maxContext.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedContext.isEmpty && trimmedContext.lowercased() != "auto" {
                let allowedChars = CharacterSet(charactersIn: "0123456789kmKM")
                if trimmedContext.unicodeScalars.allSatisfy({ allowedChars.contains($0) }) {
                    contextFlag = "--max-context \"\(trimmedContext.uppercased())\""
                }
            }
            
            var idleReleaseFlag = ""
            let trimmedIdle = self.idleRelease.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedIdle.isEmpty {
                if let validIdle = ServerCLIValidator.validateIdleRelease(trimmedIdle) {
                    idleReleaseFlag = "--idle-release \"\(validIdle)\""
                }
            }
            
            var maxMemoryFlag = ""
            let trimmedMaxMem = self.maxMemory.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedMaxMem.isEmpty && trimmedMaxMem.lowercased() != "auto" {
                if let validMem = ServerCLIValidator.validateMaxMemory(trimmedMaxMem) {
                    maxMemoryFlag = "--max-memory \"\(validMem)\""
                }
            }
            
            let languageFlag = self.languageOnly ? "--language-only" : ""
            
            var stateFormatFlag = ""
            let trimmedState = self.stateFormat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmedState == "bf16" {
                stateFormatFlag = "--state-format \"bf16\""
            }

            var kvFormatFlag = ""
            let trimmedKv = self.kvFormat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["nvfp4", "int8", "bf16", "q4_gs32_zpf16"].contains(trimmedKv) {
                kvFormatFlag = "--kv-format \"\(trimmedKv)\""
            }

            var reasoningEffortFlag = ""
            let trimmedEffort = self.defaultReasoningEffort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["none", "off", "low", "high", "xhigh"].contains(trimmedEffort) {
                reasoningEffortFlag = "--default-reasoning-effort \"\(trimmedEffort)\""
            }
            
            var thinkingBudgetFlag = ""
            let trimmedThinking = self.thinkingTokenBudget.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmedThinking == "off" || trimmedThinking == "-1" {
                thinkingBudgetFlag = "--thinking-token-budget \"-1\""
            } else if !trimmedThinking.isEmpty && trimmedThinking != "auto" {
                let clean = trimmedThinking.replacingOccurrences(of: "k", with: "000")
                if let num = Int(clean), num > 0 {
                    thinkingBudgetFlag = "--thinking-token-budget \"\(num)\""
                }
            }
            
            let persistentCacheFlag = self.persistentCache ? "--persistent-cache" : ""
            
            var verifyRowsFlag = ""
            let trimmedVerifyRows = self.verifyRows.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmedVerifyRows == "all" {
                verifyRowsFlag = "--verify-rows \"all\""
            }
            
            var expertMemoryFlag = ""
            let trimmedExpertMem = self.expertMemory.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmedExpertMem.isEmpty && trimmedExpertMem != "auto" {
                if trimmedExpertMem == "off" || ServerCLIValidator.validateMaxMemory(trimmedExpertMem.uppercased()) != nil {
                    expertMemoryFlag = "--expert-memory \"\(trimmedExpertMem)\""
                }
            }

            var activationsFlag = ""
            if self.activations.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "bf16" {
                activationsFlag = "--activations \"bf16\""
            }

            var expertFileCacheFlag = ""
            if self.expertFileCache.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "on" {
                expertFileCacheFlag = "--expert-file-cache \"on\""
            }
            
            // Flags CLI adicionales proporcionados por el usuario (ej. --no-webui --max-cache-disk 50GB)
            let (customTokens, customError) = ServerCLIValidator.validateAndTokenize(self.customServerFlags)
            if let err = customError {
                print("⚠️ [SplashService] Flags CLI adicionales ignorados por seguridad: \(err)")
            }
            // Flags del modelo lanzado: se suman a los globales solo para este modelo.
            let (modelTokens, modelError) = ServerCLIValidator.validateAndTokenize(modelServerFlags(for: validatedModel))
            if let err = modelError {
                print("⚠️ [SplashService] Flags CLI del modelo ignorados por seguridad: \(err)")
            }
            let customFlagsString = (customTokens + modelTokens).joined(separator: " ")
            let customFlagsEcho = customFlagsString.isEmpty ? "" : "\necho \"🛠️ Flags CLI:  \(customFlagsString)\""
            
            let trimmedApiKey = self.sanitizedApiKey
            self.activeServerApiKey = trimmedApiKey
            self.apiKeyLaunchWarning = nil
            self.syncApiKeyToClients(apiKey: trimmedApiKey, port: port)
            let apiKeyFlag = trimmedApiKey.isEmpty ? "" : "--api-key \"\(trimmedApiKey)\""
            let samplingFlag = self.currentSamplingValues?.cliString() ?? ""
            let extraOptions = [hostFlag, allowedHostFlags, allowedOriginFlags, apiKeyFlag, contextFlag, idleReleaseFlag, maxMemoryFlag, languageFlag, stateFormatFlag, kvFormatFlag, reasoningEffortFlag, thinkingBudgetFlag, persistentCacheFlag, verifyRowsFlag, expertMemoryFlag, activationsFlag, expertFileCacheFlag, samplingFlag, customFlagsString].filter { !$0.isEmpty }.joined(separator: " ")
            let effectiveLaunchModel = ModelIDValidator.launchModelId(validatedModel)
            let runCmd = "\"\(splashPath)\" serve --model \"\(effectiveLaunchModel)\" --port \"\(port)\" \(extraOptions) \(aliasFlags)"
            
            let hostLabel = self.listenOnAllInterfaces ? "0.0.0.0 (Toda la red local / LAN)" : "127.0.0.1 (Solo localhost)"
            let contextLabel = (trimmedContext.isEmpty || trimmedContext.lowercased() == "auto") ? "Automático (por memoria)" : trimmedContext.uppercased()
            let idleLabel = (trimmedIdle.isEmpty || trimmedIdle == "10m") ? "10m (Por defecto)" : (trimmedIdle.lowercased() == "off" ? "Desactivado (Siempre en RAM)" : trimmedIdle)
            let memoryLabel = (trimmedMaxMem.isEmpty || trimmedMaxMem.lowercased() == "auto") ? "Automático (sin límite)" : trimmedMaxMem.uppercased()
            let modalityLabel = self.languageOnly ? "Solo Texto / Código (--language-only)" : "Multimodal (Texto y Visión)"
            let allowedHostsEcho = parsedAllowedHosts.isEmpty ? "" : "\necho \"🛡️ Dominios: \(parsedAllowedHosts.joined(separator: ", "))\""
            let originEcho = !allowedOriginFlags.isEmpty ? "\necho \"🌍 Orígenes:  \(trimmedOrigin.isEmpty ? "*" : trimmedOrigin) (--allowed-origin)\"" : ""
            let stateEcho = (trimmedState == "bf16") ? "\necho \"⚡️ Estado GDN: BF16 (-50% RAM)\"" : ""
            let thinkingEcho = (trimmedThinking != "auto" && !trimmedThinking.isEmpty) ? "\necho \"💭 Thinking:  \(self.thinkingTokenBudget)\"" : ""
            let cacheEcho = self.persistentCache ? "\necho \"💾 Caché SSD:  Persistente activada\"" : ""
            let verifyEcho = (trimmedVerifyRows == "all") ? "\necho \"🎯 Verificación: Todas las filas (--verify-rows all)\"" : ""
            let expertMemEcho = (!expertMemoryFlag.isEmpty) ? "\necho \"🧠 Memoria Expertos MoE: \(trimmedExpertMem)\"" : ""
            
            let exitPrompt = self.runInBackground ? "" : "\n    echo \"Presiona Enter para cerrar esta ventana...\"\n    read -r"
            let cmd = """
            echo "🌊 ==============================================="
            echo "🚀 Iniciando Servidor Splash..."
            echo "📦 Modelo:   \(validatedModel)"
            echo "🔌 Puerto:   \(port)"
            echo "🌐 Red/Host: \(hostLabel)"\(allowedHostsEcho)\(originEcho)
            echo "🧠 Contexto: \(contextLabel)"
            echo "⏳ Inactividad: \(idleLabel)"
            echo "💾 Límite RAM: \(memoryLabel)"
            echo "👁️ Modalidad: \(modalityLabel)"\(stateEcho)\(thinkingEcho)\(cacheEcho)\(verifyEcho)\(expertMemEcho)\(customFlagsEcho)
            echo "⚡️ Motor:    \(splashPath)"
            echo "==============================================="
            echo "Presiona Ctrl+C en esta ventana para detener el servidor."
            echo ""
            \(runCmd)
            EXIT_CODE=$?
            if [ $EXIT_CODE -ne 0 ]; then
                echo ""
                echo "⚠️ Splash finalizó con código de salida: $EXIT_CODE"\(exitPrompt)
            fi
            """
            
            if let override = self.serverLaunchOverride {
                let logURL = self.runInBackground ? self.serverLogURL : nil
                override(cmd, logURL, self.runInBackground)
            } else if self.runInBackground {
                let logsDir = self.dataDirectory.appendingPathComponent("logs")
                try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
                let logFileURL = self.serverLogURL
                
                let scriptURL = self.dataDirectory.appendingPathComponent("start_splash.command")
                let fullScript = """
                #!/bin/bash
                \(cmd)
                """
                try? fullScript.write(to: scriptURL, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
                
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/bash")
                proc.arguments = ["-c", "\"\(scriptURL.path)\" < /dev/null > \"\(logFileURL.path)\" 2>&1 &"]
                try? proc.run()
                proc.waitUntilExit()
            } else {
                self.runInTerminal(
                    command: cmd,
                    title: "Splash Server - \(validatedModel)",
                    scriptFileName: "start_splash.command"
                )
            }
            
            // Poll for up to 150 intervals (120 seconds) to detect server startup (handles initial Neural Engine calibration in Splash 1.7.1+)
            for _ in 0..<150 {
                try? await Task.sleep(nanoseconds: 800_000_000)
                await self.checkServerStatus()
                if self.isRunning { break }
            }
            
            // P-13: política única de entorno — se sincroniza SIEMPRE, también en 8000,
            // porque los agentes de terminal necesitan SPLASH_PORT/ANTHROPIC_BASE_URL.
            // Antes esta ruta borraba el entorno en 8000 mientras checkServerStatus() lo
            // escribía para el mismo puerto: dos reglas opuestas.
            if self.isRunning {
                self.syncShellEnvironment(port: port)
                self.restorePollingAfterDetection()
            } else {
                // El motor no confirmó: mantener la app sensible a un arranque tardío (P-02).
                self.ensureWatchdog()
            }
            
            self.isStartingServer = false
            self.startingModelId = nil
        }
    }
    
    public func switchModel(to model: String) {
        // Si el modelo y puerto son los mismos, solo reiniciar
        // Si el puerto cambió, reiniciar con el nuevo puerto
        startServer(model: model, port: activePort)
    }
    
    // MARK: - Shell Environment Sync
    
    /// Escribe `SPLASH_PORT` y las URL base del motor en `~/.splash_monitor_env` y añade
    /// el `source` a `~/.zshrc`.
    ///
    /// P-09: escribir fuera del directorio de datos exige consentimiento explícito.
    /// Antes la app modificaba `~/.zshrc` sin avisar y solo se podía deshacer a mano.
    /// P-13: política única — el entorno se sincroniza siempre (también en 8000).
    @Published public var pendingShellConfigPort: Int?
    
    /// Consentimiento para modificar `~/.zshrc`, persistido entre sesiones.
    public var shellConfigConsent: Bool {
        get { UserDefaults.standard.bool(forKey: "shellConfigConsent") }
        set {
            UserDefaults.standard.set(newValue, forKey: "shellConfigConsent")
            objectWillChange.send()
        }
    }
    
    /// El usuario rechazó la escritura: no se vuelve a preguntar.
    public var shellConfigDeclined: Bool {
        get { UserDefaults.standard.bool(forKey: "shellConfigDeclined") }
        set {
            UserDefaults.standard.set(newValue, forKey: "shellConfigDeclined")
            objectWillChange.send()
        }
    }
    
    public func syncShellEnvironment(port: Int) {
        guard ShellEnvironment.shouldSync(port: port) else { return }
        let home = shellEnvironmentDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let envFile = home.appendingPathComponent(ShellEnvironment.fileName)
        try? ShellEnvironment.fileContents(port: port).write(to: envFile, atomically: true, encoding: .utf8)
        
        let targetModel = !self.activeModel.isEmpty && self.activeModel != "Ninguno" ? self.activeModel : self.selectedModelForLaunch
        syncCodexEnvironment(model: targetModel, port: port)
        
        switch ShellConsent.decide(hasConsent: shellConfigConsent, userDeclined: shellConfigDeclined) {
        case .write:
            injectShellSource(envFile: envFile)
        case .askUser:
            // La interfaz muestra el aviso; el fichero de entorno ya está escrito.
            if pendingShellConfigPort != port { pendingShellConfigPort = port }
        case .skip:
            break
        }
    }
    
    /// Añade la línea `source` a `~/.zshrc` si no está ya (idempotente).
    public func injectShellSource(envFile: URL) {
        let home = shellEnvironmentDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let zshrc = home.appendingPathComponent(".zshrc")
        let contents = (try? String(contentsOf: zshrc, encoding: .utf8)) ?? ""
        guard ShellEnvironment.needsInjection(into: contents) else { return }
        let updated = contents + ShellEnvironment.injectionBlock(envFilePath: envFile.path)
        if let override = shellWriteOverride {
            override(updated, zshrc)
        } else {
            try? updated.write(to: zshrc, atomically: true, encoding: .utf8)
        }
    }
    
    /// Respuesta del usuario al aviso de configuración del shell (P-09).
    public func resolveShellConfigPrompt(allow: Bool) {
        shellConfigConsent = allow
        shellConfigDeclined = !allow
        guard allow, let port = pendingShellConfigPort else {
            pendingShellConfigPort = nil
            return
        }
        pendingShellConfigPort = nil
        let envFile = (shellEnvironmentDirectory ?? FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent(ShellEnvironment.fileName)
        try? ShellEnvironment.fileContents(port: port).write(to: envFile, atomically: true, encoding: .utf8)
        injectShellSource(envFile: envFile)
    }
    
    /// Revierte por completo el efecto de `syncShellEnvironment`: quita la inyección de
    /// `~/.zshrc` (reversión exacta, no heurística) y borra el fichero de entorno.
    public func clearShellEnvironment() {
        let home = shellEnvironmentDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let envFile = home.appendingPathComponent(ShellEnvironment.fileName)
        let zshrc = home.appendingPathComponent(".zshrc")
        if let contents = try? String(contentsOf: zshrc, encoding: .utf8) {
            let cleaned = ShellEnvironment.removingInjection(from: contents)
            if cleaned != contents {
                if let override = shellWriteOverride {
                    override(cleaned, zshrc)
                } else {
                    try? cleaned.write(to: zshrc, atomically: true, encoding: .utf8)
                }
            }
        }
        try? FileManager.default.removeItem(at: envFile)
    }
    
    // MARK: - Sincronización de Codex & ChatGPT Config (~/.codex/config.toml)
    
    /// Sincroniza el modelo cargado y el puerto activo en ~/.codex/config.toml
    /// para que ChatGPT Desktop (Codex & OWL) trabaje automáticamente con el modelo activo.
    public func syncCodexEnvironment(model: String, port: Int) {
        guard !model.isEmpty && model != "Ninguno" else { return }
        let home = shellEnvironmentDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let codexConfigURL = home.appendingPathComponent(".codex/config.toml")
        guard FileManager.default.fileExists(atPath: codexConfigURL.path),
              let content = try? String(contentsOf: codexConfigURL, encoding: .utf8) else {
            return
        }
        
        var lines = content.components(separatedBy: .newlines)
        var updated = false
        var hasModelProvider = false
        var inSplashSection = false
        var hasSplashSection = false
        var splashBaseUrlUpdated = false

        let targetContextTokens = codexContextWindowTokens()
        let targetCompactLimit = Int(Double(targetContextTokens) * 0.85)

        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                inSplashSection = (trimmed == "[model_providers.splash]")
                if inSplashSection { hasSplashSection = true }
                continue
            }
            if trimmed.hasPrefix("model") && trimmed.contains("=") && !trimmed.hasPrefix("model_") {
                lines[i] = "model = \"\(model)\""
                updated = true
            } else if trimmed.hasPrefix("model_provider") && trimmed.contains("=") && !trimmed.hasPrefix("model_providers") {
                lines[i] = "model_provider = \"splash\""
                hasModelProvider = true
                updated = true
            } else if trimmed.hasPrefix("model_context_window") && trimmed.contains("=") {
                if let current = trimmed.split(separator: "=", maxSplits: 1).last.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }),
                   current > targetContextTokens {
                    lines[i] = "model_context_window = \(targetContextTokens)"
                    updated = true
                }
            } else if trimmed.hasPrefix("model_auto_compact_token_limit") && trimmed.contains("=") {
                if let current = trimmed.split(separator: "=", maxSplits: 1).last.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }),
                   current >= targetContextTokens {
                    lines[i] = "model_auto_compact_token_limit = \(targetCompactLimit)"
                    updated = true
                }
            } else if trimmed.hasPrefix("model_post_turn_compact_threshold_percent") && trimmed.contains("=") {
                if let current = trimmed.split(separator: "=", maxSplits: 1).last.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }),
                   current >= 100 {
                    lines[i] = "model_post_turn_compact_threshold_percent = 85"
                    updated = true
                }
            } else if trimmed.hasPrefix("model_catalog_json") && trimmed.contains("=") {
                lines[i] = "# \(trimmed) # disabled by Splash Monitor"
                updated = true
            } else if trimmed.hasPrefix("openai_base_url") && trimmed.contains("=") {
                lines[i] = "openai_base_url = \"http://127.0.0.1:\(port)/v1\""
                updated = true
            } else if inSplashSection && trimmed.hasPrefix("base_url") && trimmed.contains("=") {
                lines[i] = "base_url = \"http://127.0.0.1:\(port)/v1\""
                splashBaseUrlUpdated = true
                updated = true
            }
        }

        if hasModelProvider && !hasSplashSection {
            lines.append("")
            lines.append("[model_providers.splash]")
            lines.append("name = \"Splash\"")
            lines.append("base_url = \"http://127.0.0.1:\(port)/v1\"")
            lines.append("env_key = \"SPLASH_API_KEY\"")
            lines.append("wire_api = \"responses\"")
            updated = true
        } else if hasSplashSection && !splashBaseUrlUpdated {
            if let idx = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "[model_providers.splash]" }) {
                lines.insert("base_url = \"http://127.0.0.1:\(port)/v1\"", at: idx + 1)
                updated = true
            }
        }
        
        if updated {
            let newContent = lines.joined(separator: "\n")
            if let override = shellWriteOverride {
                override(newContent, codexConfigURL)
            } else {
                try? newContent.write(to: codexConfigURL, atomically: true, encoding: .utf8)
            }
        }
    }

    public func codexContextWindowTokens() -> Int {
        let lower = maxContext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "32k": return 32_768
        case "64k": return 65_536
        case "128k", "auto", "": return 131_072
        case "256k": return 262_144
        case "512k": return 524_288
        case "1m", "1024k": return 1_048_576
        default:
            if lower.hasSuffix("k"), let n = Int(lower.dropLast()), n > 0 {
                return n * 1024
            }
            return 131_072
        }
    }
    
    /// Sincroniza el modelo y puerto activos en ~/.claude/settings.json (bloque `env`)
    /// para evitar que configuraciones previas (ej. MiMo) intercepten a Claude Cowork / Claude.app.
    public func syncClaudeEnvironment(model: String, port: Int) {
        guard !model.isEmpty && model != "Ninguno" else { return }
        let home = shellEnvironmentDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let claudeSettingsURL = home.appendingPathComponent(".claude/settings.json")
        guard FileManager.default.fileExists(atPath: claudeSettingsURL.path),
              let data = try? Data(contentsOf: claudeSettingsURL),
              var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return
        }
        
        var envDict = (json["env"] as? [String: Any]) ?? [:]
        envDict["ANTHROPIC_BASE_URL"] = "http://127.0.0.1:\(port)"
        envDict["ANTHROPIC_AUTH_TOKEN"] = effectiveClientApiKey
        envDict["ANTHROPIC_API_KEY"] = sanitizedApiKey.isEmpty ? "" : sanitizedApiKey
        envDict["ANTHROPIC_MODEL"] = model
        envDict["ANTHROPIC_DEFAULT_OPUS_MODEL"] = model
        envDict["ANTHROPIC_DEFAULT_SONNET_MODEL"] = model
        envDict["ANTHROPIC_DEFAULT_HAIKU_MODEL"] = model
        envDict.removeValue(forKey: "CLAUDE_CODE_AUTO_COMPACT_WINDOW")
        json["env"] = envDict
        
        if let updatedData = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]),
           let newContent = String(data: updatedData, encoding: .utf8) {
            if let override = shellWriteOverride {
                override(newContent + "\n", claudeSettingsURL)
            } else {
                try? (newContent + "\n").write(to: claudeSettingsURL, atomically: true, encoding: .utf8)
            }
        }
    }
    
    // MARK: - Agent Launcher Helpers
    
    /// Fast check using filesystem only — no Process, no blocking
    public func isAgentInstalled(agent: String) -> Bool {
        if agent == "claude-cowork" {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return installedAgents.contains("claude-cowork")
                || FileManager.default.fileExists(atPath: "/Applications/Claude.app")
                || FileManager.default.fileExists(atPath: "\(home)/Applications/Claude.app")
        }
        if agent == "chatgpt" {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return installedAgents.contains("chatgpt")
                || FileManager.default.fileExists(atPath: "/Applications/ChatGPT.app")
                || FileManager.default.fileExists(atPath: "\(home)/Applications/ChatGPT.app")
        }
        if agent == "dsh" {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return installedAgents.contains("dsh")
                || FileManager.default.fileExists(atPath: "/Applications/DeepSeek Harness.app")
                || FileManager.default.fileExists(atPath: "\(home)/Applications/DeepSeek Harness.app")
                || FileManager.default.fileExists(atPath: "/Applications/DeepSeekHarness.app")
                || FileManager.default.fileExists(atPath: "\(home)/Applications/DeepSeekHarness.app")
                || FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/dsh")
                || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/dsh")
                || FileManager.default.isExecutableFile(atPath: "\(home)/.npm-global/bin/dsh")
                || FileManager.default.isExecutableFile(atPath: "\(home)/.local/bin/dsh")
        }
        if agent == "agy" {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return installedAgents.contains("agy")
                || FileManager.default.isExecutableFile(atPath: "\(home)/.gemini/bin/agy")
                || FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/agy")
                || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/agy")
                || FileManager.default.isExecutableFile(atPath: "\(home)/.local/bin/agy")
        }
        if agent == "antigravity-ide" {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return installedAgents.contains("antigravity-ide")
                || FileManager.default.fileExists(atPath: "/Applications/Antigravity IDE.app")
                || FileManager.default.fileExists(atPath: "\(home)/Applications/Antigravity IDE.app")
        }
        if agent == "antigravity-app" {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return installedAgents.contains("antigravity-app")
                || FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
                || FileManager.default.fileExists(atPath: "\(home)/Applications/Antigravity.app")
        }
        return installedAgents.contains(agent)
    }
    
    /// Background check — safe to call from any thread
    public func refreshAgentAvailability() {
        let agents = ["claude", "opencode", "codex", "hermes", "pi", "dsh", "agy"]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        
        Task.detached(priority: .utility) {
            var found = Set<String>()
            for agent in agents {
                let candidates = [
                    "/opt/homebrew/bin/\(agent)",
                    "/usr/local/bin/\(agent)",
                    "/usr/bin/\(agent)",
                    "\(home)/.npm-global/bin/\(agent)",
                    "\(home)/.cargo/bin/\(agent)",
                    "\(home)/.local/bin/\(agent)",
                    "\(home)/.gemini/bin/\(agent)"
                ]
                if candidates.contains(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
                    found.insert(agent)
                }
            }
            // Detección de Claude Desktop / Cowork en macOS
            if FileManager.default.fileExists(atPath: "/Applications/Claude.app") ||
               FileManager.default.fileExists(atPath: "\(home)/Applications/Claude.app") {
                found.insert("claude-cowork")
            }
            // Detección de ChatGPT Desktop / Codex en macOS
            if FileManager.default.fileExists(atPath: "/Applications/ChatGPT.app") ||
               FileManager.default.fileExists(atPath: "\(home)/Applications/ChatGPT.app") {
                found.insert("chatgpt")
            }
            // Detección de DeepSeek Harness App en macOS
            if FileManager.default.fileExists(atPath: "/Applications/DeepSeek Harness.app") ||
               FileManager.default.fileExists(atPath: "\(home)/Applications/DeepSeek Harness.app") ||
               FileManager.default.fileExists(atPath: "/Applications/DeepSeekHarness.app") ||
               FileManager.default.fileExists(atPath: "\(home)/Applications/DeepSeekHarness.app") {
                found.insert("dsh")
            }
            // Detección de Antigravity IDE en macOS
            if FileManager.default.fileExists(atPath: "/Applications/Antigravity IDE.app") ||
               FileManager.default.fileExists(atPath: "\(home)/Applications/Antigravity IDE.app") {
                found.insert("antigravity-ide")
            }
            // Detección de Antigravity 2.0 App en macOS
            if FileManager.default.fileExists(atPath: "/Applications/Antigravity.app") ||
               FileManager.default.fileExists(atPath: "\(home)/Applications/Antigravity.app") {
                found.insert("antigravity-app")
            }
            let result = found
            await MainActor.run {
                self.installedAgents = result
            }
        }
    }
    
    public func agentInstallURL(agent: String) -> URL {
        switch agent {
        case "claude":
            return URL(string: "https://code.claude.com/docs/en/overview")!
        case "claude-cowork":
            return URL(string: "https://claude.ai/download")!
        case "chatgpt":
            return URL(string: "https://openai.com/chatgpt/download/")!
        case "opencode":
            return URL(string: "https://opencode.ai/docs/")!
        case "codex":
            return URL(string: "https://developers.openai.com/codex/cli/")!
        case "hermes":
            return URL(string: "https://hermes-agent.nousresearch.com/docs/getting-started/installation/")!
        case "pi":
            return URL(string: "https://pi.dev/")!
        case "dsh":
            return URL(string: "https://github.com/deepseek-ai/deepseek-harness")!
        case "agy":
            return URL(string: "https://antigravity.google/docs/cli")!
        case "antigravity-ide", "antigravity-app":
            return URL(string: "https://antigravity.google/")!
        default:
            return URL(string: "https://github.com/incoai/splash")!
        }
    }
    
    /// Agentes que el motor sabe lanzar (`splash <agente>` o app nativa para cowork/chatgpt/dsh/antigravity).
    public static let supportedAgents = ["claude", "claude-cowork", "opencode", "codex", "hermes", "pi", "chatgpt", "dsh", "agy", "antigravity-ide", "antigravity-app"]
    
    private func relaunchGUIApp(
        at targetURL: URL,
        bundleIdentifiers: [String] = [],
        displayName: String,
        environment: [String: String]
    ) {
        let resolvedBundleId = Bundle(url: targetURL)?.bundleIdentifier
        let allIds = Set(bundleIdentifiers + (resolvedBundleId.map { [$0] } ?? []))
        for id in allIds {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                app.terminate()
            }
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = true
        var cleanEnv = environment
        cleanEnv["HTTP_PROXY"] = ""
        cleanEnv["HTTPS_PROXY"] = ""
        cleanEnv["http_proxy"] = ""
        cleanEnv["https_proxy"] = ""
        cleanEnv["ALL_PROXY"] = ""
        cleanEnv["all_proxy"] = ""
        cleanEnv["NO_PROXY"] = "127.0.0.1,localhost,::1"
        cleanEnv["no_proxy"] = "127.0.0.1,localhost,::1"
        config.environment = cleanEnv
        NSWorkspace.shared.openApplication(at: targetURL, configuration: config) { _, error in
            if let error = error {
                Task { @MainActor in
                    self.lastError = "Error al abrir \(displayName): \(error.localizedDescription)"
                }
            }
        }
    }

    public func launchAgent(agent: String) {
        guard isSplashInstalled else {
            installSplashDependency()
            return
        }
        // El nombre del agente se restringe a la lista soportada por el motor.
        guard Self.supportedAgents.contains(agent) else {
            self.lastError = "Agente no soportado: \(agent)"
            return
        }
        
        // Manejo específico para Claude Desktop / Cowork (App GUI macOS)
        if agent == "claude-cowork" {
            let port = self.activePort
            let targetModel = !self.activeModel.isEmpty && self.activeModel != "Ninguno" ? self.activeModel : self.selectedModelForLaunch
            syncClaudeEnvironment(model: targetModel, port: port)
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let appURL = [
                URL(fileURLWithPath: "/Applications/Claude.app"),
                URL(fileURLWithPath: "\(home)/Applications/Claude.app")
            ].first(where: { FileManager.default.fileExists(atPath: $0.path) })
            
            if let targetURL = appURL {
                relaunchGUIApp(
                    at: targetURL,
                    bundleIdentifiers: ["com.anthropic.claudefordesktop"],
                    displayName: "Claude Cowork",
                    environment: [
                        "SPLASH_PORT": "\(port)",
                        "SPLASH_API_KEY": runtimeClientApiKey,
                        "ANTHROPIC_BASE_URL": "http://127.0.0.1:\(port)",
                        "ANTHROPIC_AUTH_TOKEN": effectiveClientApiKey,
                        "ANTHROPIC_API_KEY": runtimeClientApiKey.isEmpty ? "" : runtimeClientApiKey,
                        "ANTHROPIC_MODEL": targetModel,
                        "ANTHROPIC_DEFAULT_OPUS_MODEL": targetModel,
                        "ANTHROPIC_DEFAULT_SONNET_MODEL": targetModel,
                        "ANTHROPIC_DEFAULT_HAIKU_MODEL": targetModel
                    ]
                )
            } else {
                _ = CommandRunner.run("/usr/bin/open", ["-a", "Claude"])
            }
            return
        }
        
        // Manejo específico para ChatGPT Desktop / Codex (App GUI macOS)
        if agent == "chatgpt" {
            let port = self.activePort
            let targetModel = !self.activeModel.isEmpty && self.activeModel != "Ninguno" ? self.activeModel : self.selectedModelForLaunch
            syncCodexEnvironment(model: targetModel, port: port)
            
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let appURL = [
                URL(fileURLWithPath: "/Applications/ChatGPT.app"),
                URL(fileURLWithPath: "\(home)/Applications/ChatGPT.app")
            ].first(where: { FileManager.default.fileExists(atPath: $0.path) })
            
            if let targetURL = appURL {
                relaunchGUIApp(
                    at: targetURL,
                    bundleIdentifiers: ["com.openai.codex", "com.openai.chat"],
                    displayName: "ChatGPT",
                    environment: [
                        "SPLASH_PORT": "\(port)",
                        "SPLASH_API_KEY": effectiveClientApiKey,
                        "OPENAI_BASE_URL": "http://127.0.0.1:\(port)/v1",
                        "OPENAI_API_KEY": effectiveClientApiKey
                    ]
                )
            } else {
                _ = CommandRunner.run("/usr/bin/open", ["-a", "ChatGPT"])
            }
            return
        }
        
        // Manejo específico para DeepSeek Harness (dsh / DeepSeek Harness.app)
        if agent == "dsh" {
            let port = self.activePort
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let appURL = [
                URL(fileURLWithPath: "/Applications/DeepSeek Harness.app"),
                URL(fileURLWithPath: "\(home)/Applications/DeepSeek Harness.app"),
                URL(fileURLWithPath: "/Applications/DeepSeekHarness.app"),
                URL(fileURLWithPath: "\(home)/Applications/DeepSeekHarness.app")
            ].first(where: { FileManager.default.fileExists(atPath: $0.path) })
            
            if let targetURL = appURL {
                relaunchGUIApp(
                    at: targetURL,
                    displayName: "DeepSeek Harness",
                    environment: [
                        "SPLASH_PORT": "\(port)",
                        "SPLASH_API_KEY": effectiveClientApiKey,
                        "OPENAI_BASE_URL": "http://127.0.0.1:\(port)/v1",
                        "OPENAI_API_KEY": effectiveClientApiKey,
                        "DEEPSEEK_BASE_URL": "http://127.0.0.1:\(port)/v1",
                        "DSH_BASE_URL": "http://127.0.0.1:\(port)/v1"
                    ]
                )
                return
            }
            
            // Fallback a CLI / entorno web en Terminal si la app nativa no está presente
            let dshCandidates = [
                "/opt/homebrew/bin/dsh",
                "/usr/local/bin/dsh",
                "\(home)/.npm-global/bin/dsh",
                "\(home)/.local/bin/dsh"
            ]
            let dshExec = dshCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
            
            let runDshCommand: String
            if let exec = dshExec {
                runDshCommand = "exec \"\(exec)\" web --port 3080"
            } else {
                runDshCommand = "exec npx -y @deepseek-ai/dsh web --port 3080"
            }
            
            let cmd = """
            echo "🤖 ==============================================="
            echo "⚡️ Conectando DeepSeek Harness (dsh) a Splash..."
            echo "🔌 Puerto Splash: \(port)"
            echo "🌐 Endpoint OpenAI: http://127.0.0.1:\(port)/v1"
            echo "==============================================="
            echo ""
            export SPLASH_PORT="\(port)"
            export OPENAI_BASE_URL="http://127.0.0.1:\(port)/v1"
            export OPENAI_API_KEY="\(effectiveClientApiKey)"
            export DEEPSEEK_BASE_URL="http://127.0.0.1:\(port)/v1"
            export DSH_BASE_URL="http://127.0.0.1:\(port)/v1"
            \(runDshCommand)
            """
            
            runInTerminal(
                command: cmd,
                title: "DeepSeek Harness - Splash",
                scriptFileName: "launch_dsh.command"
            )
            return
        }
        
        // Manejo específico para Antigravity CLI (agy), Antigravity IDE y Antigravity 2.0 App vía Puente Gemini -> Splash
        if agent == "agy" || agent == "antigravity-ide" || agent == "antigravity-app" {
            let port = self.activePort
            let bridgePort = ensureGeminiSplashBridgeRunning(splashPort: port)
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            
            if agent == "antigravity-ide" || agent == "antigravity-app" {
                let isApp2 = (agent == "antigravity-app")
                let appFileName = isApp2 ? "Antigravity.app" : "Antigravity IDE.app"
                let displayName = isApp2 ? "Antigravity 2.0" : "Antigravity IDE"
                let openName = isApp2 ? "Antigravity" : "Antigravity IDE"
                
                let appURL = [
                    URL(fileURLWithPath: "/Applications/\(appFileName)"),
                    URL(fileURLWithPath: "\(home)/Applications/\(appFileName)")
                ].first(where: { FileManager.default.fileExists(atPath: $0.path) })
                
                if let targetURL = appURL {
                    relaunchGUIApp(
                        at: targetURL,
                        displayName: displayName,
                        environment: [
                            "SPLASH_PORT": "\(port)",
                            "SPLASH_API_KEY": effectiveClientApiKey,
                            "GEMINI_API_KEY": effectiveClientApiKey,
                            "GOOGLE_GEMINI_BASE_URL": "http://127.0.0.1:\(bridgePort)"
                        ]
                    )
                } else {
                    _ = CommandRunner.run("/usr/bin/open", ["-a", openName])
                }
                return
            }
            
            let agyCandidates = [
                "\(home)/.gemini/bin/agy",
                "/opt/homebrew/bin/agy",
                "/usr/local/bin/agy",
                "\(home)/.local/bin/agy"
            ]
            let agyExec = agyCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? "\(home)/.gemini/bin/agy"
            
            let cmd = """
            echo "🤖 ==============================================="
            echo "⚡️ Conectando Antigravity CLI (agy) a Splash..."
            echo "🔌 Puerto Splash: \(port) | Puente Gemini: \(bridgePort)"
            echo "🌐 Endpoint: http://127.0.0.1:\(bridgePort)"
            echo "==============================================="
            echo ""
            export SPLASH_PORT="\(port)"
            \(runtimeClientApiKey.isEmpty ? "unset SPLASH_API_KEY" : "export SPLASH_API_KEY=\"\(runtimeClientApiKey)\"")
            export GEMINI_API_KEY="\(effectiveClientApiKey)"
            export GOOGLE_GEMINI_BASE_URL="http://127.0.0.1:\(bridgePort)"
            exec "\(agyExec)" --settings '{"modelProvider":"gemini"}'
            """
            runInTerminal(
                command: cmd,
                title: "Antigravity CLI - Splash",
                scriptFileName: "launch_agy.command"
            )
            return
        }
        
        let splashPath = splashExecutablePath
        let port = self.activePort
        let runtimeKey = self.runtimeClientApiKey
        let agentRunCommand = agentLaunchScriptBody(agent: agent, port: port, splashPath: splashPath)

        Task {
            if self.isRunning {
                let authOK = await Self.verifyServerAuth(port: port, apiKey: runtimeKey)
                await MainActor.run {
                    self.apiKeyLaunchWarning = authOK
                        ? nil
                        : "El servidor en el puerto \(port) rechazó la API Key (HTTP 401). Pulsa Apply & Restart para sincronizarla."
                }
                if !authOK { return }
            }
            await MainActor.run {
                let cmd = """
                echo "🤖 ==============================================="
                echo "⚡️ Conectando agente \(agent) al servidor Splash..."
                echo "🔌 Puerto: \(port)"
                echo "==============================================="
                echo ""
                \(agentRunCommand)
                """
                self.runInTerminal(
                    command: cmd,
                    title: "Splash Agent - \(agent)",
                    scriptFileName: "launch_\(agent).command"
                )
            }
        }
    }
    
    public func agentLaunchScriptBody(agent: String, port: Int, splashPath: String? = nil) -> String {
        let execPath = splashPath ?? splashExecutablePath
        let runtimeKey = runtimeClientApiKey
        let apiKey = effectiveClientApiKey
        let splashKeyLine = runtimeKey.isEmpty ? "unset SPLASH_API_KEY\n" : "export SPLASH_API_KEY=\"\(runtimeKey)\"\n"
        return """
        unset HTTP_PROXY HTTPS_PROXY http_proxy https_proxy ALL_PROXY all_proxy
        export NO_PROXY="127.0.0.1,localhost,::1"
        export no_proxy="127.0.0.1,localhost,::1"
        export SPLASH_PORT="\(port)"
        \(splashKeyLine)export ANTHROPIC_BASE_URL="http://127.0.0.1:\(port)"
        export ANTHROPIC_AUTH_TOKEN="\(apiKey)"
        export OPENAI_BASE_URL="http://127.0.0.1:\(port)/v1"
        export OPENAI_API_KEY="\(apiKey)"
        export CUSTOM_BASE_URL="http://127.0.0.1:\(port)/v1"
        exec "\(execPath)" "\(agent)" --port "\(port)"
        """
    }

    /// Asegura que el puente Gemini -> Splash esté instalado y escuchando en localhost:8006.
    @discardableResult
    public func ensureGeminiSplashBridgeRunning(splashPort: Int, bridgePort: Int = 8006) -> Int {
        let fm = FileManager.default
        try? fm.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let logsDir = dataDirectory.appendingPathComponent("logs")
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        
        let destScript = dataDirectory.appendingPathComponent("gemini_splash_bridge.py")
        let repoScriptPaths = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("scripts/gemini_splash_bridge.py").path,
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("scripts/gemini_splash_bridge.py").path
        ]
        if let srcPath = repoScriptPaths.first(where: { fm.fileExists(atPath: $0) }),
           let content = try? String(contentsOfFile: srcPath, encoding: .utf8) {
            try? content.write(to: destScript, atomically: true, encoding: .utf8)
        } else if !fm.fileExists(atPath: destScript.path) {
            try? Self.embeddedGeminiBridgeScript.write(to: destScript, atomically: true, encoding: .utf8)
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destScript.path)
        
        let bridgeSignature = "\(splashPort):\(runtimeClientApiKey)"
        // Si ya hay un proceso escuchando en bridgePort, reutilizarlo salvo que haya cambiado puerto o API Key
        let check = CommandRunner.run("/usr/sbin/lsof", ["-tiTCP:\(bridgePort)", "-sTCP:LISTEN"])
        if check.succeeded && !check.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if lastBridgeSignature == bridgeSignature {
                return bridgePort
            }
            let pids = check.output
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { Int($0) != nil }
            for pid in pids {
                _ = CommandRunner.run("/bin/kill", [pid])
            }
        }
        lastBridgeSignature = bridgeSignature

        let logFile = logsDir.appendingPathComponent("gemini_bridge.log").path
        let launchCmd = "SPLASH_BASE_URL=\"http://127.0.0.1:\(splashPort)/v1\" SPLASH_MODEL=\"auto\" SPLASH_API_KEY=\"\(runtimeClientApiKey)\" BRIDGE_PORT=\"\(bridgePort)\" nohup /usr/bin/python3 \"\(destScript.path)\" > \"\(logFile)\" 2>&1 &"
        _ = CommandRunner.run("/bin/bash", ["-c", launchCmd])
        return bridgePort
    }
    
    private var lastBridgeSignature: String? = nil

    private static let embeddedGeminiBridgeScript = #"""
#!/usr/bin/env python3
from __future__ import annotations
import http.server, json, os, urllib.error, urllib.request
SPLASH_BASE = os.environ.get("SPLASH_BASE_URL", "http://127.0.0.1:8005/v1").rstrip("/")
SPLASH_MODEL = os.environ.get("SPLASH_MODEL", "auto")
SPLASH_API_KEY = os.environ.get("SPLASH_API_KEY", "").strip()
LISTEN_HOST = os.environ.get("BRIDGE_HOST", "127.0.0.1")
LISTEN_PORT = int(os.environ.get("BRIDGE_PORT", "8006"))
_NO_PROXY = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def _auth_headers(extra=None):
    h = dict(extra or {})
    if SPLASH_API_KEY: h["Authorization"] = f"Bearer {SPLASH_API_KEY}"
    return h
def resolve_model():
    if SPLASH_MODEL and SPLASH_MODEL.lower() != "auto": return SPLASH_MODEL
    try:
        with _NO_PROXY.open(urllib.request.Request(f"{SPLASH_BASE}/models", headers=_auth_headers()), timeout=2.0) as r:
            d = json.loads(r.read().decode("utf-8")).get("data") or []
            if d and d[0].get("id"): return d[0]["id"]
    except Exception: pass
    return "default"
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def _json(self, code, obj):
        out = json.dumps(obj).encode("utf-8")
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(out))); self.send_header("Connection", "close"); self.end_headers(); self.wfile.write(out)
    def do_GET(self):
        m = resolve_model(); self._json(200, {"models": [{"name": f"models/{m}", "displayName": m}]})
    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode("utf-8", "replace")
        body = json.loads(raw) if raw else {}
        if ":countTokens" in self.path: self._json(200, {"totalTokens": max(1, len(raw)//4)}); return
        msgs = []
        if isinstance(body.get("systemInstruction"), dict):
            t = "\n".join(p.get("text","") for p in (body["systemInstruction"].get("parts") or []) if isinstance(p, dict) and p.get("text"))
            if t: msgs.append({"role": "system", "content": t})
        for it in body.get("contents") or []:
            role = "assistant" if it.get("role") == "model" else it.get("role", "user")
            texts, tcs, trs = [], [], []
            for idx, p in enumerate(it.get("parts") or []):
                if "text" in p and not p.get("thought"): texts.append(p["text"])
                elif "functionCall" in p:
                    fc = p["functionCall"] or {}
                    tcs.append({"id": fc.get("id") or f"call_{idx}", "type": "function", "function": {"name": fc.get("name",""), "arguments": json.dumps(fc.get("args",{}))}})
                elif "functionResponse" in p:
                    fr = p["functionResponse"] or {}
                    trs.append({"role": "tool", "tool_call_id": fr.get("id") or f"call_{idx}", "content": json.dumps(fr.get("response",{}))})
            if trs: msgs.extend(trs)
            else:
                m = {"role": role, "content": "\n".join(texts)}
                if tcs and role == "assistant": m["tool_calls"] = tcs
                msgs.append(m)
        is_sse = "alt=sse" in self.path or "streamGenerateContent" in self.path
        payload = {"model": resolve_model(), "messages": msgs, "stream": is_sse}
        tools = [{"type":"function","function":{"name":fd.get("name",""),"description":fd.get("description",""),"parameters":fd.get("parameters") or fd.get("parametersJsonSchema") or {"type":"object","properties":{}}}} for t in (body.get("tools") or []) for fd in (t.get("functionDeclarations") or [])]
        if tools: payload["tools"] = tools
        req = urllib.request.Request(f"{SPLASH_BASE}/chat/completions", data=json.dumps(payload).encode(), headers=_auth_headers({"Content-Type": "application/json"}), method="POST")
        try:
            if is_sse:
                self.send_response(200); self.send_header("Content-Type", "text/event-stream"); self.send_header("Connection", "close"); self.end_headers()
                with _NO_PROXY.open(req, timeout=300) as resp:
                    for line in resp:
                        s = line.decode("utf-8", "replace").strip()
                        if not s.startswith("data: ") or s[6:] == "[DONE]": continue
                        ch = json.loads(s[6:]); c = (ch.get("choices") or [{}])[0]; d = c.get("delta") or {}; pts = []
                        if d.get("reasoning_content"): pts.append({"text": d["reasoning_content"], "thought": True})
                        if d.get("content"): pts.append({"text": d["content"]})
                        for tc in d.get("tool_calls") or []:
                            fn = tc.get("function") or {}
                            if fn.get("name"):
                                try: args = json.loads(fn.get("arguments") or "{}")
                                except Exception: args = {}
                                pts.append({"functionCall": {"name": fn["name"], "args": args}})
                        gc = {"candidates": [{"content": {"role": "model", "parts": pts or [{"text": ""}]}, **({"finishReason": "STOP"} if c.get("finish_reason") else {})}]}
                        self.wfile.write(f"data: {json.dumps(gc)}\r\n\r\n".encode()); self.wfile.flush()
            else:
                with _NO_PROXY.open(req, timeout=300) as resp: r = json.loads(resp.read().decode())
                txt = ((r.get("choices") or [{}])[0].get("message") or {}).get("content") or ""
                self._json(200, {"candidates": [{"content": {"role": "model", "parts": [{"text": txt}]}, "finishReason": "STOP"}]})
        except (BrokenPipeError, ConnectionResetError): pass
        except Exception as e:
            try: self._json(502, {"error": {"code": 502, "message": str(e)}})
            except Exception: pass
    def log_message(self, *args): pass
if __name__ == "__main__":
    http.server.ThreadingHTTPServer((LISTEN_HOST, LISTEN_PORT), H).serve_forever()
"""#
    
    // MARK: - Formatting Helpers
    
    private var lastDockTokenBadgeCount: Int? = nil

    private func updateDockIconBadge(from status: SplashStatus?) {
        let tokens = Int(status?.metrics?.decodeOutputTokens ?? 0)
        let targetCount: Int? = tokens > 0 ? tokens : nil
        guard targetCount != lastDockTokenBadgeCount else { return }
        lastDockTokenBadgeCount = targetCount
        if let app = NSApp, let icon = AppIconView.renderDockIcon(tokenCount: targetCount) {
            app.applicationIconImage = icon
        }
    }

    public var formattedTokensDecode: String {
        guard let tokens = status?.metrics?.decodeOutputTokens else { return "0" }
        return formatNumber(tokens)
    }
    
    public var formattedTokensPrefill: String {
        guard let tokens = status?.metrics?.prefillInputTokens else { return "0" }
        return formatNumber(tokens)
    }
    
    public var formattedTokensReused: String {
        guard let tokens = status?.cache?.reusedTokens else { return "0" }
        return formatNumber(tokens)
    }
    
    public var formattedDecodeSpeed: String {
        guard let speed = status?.metrics?.decodeTokensPerSecond else { return "0.0" }
        return String(format: "%.1f", speed)
    }
    
    public var formattedPrefillSpeed: String {
        guard let speed = status?.metrics?.prefillTokensPerSecond else { return "0.0" }
        return String(format: "%.1f", speed)
    }
    
    public var formattedDraftAcceptanceRate: String {
        guard let rate = status?.metrics?.draftAcceptanceRate else { return "0.0%" }
        return String(format: "%.1f%%", rate * 100.0)
    }
    
    public var formattedCacheHitRate: String {
        guard let rate = status?.cache?.hitRate else { return "0.0%" }
        return String(format: "%.1f%%", rate * 100.0)
    }
    
    public var formattedMemoryUsed: String {
        guard let bytes = status?.memoryActual?.currentBytes else { return "0 GB" }
        let gb = Double(bytes) / 1_073_741_824.0
        return String(format: "%.1f GB", gb)
    }
    
    public var formattedMemoryLimit: String {
        guard let bytes = status?.memoryGovernor?.limitBytes ?? status?.memoryPlan?.device?.recommendedMaxWorkingSetBytes else { return "0 GB" }
        let gb = Double(bytes) / 1_073_741_824.0
        return String(format: "%.1f GB", gb)
    }
    
    public var memoryUsageRatio: Double {
        guard let current = status?.memoryActual?.currentBytes,
              let limit = status?.memoryGovernor?.limitBytes ?? status?.memoryPlan?.device?.recommendedMaxWorkingSetBytes,
              limit > 0 else { return 0.0 }
        return min(1.0, Double(current) / Double(limit))
    }
    
    private func formatNumber(_ num: Int64) -> String {
        if num >= 1_000_000 {
            return String(format: "%.1fM", Double(num) / 1_000_000.0)
        } else if num >= 1_000 {
            return String(format: "%.1fK", Double(num) / 1_000.0)
        }
        return "\(num)"
    }
    
    // MARK: - Active Request Lifecycle (Issue #6)
    
    public enum ActiveRequestStage: String, CaseIterable {
        case idle
        case queued
        case prefilling
        case decoding
        case offline
        
        public func title(isSpanish: Bool) -> String {
            switch self {
            case .idle: return isSpanish ? "En Espera (Listo)" : "Idle (Ready)"
            case .queued: return isSpanish ? "En Cola de Espera" : "In Queue"
            case .prefilling: return isSpanish ? "Prefill (Procesando Entrada)" : "Prefilling (Prompt Intake)"
            case .decoding: return isSpanish ? "Decode (Generando Salida)" : "Decoding (Token Generation)"
            case .offline: return isSpanish ? "Servidor Detenido" : "Server Stopped"
            }
        }
        
        public var icon: String {
            switch self {
            case .idle: return "checkmark.circle.fill"
            case .queued: return "hourglass"
            case .prefilling: return "arrow.down.forward.circle.fill"
            case .decoding: return "bolt.fill"
            case .offline: return "pause.circle"
            }
        }
    }
    
    public var activeRequestStage: ActiveRequestStage {
        guard isRunning else { return .offline }
        let prefilling = status?.scheduler?.prefilling ?? 0
        let decoding = status?.scheduler?.decoding ?? 0
        let queued = status?.scheduler?.queued ?? 0
        
        if prefilling > 0 {
            return .prefilling
        } else if decoding > 0 {
            return .decoding
        } else if queued > 0 {
            return .queued
        } else {
            return .idle
        }
    }
    
    public var isRequestActive: Bool {
        let stage = activeRequestStage
        return stage == .prefilling || stage == .decoding
    }
    
    // MARK: - Connected Apps / Client Detection
    
    public func scanConnectedClients() async {
        guard isRunning else {
            if !connectedApps.isEmpty {
                self.connectedApps = []
                self.knownClientsSession.removeAll()
            }
            return
        }
        
        let port = self.activePort
        let serverPid = self.activePid
        
        // Solo la inspección de sockets sale del actor principal y devuelve texto
        // (`String` es Sendable). La consulta a AppKit (`NSRunningApplication`) se hace
        // después, ya en el actor principal: Swift 6 exige Sendable para cruzar actores y
        // las API de AppKit no deben usarse desde hilos en segundo plano.
        let listing = await Task.detached(priority: .utility) {
            CommandRunner.run("/usr/sbin/lsof",
                              ["-iTCP:\(port)", "-sTCP:ESTABLISHED", "-n", "-P"]).output
        }.value
        
        var pidConnections: [Int32: (name: String, count: Int, remote: String)] = [:]
        var lanConnections: [String: (count: Int, remote: String)] = [:]
        let localLANIP = self.localNetworkIP
        
        // Parser puro y comprobado (`ListerOutput`) en lugar del bucle en línea.
        for connection in ListerOutput.establishedConnections(listing) {
            let pid = connection.pid
            let comm = connection.command
            
            let isServer = (serverPid != nil && Int32(serverPid!) == pid) || SplashEngineIdentity.isEngineCommand(comm)
            
            // Si la conexión pertenece al proceso del servidor Splash, inspeccionar si proviene de un cliente remoto de la LAN
            if isServer {
                let parts = connection.remoteAddress.components(separatedBy: "->")
                let remoteTarget = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                let remoteIP = remoteTarget.components(separatedBy: ":").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                
                if !remoteIP.isEmpty &&
                   remoteIP != "127.0.0.1" &&
                   remoteIP != "::1" &&
                   remoteIP != "localhost" &&
                   remoteIP != localLANIP {
                    if let existing = lanConnections[remoteIP] {
                        lanConnections[remoteIP] = (count: existing.count + 1, remote: remoteTarget)
                    } else {
                        lanConnections[remoteIP] = (count: 1, remote: remoteTarget)
                    }
                }
                continue
            }
            
            // Filter out Splash's internal engine or python if under a different PID
            if comm.localizedCaseInsensitiveContains("splash") && !comm.localizedCaseInsensitiveContains("claude") {
                continue
            }
            
            if let existing = pidConnections[pid] {
                pidConnections[pid] = (name: existing.name, count: existing.count + 1, remote: existing.remote)
            } else {
                pidConnections[pid] = (name: comm, count: 1, remote: connection.remoteAddress)
            }
        }
        
        var detected: [ConnectedApp] = []
        
        // Clientes remotos conectados a través de la red de área local (LAN)
        for (remoteIP, info) in lanConnections {
            let syntheticPid = Int32(abs(remoteIP.hashValue % 100000) + 900000)
            let app = ConnectedApp(
                pid: syntheticPid,
                name: "Cliente LAN (\(remoteIP))",
                bundleId: nil,
                executablePath: nil,
                category: .lanClient,
                icon: NSImage(systemSymbolName: "network", accessibilityDescription: "LAN"),
                connectionCount: info.count,
                status: .active,
                firstConnected: Date(),
                lastSeen: Date(),
                remoteAddress: info.remote
            )
            detected.append(app)
        }
        
        for (pid, info) in pidConnections {
            let runningApp = NSRunningApplication(processIdentifier: pid)
            var appName = runningApp?.localizedName ?? info.name
            let bundleId = runningApp?.bundleIdentifier
            let icon = runningApp?.icon
            let execPath = runningApp?.executableURL?.path
            
            let lowerName = appName.lowercased()
            let lowerComm = info.name.lowercased()
            let category: AppCategory
            
            if bundleId == "com.anthropic.claudefordesktop" || (lowerName == "claude" && execPath?.contains("Claude.app") == true) {
                appName = "Claude Desktop / Cowork"
                category = .codingAgent
            } else if bundleId == "com.openai.codex" || bundleId == "com.openai.chat" || lowerName == "chatgpt" || execPath?.contains("ChatGPT.app") == true {
                appName = "ChatGPT Desktop (Codex)"
                category = .codingAgent
            } else if bundleId == "com.deepseek.dsh" || (lowerName.contains("deepseek") && execPath?.contains("DeepSeek Harness.app") == true) {
                appName = "DeepSeek Harness"
                category = .codingAgent
            } else if lowerName.contains("cursor") || lowerName.contains("code") || lowerName.contains("xcode") || lowerName.contains("zed") || lowerName.contains("studio") || lowerName.contains("intellij") || lowerName.contains("pycharm") {
                category = .ide
            } else if lowerComm.contains("claude") || lowerComm.contains("opencode") || lowerComm.contains("hermes") || lowerComm.contains("codex") || lowerComm.contains("aider") || lowerComm.contains("dsh") || lowerComm.contains("deepseek") || lowerComm.contains("harness") {
                if lowerComm.contains("dsh") || lowerComm.contains("deepseek") || lowerComm.contains("harness") {
                    appName = "DeepSeek Harness (dsh)"
                } else if lowerComm.contains("hermes") {
                    appName = "Hermes Agent"
                }
                category = .codingAgent
            } else if lowerName.contains("chat") || lowerName.contains("webui") || lowerName.contains("lmstudio") || lowerName.contains("ollama") || lowerName.contains("nextchat") {
                category = .chatbot
            } else if lowerName.contains("terminal") || lowerName.contains("iterm") || lowerName.contains("warp") || lowerName.contains("kitty") || lowerName.contains("alacritty") {
                category = .terminal
            } else {
                category = .customScript
            }
            
            let app = ConnectedApp(
                pid: pid,
                name: appName,
                bundleId: bundleId,
                executablePath: execPath,
                category: category,
                icon: icon,
                connectionCount: info.count,
                status: .active,
                firstConnected: Date(),
                lastSeen: Date(),
                remoteAddress: info.remote
            )
            detected.append(app)
        }
        
        let now = Date()
        var updatedList: [ConnectedApp] = []
        var activePids = Set<Int32>()
        
        for var detectedApp in detected {
            activePids.insert(detectedApp.pid)
            if let existing = knownClientsSession[detectedApp.pid] {
                detectedApp.firstConnected = existing.firstConnected
            }
            detectedApp.lastSeen = now
            detectedApp.status = .active
            knownClientsSession[detectedApp.pid] = detectedApp
            updatedList.append(detectedApp)
        }
        
        for (pid, var cachedApp) in knownClientsSession {
            if !activePids.contains(pid) {
                let elapsed = now.timeIntervalSince(cachedApp.lastSeen)
                if elapsed < 60.0 {
                    cachedApp.status = .recent
                    cachedApp.connectionCount = 0
                    updatedList.append(cachedApp)
                } else {
                    knownClientsSession.removeValue(forKey: pid)
                }
            }
        }
        
        self.connectedApps = updatedList.sorted { 
            if $0.status == .active && $1.status != .active { return true }
            if $0.status != .active && $1.status == .active { return false }
            return $0.lastSeen > $1.lastSeen
        }
    }
    
    public func activateApp(app: ConnectedApp) {
        if let running = NSRunningApplication(processIdentifier: app.pid) {
            running.activate(options: .activateIgnoringOtherApps)
        }
    }
    
    public func revealAppInFinder(app: ConnectedApp) {
        if let path = app.executablePath, FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
        } else if let bundle = app.bundleId,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
        }
    }
    
    /// Termina la aplicación cliente indicada.
    ///
    /// P-04 / H-05: la interfaz pide confirmación y aquí se reverifica la identidad
    /// antes de señalizar. Antes se enviaba `SIGTERM` al PID registrado sin comprobar
    /// que siguiera siendo la misma aplicación (un PID reciclado apuntaba a otro
    /// proceso) y sin distinguir las apps del propio monitor.
    /// - Returns: `true` si la aplicación fue terminada.
    @discardableResult
    public func terminateApp(app: ConnectedApp) -> Bool {
        let running = NSRunningApplication(processIdentifier: app.pid)
        let allowed = ClientTerminationPolicy.canTerminate(
            pid: app.pid,
            recordedBundleID: app.bundleId,
            currentBundleID: running?.bundleIdentifier,
            currentName: running?.localizedName,
            isRunning: running != nil,
            ownBundleID: Bundle.main.bundleIdentifier
        )
        knownClientsSession.removeValue(forKey: app.pid)
        guard allowed, let running else { return false }
        running.terminate()
        self.connectedApps.removeAll(where: { $0.pid == app.pid })
        return true
    }
    
    /// Libera la memoria del servidor de inmediato usando el endpoint nativo POST /v1/memory/release (Splash 1.3.2+)
    /// o deteniendo el servidor si no está respondiendo.
    public func releaseMemoryNow() {
        guard isRunning else { return }
        memoryReliefNotice = "Memoria liberada manualmente por el usuario."
        
        let port = activePort
        Task {
            guard let url = URL(string: "http://127.0.0.1:\(port)/v1/memory/release") else {
                await MainActor.run { self.stopServer() }
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 2.0
            
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                    await MainActor.run {
                        self.memoryReliefNotice = "Pesos del modelo liberados de la memoria unificada (Caché preservada en Splash 1.3.2)."
                    }
                    return
                }
            } catch {
                // Fallback a detención segura si el servidor no soporta el endpoint nativo
            }
            
            await MainActor.run {
                self.stopServer()
            }
        }
    }
}

// MARK: - Centinela de Presión de Memoria del Kernel de macOS
extension SplashService: SystemMemoryPressureSentinelDelegate {
    public func memoryPressureDidChange(to level: SystemMemoryPressureLevel) {
        self.systemMemoryPressure = level
        
        guard autoReleaseOnMemoryPressure else { return }
        
        if level == .critical && isRunning {
            let queued = status?.scheduler?.queued ?? 0
            let prefilling = status?.scheduler?.prefilling ?? 0
            let decoding = status?.scheduler?.decoding ?? 0
            let isBusy = (queued + prefilling + decoding) > 0
            if !isBusy {
                print("⚠️ [SplashService] Presión de memoria del sistema CRÍTICA detectada y servidor inactivo. Liberando memoria...")
                self.memoryReliefNotice = Localization.shared.isSpanish
                    ? "El motor Splash fue puesto en reposo para proteger la memoria del sistema macOS."
                    : "The Splash engine was put to sleep to protect macOS system memory."
                NotificationService.shared.notifyMemoryPressureCritical()
                self.stopServer()
            } else {
                print("⚠️ [SplashService] Presión de memoria CRÍTICA detectada, pero hay operaciones en curso (prefilling: \(prefilling), decoding: \(decoding)).")
            }
        }
    }
}

