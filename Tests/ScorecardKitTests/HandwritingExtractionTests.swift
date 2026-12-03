import XCTest
@testable import ScorecardKit

/// Handwriting-specific extraction cases.
///
/// These lock the local OCR path that Vision's print-trained recognizer still walks for pencil: annotation
/// noise around a digit, a trailing stroke expanded into a second digit, a fragmented cell, and a score
/// row whose baseline wanders enough to split across two y-bands. No value is invented — every recovery
/// comes from text (or arithmetic) that was actually on the card.
///
/// Real-photograph evidence is still missing from this tree. These fixtures model the failure modes the
/// README calls out; they do not replace a Steel Canyon scan through the debug inspector.
final class HandwritingExtractionTests: XCTestCase {

    // MARK: - NumericOCR / annotation noise

    func testBoxedAndAnnotatedDigitsStillReadAsScores() {
        XCTAssertEqual(
            NumericOCR.bestInteger(from: "(4)", plausibleRange: 1...15, preferSingleDigitInRange: true)?.value,
            4
        )
        XCTAssertEqual(
            NumericOCR.bestInteger(from: "[3]", plausibleRange: 1...15, preferSingleDigitInRange: true)?.value,
            3
        )
        XCTAssertEqual(
            NumericOCR.bestInteger(from: "*5*", plausibleRange: 1...15, preferSingleDigitInRange: true)?.value,
            5
        )
        XCTAssertEqual(
            NumericOCR.bestInteger(from: "~6", plausibleRange: 1...15, preferSingleDigitInRange: true)?.value,
            6
        )
        XCTAssertEqual(
            NumericOCR.bestInteger(from: "#8", plausibleRange: 1...15, preferSingleDigitInRange: true)?.value,
            8
        )
    }

    func testTrailingStrokeNoiseDoesNotInventADoubleDigitScore() {
        // A box edge or pencil flick often lands as `|` / `l` next to the digit. Expanding that into 41 or
        // 14 would be a confident-looking wrong score — exactly the failure this path exists to avoid.
        let trailing = NumericOCR.bestInteger(
            from: "4|",
            plausibleRange: ScoreMath.plausibleScoreRange,
            preferSingleDigitInRange: true
        )
        XCTAssertEqual(trailing?.value, 4)
        XCTAssertLessThan(trailing?.penalty ?? 1, 1.0)

        let leading = NumericOCR.bestInteger(
            from: "l5",
            plausibleRange: ScoreMath.plausibleScoreRange,
            preferSingleDigitInRange: true
        )
        XCTAssertEqual(leading?.value, 5)

        // A genuine two-digit token with no peelable noise still reads as itself when in range.
        let ten = NumericOCR.bestInteger(
            from: "10",
            plausibleRange: ScoreMath.plausibleScoreRange,
            preferSingleDigitInRange: true
        )
        XCTAssertEqual(ten?.value, 10)
    }

    func testAnnotationNoiseAloneIsNotReadAsAScore() {
        // Stripping wrappers from pure noise must not invent a digit. Empty stays empty.
        XCTAssertNil(
            NumericOCR.bestInteger(from: "~~", plausibleRange: 1...15, preferSingleDigitInRange: true)
        )
        XCTAssertNil(
            NumericOCR.bestInteger(from: "()", plausibleRange: 1...15, preferSingleDigitInRange: true)
        )
    }

    // MARK: - PlayerScoreExtractor

    func testExtractorRecoversAnnotatedHandwriting() {
        let extractor = PlayerScoreExtractor()
        let cell = TableCell(
            holeNumber: 6,
            observations: [
                TextObservation(
                    text: "(6)",
                    rect: CardRect(x: 0.40, y: 0.50, width: 0.03, height: 0.03),
                    confidence: 0.52
                )
            ],
            rect: CardRect(x: 0.40, y: 0.50, width: 0.03, height: 0.03)
        )
        let field = extractor.readScore(cell: cell, columnIsInterpolated: false, par: 5)
        XCTAssertEqual(field.value, 6)
        XCTAssertEqual(field.rawText, "(6)")
        XCTAssertEqual(field.provenance, .ocr)
    }

    func testVisionAlternativeDoesNotBeatAPeeledPrimary() {
        // Primary `4|` peels to 4 (peel penalty ~0.15). A Vision alternative of `9` with only +0.05
        // must not win — that was the mis-priority the PR review flagged.
        let extractor = PlayerScoreExtractor()
        let cell = TableCell(
            holeNumber: 4,
            observations: [
                TextObservation(
                    text: "4|",
                    rect: CardRect(x: 0.30, y: 0.50, width: 0.03, height: 0.03),
                    confidence: 0.55,
                    alternativeTexts: ["9"]
                )
            ],
            rect: CardRect(x: 0.30, y: 0.50, width: 0.03, height: 0.03)
        )
        let field = extractor.readScore(cell: cell, columnIsInterpolated: false, par: 3)
        XCTAssertEqual(field.value, 4)
        XCTAssertEqual(field.rawText, "4|")
    }

    func testFragmentedCellWithMarkPlusDigitRecoversTheDigit() {
        let extractor = PlayerScoreExtractor()
        // Vision sometimes returns the strikethrough/box mark and the digit as two observations in one
        // cell. Joining them used to poison the read (`~4`); reading fragments recovers the digit.
        let cell = TableCell(
            holeNumber: 3,
            observations: [
                TextObservation(
                    text: "~",
                    rect: CardRect(x: 0.30, y: 0.50, width: 0.01, height: 0.02),
                    confidence: 0.40
                ),
                TextObservation(
                    text: "4",
                    rect: CardRect(x: 0.32, y: 0.50, width: 0.02, height: 0.03),
                    confidence: 0.55
                )
            ],
            rect: CardRect(x: 0.30, y: 0.50, width: 0.04, height: 0.03)
        )
        let field = extractor.readScore(cell: cell, columnIsInterpolated: false, par: 3)
        XCTAssertEqual(field.value, 4)
        XCTAssertEqual(field.provenance, .ocr)
    }

    func testIllegibleAnnotatedJunkStillStaysEmpty() {
        let extractor = PlayerScoreExtractor()
        let cell = TableCell(
            holeNumber: 11,
            observations: [
                TextObservation(
                    text: "~~",
                    rect: CardRect(x: 0.50, y: 0.50, width: 0.03, height: 0.03),
                    confidence: 0.35
                )
            ],
            rect: CardRect(x: 0.50, y: 0.50, width: 0.03, height: 0.03)
        )
        let field = extractor.readScore(cell: cell, columnIsInterpolated: false, par: 4)
        XCTAssertNil(field.value, "Annotation noise without a digit must not become a score")
        XCTAssertEqual(field.rawText, "~~")
    }

    func testFrontNineSubtotalAcceptsAnExecutiveCourseTotal() {
        // A previous range used the 18-hole floor for every aggregate on an 18-hole card, which rejected
        // a legitimate OUT in the low twenties on a short course.
        let extractor = PlayerScoreExtractor()
        let cell = TableCell(
            aggregateKind: .out,
            observations: [
                TextObservation(
                    text: "27",
                    rect: CardRect(x: 0.70, y: 0.50, width: 0.04, height: 0.03),
                    confidence: 0.6
                )
            ],
            rect: CardRect(x: 0.70, y: 0.50, width: 0.04, height: 0.03)
        )
        let field = extractor.readSubtotal(cell: cell, kind: .out, holeCount: 18)
        XCTAssertEqual(field.value, 27)
    }

    func testDamagedHandwritingRecoversLocallyAndChecksumFillsTheRest() async throws {
        // Hole 4: boxed digit recovered by local OCR. Hole 13: trailing stroke peeled to the real digit.
        // Hole 6: pure markup with no digit — stays empty, then the written OUT settles it. That last step
        // is exercised through the extractor + checksum solver (the same stages the parser runs) so the
        // case does not depend on fixture geometry for aggregate columns.
        let scores = ParserTestSupport.steelCanyonScores
        let frontSum = scores.prefix(9).compactMap { $0 }.reduce(0, +)
        let backSum = scores.suffix(9).compactMap { $0 }.reduce(0, +)

        var card = ScorecardFixtureBuilder.steelCanyonCard(scores: scores)
        var player = ScorecardFixtureBuilder.Row(
            label: "J. PEARLMAN",
            cellsByHole: Dictionary(uniqueKeysWithValues: scores.enumerated().compactMap { offset, value in
                value.map { (offset + 1, String($0)) }
            }),
            confidence: 0.55,
            heightScale: 1.15,
            heightJitter: 0.28,
            verticalJitter: 0
        )
        player = player
            .corruptingHole(4, to: "(4)")
            .corruptingHole(6, to: "~")
            .corruptingHole(13, to: "3|")
        card.rows[5] = player

        let parsed = try await ParserTestSupport.parse(card)
        XCTAssertEqual(parsed.hole(4)?.playerScore.value, 4, "boxed digit recovered locally")
        XCTAssertEqual(parsed.hole(13)?.playerScore.value, 3, "trailing stroke peeled to the real digit")
        XCTAssertNil(parsed.hole(6)?.playerScore.value, "pure markup must not become a score")
        XCTAssertEqual(parsed.hole(6)?.playerScore.rawText, "~")

        // Feed the card's own arithmetic the same way ScoreChecksumSolverTests do: one unknown on the
        // front nine, written OUT known. Confirms annotation recovery still leaves a solvable hole.
        var holes = (1...18).map { number -> ParsedHole in
            var hole = ParsedHole(holeNumber: number)
            hole.par = .template(SteelCanyonTemplate.pars[number - 1])
            if number == 6 {
                hole.playerScore = ParsedField(value: nil, confidence: 0, provenance: .ocr, rawText: "~")
            } else if let value = scores[number - 1] {
                // Above the checksum overwrite floor (0.55): otherwise every handwritten cell looks unknown.
                hole.playerScore = .ocr(value, confidence: 0.60)
            }
            return hole
        }
        // Mirror the local recoveries the parse just proved (confidence above the overwrite floor).
        holes[3].playerScore = .ocr(4, confidence: 0.60, rawText: "(4)")
        holes[12].playerScore = .ocr(3, confidence: 0.60, rawText: "3|")

        let solution = ScoreChecksumSolver().solve(
            holes: holes,
            writtenOut: .ocr(frontSum, confidence: 0.8),
            writtenIn: .ocr(backSum, confidence: 0.8),
            writtenTotal: .ocr(frontSum + backSum, confidence: 0.8),
            holeCount: 18
        )
        XCTAssertEqual(solution.holes[5].playerScore.value, 6, "unreadable cell solved from the written OUT")
        XCTAssertEqual(solution.holes[5].playerScore.provenance, .solvedFromSubtotal)
        XCTAssertEqual(solution.solvedHoles, [6])
        XCTAssertEqual(solution.front, .solved(hole: 6, strokes: 6))
        XCTAssertEqual(solution.back, .verified(subtotal: backSum))
    }

    // MARK: - RowClusterer fragment merge

    func testComplementaryHandwritingFragmentsMergeIntoOneRow() {
        let clusterer = RowClusterer()
        // Two bands of cells that belong to one score line: left half a little high, right half a little
        // low — the uneven baseline pencil produces. Without the merge pass these become two rows.
        var observations: [TextObservation] = []
        for hole in 1...9 {
            observations.append(TextObservation(
                text: String(hole == 1 ? 5 : 4),
                rect: CardRect(x: 0.10 + Double(hole) * 0.04, y: 0.500, width: 0.025, height: 0.028),
                confidence: 0.55
            ))
        }
        for hole in 10...18 {
            observations.append(TextObservation(
                text: "4",
                rect: CardRect(x: 0.10 + Double(hole) * 0.04, y: 0.518, width: 0.025, height: 0.028),
                confidence: 0.55
            ))
        }

        let result = clusterer.clusterRows(from: observations)
        XCTAssertEqual(result.rows.count, 1, "Complementary fragments of one score row must rejoin")
        XCTAssertEqual(result.rows[0].observations.count, 18)
    }

    func testStackedRowsWithSharedXRangeDoNotMerge() {
        let clusterer = RowClusterer()
        // A printed par row and a handwritten score row occupy the same columns a short distance apart.
        // Horizontal overlap is near-total, so the fragment merge must leave them alone.
        var observations: [TextObservation] = []
        for hole in 1...9 {
            observations.append(TextObservation(
                text: "4",
                rect: CardRect(x: 0.10 + Double(hole) * 0.04, y: 0.40, width: 0.025, height: 0.022),
                confidence: 0.95
            ))
            observations.append(TextObservation(
                text: "5",
                rect: CardRect(x: 0.10 + Double(hole) * 0.04, y: 0.455, width: 0.025, height: 0.030),
                confidence: 0.55
            ))
        }

        let result = clusterer.clusterRows(from: observations)
        XCTAssertEqual(result.rows.count, 2, "Stacked rows that share an x-range must stay separate")
    }

    func testSteelCanyonHandwritingWithBaselineJitterStillYieldsOnePlayerRow() async throws {
        let card = ScorecardFixtureBuilder.steelCanyonCard(scores: ParserTestSupport.steelCanyonScores)
        let table = ParserTestSupport.table(card)
        XCTAssertEqual(table.playerRows.count, 1, "Baseline jitter must not split the golfer into two rows")

        let parsed = try await ParserTestSupport.parse(card)
        XCTAssertEqual(
            parsed.holes.compactMap(\.playerScore.value).count, 18,
            "Every score must survive the jittered handwritten baseline"
        )
    }
}
