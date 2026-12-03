#!/usr/bin/env swift
import Foundation
import Vision
import ImageIO
import CoreGraphics

/// One-off macOS harness: run Vision on a scorecard JPEG and emit ScorecardKit-shaped JSON
/// observations (top-left origin rects) for fixture capture.
///
/// Usage:
///   swift Scripts/capture-vision-ocr.swift <image.jpg> [output.json]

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

func loadCGImage(from url: URL) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        fputs("failed to load image: \(url.path)\n", stderr)
        exit(1)
    }
    return image
}

func recognize(
    on image: CGImage,
    pass: String,
    usesLanguageCorrection: Bool,
    minimumTextHeight: Float
) throws -> [EncodedObservation] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = usesLanguageCorrection
    request.recognitionLanguages = ["en-US"]
    request.minimumTextHeight = minimumTextHeight
    request.revision = VNRecognizeTextRequestRevision3
    if usesLanguageCorrection {
        request.customWords = [
            "HOLE", "PAR", "HCP", "HDCP", "HANDICAP", "OUT", "IN", "TOT", "TOTAL",
            "YARDS", "YDS", "TEE", "TEES", "BLACK", "BLUE", "WHITE", "RED", "GOLD",
            "STEEL", "CANYON", "SLOPE", "RATING"
        ]
    }

    let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
    try handler.perform([request])
    let results = (request.results as? [VNRecognizedTextObservation]) ?? []

    var out: [EncodedObservation] = []
    for observation in results {
        guard let candidate = observation.topCandidates(3).first else { continue }
        let alternatives = observation.topCandidates(3).dropFirst().map(\.string)
        let fullText = candidate.string
        var searchStart = fullText.startIndex
        var tokenCount = 0

        for token in fullText.split(separator: " ", omittingEmptySubsequences: true) {
            guard let tokenRange = fullText.range(of: String(token), range: searchStart..<fullText.endIndex) else {
                continue
            }
            searchStart = tokenRange.upperBound
            let box: CGRect
            if let tokenObservation = try? candidate.boundingBox(for: tokenRange) {
                box = tokenObservation.boundingBox
            } else {
                box = observation.boundingBox
            }
            // Vision: bottom-left origin → ScorecardKit top-left origin.
            let yTopLeft = 1.0 - Double(box.origin.y) - Double(box.height)
            out.append(EncodedObservation(
                text: String(token),
                x: Double(box.origin.x),
                y: yTopLeft,
                width: Double(box.width),
                height: Double(box.height),
                confidence: Double(candidate.confidence),
                pass: pass,
                alternatives: tokenCount == 0 && fullText == String(token) ? Array(alternatives) : []
            ))
            tokenCount += 1
        }

        if tokenCount == 0 {
            let box = observation.boundingBox
            let yTopLeft = 1.0 - Double(box.origin.y) - Double(box.height)
            out.append(EncodedObservation(
                text: fullText,
                x: Double(box.origin.x),
                y: yTopLeft,
                width: Double(box.width),
                height: Double(box.height),
                confidence: Double(candidate.confidence),
                pass: pass,
                alternatives: Array(alternatives)
            ))
        }
    }
    return out
}

func iou(_ a: EncodedObservation, _ b: EncodedObservation) -> Double {
    let aMaxX = a.x + a.width, aMaxY = a.y + a.height
    let bMaxX = b.x + b.width, bMaxY = b.y + b.height
    let interW = min(aMaxX, bMaxX) - max(a.x, b.x)
    let interH = min(aMaxY, bMaxY) - max(a.y, b.y)
    guard interW > 0, interH > 0 else { return 0 }
    let inter = interW * interH
    let union = a.width * a.height + b.width * b.height - inter
    return union > 0 ? inter / union : 0
}

func looksNumeric(_ text: String) -> Bool {
    let cleaned = text.filter { $0.isNumber || "OIlSZBAos".contains($0) }
    return !cleaned.isEmpty && cleaned.count >= text.filter { !$0.isWhitespace }.count / 2
}

func merge(corrected: [EncodedObservation], numeric: [EncodedObservation]) -> [EncodedObservation] {
    var result: [EncodedObservation] = []
    var consumed = Set<Int>()
    for c in corrected {
        var bestIndex: Int?
        var best = 0.35
        for (i, n) in numeric.enumerated() where !consumed.contains(i) {
            let overlap = iou(c, n)
            if overlap > best {
                best = overlap
                bestIndex = i
            }
        }
        guard let bestIndex else {
            result.append(c)
            continue
        }
        consumed.insert(bestIndex)
        let n = numeric[bestIndex]
        let nNum = looksNumeric(n.text)
        let cNum = looksNumeric(c.text)
        if nNum && !cNum {
            result.append(n)
        } else if cNum && !nNum {
            result.append(c)
        } else if nNum && cNum {
            result.append(n.confidence >= c.confidence * 0.85 ? n : c)
        } else {
            result.append(c.confidence >= n.confidence ? c : n)
        }
    }
    for (i, n) in numeric.enumerated() where !consumed.contains(i) {
        result.append(n)
    }
    return result
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("usage: swift Scripts/capture-vision-ocr.swift <image.jpg> [output.json]\n", stderr)
    exit(2)
}
let imageURL = URL(fileURLWithPath: args[1])
let outputURL = URL(fileURLWithPath: args.count >= 3 ? args[2] : "vision-ocr.json")
let image = loadCGImage(from: imageURL)

do {
    let corrected = try recognize(
        on: image, pass: "languageCorrected",
        usesLanguageCorrection: true, minimumTextHeight: 0.010
    )
    let numeric = try recognize(
        on: image, pass: "numeric",
        usesLanguageCorrection: false, minimumTextHeight: 0.006
    )
    let merged = merge(corrected: corrected, numeric: numeric)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(merged)
    try data.write(to: outputURL)
    fputs("wrote \(merged.count) observations → \(outputURL.path)\n", stderr)
    fputs("corrected=\(corrected.count) numeric=\(numeric.count)\n", stderr)
} catch {
    fputs("Vision failed: \(error)\n", stderr)
    exit(1)
}
