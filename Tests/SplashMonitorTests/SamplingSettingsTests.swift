import XCTest
@testable import SplashMonitor

final class SamplingSettingsTests: XCTestCase {

    // MARK: - 1. clamped(...) recorta valores fuera de rango

    func testClamped_negativeTemperature_clampsToZero() {
        let values = SamplingValues.clamped(
            temperature: -1.0,
            topP: 0.9,
            topK: 20,
            minP: 0.0,
            presencePenalty: 0.0
        )
        XCTAssertEqual(values.temperature, 0.0, "Negative temperature should be clamped to 0")
    }

    func testClamped_temperatureAboveMax_clampsToMax() {
        let values = SamplingValues.clamped(
            temperature: 999.0,
            topP: 0.9,
            topK: 20,
            minP: 0.0,
            presencePenalty: 0.0
        )
        XCTAssertLessThanOrEqual(values.temperature, 2.0, "Temperature should not exceed 2.0")
    }

    func testClamped_negativeTopP_clampsToZero() {
        let values = SamplingValues.clamped(
            temperature: 0.6,
            topP: -0.5,
            topK: 20,
            minP: 0.0,
            presencePenalty: 0.0
        )
        XCTAssertEqual(values.topP, 0.0, "Negative topP should be clamped to 0")
    }

    func testClamped_topPAboveOne_clampsToOne() {
        let values = SamplingValues.clamped(
            temperature: 0.6,
            topP: 5.0,
            topK: 20,
            minP: 0.0,
            presencePenalty: 0.0
        )
        XCTAssertEqual(values.topP, 1.0, "topP should not exceed 1.0")
    }

    func testClamped_negativeTopK_clampsToZero() {
        let values = SamplingValues.clamped(
            temperature: 0.6,
            topP: 0.9,
            topK: -10,
            minP: 0.0,
            presencePenalty: 0.0
        )
        XCTAssertEqual(values.topK, 0, "Negative topK should be clamped to 0")
    }

    func testClamped_negativeMinP_clampsToZero() {
        let values = SamplingValues.clamped(
            temperature: 0.6,
            topP: 0.9,
            topK: 20,
            minP: -0.3,
            presencePenalty: 0.0
        )
        XCTAssertEqual(values.minP, 0.0, "Negative minP should be clamped to 0")
    }

    func testClamped_minPAboveOne_clampsToOne() {
        let values = SamplingValues.clamped(
            temperature: 0.6,
            topP: 0.9,
            topK: 20,
            minP: 3.0,
            presencePenalty: 0.0
        )
        XCTAssertEqual(values.minP, 1.0, "minP should not exceed 1.0")
    }

    func testClamped_negativePresencePenalty_clampsToZero() {
        let values = SamplingValues.clamped(
            temperature: 0.6,
            topP: 0.9,
            topK: 20,
            minP: 0.0,
            presencePenalty: -2.0
        )
        XCTAssertEqual(values.presencePenalty, 0.0, "Negative presencePenalty should be clamped to 0")
    }

    func testClamped_presencePenaltyAboveMax_clampsToMax() {
        let values = SamplingValues.clamped(
            temperature: 0.6,
            topP: 0.9,
            topK: 20,
            minP: 0.0,
            presencePenalty: 100.0
        )
        XCTAssertLessThanOrEqual(values.presencePenalty, 2.0, "presencePenalty should not exceed 2.0")
    }

    func testClamped_allValuesInRange_unchanged() {
        let values = SamplingValues.clamped(
            temperature: 0.6,
            topP: 0.95,
            topK: 20,
            minP: 0.0,
            presencePenalty: 1.5
        )
        XCTAssertEqual(values.temperature, 0.6)
        XCTAssertEqual(values.topP, 0.95)
        XCTAssertEqual(values.topK, 20)
        XCTAssertEqual(values.minP, 0.0)
        XCTAssertEqual(values.presencePenalty, 1.5)
    }

    // MARK: - 2. cliArguments() devuelve 10 elementos con formato correcto

    func testCliArguments_returnsTenElements() {
        let values = SamplingValues(
            temperature: 0.6,
            topP: 0.95,
            topK: 20,
            minP: 0.0,
            presencePenalty: 1.5
        )
        let args = values.cliArguments()
        XCTAssertEqual(args.count, 10, "cliArguments() should return exactly 10 elements")
    }

    func testCliArguments_containsSamplingDefaultFlag() {
        let values = SamplingValues(
            temperature: 0.6,
            topP: 0.95,
            topK: 20,
            minP: 0.0,
            presencePenalty: 1.5
        )
        let args = values.cliArguments()
        XCTAssertTrue(args.contains("--sampling-default"), "cliArguments() should contain --sampling-default")
    }

    func testCliArguments_noTrailingZerosOnDoubles() {
        let values = SamplingValues(
            temperature: 0.6,
            topP: 0.95,
            topK: 20,
            minP: 0.0,
            presencePenalty: 1.5
        )
        let args = values.cliArguments()
        let joined = args.joined(separator: " ")
        // "0.6" not "0.60", "0.95" not "0.950", "20" not "20.0", "0" not "0.0", "1.5" not "1.50"
        XCTAssertTrue(joined.contains("0.6"), "Should contain '0.6' not '0.60'")
        XCTAssertTrue(joined.contains("0.95"), "Should contain '0.95'")
        XCTAssertTrue(joined.contains("20"), "Should contain '20'")
        XCTAssertTrue(joined.contains("0"), "Should contain '0'")
        XCTAssertTrue(joined.contains("1.5"), "Should contain '1.5'")
        // Ensure no trailing zeros on decimal representation
        for arg in args {
            if arg.contains(".") {
                let components = arg.split(separator: ".")
                if components.count == 2 {
                    let decimal = String(components[1])
                    if !decimal.isEmpty {
                        XCTAssertFalse(
                            decimal.last == "0",
                            "Argument '\(arg)' has a trailing zero in the decimal part"
                        )
                    }
                }
            }
        }
    }

    func testCliArguments_integerValuesHaveNoDecimalPoint() {
        let values = SamplingValues(
            temperature: 1.0,
            topP: 1.0,
            topK: 40,
            minP: 1.0,
            presencePenalty: 2.0
        )
        let args = values.cliArguments()
        let joined = args.joined(separator: " ")
        // 1.0 should appear as "1" (no trailing ".0")
        XCTAssertFalse(joined.contains("1.0"), "Integer-valued doubles should not have '.0'")
        XCTAssertFalse(joined.contains("2.0"), "Integer-valued doubles should not have '.0'")
    }

    func testCliArguments_formatIsConsistent() {
        let values = SamplingValues(
            temperature: 0.6,
            topP: 0.95,
            topK: 20,
            minP: 0.0,
            presencePenalty: 1.5
        )
        let args = values.cliArguments()
        // Verify the flag appears before the values
        let flagIndex = args.firstIndex(of: "--sampling-default")
        XCTAssertNotNil(flagIndex, "Should contain --sampling-default flag")
        if let idx = flagIndex {
            // The flag should be followed by value pairs
            let remaining = args.suffix(from: args.index(after: idx))
            let valueTokens = remaining.filter { !$0.hasPrefix("-") }
            XCTAssertEqual(valueTokens.count, 5, "Expected 5 value tokens after --sampling-default")
        }
    }

    // MARK: - 3. Presets de Qwen: valores exactos y nil para automatic/custom

    func testThinkingPrecise_hasExactValues() {
        guard let values = SamplingPreset.thinkingPrecise.defaultValues else {
            XCTFail("thinkingPrecise should have default values")
            return
        }
        XCTAssertEqual(values.temperature, 0.6)
        XCTAssertEqual(values.topP, 0.95)
        XCTAssertEqual(values.topK, 20)
        XCTAssertEqual(values.minP, 0.0)
        XCTAssertEqual(values.presencePenalty, 0.0)
    }

    func testThinkingGeneral_hasExactValues() {
        guard let values = SamplingPreset.thinkingGeneral.defaultValues else {
            XCTFail("thinkingGeneral should have default values")
            return
        }
        XCTAssertEqual(values.temperature, 1.0)
        XCTAssertEqual(values.topP, 0.95)
        XCTAssertEqual(values.topK, 20)
        XCTAssertEqual(values.minP, 0.0)
        XCTAssertEqual(values.presencePenalty, 1.5)
    }

    func testThinkingJsonSafe_hasExactValues() {
        guard let values = SamplingPreset.thinkingJsonSafe.defaultValues else {
            XCTFail("thinkingJsonSafe should have default values")
            return
        }
        XCTAssertEqual(values.temperature, 1.0)
        XCTAssertEqual(values.topP, 0.95)
        XCTAssertEqual(values.topK, 20)
        XCTAssertEqual(values.minP, 0.0)
        XCTAssertEqual(values.presencePenalty, 0.7)
    }

    func testNoThinking_hasExactValues() {
        guard let values = SamplingPreset.noThinking.defaultValues else {
            XCTFail("noThinking should have default values")
            return
        }
        XCTAssertEqual(values.temperature, 0.7)
        XCTAssertEqual(values.topP, 0.8)
        XCTAssertEqual(values.topK, 20)
        XCTAssertEqual(values.minP, 0.0)
        XCTAssertEqual(values.presencePenalty, 1.5)
    }

    func testAutomatic_returnsNil() {
        XCTAssertNil(SamplingPreset.automatic.defaultValues, "automatic should return nil")
    }

    func testCustom_returnsNil() {
        XCTAssertNil(SamplingPreset.custom.defaultValues, "custom should return nil")
    }

    // MARK: - SamplingPreset enum properties

    func testAllPresets_haveStringBackedId() {
        for preset in SamplingPreset.allCases {
            XCTAssertFalse(preset.id.isEmpty, "Preset \(preset) should have a non-empty id")
        }
    }

    func testAllPresets_haveNonEmptyLabelsEs() {
        for preset in SamplingPreset.allCases {
            XCTAssertFalse(preset.labelEs.isEmpty, "Preset \(preset) should have a non-empty labelEs")
        }
    }

    func testAllPresets_haveNonEmptyLabelsEn() {
        for preset in SamplingPreset.allCases {
            XCTAssertFalse(preset.labelEn.isEmpty, "Preset \(preset) should have a non-empty labelEn")
        }
    }

    func testPresetIds_areUnique() {
        let ids = SamplingPreset.allCases.map { $0.id }
        let uniqueIDs = Set(ids)
        XCTAssertEqual(ids.count, uniqueIDs.count, "Preset IDs should be unique")
    }

    func testAllCases_count() {
        XCTAssertEqual(SamplingPreset.allCases.count, 6, "There should be 6 presets")
    }

    // MARK: - SamplingValues Equatable & Codable

    func testSamplingValues_equatable() {
        let a = SamplingValues(temperature: 0.6, topP: 0.95, topK: 20, minP: 0.0, presencePenalty: 1.5)
        let b = SamplingValues(temperature: 0.6, topP: 0.95, topK: 20, minP: 0.0, presencePenalty: 1.5)
        XCTAssertEqual(a, b, "Two identical SamplingValues should be equal")
    }

    func testSamplingValues_notEqual() {
        let a = SamplingValues(temperature: 0.6, topP: 0.95, topK: 20, minP: 0.0, presencePenalty: 1.5)
        let b = SamplingValues(temperature: 0.7, topP: 0.95, topK: 20, minP: 0.0, presencePenalty: 1.5)
        XCTAssertNotEqual(a, b, "Different temperature should produce non-equal values")
    }

    func testSamplingValues_codable_roundTrip() throws {
        let original = SamplingValues(temperature: 0.6, topP: 0.95, topK: 20, minP: 0.0, presencePenalty: 1.5)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SamplingValues.self, from: data)
        XCTAssertEqual(original, decoded, "Codable round-trip should preserve all values")
    }

    func testSamplingPreset_codable_roundTrip() throws {
        let original = SamplingPreset.thinkingPrecise
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SamplingPreset.self, from: data)
        XCTAssertEqual(original, decoded, "Codable round-trip should preserve preset")
    }

    // MARK: - cliString()

    func testCliString_returnsNonEmptyString() {
        let values = SamplingValues(
            temperature: 0.6,
            topP: 0.95,
            topK: 20,
            minP: 0.0,
            presencePenalty: 1.5
        )
        let result = values.cliString()
        XCTAssertFalse(result.isEmpty, "cliString() should return a non-empty string")
    }

    func testCliString_containsFlag() {
        let values = SamplingValues(
            temperature: 0.6,
            topP: 0.95,
            topK: 20,
            minP: 0.0,
            presencePenalty: 1.5
        )
        let result = values.cliString()
        XCTAssertTrue(result.contains("--sampling-default"), "cliString() should contain --sampling-default")
    }

    @MainActor
    func testGenerateRandomApiKey_hasValidPrefixAndUniqueness() {
        let key1 = SplashService.generateRandomApiKey()
        let key2 = SplashService.generateRandomApiKey()
        XCTAssertTrue(key1.hasPrefix("sk-splash-"))
        XCTAssertEqual(key1.count, "sk-splash-".count + 48)
        XCTAssertNotEqual(key1, key2)
    }
}
