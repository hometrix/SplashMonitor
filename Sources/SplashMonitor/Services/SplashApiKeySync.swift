import Foundation

/// Sincroniza `SPLASH_API_KEY` de forma idempotente hacia perfiles de clientes (Hermes)
/// y el entorno de shell (`~/.config/splash/env` y `~/.zshrc`) para que los lanzamientos
/// desde Splash Monitor y desde cualquier terminal usen siempre la clave activa.
public enum SplashApiKeySync {
    private static let rcMarkerStart = "# >>> splash-monitor-env >>>"
    private static let rcMarkerEnd = "# <<< splash-monitor-env <<<"

    /// Inserta o actualiza una variable `KEY=VALUE` en un archivo `.env` sin alterar
    /// comentarios ni otras variables existentes.
    @discardableResult
    public static func upsertEnvVar(
        in fileURL: URL,
        key: String,
        value: String,
        createIfMissing: Bool = false
    ) -> Bool {
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: fileURL.path)
        if !exists && !createIfMissing {
            return false
        }

        let existingContent = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        var lines = existingContent.components(separatedBy: .newlines)
        if lines.last == "" && existingContent.hasSuffix("\n") {
            lines.removeLast()
        }

        let newLine = "\(key)=\(value)"
        var replaced = false
        for idx in lines.indices {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("\(key)=") || trimmed.hasPrefix("# \(key)=") || trimmed.hasPrefix("#\(key)=") {
                if !replaced {
                    lines[idx] = newLine
                    replaced = true
                }
            }
        }
        if !replaced {
            lines.append(newLine)
        }

        let updated = lines.joined(separator: "\n") + "\n"
        do {
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try updated.write(to: fileURL, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return true
        } catch {
            return false
        }
    }

    /// Actualiza `SPLASH_API_KEY` en `~/.hermes/profiles/splash-<port>/.env` si el perfil existe.
    @discardableResult
    public static func syncHermesProfileEnv(
        port: Int,
        apiKey: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let fm = FileManager.default
        let profileDir = homeDirectory
            .appendingPathComponent(".hermes/profiles/splash-\(port)")
        guard fm.fileExists(atPath: profileDir.path) else {
            return false
        }
        let envURL = profileDir.appendingPathComponent(".env")
        return upsertEnvVar(in: envURL, key: "SPLASH_API_KEY", value: apiKey, createIfMissing: true)
    }

    /// Escribe `~/.config/splash/env` con `export SPLASH_API_KEY=...` o `unset SPLASH_API_KEY`.
    @discardableResult
    public static func writeSplashShellEnv(
        apiKey: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let fm = FileManager.default
        let envDir = homeDirectory.appendingPathComponent(".config/splash")
        let envURL = envDir.appendingPathComponent("env")
        let escaped = apiKey
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let line = apiKey.isEmpty ? "unset SPLASH_API_KEY" : "export SPLASH_API_KEY=\"\(escaped)\""
        let content = """
        # Managed by Splash Monitor — do not edit manually
        \(line)
        """
        do {
            try fm.createDirectory(at: envDir, withIntermediateDirectories: true)
            try content.write(to: envURL, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: envURL.path)
            return true
        } catch {
            return false
        }
    }

    /// Asegura de forma idempotente que `~/.zshrc` cargue `~/.config/splash/env`.
    @discardableResult
    public static func ensureShellRcSourcesSplashEnv(
        rcURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".zshrc")
    ) -> Bool {
        let fm = FileManager.default
        let existing = (try? String(contentsOf: rcURL, encoding: .utf8)) ?? ""
        if existing.contains(rcMarkerStart) && existing.contains(".config/splash/env") {
            return true
        }
        let block = """
        \(rcMarkerStart)
        [ -f "$HOME/.config/splash/env" ] && source "$HOME/.config/splash/env"
        \(rcMarkerEnd)
        """
        let separator = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
        let updated = existing + separator + (existing.isEmpty ? "" : "\n") + block + "\n"
        do {
            try fm.createDirectory(at: rcURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try updated.write(to: rcURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    /// Extrae `--api-key "..."` de un script `start_splash.command` existente si se inició externamente.
    public static func parseApiKeyFromStartScript(_ content: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"--api-key\s+"([^"]*)""#) else {
            return nil
        }
        let range = NSRange(content.startIndex..<content.endIndex, in: content)
        guard let match = regex.firstMatch(in: content, range: range),
              let keyRange = Range(match.range(at: 1), in: content) else {
            return nil
        }
        return String(content[keyRange])
    }
}
