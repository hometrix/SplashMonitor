import Foundation

public struct SamplingValues: Equatable, Codable, Sendable {
    public var temperature: Double
    public var topP: Double
    public var topK: Int
    public var minP: Double
    public var presencePenalty: Double

    public init(temperature: Double, topP: Double, topK: Int, minP: Double, presencePenalty: Double) {
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.minP = minP
        self.presencePenalty = presencePenalty
    }

    public static func clamped(
        temperature: Double,
        topP: Double,
        topK: Int,
        minP: Double,
        presencePenalty: Double
    ) -> SamplingValues {
        SamplingValues(
            temperature: min(max(temperature, 0), 2),
            topP: min(max(topP, 0), 1),
            topK: min(max(topK, 0), 200),
            minP: min(max(minP, 0), 1),
            presencePenalty: min(max(presencePenalty, 0), 2)
        )
    }

    private static func formatDouble(_ value: Double) -> String {
        if value == value.rounded() {
            return String(Int(value))
        }
        return String(format: "%.2f", value)
            .replacingOccurrences(of: "0$", with: "", options: .regularExpression, range: nil)
    }

    public func cliArguments() -> [String] {
        [
            "--sampling-default", "temperature=\(Self.formatDouble(temperature))",
            "--sampling-default", "top_p=\(Self.formatDouble(topP))",
            "--sampling-default", "top_k=\(topK)",
            "--sampling-default", "min_p=\(Self.formatDouble(minP))",
            "--sampling-default", "presence_penalty=\(Self.formatDouble(presencePenalty))",
        ]
    }

    public func cliString() -> String {
        cliArguments()
            .map { arg in
                if arg.hasPrefix("--") {
                    return arg
                }
                return "\"\(arg)\""
            }
            .joined(separator: " ")
    }
}

public enum SamplingPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case automatic
    case thinkingPrecise
    case thinkingGeneral
    case thinkingJsonSafe
    case noThinking
    case custom

    public var id: String { rawValue }

    public var labelEs: String {
        switch self {
        case .automatic: return "Automático"
        case .thinkingPrecise: return "Thinking · Preciso"
        case .thinkingGeneral: return "Thinking · Anti-bucles"
        case .thinkingJsonSafe: return "Thinking · JSON seguro"
        case .noThinking: return "Sin Thinking"
        case .custom: return "Personalizado"
        }
    }

    public var labelEn: String {
        switch self {
        case .automatic: return "Automatic"
        case .thinkingPrecise: return "Thinking · Precise"
        case .thinkingGeneral: return "Thinking · Anti-loop"
        case .thinkingJsonSafe: return "Thinking · JSON Safe"
        case .noThinking: return "No Thinking"
        case .custom: return "Custom"
        }
    }

    public var defaultValues: SamplingValues? {
        switch self {
        case .automatic:
            return nil
        case .thinkingPrecise:
            return SamplingValues(
                temperature: 0.6,
                topP: 0.95,
                topK: 20,
                minP: 0.0,
                presencePenalty: 0.0
            )
        case .thinkingGeneral:
            return SamplingValues(
                temperature: 1.0,
                topP: 0.95,
                topK: 20,
                minP: 0.0,
                presencePenalty: 1.5
            )
        case .thinkingJsonSafe:
            return SamplingValues(
                temperature: 1.0,
                topP: 0.95,
                topK: 20,
                minP: 0.0,
                presencePenalty: 0.7
            )
        case .noThinking:
            return SamplingValues(
                temperature: 0.7,
                topP: 0.8,
                topK: 20,
                minP: 0.0,
                presencePenalty: 1.5
            )
        case .custom:
            return nil
        }
    }
}
