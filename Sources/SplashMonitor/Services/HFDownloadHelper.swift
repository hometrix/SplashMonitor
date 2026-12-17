import Foundation

/// Utilidades para gestión del token de Hugging Face, detección de límites 429
/// y descarga dividida opcional (proxy para metadatos + CDN directo para pesos).
public enum HFDownloadHelper {

    /// Resuelve `HF_TOKEN` buscando en orden:
    /// 1. Variable de entorno `HF_TOKEN`
    /// 2. `~/.cache/huggingface/token`
    /// 3. `~/.zshrc` y `~/.zprofile` (para apps GUI de macOS que no cargan el shell)
    public static func resolveToken(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        if let envToken = environment["HF_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envToken.isEmpty {
            return envToken
        }

        let cacheTokenURL = homeDirectory.appendingPathComponent(".cache/huggingface/token")
        if let fileToken = try? String(contentsOf: cacheTokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !fileToken.isEmpty {
            return fileToken
        }

        for rcName in [".zshrc", ".zprofile"] {
            let rcURL = homeDirectory.appendingPathComponent(rcName)
            if let content = try? String(contentsOf: rcURL, encoding: .utf8),
               let parsed = extractTokenFromShellRC(content) {
                return parsed
            }
        }
        return nil
    }

    /// Extrae el último `HF_TOKEN` definido en un archivo shell (`.zshrc` / `.zprofile`).
    public static func extractTokenFromShellRC(_ content: String) -> String? {
        let pattern = #"(?:export\s+)?HF_TOKEN\s*=\s*["']?(hf_[A-Za-z0-9]+)["']?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(content.startIndex..<content.endIndex, in: content)
        let matches = regex.matches(in: content, range: range)
        guard let last = matches.last,
              let tokenRange = Range(last.range(at: 1), in: content) else {
            return nil
        }
        return String(content[tokenRange])
    }

    /// Guarda o elimina `~/.cache/huggingface/token` con permisos `0600`.
    @discardableResult
    public static func saveToken(
        _ rawToken: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let fm = FileManager.default
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheDir = homeDirectory.appendingPathComponent(".cache/huggingface")
        let tokenURL = cacheDir.appendingPathComponent("token")

        if token.isEmpty {
            if fm.fileExists(atPath: tokenURL.path) {
                return (try? fm.removeItem(at: tokenURL)) != nil
            }
            return true
        }

        do {
            try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try token.write(to: tokenURL, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenURL.path)
            return true
        } catch {
            return false
        }
    }

    /// Detecta si los logs de instalación indican un bloqueo temporal 429 de Hugging Face / CloudFront.
    public static func isRateLimitError(in logs: [String]) -> Bool {
        logs.contains { line in
            let lower = line.lowercased()
            return lower.contains("429 too many requests")
                || lower.contains("error from cloudfront")
                || lower.contains("http 429")
        }
    }

    /// Valida y sanitiza una URL de proxy opcional (`http`, `https`, `socks5`, `socks5h`).
    public static func sanitizedProxyURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ";|&$`'\"<>()\\"))
        guard trimmed.rangeOfCharacter(from: forbidden) == nil,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "socks5", "socks5h"].contains(scheme),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// Descarga archivos LFS de un repositorio resolviendo metadatos/URLs vía proxy
    /// y bajando los pesos directamente desde el CDN firmado sin pasar por el proxy.
    public static func downloadLFSBlobsWithSplitProxy(
        repoId: String,
        proxyURL: String,
        token: String?,
        hubDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub"),
        onLog: @escaping @Sendable (String) -> Void
    ) throws {
        let fm = FileManager.default
        let baseRepo = repoId.split(separator: ":", maxSplits: 1).first.map(String.init) ?? repoId
        let blobsDir = hubDirectory
            .appendingPathComponent("models--\(baseRepo.replacingOccurrences(of: "/", with: "--"))")
            .appendingPathComponent("blobs")
        try fm.createDirectory(at: blobsDir, withIntermediateDirectories: true)

        var metaArgs = ["-sSf", "-x", proxyURL]
        if let tok = token, !tok.isEmpty {
            metaArgs.append(contentsOf: ["-H", "Authorization: Bearer \(tok)"])
        }
        metaArgs.append("https://huggingface.co/api/models/\(baseRepo)?blobs=true")

        onLog("🌐 Consultando metadatos vía proxy...")
        let metaOutput = try runCurlCapture(arguments: metaArgs)
        guard let metaData = metaOutput.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: metaData) as? [String: Any],
              let siblings = json["siblings"] as? [[String: Any]] else {
            throw NSError(domain: "HFDownloadHelper", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No se pudieron leer los metadatos de \(baseRepo)."
            ])
        }

        let lfsItems: [(name: String, sha256: String, size: Int64)] = siblings.compactMap { item in
            guard let name = item["rfilename"] as? String,
                  let lfs = item["lfs"] as? [String: Any],
                  let sha256 = lfs["sha256"] as? String,
                  let sizeNum = lfs["size"] as? NSNumber else {
                return nil
            }
            return (name, sha256, sizeNum.int64Value)
        }

        onLog("📦 \(lfsItems.count) archivos de pesos detectados. Descargando directo desde CDN...")

        for (index, item) in lfsItems.enumerated() {
            let blobURL = blobsDir.appendingPathComponent(item.sha256)
            let partURL = blobsDir.appendingPathComponent("\(item.sha256).part")
            let currentSize = (try? fm.attributesOfItem(atPath: blobURL.path)[.size] as? NSNumber)?.int64Value

            if currentSize == item.size {
                onLog("[\(index + 1)/\(lfsItems.count)] \(item.name) ya está en caché.")
                continue
            }

            if !fm.fileExists(atPath: partURL.path),
               let contents = try? fm.contentsOfDirectory(at: blobsDir, includingPropertiesForKeys: nil),
               let incomplete = contents.first(where: { $0.lastPathComponent.hasPrefix("\(item.sha256).") && $0.pathExtension == "incomplete" }) {
                try? fm.moveItem(at: incomplete, to: partURL)
            }

            var headArgs = ["-sSI", "-x", proxyURL]
            if let tok = token, !tok.isEmpty {
                headArgs.append(contentsOf: ["-H", "Authorization: Bearer \(tok)"])
            }
            headArgs.append("https://huggingface.co/\(baseRepo)/resolve/main/\(item.name)")
            let headOutput = try runCurlCapture(arguments: headArgs)
            guard let location = headOutput
                .components(separatedBy: .newlines)
                .first(where: { $0.lowercased().hasPrefix("location:") })?
                .split(separator: ":", maxSplits: 1).last?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !location.isEmpty else {
                throw NSError(domain: "HFDownloadHelper", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "No se pudo resolver la URL CDN para \(item.name)."
                ])
            }

            let sizeGB = Double(item.size) / 1_073_741_824.0
            onLog(String(format: "[\(index + 1)/\(lfsItems.count)] Descargando %@ (%.2f GB) directo desde CDN...", item.name, sizeGB))
            try runCurlDownload(arguments: ["-fL", "-C", "-", "--retry", "5", "--retry-delay", "3", "-o", partURL.path, location])

            let downloadedSize = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? NSNumber)?.int64Value ?? -1
            guard downloadedSize == item.size else {
                throw NSError(domain: "HFDownloadHelper", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "Tamaño incompleto para \(item.name): \(downloadedSize) de \(item.size) bytes."
                ])
            }
            if fm.fileExists(atPath: blobURL.path) {
                try? fm.removeItem(at: blobURL)
            }
            try fm.moveItem(at: partURL, to: blobURL)
            onLog("[\(index + 1)/\(lfsItems.count)] Completado: \(item.name)")
        }
    }

    private static func runCurlCapture(arguments: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "HFDownloadHelper", code: Int(proc.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: errText.isEmpty ? "curl falló con código \(proc.terminationStatus)" : errText
            ])
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func runCurlDownload(arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        try proc.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "HFDownloadHelper", code: Int(proc.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: errText.isEmpty ? "Descarga CDN falló con código \(proc.terminationStatus)" : errText
            ])
        }
    }
}
