import SwiftUI
import AppKit

public struct ServerControlView: View {
    @ObservedObject var service: SplashService
    @ObservedObject var loc = Localization.shared
    @State private var portString: String = "8000"
    @State private var revealApiKey: Bool = false
    @State private var copiedApiKey: Bool = false
    @State private var isCustomModel: Bool = false
    @State private var customModelText: String = ""
    @State private var copiedMessage: String? = nil
    @State private var showOptimalAppliedBanner: Bool = false
    
    // Agent alert state
    @State private var showingAgentOfflineAlert: Bool = false
    @State private var showingAgentNotInstalledAlert: Bool = false
    @State private var showingLogsSheet: Bool = false
    @State private var pendingAgentName: String = ""
    @State private var pendingAgentCommand: String = ""
    
    public init(service: SplashService) {
        self.service = service
    }
    
    /// Error de validación del identificador personalizado (P-03).
    /// `nil` = válido o campo no utilizado. Misma regla que aplica el servicio.
    private var customModelError: String? {
        guard isCustomModel else { return nil }
        let value = customModelText.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            return tr(es: "Escribe un identificador owner/repo o owner/repo:variante.", en: "Enter an owner/repo or owner/repo:variant identifier.")
        }
        return ModelIDValidator.rejectionReason(value)
    }
    
    /// Error de validación de flags CLI adicionales (P-03).
    private var customFlagsError: String? {
        let (_, err) = ServerCLIValidator.validateAndTokenize(service.customServerFlags)
        return err
    }

    /// Modelo que se lanzaría con la selección actual.
    private var launchTargetModel: String {
        isCustomModel ? customModelText.trimmingCharacters(in: .whitespacesAndNewlines) : service.selectedModelForLaunch
    }

    /// Flags CLI guardados para el modelo seleccionado.
    private var modelFlagsBinding: Binding<String> {
        Binding(
            get: { service.modelServerFlags(for: launchTargetModel) },
            set: { service.setModelServerFlags($0, for: launchTargetModel) }
        )
    }

    /// Error de validación de los flags CLI del modelo seleccionado.
    private var modelFlagsError: String? {
        let (_, err) = ServerCLIValidator.validateAndTokenize(service.modelServerFlags(for: launchTargetModel))
        return err
    }
    
    public var body: some View {
        VStack(spacing: 12) {
            // 0. Dependency missing alert if needed
            if !service.isSplashInstalled {
                dependencyWarningBanner
            }
            
            // 1. Current Status Banner
            statusBannerView
            
            // 2. Model Selection & Launch Section (FEATURED)
            modelSelectionAndLaunchView
            
            // 2.5. Sampling Defaults (--sampling-default)
            samplingDefaultsView
            
            // 3. Coding Agents Launcher
            agentsLauncherView
            
            // 4. API Endpoints & Copy Helpers
            apiEndpointsView
        }
        .onAppear {
            portString = "\(service.activePort)"
        }
        .onChange(of: service.activePort) { newPort in
            portString = "\(newPort)"
        }
        .alert(
            tr(es: "Servidor Splash Apagado", en: "Splash Server Offline"),
            isPresented: $showingAgentOfflineAlert
        ) {
            Button(tr(es: "Arrancar Servidor Primero", en: "Start Server First")) {
                let targetModel = isCustomModel ? customModelText.trimmingCharacters(in: .whitespacesAndNewlines) : service.selectedModelForLaunch
                let targetPort = Int(portString) ?? service.activePort
                service.startServer(model: targetModel, port: targetPort)
            }
            Button(tr(es: "Cancelar", en: "Cancel"), role: .cancel) {}
        } message: {
            Text(tr(
                es: "Para conectar \(pendingAgentName), el servidor de inferencia local Splash debe estar activo. Arranca el servidor primero.",
                en: "To connect \(pendingAgentName), the local Splash inference server must be running. Start the server first."
            ))
        }
        .alert(
            tr(es: "\(pendingAgentName) No Encontrado", en: "\(pendingAgentName) Not Found"),
            isPresented: $showingAgentNotInstalledAlert
        ) {
            Button(tr(es: "Abrir Guía de Instalación", en: "Open Installation Guide")) {
                let url = service.agentInstallURL(agent: pendingAgentCommand)
                NSWorkspace.shared.open(url)
            }
            Button(tr(es: pendingAgentCommand == "claude-cowork" ? "Abrir Claude de Todos Modos" : (pendingAgentCommand == "chatgpt" ? "Abrir ChatGPT de Todos Modos" : (pendingAgentCommand == "dsh" ? "Abrir DeepSeek Harness de Todos Modos" : "Lanzar en Terminal de Todos Modos")),
                      en: pendingAgentCommand == "claude-cowork" ? "Open Claude Anyway" : (pendingAgentCommand == "chatgpt" ? "Open ChatGPT Anyway" : (pendingAgentCommand == "dsh" ? "Open DeepSeek Harness Anyway" : "Launch in Terminal Anyway")))) {
                service.launchAgent(agent: pendingAgentCommand)
            }
            Button(tr(es: "Cancelar", en: "Cancel"), role: .cancel) {}
        } message: {
            Text(tr(
                es: pendingAgentCommand == "claude-cowork" ? "No se detectó la aplicación Claude for Mac en tu sistema (/Applications/Claude.app). Puedes descargarla desde la web oficial de Claude." : (pendingAgentCommand == "chatgpt" ? "No se detectó la aplicación ChatGPT for Mac en tu sistema (/Applications/ChatGPT.app). Puedes descargarla desde la web oficial de OpenAI." : (pendingAgentCommand == "dsh" ? "No se detectó la aplicación DeepSeek Harness (/Applications/DeepSeek Harness.app) ni el binario 'dsh' en tu sistema. Puedes descargar la app oficial o instalar el CLI con 'npm i -g @deepseek-ai/dsh'." : "No se detectó el comando '\(pendingAgentCommand)' en tu sistema. Puedes instalarlo siguiendo la guía oficial.")),
                en: pendingAgentCommand == "claude-cowork" ? "Claude for Mac application was not detected on your system (/Applications/Claude.app). You can download it from the official Claude website." : (pendingAgentCommand == "chatgpt" ? "ChatGPT for Mac application was not detected on your system (/Applications/ChatGPT.app). You can download it from the official OpenAI website." : (pendingAgentCommand == "dsh" ? "DeepSeek Harness app (/Applications/DeepSeek Harness.app) or binary 'dsh' was not detected on your system. You can download the official app or install the CLI via 'npm i -g @deepseek-ai/dsh'." : "Command '\(pendingAgentCommand)' was not detected on your system. You can install it following the official guide."))
            ))
        }
        .alert(
            item: $service.portConflict
        ) { conflict in
            Alert(
                title: Text(tr(es: "⚠️ Puerto \(conflict.port) en Uso", en: "⚠️ Port \(conflict.port) In Use")),
                message: Text(tr(
                    es: "El proceso '\(conflict.processName)' (PID \(conflict.pid)) está utilizando el puerto \(conflict.port).\n\n¿Deseas cambiar al puerto libre sugerido \(conflict.suggestedPort) o liberar el puerto \(conflict.port)?",
                    en: "Process '\(conflict.processName)' (PID \(conflict.pid)) is currently using port \(conflict.port).\n\nWould you like to switch to suggested free port \(conflict.suggestedPort) or free port \(conflict.port)?"
                )),
                primaryButton: .default(Text(tr(es: "Usar puerto \(conflict.suggestedPort)", en: "Use port \(conflict.suggestedPort)"))) {
                    portString = "\(conflict.suggestedPort)"
                    service.useSuggestedPort(conflict.suggestedPort)
                },
                secondaryButton: .destructive(Text(tr(es: "Liberar puerto \(conflict.port)", en: "Free port \(conflict.port)"))) {
                    service.resolvePortConflict(killProcess: true)
                }
            )
        }
        .alert(
            tr(es: "Configurar tu shell", en: "Configure your shell"),
            isPresented: Binding(
                get: { service.pendingShellConfigPort != nil },
                set: { presented in
                    if !presented { service.pendingShellConfigPort = nil }
                }
            )
        ) {
            Button(tr(es: "Permitir y configurar", en: "Allow and configure")) {
                service.resolveShellConfigPrompt(allow: true)
            }
            Button(tr(es: "No, gracias", en: "No thanks"), role: .cancel) {
                service.resolveShellConfigPrompt(allow: false)
            }
        } message: {
            Text(tr(
                es: "Splash Monitor puede añadir una línea a tu ~/.zshrc para que los agentes lanzados desde una terminal hereden el puerto \(service.pendingShellConfigPort ?? service.activePort). Escribirá en tu configuración personal; podrás deshacerlo desde Configuración. El fichero ~/.splash_monitor_env se escribe siempre.",
                en: "Splash Monitor can add a line to your ~/.zshrc so agents launched from a terminal inherit port \(service.pendingShellConfigPort ?? service.activePort). This writes to your personal configuration; you can undo it from Settings. The ~/.splash_monitor_env file is always written."
            ))
        }
        .sheet(isPresented: $showingLogsSheet) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(tr(es: "Registros del Servidor Splash", en: "Splash Server Logs"), systemImage: "terminal.fill")
                        .font(.system(size: 13, weight: .bold))
                    Spacer()
                    Button(tr(es: "Cerrar", en: "Close")) {
                        showingLogsSheet = false
                    }
                    .buttonStyle(.bordered)
                }
                
                let logs = service.readRecentServerLogs(lines: 100)
                ScrollView {
                    Text(logs.isEmpty ? tr(es: "No hay registros disponibles aún.", en: "No logs available yet.") : logs)
                        .font(.system(size: 10, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color(nsColor: .textBackgroundColor))
                        .cornerRadius(6)
                }
                .frame(minHeight: 280, maxHeight: 420)
            }
            .padding(16)
            .frame(width: 580)
        }
    }
    
    // MARK: - 0. Dependency Warning Banner
    private var dependencyWarningBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .font(.system(size: 14))
            
            VStack(alignment: .leading, spacing: 1) {
                Text(tr(es: "Splash CLI no está instalado en este Mac", en: "Splash CLI is not installed on this Mac"))
                    .font(.system(size: 11, weight: .bold))
                Text("brew install incoai/tap/splash")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            
            Spacer()
            
            Button {
                service.installSplashDependency()
            } label: {
                Text(tr(es: "Instalar Ahora", en: "Install Now"))
                    .font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(8)
        .background(Color.orange.opacity(0.15))
        .cornerRadius(8)
    }
    
    // MARK: - 1. Status Banner
    private var statusBannerView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle()
                    .fill(service.isRunning ? Color.green : Color.red)
                    .frame(width: 9, height: 9)
                
                Text(service.isRunning ? tr(es: "Servidor Splash Activo", en: "Splash Server Active") : tr(es: "Servidor Splash Detenido", en: "Splash Server Stopped"))
                    .font(.system(size: 12, weight: .bold))
                
                Spacer()
                
                if let pid = service.activePid {
                    Text("PID: \(pid)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }
            
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr(es: "Modelo en Ejecución", en: "Running Model"))
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    Text(service.isRunning ? service.activeModel : tr(es: "Ninguno (servidor apagado)", en: "None (server stopped)"))
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                
                Spacer()
                
                VStack(alignment: .trailing, spacing: 2) {
                    Text(tr(es: "Puerto Activo", en: "Active Port"))
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    HStack(spacing: 4) {
                        Text("\(service.activePort)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        if service.listenOnAllInterfaces, let ip = service.localNetworkIP {
                            Text("(LAN: \(ip))")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundColor(.blue)
                        }
                    }
                }
            }
            
            if service.isRunning {
                HStack(spacing: 8) {
                    Button(role: .destructive) {
                        service.stopServer()
                    } label: {
                        Label(tr(es: "Detener Servidor", en: "Stop Server"), systemImage: "stop.fill")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    
                    Button {
                        service.switchModel(to: service.activeModel)
                    } label: {
                        Label(tr(es: "Reiniciar", en: "Restart"), systemImage: "arrow.clockwise")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(service.isStartingServer)
                    
                    Button {
                        if let url = URL(string: "http://127.0.0.1:\(service.activePort)") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("WebUI", systemImage: "safari")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    
                    if let vision = service.status?.vision {
                        HStack(spacing: 4) {
                            Image(systemName: vision ? "eye.fill" : "doc.text.fill")
                                .font(.system(size: 9))
                            Text(vision ? tr(es: "Visión Activa", en: "Vision Active") : tr(es: "Solo Texto", en: "Text Only"))
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(vision ? Color.purple.opacity(0.15) : Color.orange.opacity(0.15))
                        .foregroundColor(vision ? .purple : .orange)
                        .cornerRadius(4)
                        .help(vision
                            ? tr(es: "El modelo soporta modalidades de visión (imágenes y PDF).", en: "Model supports vision modalities (images and PDF).")
                            : tr(es: "El modelo está corriendo en modo solo texto/código (--language-only).", en: "Model is running in text/code only mode (--language-only)."))
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(8)
    }
    
    // MARK: - 2. Model Selection & Launch Section
    private var modelSelectionAndLaunchView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "cpu")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.accentColor)
                Text(service.isRunning ? tr(es: "Cambiar Modelo o Reiniciar", en: "Switch Model or Restart") : tr(es: "Arrancar Servidor con Modelo", en: "Start Server with Model"))
                    .font(.system(size: 11, weight: .semibold))
                
                Spacer()
                
                Button {
                    service.restoreOptimalProfile()
                    portString = "\(service.lastUsedPort)"
                    withAnimation {
                        showOptimalAppliedBanner = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                        withAnimation {
                            showOptimalAppliedBanner = false
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .foregroundColor(.orange)
                        Text(tr(es: "Perfil Óptimo", en: "Optimal Profile"))
                    }
                    .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(tr(
                    es: "Restaura la configuración recomendada de alto rendimiento para Apple M4 Max (64 GB): GDN BF16, Thinking 8K, Caché SSD, Contexto 128K, Puerto 8005 y LAN 0.0.0.0.",
                    en: "Restores high-performance recommended configuration for Apple M4 Max (64 GB): GDN BF16, Thinking 8K, SSD Cache, Context 128K, Port 8005, and LAN 0.0.0.0."
                ))
                
                Toggle(tr(es: "Personalizado", en: "Custom"), isOn: $isCustomModel)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 10))
            }
            
            if showOptimalAppliedBanner {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                        .font(.system(size: 11))
                    Text(tr(
                        es: "¡Perfil óptimo M4 Max (64 GB) restaurado: Puerto 8005, GDN BF16, Thinking 8K, Ctx 128K, Caché SSD!",
                        en: "Optimal M4 Max (64 GB) profile restored: Port 8005, GDN BF16, Thinking 8K, Ctx 128K, SSD Cache!"
                    ))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.green)
                    Spacer()
                }
                .padding(6)
                .background(Color.green.opacity(0.12))
                .cornerRadius(6)
                .transition(.opacity)
            }
            
            if isCustomModel {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr(es: "Identificador de Hugging Face (owner/repo):", en: "Hugging Face Identifier (owner/repo):"))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    TextField(tr(es: "ej. mlx-community/Qwen3.8-27B-4bit", en: "e.g. mlx-community/Qwen3.8-27B-4bit"), text: $customModelText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    
                    // P-03: aviso inmediato; el botón de arranque queda bloqueado mientras
                    // el identificador no sea válido, así el usuario no descubre el error
                    // después de intentar arrancar el motor.
                    if let error = customModelError {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                            Text(error)
                                .font(.system(size: 10))
                        }
                        .foregroundColor(.orange)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr(es: "Selecciona el modelo para la inferencia:", en: "Select model for inference:"))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    
                    if service.installedModels.isEmpty {
                        HStack {
                            Text(tr(es: "No hay modelos instalados.", en: "No models installed."))
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(tr(es: "Usa la pestaña 'Modelos' para descargar", en: "Use 'Models' tab to download"))
                                .font(.system(size: 9))
                                .foregroundColor(.orange)
                        }
                        .padding(6)
                        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.15))
                        .cornerRadius(6)
                    } else {
                        Picker("", selection: $service.selectedModelForLaunch) {
                            ForEach(service.installedModels) { model in
                                HStack {
                                    Text(model.shortName)
                                    Text("(\(model.formattedSize))")
                                        .foregroundColor(.secondary)
                                }
                                .tag(model.repoId)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                }
            }
            
            // Configuration Rows: Row 1 (Network & Port) & Row 2 (Inference Options & Action)
            VStack(spacing: 9) {
                // Fila 1: Puerto y Configuración de Red / Host
                HStack(spacing: 8) {
                    Text(tr(es: "Puerto:", en: "Port:"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                    
                    TextField("8000", text: $portString)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 65)
                    
                    Button {
                        let suggested = service.findSuggestedFreePort()
                        portString = "\(suggested)"
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                            Text(tr(es: "Sugerir libre", en: "Suggest free"))
                                .lineLimit(1)
                        }
                        .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(.blue)
                    .fixedSize()
                    .help(tr(es: "Escanear y sugerir automáticamente un puerto libre en tu sistema", en: "Scan and automatically suggest a free port on your system"))
                    
                    if let p = Int(portString) {
                        if service.isPortListening(port: p) && (!service.isRunning || p != service.activePort) {
                            HStack(spacing: 3) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .font(.system(size: 9))
                                    .foregroundColor(.orange)
                                Text(tr(es: "En uso", en: "In use"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.orange)
                                    .lineLimit(1)
                            }
                            .fixedSize()
                        } else {
                            HStack(spacing: 3) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 9))
                                    .foregroundColor(.green)
                                Text(tr(es: "Libre", en: "Free"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.green)
                                    .lineLimit(1)
                            }
                            .fixedSize()
                        }
                    }
                    
                    Spacer()
                    
                    // Selector de Host / Red (127.0.0.1 vs 0.0.0.0)
                    Menu {
                        Button {
                            service.listenOnAllInterfaces = false
                        } label: {
                            HStack {
                                Text("127.0.0.1 (Localhost)")
                                if !service.listenOnAllInterfaces {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        Button {
                            service.listenOnAllInterfaces = true
                        } label: {
                            HStack {
                                let label = service.localNetworkIP != nil
                                    ? tr(es: "0.0.0.0 (Acceso LAN: \(service.localNetworkIP!))", en: "0.0.0.0 (LAN: \(service.localNetworkIP!))")
                                    : tr(es: "0.0.0.0 (Acceso LAN)", en: "0.0.0.0 (LAN Access)")
                                Text(label)
                                if service.listenOnAllInterfaces {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: service.listenOnAllInterfaces ? "network" : "lock.laptopcomputer")
                                .font(.system(size: 10))
                                .foregroundColor(service.listenOnAllInterfaces ? .blue : .secondary)
                            let hostText: String = {
                                if service.listenOnAllInterfaces {
                                    if let ip = service.localNetworkIP {
                                        return "0.0.0.0 (\(ip))"
                                    }
                                    return "0.0.0.0 (LAN)"
                                }
                                return "127.0.0.1 (Localhost)"
                            }()
                            Text(hostText)
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.08))
                        .cornerRadius(5)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(tr(
                        es: "127.0.0.1 solo acepta conexiones en este Mac. 0.0.0.0 expone el servidor a tu red local (LAN) para que otros equipos puedan conectarse.",
                        en: "127.0.0.1 only accepts connections from this Mac. 0.0.0.0 exposes the server to your local network (LAN) for other devices to connect."
                    ))
                }
                
                // Fila 2: Modalidad, Contexto Máximo y Botón de Acción Principal
                HStack(spacing: 8) {
                    // Selector de Contexto Máximo (--max-context)
                    Menu {
                        Button {
                            service.maxContext = "auto"
                        } label: {
                            HStack {
                                Text(tr(es: "Automático (por memoria)", en: "Auto (by memory)"))
                                if service.maxContext == "auto" {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        Divider()
                        ForEach(["16K", "32K", "64K", "128K", "256K", "512K", "1M"], id: \.self) { ctx in
                            Button {
                                service.maxContext = ctx
                            } label: {
                                HStack {
                                    Text(ctx == "1M" ? "1M tokens (YaRN)" : "\(ctx) tokens")
                                    if service.maxContext == ctx {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "brain.head.profile")
                                .font(.system(size: 10))
                                .foregroundColor(.purple)
                            Text(service.maxContext == "auto" ? "Ctx: Auto" : "Ctx: \(service.maxContext)")
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.08))
                        .cornerRadius(5)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(tr(
                        es: "Límite máximo de tokens de contexto (--max-context) para la inferencia de Splash.",
                        en: "Maximum context token limit (--max-context) for Splash inference."
                    ))
                    
                    Divider()
                        .frame(height: 14)
                    
                    // Selector de Modalidad (Visión vs Solo Texto / --language-only)
                    Menu {
                        Button {
                            service.languageOnly = false
                        } label: {
                            HStack {
                                Text(tr(es: "👁️ Visión + Texto (Normal)", en: "👁️ Vision + Text (Standard)"))
                                if !service.languageOnly {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        Button {
                            service.languageOnly = true
                        } label: {
                            HStack {
                                Text(tr(es: "📝 Solo Texto / Código (--language-only)", en: "📝 Text / Code Only (--language-only)"))
                                if service.languageOnly {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: service.languageOnly ? "doc.text" : "eye")
                                .font(.system(size: 10))
                                .foregroundColor(service.languageOnly ? .orange : .teal)
                            Text(service.languageOnly ? tr(es: "Solo Texto", en: "Text Only") : tr(es: "Visión", en: "Vision"))
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.08))
                        .cornerRadius(5)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(tr(
                        es: "Configura si Splash debe inicializar soporte multimodal de imágenes o modo solo texto (--language-only, requerido para modelos Coder sin proyector mmproj).",
                        en: "Configures whether Splash should initialize multimodal image support or text-only mode (--language-only, required for Coder models without mmproj projectors)."
                    ))
                    
                    Divider()
                        .frame(height: 14)
                    
                    // Selector de Liberación de Memoria por Inactividad (--idle-release)
                    Menu {
                        ForEach([
                            ("1m", tr(es: "1 min (Ahorro rápido)", en: "1 min (Fast saving)")),
                            ("2m", tr(es: "2 min (Agresivo)", en: "2 min (Aggressive)")),
                            ("5m", tr(es: "5 min (Equilibrado)", en: "5 min (Balanced)")),
                            ("10m", tr(es: "10 min (Por defecto)", en: "10 min (Default)")),
                            ("30m", tr(es: "30 min (Extendido)", en: "30 min (Extended)")),
                            ("off", tr(es: "Desactivado (Siempre en RAM)", en: "Disabled (Always in RAM)"))
                        ], id: \.0) { item in
                            Button {
                                service.idleRelease = item.0
                            } label: {
                                HStack {
                                    Text(item.1)
                                    if service.idleRelease == item.0 {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "timer")
                                .font(.system(size: 10))
                                .foregroundColor(.cyan)
                            Text(tr(es: "Reposo: \(service.idleRelease)", en: "Idle: \(service.idleRelease)"))
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.08))
                        .cornerRadius(5)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(tr(
                        es: "Tiempo de inactividad antes de desvincular y liberar la memoria unificada de Metal (--idle-release). Cuando llega una nueva consulta, Splash recarga los pesos al vuelo.",
                        en: "Idle time before unwiring and releasing Metal unified memory weights (--idle-release). Weights are restored automatically on incoming requests."
                    ))
                    
                    Divider()
                        .frame(height: 14)
                    
                    // Selector de Límite de Memoria (--max-memory)
                    Menu {
                        Button {
                            service.maxMemory = "auto"
                        } label: {
                            HStack {
                                Text(tr(es: "Automático (sin límite)", en: "Auto (unlimited)"))
                                if service.maxMemory == "auto" {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        Divider()
                        ForEach(["16G", "24G", "28G", "32G", "40G", "48G", "64G"], id: \.self) { mem in
                            Button {
                                service.maxMemory = mem
                            } label: {
                                HStack {
                                    Text("\(mem) Metal")
                                    if service.maxMemory == mem {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "memorychip")
                                .font(.system(size: 10))
                                .foregroundColor(.indigo)
                            Text(service.maxMemory == "auto" ? "RAM: Auto" : "RAM: \(service.maxMemory)")
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.08))
                        .cornerRadius(5)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(tr(
                        es: "Presupuesto máximo de memoria Metal (--max-memory) para evitar acaparar toda la memoria unificada del Mac.",
                        en: "Maximum Metal memory budget (--max-memory) to prevent hogging all unified memory."
                    ))
                    
                    Spacer()
                    
                    let targetModel = isCustomModel ? customModelText.trimmingCharacters(in: .whitespacesAndNewlines) : service.selectedModelForLaunch
                    let targetPort = Int(portString) ?? service.activePort
                    let isSameAsActive = (targetModel == service.activeModel && service.isRunning)
                    
                    if service.isStartingServer {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(tr(es: "Iniciando Servidor...", en: "Starting Server..."))
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.green.opacity(0.15))
                        .cornerRadius(6)
                        .fixedSize()
                    } else if service.isRunning {
                        if isSameAsActive {
                            Button {
                                service.switchModel(to: targetModel)
                            } label: {
                                Label(tr(es: "Reiniciar", en: "Restart"), systemImage: "arrow.clockwise")
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            .fixedSize()
                        } else {
                            Button {
                                service.startServer(model: targetModel, port: targetPort)
                            } label: {
                                Label(tr(es: "Cambiar Modelo", en: "Switch Model"), systemImage: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 11, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.purple)
                            .controlSize(.regular)
                            .disabled(targetModel.isEmpty || customModelError != nil || customFlagsError != nil || modelFlagsError != nil)
                            .fixedSize()
                        }
                    } else {
                        Button {
                            service.startServer(model: targetModel, port: targetPort)
                        } label: {
                            Label(tr(es: "Arrancar Servidor", en: "Start Server"), systemImage: "play.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.regular)
                        .disabled(targetModel.isEmpty || customFlagsError != nil || modelFlagsError != nil)
                        .fixedSize()
                    }
                }
            }
            
            // Fila 3: Optimizaciones Splash 1.3.2+ / 1.8+ / 1.9+ (divididas en 2 filas para evitar desbordamiento horizontal)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                // Selector de Formato de Estado Recurrente GDN (--state-format)
                Menu {
                    Button {
                        service.stateFormat = "fp32"
                    } label: {
                        HStack {
                            Text(tr(es: "FP32 (Estándar, máxima fidelidad)", en: "FP32 (Standard, maximum fidelity)"))
                            if service.stateFormat == "fp32" {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        service.stateFormat = "bf16"
                    } label: {
                        HStack {
                            Text(tr(es: "BF16 (-50% RAM en estados GDN)", en: "BF16 (-50% RAM in GDN states)"))
                            if service.stateFormat == "bf16" {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                            .foregroundColor(.pink)
                        Text(service.stateFormat.uppercased() == "BF16" ? "GDN: BF16 (-50%)" : "GDN: FP32")
                            .font(.system(size: 10, design: .monospaced))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(5)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr(
                    es: "Formato de almacenamiento para los estados recurrentes GDN (--state-format). BF16 reduce a la mitad el tamaño del estado en RAM (de 153 MiB a 81 MiB en 27B) manteniendo el cálculo en FP32.",
                    en: "Storage format for GDN recurrent states (--state-format). BF16 halves state memory in RAM (from 153 to 81 MiB on 27B) while keeping computation in FP32."
                ))
                
                Divider()
                    .frame(height: 14)
                
                // Selector de Presupuesto de Razonamiento (--thinking-token-budget)
                Menu {
                    Button {
                        service.thinkingTokenBudget = "auto"
                    } label: {
                        HStack {
                            Text(tr(es: "Ilimitado (Sin tope)", en: "Uncapped (No limit)"))
                            if service.thinkingTokenBudget == "auto" {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Divider()
                    ForEach(["2K", "4K", "8K", "16K", "32K"], id: \.self) { budget in
                        Button {
                            service.thinkingTokenBudget = budget
                        } label: {
                            HStack {
                                Text("\(budget) tokens")
                                if service.thinkingTokenBudget == budget {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        service.thinkingTokenBudget = "off"
                    } label: {
                        HStack {
                            Text(tr(es: "Desactivado (-1)", en: "Disabled (-1)"))
                            if service.thinkingTokenBudget == "off" {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "lightbulb")
                            .font(.system(size: 10))
                            .foregroundColor(.yellow)
                        Text(service.thinkingTokenBudget == "auto" ? "Thinking: Auto" : (service.thinkingTokenBudget == "off" ? "Thinking: Off" : "Thinking: \(service.thinkingTokenBudget)"))
                            .font(.system(size: 10, design: .monospaced))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(5)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr(
                    es: "Presupuesto máximo de tokens de razonamiento / pensamiento (--thinking-token-budget) para modelos con cadena de pensamiento.",
                    en: "Maximum reasoning / thinking token budget (--thinking-token-budget) for chain-of-thought models."
                ))
                
                Divider()
                    .frame(height: 14)

                // Selector Formato KV Cache (--kv-format)
                Menu {
                    ForEach(["auto", "nvfp4", "int8", "bf16", "q4_gs32_zpf16"], id: \.self) { fmt in
                        Button {
                            service.kvFormat = fmt
                        } label: {
                            HStack {
                                Text(
                                    fmt == "nvfp4"
                                        ? "NVFP4 (Qwen4 Nativo)"
                                        : (fmt == "q4_gs32_zpf16" ? "Q4_GS32_ZPF16 (Muse Glimmer)" : fmt.uppercased())
                                )
                                if service.kvFormat.lowercased() == fmt { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "memorychip")
                            .font(.system(size: 10))
                            .foregroundColor(service.kvFormat == "nvfp4" ? .cyan : .secondary)
                        Text("KV: \(service.kvFormat.uppercased())")
                            .font(.system(size: 10, design: .monospaced))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(5)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr(
                    es: "Formato de cuantización del KV Cache (--kv-format). NVFP4 es nativo para Qwen4 QSA y reduce la RAM de contexto a la mitad.",
                    en: "KV Cache quantization format (--kv-format). NVFP4 is native to Qwen4 QSA and halves context memory."
                ))

                Divider()
                    .frame(height: 14)

                // Selector Esfuerzo de Razonamiento (--default-reasoning-effort)
                Menu {
                    ForEach(["auto", "low", "high", "xhigh", "none"], id: \.self) { effort in
                        Button {
                            service.defaultReasoningEffort = effort
                        } label: {
                            HStack {
                                Text(effort == "low" ? "Low (Óptimo)" : effort.capitalized)
                                if service.defaultReasoningEffort.lowercased() == effort { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "brain")
                            .font(.system(size: 10))
                            .foregroundColor(service.defaultReasoningEffort == "low" ? .green : .secondary)
                        Text("Effort: \(service.defaultReasoningEffort.capitalized)")
                            .font(.system(size: 10, design: .monospaced))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(5)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr(
                    es: "Esfuerzo de razonamiento por defecto (--default-reasoning-effort). 'Low' equilibra precisión en agentes sin la verbosidad extrema de 'High/XHigh'.",
                    en: "Default reasoning effort (--default-reasoning-effort). 'Low' balances agent accuracy without the extreme verbosity of 'High/XHigh'."
                ))

                Divider()
                    Spacer()
                }

                HStack(spacing: 8) {
                    // Toggle Caché SSD Persistente (--persistent-cache)
                    Toggle(isOn: $service.persistentCache) {
                    HStack(spacing: 4) {
                        Image(systemName: service.persistentCache ? "internaldrive.fill" : "internaldrive")
                            .font(.system(size: 10))
                            .foregroundColor(service.persistentCache ? .green : .secondary)
                        Text(tr(es: "Caché SSD Persistente", en: "Persistent SSD Cache"))
                            .font(.system(size: 10))
                    }
                }
                .toggleStyle(.checkbox)
                .help(tr(
                    es: "Mantiene la caché de prefijos en SSD a través de reinicios (--persistent-cache). En Splash 1.3.2+ la caché SSD viene activada en modo 'auto' y se adapta al disco.",
                    en: "Keeps prefix cache on SSD across restarts (--persistent-cache). In Splash 1.3.2+ SSD cache is on by default in 'auto' mode and adjusts to disk space."
                ))
                
                Divider()
                    .frame(height: 14)
                
                // Selector de Verificación de Borrador MoE (--verify-rows)
                Menu {
                    Button {
                        service.verifyRows = "auto"
                    } label: {
                        HStack {
                            Text(tr(es: "Auto (Adaptativa, +13–42% vel)", en: "Auto (Adaptive, +13–42% speed)"))
                            if service.verifyRows == "auto" {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Button {
                        service.verifyRows = "all"
                    } label: {
                        HStack {
                            Text(tr(es: "All (Todas las filas, Determinista)", en: "All (All rows, Deterministic)"))
                            if service.verifyRows == "all" {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "gauge.with.needle")
                            .font(.system(size: 10))
                            .foregroundColor(.indigo)
                        Text(service.verifyRows == "all" ? "Verify: All" : "Verify: Auto")
                            .font(.system(size: 10, design: .monospaced))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(5)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr(
                    es: "Verificación de tokens de borrador especulativos (--verify-rows). 'auto' adapta la verificación aumentando la velocidad de decodificación. 'all' verifica todas las filas para determinismo.",
                    en: "Speculative draft verification mode (--verify-rows). 'auto' adapts verification boosting decode speed. 'all' verifies all rows for determinism."
                ))

                Divider()
                    .frame(height: 14)

                // Selector Activaciones (--activations, Splash 1.9.2+)
                Menu {
                    ForEach(["auto", "bf16"], id: \.self) { mode in
                        Button {
                            service.activations = mode
                        } label: {
                            HStack {
                                Text(mode == "auto" ? tr(es: "Auto (INT8 en M5+)", en: "Auto (INT8 on M5+)") : "BF16")
                                if service.activations.lowercased() == mode { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.circle")
                            .font(.system(size: 10))
                            .foregroundColor(service.activations == "bf16" ? .orange : .secondary)
                        Text("Act: \(service.activations.uppercased())")
                            .font(.system(size: 10, design: .monospaced))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(5)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr(
                    es: "Precisión de activaciones (--activations, Splash 1.9.2+). 'auto' acelera prefill en M5+; 'bf16' fuerza precisión completa.",
                    en: "Activation precision (--activations, Splash 1.9.2+). 'auto' speeds up prefill on M5+; 'bf16' forces full precision."
                ))

                Divider()
                    .frame(height: 14)

                // Selector Caché de Expertos en macOS (--expert-file-cache, Splash 1.9.1+)
                Menu {
                    ForEach(["off", "on"], id: \.self) { mode in
                        Button {
                            service.expertFileCache = mode
                        } label: {
                            HStack {
                                Text(mode == "on" ? tr(es: "On (Caché macOS)", en: "On (macOS File Cache)") : "Off")
                                if service.expertFileCache.lowercased() == mode { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "internaldrive")
                            .font(.system(size: 10))
                            .foregroundColor(service.expertFileCache == "on" ? .green : .secondary)
                        Text("ExpCache: \(service.expertFileCache.uppercased())")
                            .font(.system(size: 10, design: .monospaced))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08))
                    .cornerRadius(5)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr(
                    es: "Caché de archivos de macOS para expertos en streaming (--expert-file-cache, Splash 1.9.1+).",
                    en: "macOS file cache for streamed experts (--expert-file-cache, Splash 1.9.1+)."
                ))
                
                Spacer()
                }
            }
            .padding(.top, 2)
            
            // Flags CLI adicionales (ej. --no-webui --max-cache-disk 50GB)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "terminal")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    Text(tr(es: "Flags CLI adicionales (todos los modelos):", en: "Additional CLI flags (all models):"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                    Spacer()
                    if let err = customFlagsError {
                        Text(err)
                            .font(.system(size: 9))
                            .foregroundColor(.red)
                            .lineLimit(1)
                    }
                }
                
                TextField(
                    tr(es: "Ej: --no-webui --max-cache-disk 50GB", en: "e.g. --no-webui --max-cache-disk 50GB"),
                    text: $service.customServerFlags
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 10, design: .monospaced))
                .help(tr(
                    es: "Flags y opciones adicionales que se pasan directamente al final del comando 'splash serve'.",
                    en: "Additional flags and options passed directly at the end of the 'splash serve' command."
                ))
            }
            .padding(.top, 2)
            
            // Flags CLI del modelo seleccionado (ej. --model-dir, --mmproj, --draft-model)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                    Text(tr(es: "Flags CLI de este modelo:", en: "CLI flags for this model:"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                    Text(launchTargetModel)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if let err = modelFlagsError {
                        Text(err)
                            .font(.system(size: 9))
                            .foregroundColor(.red)
                            .lineLimit(1)
                    }
                }
                
                TextField(
                    tr(es: "Ej: --model-dir /ruta/modelo.gguf --mmproj /ruta/mmproj.gguf", en: "e.g. --model-dir /path/model.gguf --mmproj /path/mmproj.gguf"),
                    text: modelFlagsBinding
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 10, design: .monospaced))
                // Sin id válido los flags quedarían guardados bajo un id a medio escribir.
                .disabled(launchTargetModel.isEmpty || customModelError != nil)
                .help(tr(
                    es: "Se añaden después de los flags globales y solo al lanzar este modelo.",
                    en: "Appended after the global flags, only when launching this model."
                ))
            }
            .padding(.top, 2)
            
            // Background / Silent mode & logs options
            HStack {
                Toggle(isOn: $service.runInBackground) {
                    HStack(spacing: 4) {
                        Image(systemName: service.runInBackground ? "speaker.slash.fill" : "terminal")
                            .font(.system(size: 10))
                        Text(tr(es: "Ejecutar en silencio (segundo plano)", en: "Run silently in background"))
                            .font(.system(size: 11))
                    }
                }
                .toggleStyle(.checkbox)
                
                Spacer()
                
                Button {
                    showingLogsSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text.magnifyingglass")
                        Text(tr(es: "Ver Registros", en: "View Logs"))
                    }
                    .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .foregroundColor(.blue)
            }
            .padding(.top, 4)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(8)
        .onChange(of: portString) { newValue in
            guard let newPort = Int(newValue), newPort > 1024, newPort <= 65535 else { return }
            // If server is running on a different port, auto-restart on new port
            if service.isRunning && newPort != service.activePort {
                service.startServer(model: service.activeModel, port: newPort)
            }
        }
    }
    
    // MARK: - 2.5. Sampling Defaults (--sampling-default)
    private var samplingDefaultsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    tr(es: "Muestreo por Defecto (--sampling-default)", en: "Default Sampling (--sampling-default)"),
                    systemImage: "slider.horizontal.3"
                )
                .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(service.samplingPreset == SamplingPreset.automatic.rawValue
                     ? tr(es: "Automático (Splash)", en: "Automatic (Splash)")
                     : tr(es: "Activo al arrancar", en: "Active on launch"))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(service.samplingPreset == SamplingPreset.automatic.rawValue ? .secondary : .cyan)
            }

            // 1-click Presets
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(SamplingPreset.allCases.filter { $0 != .custom }) { preset in
                        let isSelected = service.samplingPreset == preset.rawValue
                        Button {
                            service.applySamplingPreset(preset)
                        } label: {
                            Text(tr(es: preset.labelEs, en: preset.labelEn))
                                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(isSelected ? Color.cyan.opacity(0.22) : Color.secondary.opacity(0.1))
                                .foregroundColor(isSelected ? .cyan : .primary)
                                .cornerRadius(6)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(isSelected ? Color.cyan.opacity(0.6) : Color.clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Manual sliders (hidden only when Automatic is selected? Always editable so user can tweak!)
            VStack(spacing: 6) {
                samplingSliderRow(
                    title: "temperature",
                    value: Binding(
                        get: { service.samplingTemperature },
                        set: { service.samplingTemperature = $0; service.samplingPreset = SamplingPreset.custom.rawValue }
                    ),
                    range: 0...2,
                    step: 0.05,
                    format: "%.2f"
                )
                samplingSliderRow(
                    title: "top_p",
                    value: Binding(
                        get: { service.samplingTopP },
                        set: { service.samplingTopP = $0; service.samplingPreset = SamplingPreset.custom.rawValue }
                    ),
                    range: 0...1,
                    step: 0.05,
                    format: "%.2f"
                )
                HStack(spacing: 8) {
                    Text("top_k")
                        .font(.system(size: 10, design: .monospaced))
                        .frame(width: 110, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(service.samplingTopK) },
                            set: { service.samplingTopK = Int($0.rounded()); service.samplingPreset = SamplingPreset.custom.rawValue }
                        ),
                        in: 0...100,
                        step: 1
                    )
                    Text("\(service.samplingTopK)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .frame(width: 44, alignment: .trailing)
                }
                samplingSliderRow(
                    title: "min_p",
                    value: Binding(
                        get: { service.samplingMinP },
                        set: { service.samplingMinP = $0; service.samplingPreset = SamplingPreset.custom.rawValue }
                    ),
                    range: 0...0.5,
                    step: 0.01,
                    format: "%.2f"
                )
                samplingSliderRow(
                    title: "presence_penalty",
                    value: Binding(
                        get: { service.samplingPresencePenalty },
                        set: { service.samplingPresencePenalty = $0; service.samplingPreset = SamplingPreset.custom.rawValue }
                    ),
                    range: 0...2,
                    step: 0.1,
                    format: "%.1f"
                )
            }

            // API Key (--api-key) para proteger acceso LAN / remoto
            HStack(spacing: 6) {
                Label(tr(es: "API Key", en: "API Key"), systemImage: "key.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(service.serverApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .orange : .green)
                if revealApiKey {
                    TextField(
                        tr(es: "Opcional (recomendado en LAN/DuckDNS)", en: "Optional (recommended for LAN/DuckDNS)"),
                        text: $service.serverApiKey
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10, design: .monospaced))
                } else {
                    SecureField(
                        tr(es: "Opcional (recomendado en LAN/DuckDNS)", en: "Optional (recommended for LAN/DuckDNS)"),
                        text: $service.serverApiKey
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 10, design: .monospaced))
                }
                Button {
                    revealApiKey.toggle()
                } label: {
                    Image(systemName: revealApiKey ? "eye.slash" : "eye")
                        .font(.system(size: 10))
                }
                .buttonStyle(.borderless)
                .help(tr(es: "Mostrar u ocultar clave", en: "Show or hide key"))

                Button {
                    _ = service.generateAndSetApiKey()
                    copiedApiKey = false
                } label: {
                    Label(tr(es: "Generar", en: "Generate"), systemImage: "wand.and.stars")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(tr(es: "Generar API Key segura aleatoria", en: "Generate random secure API Key"))

                if !service.serverApiKey.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(service.serverApiKey, forType: .string)
                        copiedApiKey = true
                    } label: {
                        Image(systemName: copiedApiKey ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                            .foregroundColor(copiedApiKey ? .green : .primary)
                    }
                    .buttonStyle(.borderless)
                    .help(tr(es: "Copiar API Key", en: "Copy API Key"))

                    Button {
                        service.serverApiKey = ""
                        copiedApiKey = false
                    } label: {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(tr(es: "Quitar API Key", en: "Clear API Key"))
                }
            }

            HStack(spacing: 8) {
                Toggle(
                    tr(es: "Sincronizar SPLASH_API_KEY en terminal (~/.zshrc y Hermes)", en: "Sync SPLASH_API_KEY to terminal (~/.zshrc & Hermes)"),
                    isOn: $service.autoSyncShellEnv
                )
                .toggleStyle(.checkbox)
                .font(.system(size: 10))
                .foregroundColor(.secondary)

                Spacer()

                if service.hasPendingApiKeyChange {
                    Label(
                        tr(es: "Clave modificada: pulsa Apply & Restart", en: "Key changed: click Apply & Restart"),
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(.orange)
                }
            }

            if let warning = service.apiKeyLaunchWarning {
                Label(warning, systemImage: "exclamationmark.octagon.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.red)
            }

            // Preview + Apply button
            HStack(spacing: 8) {
                Text(service.currentSamplingValues?.cliString() ?? tr(es: "(Sin --sampling-default: usa valores del modelo)", en: "(No --sampling-default: uses model defaults)"))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.green)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer()
                Button {
                    let port = Int(portString) ?? service.activePort
                    service.startServer(model: launchTargetModel, port: port)
                } label: {
                    Text(service.isRunning
                         ? tr(es: "Aplicar y Reiniciar", en: "Apply & Restart")
                         : tr(es: "Aplicar y Arrancar", en: "Apply & Start"))
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(service.isStartingServer)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(8)
    }

    private func samplingSliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 10, design: .monospaced))
                .frame(width: 110, alignment: .leading)
            Slider(value: value, in: range, step: step)
            Text(String(format: format, value.wrappedValue))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .frame(width: 44, alignment: .trailing)
        }
    }

    // MARK: - 3. Coding Agents Launcher
    private var agentsLauncherView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(tr(es: "Conectar Agentes de Código", en: "Connect Coding Agents"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                
                Spacer()
                
                if !service.isRunning {
                    HStack(spacing: 3) {
                        Image(systemName: "info.circle")
                        Text(tr(es: "Servidor inactivo", en: "Server offline"))
                    }
                    .font(.system(size: 9))
                    .foregroundColor(.orange)
                }
            }
            
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                let port = service.activePort
                AgentButton(
                    name: "Claude Code",
                    icon: "brain.head.profile",
                    command: "claude",
                    copyCommand: "splash claude --port \(port)",
                    isInstalled: service.isAgentInstalled(agent: "claude"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando Claude copiado!", en: "Claude command copied!")) }
                ) {
                    handleAgentLaunch(name: "Claude Code", command: "claude")
                }
                
                AgentButton(
                    name: "Claude Cowork",
                    icon: "person.2.badge.gearshape",
                    command: "claude-cowork",
                    subtitle: "open -a Claude",
                    copyCommand: "ANTHROPIC_BASE_URL=\"http://127.0.0.1:\(port)\" ANTHROPIC_AUTH_TOKEN=\"splash\" open -a Claude",
                    isInstalled: service.isAgentInstalled(agent: "claude-cowork"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando Claude.app copiado!", en: "Claude.app command copied!")) }
                ) {
                    handleAgentLaunch(name: "Claude Cowork", command: "claude-cowork")
                }
                
                AgentButton(
                    name: "ChatGPT Desktop",
                    icon: "sparkles",
                    command: "chatgpt",
                    subtitle: "open -a ChatGPT",
                    copyCommand: "OPENAI_BASE_URL=\"http://127.0.0.1:\(port)/v1\" OPENAI_API_KEY=\"\(service.effectiveClientApiKey)\" open -a ChatGPT",
                    isInstalled: service.isAgentInstalled(agent: "chatgpt"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando ChatGPT copiado!", en: "ChatGPT command copied!")) }
                ) {
                    handleAgentLaunch(name: "ChatGPT Desktop", command: "chatgpt")
                }
                
                AgentButton(
                    name: "OpenCode",
                    icon: "chevron.left.forwardslash.chevron.right",
                    command: "opencode",
                    copyCommand: "\(service.runtimeClientApiKey.isEmpty ? "" : "SPLASH_API_KEY=\"\(service.runtimeClientApiKey)\" ")splash opencode --port \(port)",
                    isInstalled: service.isAgentInstalled(agent: "opencode"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando OpenCode copiado!", en: "OpenCode command copied!")) }
                ) {
                    handleAgentLaunch(name: "OpenCode", command: "opencode")
                }
                
                AgentButton(
                    name: "Codex",
                    icon: "terminal",
                    command: "codex",
                    copyCommand: "\(service.runtimeClientApiKey.isEmpty ? "" : "SPLASH_API_KEY=\"\(service.runtimeClientApiKey)\" ")splash codex --port \(port)",
                    isInstalled: service.isAgentInstalled(agent: "codex"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando Codex copiado!", en: "Codex command copied!")) }
                ) {
                    handleAgentLaunch(name: "Codex", command: "codex")
                }
                
                AgentButton(
                    name: "Hermes",
                    icon: "bolt.horizontal",
                    command: "hermes",
                    copyCommand: "\(service.runtimeClientApiKey.isEmpty ? "" : "SPLASH_API_KEY=\"\(service.runtimeClientApiKey)\" ")splash hermes --port \(port)",
                    isInstalled: service.isAgentInstalled(agent: "hermes"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando Hermes copiado!", en: "Hermes command copied!")) }
                ) {
                    handleAgentLaunch(name: "Hermes", command: "hermes")
                }
                
                AgentButton(
                    name: "Pi Agent",
                    icon: "character.cursor.ibeam",
                    command: "pi",
                    subtitle: "splash pi",
                    copyCommand: "\(service.runtimeClientApiKey.isEmpty ? "" : "SPLASH_API_KEY=\"\(service.runtimeClientApiKey)\" ")splash pi --port \(port)",
                    isInstalled: service.isAgentInstalled(agent: "pi"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando Pi copiado!", en: "Pi command copied!")) }
                ) {
                    handleAgentLaunch(name: "Pi Agent", command: "pi")
                }
                
                AgentButton(
                    name: "DeepSeek Harness",
                    icon: "cpu.fill",
                    command: "dsh",
                    subtitle: "OPENAI_BASE_URL=... dsh",
                    copyCommand: "OPENAI_BASE_URL=\"http://127.0.0.1:\(port)/v1\" OPENAI_API_KEY=\"\(service.effectiveClientApiKey)\" dsh web",
                    isInstalled: service.isAgentInstalled(agent: "dsh"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando dsh copiado!", en: "dsh command copied!")) }
                ) {
                    handleAgentLaunch(name: "DeepSeek Harness", command: "dsh")
                }
                
                AgentButton(
                    name: "Antigravity CLI",
                    icon: "terminal.fill",
                    command: "agy",
                    subtitle: "splash-agy",
                    copyCommand: "GEMINI_API_KEY=\"splash\" GOOGLE_GEMINI_BASE_URL=\"http://127.0.0.1:8006\" agy --settings '{\"modelProvider\":\"gemini\"}'",
                    isInstalled: service.isAgentInstalled(agent: "agy"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando agy copiado!", en: "agy command copied!")) }
                ) {
                    handleAgentLaunch(name: "Antigravity CLI", command: "agy")
                }
                
                AgentButton(
                    name: "Antigravity IDE",
                    icon: "hammer.fill",
                    command: "antigravity-ide",
                    subtitle: "open -a \"Antigravity IDE\"",
                    copyCommand: "GEMINI_API_KEY=\"splash\" GOOGLE_GEMINI_BASE_URL=\"http://127.0.0.1:8006\" open -a \"Antigravity IDE\"",
                    isInstalled: service.isAgentInstalled(agent: "antigravity-ide"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando Antigravity IDE copiado!", en: "Antigravity IDE command copied!")) }
                ) {
                    handleAgentLaunch(name: "Antigravity IDE", command: "antigravity-ide")
                }
                
                AgentButton(
                    name: "Antigravity 2.0",
                    icon: "app.badge.fill",
                    command: "antigravity-app",
                    subtitle: "open -a Antigravity",
                    copyCommand: "GEMINI_API_KEY=\"splash\" GOOGLE_GEMINI_BASE_URL=\"http://127.0.0.1:8006\" open -a Antigravity",
                    isInstalled: service.isAgentInstalled(agent: "antigravity-app"),
                    isServerRunning: service.isRunning,
                    onCopy: { cmd in copyToClipboard(cmd); showCopied(tr(es: "¡Comando Antigravity 2.0 copiado!", en: "Antigravity 2.0 command copied!")) }
                ) {
                    handleAgentLaunch(name: "Antigravity 2.0", command: "antigravity-app")
                }
            }
        }
    }
    
    private func handleAgentLaunch(name: String, command: String) {
        pendingAgentName = name
        pendingAgentCommand = command
        
        guard service.isRunning else {
            showingAgentOfflineAlert = true
            return
        }
        
        if !service.isAgentInstalled(agent: command) {
            showingAgentNotInstalledAlert = true
            return
        }
        
        service.launchAgent(agent: command)
    }
    
    // MARK: - 4. API Endpoints & Copy Helpers
    private var apiEndpointsView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(tr(es: "Endpoints de Integración", en: "Integration Endpoints"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                if let msg = copiedMessage {
                    Text(msg)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.green)
                        .transition(.opacity)
                }
            }
            
            HStack(spacing: 8) {
                Button {
                    let host = service.preferredHostOrIP
                    copyToClipboard("http://\(host):\(service.activePort)/v1")
                    showCopied(tr(es: "¡Copiado OpenAI URL!", en: "OpenAI URL copied!"))
                } label: {
                    Label(tr(es: "Copiar OpenAI URL", en: "Copy OpenAI URL"), systemImage: "doc.on.doc")
                        .font(.system(size: 10))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                
                Button {
                    let host = service.preferredHostOrIP
                    copyToClipboard("export OPENAI_BASE_URL=http://\(host):\(service.activePort)/v1\nexport ANTHROPIC_BASE_URL=http://\(host):\(service.activePort)")
                    showCopied(tr(es: "¡Copiado Env Vars!", en: "Env Vars copied!"))
                } label: {
                    Label(tr(es: "Copiar Env Vars", en: "Copy Env Vars"), systemImage: "terminal")
                        .font(.system(size: 10))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
    
    private func copyToClipboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
    
    private func showCopied(_ message: String) {
        withAnimation {
            copiedMessage = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation {
                if copiedMessage == message {
                    copiedMessage = nil
                }
            }
        }
    }
}

struct AgentButton: View {
    let name: String
    let icon: String
    let command: String
    var subtitle: String? = nil
    var copyCommand: String? = nil
    let isInstalled: Bool
    let isServerRunning: Bool
    var onCopy: ((String) -> Void)? = nil
    let action: () -> Void
    
    var body: some View {
        HStack(spacing: 6) {
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 11))
                        .foregroundColor(isServerRunning ? .accentColor : .secondary)
                    
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(name)
                                .font(.system(size: 11, weight: .medium))
                            
                            Circle()
                                .fill(isInstalled ? Color.green : Color.secondary.opacity(0.4))
                                .frame(width: 5, height: 5)
                        }
                        
                        Text(subtitle ?? "splash \(command)")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    
                    Spacer()
                    
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 9))
                        .foregroundColor(isServerRunning ? .secondary : .secondary.opacity(0.4))
                }
            }
            .buttonStyle(.plain)
            
            if let copyCmd = copyCommand, let onCopy = onCopy {
                Button {
                    onCopy(copyCmd)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
                .help(copyCmd)
            }
        }
        .padding(6)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(6)
        .opacity(isServerRunning ? 1.0 : 0.75)
    }
}
