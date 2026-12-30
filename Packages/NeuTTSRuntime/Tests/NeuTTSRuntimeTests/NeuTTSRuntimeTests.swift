import Foundation
import XCTest
@testable import NeuTTSRuntime

final class NeuTTSRuntimeTests: XCTestCase {
    func testBundledVoicesPresentAndMatchManifest() throws {
        let manifest = try NeuTTSBundledVoices.loadManifestFromBundle()
        XCTAssertEqual(Set(manifest.keys), Set(["lin", "jun", "wei"]))

        var totalBytes: Int64 = 0
        for voice in NeuTTSBundledVoices.all {
            let url = try XCTUnwrap(voice.fileURL, "Missing bundled voice file for \(voice.id)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Voice file missing at \(url.path)")
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            XCTAssertGreaterThan(size, 40_000, "Voice file \(voice.fileName) unexpectedly small: \(size) bytes")
            totalBytes += size

            let entry = try XCTUnwrap(manifest[voice.id])
            XCTAssertEqual(entry.language, voice.language)
            XCTAssertEqual(entry.transcript, voice.transcript)
        }

        XCTAssertLessThan(totalBytes, 300 * 1024, "Bundled voices exceed 300 KB budget: \(totalBytes) bytes")
        XCTAssertEqual(NeuTTSBundledVoices.voice(id: "neutts:lin"), NeuTTSBundledVoices.lin)
        XCTAssertEqual(NeuTTSBundledVoices.voice(id: "JUN"), NeuTTSBundledVoices.jun)
        XCTAssertEqual(NeuTTSBundledVoices.voice(id: "wei.mtv"), NeuTTSBundledVoices.wei)
    }

    func testDataBundleLocatorFindsZhG2PAndAcronyms() throws {
        let location = try XCTUnwrap(
            NeuTTSDataBundleLocator.locate(),
            "Failed to locate neutts-data inside NeuTTS.framework"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: location.zhG2PFileURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: location.acronymsFileURL.path))

        let handle = try FileHandle(forReadingFrom: location.zhG2PFileURL)
        defer { try? handle.close() }
        let magic = try handle.read(upToCount: 8)
        XCTAssertEqual(magic, Data("ZHG2PDAT".utf8), "zh_g2p.bin should start with ZHG2PDAT magic")

        // Verify PrivacyInfo.xcprivacy beside neutts-data is a valid XML plist declaring zero collected telemetry types.
        let privacyURL = location.dataDirectoryURL
            .deletingLastPathComponent()
            .appendingPathComponent("PrivacyInfo.xcprivacy")
        let privacyData = try Data(contentsOf: privacyURL)
        let parsed = try PropertyListSerialization.propertyList(from: privacyData, options: [], format: nil) as? [String: Any]
        XCTAssertNotNil(parsed, "PrivacyInfo.xcprivacy must parse as a valid plist dictionary")
        XCTAssertEqual(parsed?["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((parsed?["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0)
        XCTAssertEqual((parsed?["NSPrivacyAccessedAPITypes"] as? [Any])?.count, 2)
    }

    func testRuntimeAvailabilityAndTelemetryCompiledOut() {
        let info = NeuTTSRuntimeAvailability.inspect()
        #if !targetEnvironment(macCatalyst)
        XCTAssertTrue(info.isNativeLibraryLinked)
        XCTAssertEqual(info.libraryVersion, "2.1.0")
        XCTAssertEqual(info.sampleRate, 24_000)
        XCTAssertTrue(info.isTelemetryCompiledOut, "Telemetry must be compiled out (NEUTTS_TELEMETRY_DEFAULT=-1)")
        XCTAssertEqual(info.telemetryURL, "")
        XCTAssertNotNil(info.dataDirectoryPath)
        XCTAssertNotNil(info.zhG2PPath)
        XCTAssertEqual(info.bundledVoiceIDs, ["lin", "jun", "wei"])
        XCTAssertTrue(info.isReadyForModelLoading)
        #else
        XCTAssertFalse(info.isNativeLibraryLinked)
        XCTAssertTrue(info.isMacCatalyst)
        #endif
    }

    func testCAPINormaliseNullModelGuard() throws {
        #if !targetEnvironment(macCatalyst)
        let probe = try NeuTTSRuntimeAvailability.probeNormaliseNullModelGuard()
        // NEUTTS_ERR_INVALID_ARG == 1
        XCTAssertEqual(probe.statusCode, 1)
        XCTAssertFalse(probe.lastError.isEmpty)
        #endif
    }

    func testRealNormaliseAndBundledVoicesWhenModelDirProvided() throws {
        #if !targetEnvironment(macCatalyst)
        guard let modelDir = ProcessInfo.processInfo.environment["NEUTTS_TEST_MODEL_DIR"],
              !modelDir.isEmpty else {
            throw XCTSkip("NEUTTS_TEST_MODEL_DIR not set; skipping live model normalise verification")
        }
        let dirURL = URL(fileURLWithPath: modelDir, isDirectory: true)
        let backbone = dirURL.appendingPathComponent("neutts-backbone-q8_0.gguf").path
        let decoder = dirURL.appendingPathComponent("neutts-decoder-q8_0.gguf").path
        guard FileManager.default.fileExists(atPath: backbone),
              FileManager.default.fileExists(atPath: decoder) else {
            throw XCTSkip("Model GGUF files missing in \(modelDir)")
        }

        let zhProbe = try NeuTTSRuntimeAvailability.normaliseWithModelFiles(
            backbonePath: backbone,
            decoderPath: decoder,
            text: "三角形ABC中，角诶等于90度，价格12.5元。",
            language: "zh"
        )
        print("[NeuTTSRuntimeTests] zh normalise => \(zhProbe.normalizedText)")
        XCTAssertTrue(zhProbe.supportsChinese)
        XCTAssertTrue(zhProbe.supportsEnglish)
        XCTAssertFalse(zhProbe.supportsJapanese, "Japanese should be disabled (-DNEUTTS_JAPANESE=OFF)")
        XCTAssertTrue(zhProbe.normalizedText.contains("san1"))
        XCTAssertTrue(zhProbe.normalizedText.contains("jiao3"))
        XCTAssertTrue(zhProbe.normalizedText.contains("jiu3"))

        let enProbe = try NeuTTSRuntimeAvailability.normaliseWithModelFiles(
            backbonePath: backbone,
            decoderPath: decoder,
            text: "It costs $5 on 3 May.",
            language: "en"
        )
        print("[NeuTTSRuntimeTests] en normalise => \(enProbe.normalizedText)")
        XCTAssertTrue(enProbe.normalizedText.lowercased().contains("five dollars"))

        for voice in NeuTTSBundledVoices.all {
            let warnings = try NeuTTSRuntimeAvailability.verifyBundledVoiceWithModelFiles(
                backbonePath: backbone,
                decoderPath: decoder,
                voice: voice
            )
            XCTAssertEqual(warnings, 0, "Bundled voice \(voice.id) reported transcript/voice warnings: \(warnings)")
        }
        #endif
    }
}
