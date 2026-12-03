import XCTest
@testable import ScorecardKit

/// End-to-end checks against Vision OCR captured from Jake's real Steel Canyon photograph.
///
/// The JSON fixture is produced by `Scripts/capture-vision-ocr.swift` from
/// `Fixtures/steel-canyon-scorecard.jpg`. Ground truth is Jake's readout of the card.
///
/// Hole 18 for player C is taken as **4** (matching written IN 33 / TOT 68). The glyph is ambiguous
/// in the photo and can look like a 2; arithmetic on the card itself settles it.
final class RealSteelCanyonPhotoTests: XCTestCase {

    /// Player C: boxed bogeys on 4,6,8,9,10,14,17; circled birdie on 11.
    private let playerC: [Int?] = [
        4, 4, 3, 4, 3, 6, 3, 4, 4,
        4, 3, 3, 3, 4, 4, 4, 4, 4
    ]
    private let playerJ: [Int?] = [
        6, 4, 3, 5, 3, 8, 5, 3, 3,
        4, 5, 4, 3, 4, 4, 6, 4, 3
    ]

    func testWideDigitRunSplitsAcrossHoleColumns() {
        let observation = TextObservation(
            text: "4353853",
            rect: CardRect(x: 0.193, y: 0.27, width: 0.217, height: 0.03),
            confidence: 0.45,
            pass: .numeric
        )
        let columns = (2...8).map { hole in
            let center = 0.16 + Double(hole) * 0.035
            return HoleColumn(holeNumber: hole, minX: center - 0.017, maxX: center + 0.017, centerX: center)
        }
        let pieces = WideDigitObservationSplitter.expand(
            [observation],
            holeColumns: columns,
            aggregateColumns: []
        )
        XCTAssertGreaterThanOrEqual(pieces.count, 6)
        XCTAssertEqual(pieces.map(\.trimmed).joined(), "4353853")
    }

    func testJammedInAndTotalSplitIntoTwoAggregates() {
        let observation = TextObservation(
            text: "3368",
            rect: CardRect(x: 0.821, y: 0.21, width: 0.090, height: 0.03),
            confidence: 0.5,
            pass: .numeric
        )
        let aggregates = [
            AggregateColumn(kind: .inward, minX: 0.82, maxX: 0.86, centerX: 0.84),
            AggregateColumn(kind: .total, minX: 0.86, maxX: 0.91, centerX: 0.885)
        ]
        let pieces = WideDigitObservationSplitter.expand(
            [observation],
            holeColumns: [],
            aggregateColumns: aggregates
        )
        XCTAssertEqual(pieces.count, 2)
        XCTAssertEqual(Set(pieces.map(\.trimmed)), Set(["33", "68"]))
    }

    func testLeadingZeroFromBoxEdgeReadsAsSingleDigit() {
        let reading = NumericOCR.bestInteger(
            from: "030",
            plausibleRange: ScoreMath.plausibleScoreRange,
            preferSingleDigitInRange: true
        )
        XCTAssertEqual(reading?.value, 3)
    }

    func testRealPhotoVisionDumpMissesClubNameSoAutoIDNeedsHelp() async throws {
        // This capture has no "STEEL"/"CANYON" tokens — Vision skipped the heading. Auto-ID cannot
        // invent the course; the golfer (or a forced template in tests) must name it.
        let observations = try VisionOCRFixtureLoader.loadSteelCanyonPhotoOCR()
        let texts = observations.map { $0.trimmed.uppercased() }
        XCTAssertFalse(texts.contains(where: { $0.contains("STEEL") && $0.contains("CANYON") }))

        let parsed = try await DefaultScorecardParser().parse(ScorecardParseRequest(
            observations: observations,
            templates: GeorgiaCourseCatalog.templates
        )).scorecard
        // Without a readable name, this dump must not confidently lock Steel Canyon on its own.
        if let id = parsed.candidateCourse?.id {
            XCTAssertNotEqual(id, "ga-steel-canyon", "auto-ID must not invent Steel Canyon from this dump")
        }
        XCTAssertLessThan(parsed.courseConfidence, 0.72)
    }

    func testRealPhotoWithForcedTemplateReportsHoleAccuracy() async throws {
        let observations = try VisionOCRFixtureLoader.loadSteelCanyonPhotoOCR()
        let parsed = try await DefaultScorecardParser().parse(ScorecardParseRequest(
            observations: observations,
            templates: GeorgiaCourseCatalog.templates,
            forcedTemplateID: "ga-steel-canyon",
            forcedTeeName: "White"
        )).scorecard

        XCTAssertEqual(parsed.appliedTemplateID, "ga-steel-canyon")
        XCTAssertEqual(parsed.holes.map { $0.par.value ?? -1 }, SteelCanyonTemplate.pars)
        XCTAssertGreaterThanOrEqual(parsed.detectedPlayers.count, 1)

        let expectedRows = [playerC, playerJ]
        var lines: [String] = []
        for (index, player) in parsed.detectedPlayers.prefix(2).enumerated() {
            let expected = expectedRows[index]
            let got = player.scores.map(\.value)
            let matched = zip(got, expected).filter { $0.0 != nil && $0.0 == $0.1 }.count
            let filled = got.compactMap { $0 }.count
            let wrong = zip(got, expected).filter { $0.0 != nil && $0.0 != $0.1 }.count
            lines.append(
                "\(player.displayName): exact=\(matched)/18 filled=\(filled)/18 wrong=\(wrong) got=\(got.map { $0.map(String.init) ?? "_" }.joined(separator: ","))"
            )
            // Vision's pencil read on this photo is sparse. After wide-split we still expect a
            // handful of exact hits without inventing a full card.
            XCTAssertGreaterThanOrEqual(matched, 3, lines.joined(separator: " | "))
            XCTAssertEqual(wrong + matched, filled, "every filled cell is exact or wrong")
        }
        XCTContext.runActivity(named: lines.joined(separator: " || ")) { _ in }
    }

    func testSyntheticCardMatchingRealLayoutRecoversBothPlayers() async throws {
        // Real Steel Canyon card order: Black, White, C, J, Par, Handicap, Red — players sit *above*
        // the par band. Vision also jammed J's front nine and C's IN/TOT. This fixture locks that shape.
        var cCells: [Int: String] = [:]
        for (i, v) in playerC.enumerated() {
            guard let v else { continue }
            // Boxed holes as Vision often wraps them.
            let boxed: Set<Int> = [4, 6, 8, 9, 10, 14, 17]
            cCells[i + 1] = boxed.contains(i + 1) ? "(\(v))" : String(v)
        }
        cCells[11] = "(3)" // circled birdie; annotation strip still yields 3
        var jCells: [Int: String] = Dictionary(uniqueKeysWithValues: playerJ.enumerated().compactMap { i, v in
            v.map { (i + 1, String($0)) }
        })
        // Hole 13 overwritten / messy.
        jCells[13] = "3|"

        let card = ScorecardFixtureBuilder.Card(
            titleLines: ["STEEL CANYON GOLF CLUB", "SANDY SPRINGS, GEORGIA"],
            holeNumbers: Array(1...18),
            rows: [
                .printed(label: "BLACK", values: SteelCanyonTemplate.blackYardages.map { Optional($0) })
                    .withTotals(out: 2021, inward: 1821, total: 3842),
                .printed(label: "WHITE", values: SteelCanyonTemplate.whiteYardages.map { Optional($0) })
                    .withTotals(out: 1811, inward: 1586, total: 3397),
                ScorecardFixtureBuilder.Row(
                    label: "C",
                    cellsByHole: cCells,
                    out: "35", inward: "33", total: "68",
                    confidence: 0.55, heightScale: 1.15, heightJitter: 0.2, verticalJitter: 0.12
                ),
                ScorecardFixtureBuilder.Row(
                    label: "J",
                    cellsByHole: jCells,
                    out: "40", inward: "37", total: "77",
                    confidence: 0.55, heightScale: 1.15, heightJitter: 0.2, verticalJitter: 0.12
                ),
                .printed(label: "PAR", values: SteelCanyonTemplate.template.pars)
                    .withTotals(out: 31, inward: 30, total: 61),
                .printed(label: "HCP", values: SteelCanyonTemplate.template.handicapIndices),
                .printed(label: "RED", values: SteelCanyonTemplate.redYardages.map { Optional($0) })
                    .withTotals(out: 1484, inward: 1350, total: 2834)
            ]
        )

        let parsed = try await ParserTestSupport.parse(card)
        XCTAssertEqual(parsed.candidateCourse?.id, "ga-steel-canyon")
        XCTAssertEqual(parsed.detectedPlayers.count, 2)
        XCTAssertEqual(Set(parsed.detectedPlayers.map(\.displayName)), Set(["C", "J"]))

        let byName = Dictionary(uniqueKeysWithValues: parsed.detectedPlayers.map { ($0.displayName, $0) })
        let c = try XCTUnwrap(byName["C"])
        let j = try XCTUnwrap(byName["J"])
        XCTAssertEqual(c.scores.map(\.value), playerC)
        XCTAssertEqual(j.scores.map(\.value), playerJ)
        XCTAssertEqual(c.writtenOut.value, 35)
        XCTAssertEqual(c.writtenIn.value, 33)
        XCTAssertEqual(c.writtenTotal.value, 68)
        XCTAssertEqual(j.writtenOut.value, 40)
        XCTAssertEqual(j.writtenIn.value, 37)
        XCTAssertEqual(j.writtenTotal.value, 77)
    }

    func testRealPhotoDoesNotInventScoresOnUnreadCells() async throws {
        let observations = try VisionOCRFixtureLoader.loadSteelCanyonPhotoOCR()
        let parsed = try await DefaultScorecardParser().parse(ScorecardParseRequest(
            observations: observations,
            templates: GeorgiaCourseCatalog.templates,
            forcedTemplateID: "ga-steel-canyon"
        )).scorecard

        for player in parsed.detectedPlayers {
            for (holeIndex, field) in player.scores.enumerated() {
                guard let value = field.value else { continue }
                XCTAssertTrue(
                    ScoreMath.plausibleScoreRange.contains(value),
                    "Hole \(holeIndex + 1) on \(player.displayName) invented out-of-range \(value)"
                )
                XCTAssertTrue(
                    field.provenance.isPermittedForPlayerScore,
                    "Hole \(holeIndex + 1) used forbidden provenance \(field.provenance)"
                )
            }
        }
    }
}
