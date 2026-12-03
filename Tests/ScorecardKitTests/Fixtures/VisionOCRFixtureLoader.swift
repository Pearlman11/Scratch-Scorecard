import Foundation
@testable import ScorecardKit

/// Loads Vision OCR dumps produced by `Scripts/capture-vision-ocr.swift`.
enum VisionOCRFixtureLoader {

    struct EncodedObservation: Codable {
        var text: String
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        var confidence: Double
        var pass: String
        var alternatives: [String]
    }

    static func loadSteelCanyonPhotoOCR() throws -> [TextObservation] {
        let url = try XCTUnwrapBundleURL(
            named: "steel-canyon-scorecard-ocr",
            extension: "json"
        )
        let data = try Data(contentsOf: url)
        let decoded = try JSONDecoder().decode([EncodedObservation].self, from: data)
        return decoded.map { entry in
            let pass: OCRPass
            switch entry.pass {
            case "languageCorrected": pass = .languageCorrected
            case "numeric": pass = .numeric
            case "targetedCell": pass = .targetedCell
            default: pass = .synthetic
            }
            return TextObservation(
                text: entry.text,
                rect: CardRect(x: entry.x, y: entry.y, width: entry.width, height: entry.height),
                confidence: entry.confidence,
                pass: pass,
                alternativeTexts: entry.alternatives
            )
        }
    }

    /// Bundle lookup that works for SwiftPM test resources.
    private static func XCTUnwrapBundleURL(named name: String, extension ext: String) throws -> URL {
        if let url = Bundle.module.url(forResource: name, withExtension: ext) {
            return url
        }
        // Fallback when running from the source tree without resource bundling.
        let fallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("\(name).\(ext)")
        if FileManager.default.fileExists(atPath: fallback.path) {
            return fallback
        }
        throw NSError(
            domain: "VisionOCRFixtureLoader",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Missing fixture \(name).\(ext)"]
        )
    }
}
