import Foundation

/// Información de actualización disponible para un modelo instalado.
public struct ModelUpdateInfo: Identifiable, Equatable, Codable, Sendable {
    public var id: String { repoId }
    public let repoId: String
    public let localCommitSha: String?
    public let remoteCommitSha: String?
    public let remoteLastModified: String?
    public let newerRepoId: String?
    public let newerRepoLastModified: String?

    public init(
        repoId: String,
        localCommitSha: String?,
        remoteCommitSha: String?,
        remoteLastModified: String?,
        newerRepoId: String? = nil,
        newerRepoLastModified: String? = nil
    ) {
        self.repoId = repoId
        self.localCommitSha = localCommitSha
        self.remoteCommitSha = remoteCommitSha
        self.remoteLastModified = remoteLastModified
        self.newerRepoId = newerRepoId
        self.newerRepoLastModified = newerRepoLastModified
    }

    public var hasInPlaceUpdate: Bool {
        guard let local = localCommitSha, !local.isEmpty,
              let remote = remoteCommitSha, !remote.isEmpty else {
            return false
        }
        return local != remote
    }

    public var hasNewerRepo: Bool {
        guard let newer = newerRepoId, !newer.isEmpty else { return false }
        return newer.caseInsensitiveCompare(repoId) != .orderedSame
    }

    public var hasAnyUpdate: Bool {
        hasInPlaceUpdate || hasNewerRepo
    }

    /// Firma estable para notificar una sola vez por cada cambio detectado.
    public var signature: String {
        "\(repoId)|\(remoteCommitSha ?? "")|\(newerRepoId ?? "")"
    }

    /// URL directa en Hugging Face para leer los commits o la ficha del nuevo repositorio.
    public var notesURL: URL? {
        let targetRaw = hasNewerRepo ? (newerRepoId ?? repoId) : repoId
        let targetBase = targetRaw.split(separator: ":", maxSplits: 1).first.map(String.init) ?? targetRaw
        let urlString = hasNewerRepo
            ? "https://huggingface.co/\(targetBase)"
            : "https://huggingface.co/\(targetBase)/commits/main"
        return URL(string: urlString)
    }
}

/// Notas de cambios (commits recientes y ficha README) de una actualización de modelo en Hugging Face.
public struct ModelReleaseNotes: Equatable, Sendable {
    public let repoId: String
    public let targetRepoId: String
    public let commitsSummary: String
    public let readmeExcerpt: String?
    public let webURL: URL?

    public init(
        repoId: String,
        targetRepoId: String,
        commitsSummary: String,
        readmeExcerpt: String?,
        webURL: URL?
    ) {
        self.repoId = repoId
        self.targetRepoId = targetRepoId
        self.commitsSummary = commitsSummary
        self.readmeExcerpt = readmeExcerpt
        self.webURL = webURL
    }
}

/// Verifica en Hugging Face si un modelo instalado tiene nuevos commits en su repo
/// o si su autor publicó una versión más reciente en otro repositorio compatible.
public enum ModelUpdateChecker {

    public struct LocalSnapshotInfo: Equatable {
        public let commitSha: String?
        public let installedAt: Date?
    }

    /// Lee el commit SHA local desde `.resolved/*/model.json` o `~/.cache/huggingface/hub/.../refs/main`.
    public static func localSnapshotInfo(
        for repoId: String,
        modelsDirectory: URL,
        hubDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub")
    ) -> LocalSnapshotInfo {
        let fm = FileManager.default
        let baseRepo = repoId.split(separator: ":", maxSplits: 1).first.map(String.init) ?? repoId

        // 1. Buscar en Splash .resolved/*/model.json
        let resolvedDir = modelsDirectory.appendingPathComponent(".resolved")
        if let dirs = try? fm.contentsOfDirectory(at: resolvedDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
            for dir in dirs where dir.hasDirectoryPath {
                let modelJsonURL = dir.appendingPathComponent("model.json")
                guard let data = try? Data(contentsOf: modelJsonURL),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let model = json["model"] as? String,
                      model.caseInsensitiveCompare(repoId) == .orderedSame || model.caseInsensitiveCompare(baseRepo) == .orderedSame else {
                    continue
                }
                let mtime = (try? modelJsonURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let files = json["files"] as? [String: Any],
                   let config = files["config.json"] as? [String: Any],
                   let configPath = config["path"] as? String,
                   let sha = extractSnapshotSha(from: configPath) {
                    return LocalSnapshotInfo(commitSha: sha, installedAt: mtime)
                }
                return LocalSnapshotInfo(commitSha: nil, installedAt: mtime)
            }
        }

        // 2. Fallback: ~/.cache/huggingface/hub/models--OWNER--REPO/refs/main
        let refURL = hubDirectory
            .appendingPathComponent("models--\(baseRepo.replacingOccurrences(of: "/", with: "--"))")
            .appendingPathComponent("refs/main")
        if let sha = try? String(contentsOf: refURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !sha.isEmpty {
            let mtime = (try? refURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return LocalSnapshotInfo(commitSha: sha, installedAt: mtime)
        }

        return LocalSnapshotInfo(commitSha: nil, installedAt: nil)
    }

    public static func extractSnapshotSha(from path: String) -> String? {
        let components = path.split(separator: "/").map(String.init)
        guard let idx = components.firstIndex(of: "snapshots"), idx + 1 < components.count else {
            return nil
        }
        let sha = components[idx + 1]
        return sha.count >= 7 ? sha : nil
    }

    /// Palabras clave de familia/formato para detectar versiones sucesoras del mismo autor sin falsos positivos.
    public static func familySignatureTokens(from repoId: String) -> (family: String?, format: String?) {
        let lower = repoId.lowercased()
        let families = ["qwen4", "qwen3.8", "qwen3.6", "qwen3.5", "muse-glimmer", "nemochonk", "flint", "ornith"]
        let family = families.first { lower.contains($0) }
        let format: String?
        if lower.contains("mlx") {
            format = "mlx"
        } else if lower.contains("gguf") {
            format = "gguf"
        } else {
            format = nil
        }
        return (family, format)
    }

    /// Selecciona un repositorio sucesor del mismo autor publicado después de la instalación local.
    public static func findNewerAuthorRepo(
        for repoId: String,
        localDate: Date?,
        candidates: [(id: String, lastModified: String?)]
    ) -> (id: String, lastModified: String?)? {
        let baseRepo = repoId.split(separator: ":", maxSplits: 1).first.map(String.init) ?? repoId
        let (family, format) = familySignatureTokens(from: baseRepo)
        guard let family else { return nil }

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallbackFormatter = ISO8601DateFormatter()

        for candidate in candidates {
            if candidate.id.caseInsensitiveCompare(baseRepo) == .orderedSame { continue }
            let lower = candidate.id.lowercased()
            guard lower.contains(family) else { continue }
            if let format, !lower.contains(format) { continue }

            // Evitar sugerir modelos base distintos de tamaño completamente diferente si tienen 35B en origen
            if baseRepo.lowercased().contains("35b") && !lower.contains("35b") { continue }

            if let localDate, let remoteStr = candidate.lastModified,
               let remoteDate = isoFormatter.date(from: remoteStr) ?? fallbackFormatter.date(from: remoteStr) {
                // Margen de 1 hora para evitar falsos positivos por diferencia de reloj al instalar
                if remoteDate.timeIntervalSince(localDate) <= 3600 {
                    continue
                }
            }
            return candidate
        }
        return nil
    }

    /// Consulta Hugging Face para todos los modelos instalados (silencioso ante 429 o falta de red).
    public static func checkUpdates(
        for installedModels: [InstalledSplashModel],
        modelsDirectory: URL,
        token: String?
    ) async -> [String: ModelUpdateInfo] {
        var results: [String: ModelUpdateInfo] = [:]
        var authorCache: [String: [(id: String, lastModified: String?)]] = [:]

        for model in installedModels {
            let baseRepo = model.repoId.split(separator: ":", maxSplits: 1).first.map(String.init) ?? model.repoId
            let local = localSnapshotInfo(for: model.repoId, modelsDirectory: modelsDirectory)

            guard let repoURL = URL(string: "https://huggingface.co/api/models/\(baseRepo)") else { continue }
            var repoReq = URLRequest(url: repoURL, timeoutInterval: 8)
            if let token, !token.isEmpty {
                repoReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }

            var remoteSha: String? = nil
            var remoteModified: String? = nil
            if let (data, resp) = try? await URLSession.shared.data(for: repoReq),
               let http = resp as? HTTPURLResponse {
                if http.statusCode == 429 {
                    return results
                }
                if http.statusCode == 200,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    remoteSha = json["sha"] as? String
                    remoteModified = json["lastModified"] as? String
                }
            }

            // Buscar repos más recientes del mismo autor (cacheado por autor)
            var newerRepo: (id: String, lastModified: String?)? = nil
            let owner = baseRepo.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            if !owner.isEmpty {
                if authorCache[owner] == nil,
                   let encodedOwner = owner.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                   let authorURL = URL(string: "https://huggingface.co/api/models?author=\(encodedOwner)&sort=lastModified&direction=-1&limit=10") {
                    var authorReq = URLRequest(url: authorURL, timeoutInterval: 8)
                    if let token, !token.isEmpty {
                        authorReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    }
                    if let (data, resp) = try? await URLSession.shared.data(for: authorReq),
                       let http = resp as? HTTPURLResponse,
                       http.statusCode == 200,
                       let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                        authorCache[owner] = items.compactMap { item in
                            guard let id = item["id"] as? String else { return nil }
                            return (id, item["lastModified"] as? String)
                        }
                    } else {
                        authorCache[owner] = []
                    }
                }
                if let candidates = authorCache[owner], !candidates.isEmpty {
                    newerRepo = findNewerAuthorRepo(for: model.repoId, localDate: local.installedAt, candidates: candidates)
                }
            }

            let info = ModelUpdateInfo(
                repoId: model.repoId,
                localCommitSha: local.commitSha,
                remoteCommitSha: remoteSha,
                remoteLastModified: remoteModified,
                newerRepoId: newerRepo?.id,
                newerRepoLastModified: newerRepo?.lastModified
            )
            if info.hasAnyUpdate {
                results[model.repoId] = info
            }
        }
        return results
    }

    /// Formatea los commits recientes de Hugging Face deteniéndose al llegar a `stopAtSha`.
    public static func parseCommitsJSON(_ data: Data, stopAtSha: String? = nil, limit: Int = 8) -> String {
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return ""
        }
        var lines: [String] = []
        for item in items {
            let sha = (item["id"] as? String) ?? ""
            if let stop = stopAtSha, !stop.isEmpty, sha.caseInsensitiveCompare(stop) == .orderedSame {
                break
            }
            let shortSha = String(sha.prefix(7))
            let dateStr = ((item["date"] as? String) ?? "").prefix(10)
            let title = ((item["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = ((item["message"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            var entry = "• [\(dateStr)] \(shortSha): \(title.isEmpty ? "Sin título" : title)"
            if !msg.isEmpty && msg != title {
                entry += "\n  \(msg)"
            }
            lines.append(entry)
            if lines.count >= limit { break }
        }
        return lines.joined(separator: "\n\n")
    }

    /// Obtiene las notas de la actualización (commits desde la versión local y extracto de README si es un repo nuevo).
    public static func fetchReleaseNotes(for update: ModelUpdateInfo, token: String?) async -> ModelReleaseNotes {
        let targetRepoRaw = update.hasNewerRepo ? (update.newerRepoId ?? update.repoId) : update.repoId
        let targetRepo = targetRepoRaw.split(separator: ":", maxSplits: 1).first.map(String.init) ?? targetRepoRaw
        let stopSha = update.hasNewerRepo ? nil : update.localCommitSha

        var commitsSummary = ""
        if let commitsURL = URL(string: "https://huggingface.co/api/models/\(targetRepo)/commits/main") {
            var req = URLRequest(url: commitsURL, timeoutInterval: 8)
            if let token, !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200 {
                commitsSummary = parseCommitsJSON(data, stopAtSha: stopSha)
            }
        }

        var readmeExcerpt: String? = nil
        if let readmeURL = URL(string: "https://huggingface.co/\(targetRepo)/raw/main/README.md") {
            var req = URLRequest(url: readmeURL, timeoutInterval: 8)
            if let token, !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200,
               let text = String(data: data, encoding: .utf8) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    readmeExcerpt = String(trimmed.prefix(3500))
                }
            }
        }

        let webString = update.hasNewerRepo
            ? "https://huggingface.co/\(targetRepo)"
            : "https://huggingface.co/\(targetRepo)/commits/main"

        return ModelReleaseNotes(
            repoId: update.repoId,
            targetRepoId: targetRepoRaw,
            commitsSummary: commitsSummary,
            readmeExcerpt: readmeExcerpt,
            webURL: URL(string: webString)
        )
    }
}
