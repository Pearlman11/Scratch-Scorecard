import Foundation

/// Splits a Vision observation that spans several scorecard columns into one observation per column.
///
/// ## Why this exists
///
/// On a dense handwritten score row Vision often returns a single token covering many holes —
/// `4353853`, or an IN/TOT pair jammed as `3368`. Left whole, that token's midpoint lands in one
/// column and every other hole goes blank. The characters themselves are usually right; only the
/// grouping is wrong. Distributing glyphs across the columns the box actually covers recovers the
/// per-hole (or per-aggregate) readings without inventing digits that were never recognised.
public enum WideDigitObservationSplitter {

    /// Columns a splitter may assign glyphs into.
    public struct Target: Sendable {
        public var centerX: Double
        public var minX: Double
        public var maxX: Double
        public var id: String

        public init(centerX: Double, minX: Double, maxX: Double, id: String) {
            self.centerX = centerX
            self.minX = minX
            self.maxX = maxX
            self.id = id
        }

        public func contains(_ x: Double) -> Bool { x >= minX && x < maxX }

        public static func from(holeColumns: [HoleColumn], aggregateColumns: [AggregateColumn]) -> [Target] {
            var targets: [Target] = holeColumns.map {
                Target(centerX: $0.centerX, minX: $0.minX, maxX: $0.maxX, id: "h\($0.holeNumber)")
            }
            targets += aggregateColumns.map {
                Target(centerX: $0.centerX, minX: $0.minX, maxX: $0.maxX, id: "a\($0.kind.rawValue)")
            }
            return targets.sorted { $0.centerX < $1.centerX }
        }
    }

    /// Expands wide digit-run observations; leaves everything else untouched.
    public static func expand(
        _ observations: [TextObservation],
        holeColumns: [HoleColumn],
        aggregateColumns: [AggregateColumn]
    ) -> [TextObservation] {
        let targets = Target.from(holeColumns: holeColumns, aggregateColumns: aggregateColumns)
        guard targets.count >= 2 else { return observations }
        let medianWidth = medianColumnWidth(targets) ?? 0.03

        var result: [TextObservation] = []
        result.reserveCapacity(observations.count)
        for observation in observations {
            let pieces = split(observation, targets: targets, medianColumnWidth: medianWidth)
            result.append(contentsOf: pieces)
        }
        return result
    }

    /// Splits one observation when it overlaps multiple columns and carries several digit glyphs.
    ///
    /// A minimum width gate keeps ordinary single-cell yardages/pars (`2021`, `333`) intact — those
    /// sit in one column even when their box slightly brushes a neighbour. Only tokens that are
    /// clearly wider than one column (Vision's jammed handwriting runs) are rewritten.
    public static func split(
        _ observation: TextObservation,
        targets: [Target],
        medianColumnWidth: Double
    ) -> [TextObservation] {
        guard observation.rect.width >= medianColumnWidth * 1.75 else { return [observation] }

        let overlapping = targets.filter { target in
            horizontalOverlapFraction(observation.rect, target: target) >= 0.25
                || target.contains(observation.rect.midX)
        }
        guard overlapping.count >= 2 else { return [observation] }

        let glyphs = digitGlyphs(in: observation.trimmed)
        let holeOverlap = overlapping.filter { $0.id.hasPrefix("h") }.count
        let aggregateOverlap = overlapping.filter { $0.id.hasPrefix("a") }.count
        // Yardages and OUT totals are clean 3–4 digit numbers that may brush a neighbour column.
        // Only rewrite the two Vision failure modes we actually see: a long digit run across many
        // hole columns (`4353853`), or IN+TOT jammed as one token (`3368`).
        let looksLikeJammedScores = holeOverlap >= 3 && glyphs.count >= 4
        let looksLikeJammedAggregates = aggregateOverlap >= 2 && glyphs.count >= 4
        guard looksLikeJammedScores || looksLikeJammedAggregates else { return [observation] }

        // Place each glyph at an even x within the observation box and assign it to the nearest
        // overlapping column (falling back to any target that contains that x).
        var buckets: [String: (target: Target, chars: [Character])] = [:]
        for (index, glyph) in glyphs.enumerated() {
            let t = (Double(index) + 0.5) / Double(glyphs.count)
            let glyphX = observation.rect.minX + t * observation.rect.width
            let assigned = overlapping.min(by: { abs($0.centerX - glyphX) < abs($1.centerX - glyphX) })
                ?? targets.first(where: { $0.contains(glyphX) })
            guard let assigned else { continue }
            var entry = buckets[assigned.id] ?? (assigned, [])
            entry.chars.append(glyph)
            buckets[assigned.id] = entry
        }

        // If everything collapsed into one bucket, splitting bought nothing — keep the original.
        guard buckets.count >= 2 else { return [observation] }

        return buckets.values
            .sorted { $0.target.centerX < $1.target.centerX }
            .map { entry in
                let text = String(entry.chars)
                let width = max(0.008, entry.target.maxX - entry.target.minX)
                let x = entry.target.centerX - width / 2
                return TextObservation(
                    text: text,
                    rect: CardRect(
                        x: x,
                        y: observation.rect.minY,
                        width: width,
                        height: observation.rect.height
                    ),
                    confidence: observation.confidence * 0.92,
                    pass: observation.pass,
                    alternativeTexts: []
                )
            }
    }

    /// Characters that can stand for a digit, in order. Non-digit annotation noise is dropped so a
    /// boxed `030` or a jammed `33B8` still yields a glyph sequence the columns can share.
    static func digitGlyphs(in raw: String) -> [Character] {
        let cleaned = NumericOCR.strippedForNumericReading(raw)
        var glyphs: [Character] = []
        for character in cleaned {
            if character.isNumber {
                glyphs.append(character)
            } else if NumericOCR.glyphToDigits[character] != nil {
                glyphs.append(character)
            }
        }
        return glyphs
    }

    static func horizontalOverlapFraction(_ rect: CardRect, target: Target) -> Double {
        let overlap = max(0, min(rect.maxX, target.maxX) - max(rect.minX, target.minX))
        let targetWidth = target.maxX - target.minX
        guard targetWidth > 1e-9 else { return 0 }
        return overlap / targetWidth
    }

    static func medianColumnWidth(_ targets: [Target]) -> Double? {
        let widths = targets.map { $0.maxX - $0.minX }.filter { $0 > 0 }.sorted()
        guard !widths.isEmpty else { return nil }
        return widths[widths.count / 2]
    }
}
