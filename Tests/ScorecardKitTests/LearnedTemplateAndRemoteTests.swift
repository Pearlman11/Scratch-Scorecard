import XCTest
@testable import ScorecardKit

/// Growing the catalog from confirmed scans, and the optional remote parser.
final class LearnedTemplateAndRemoteTests: XCTestCase {

    /// A confirmed parse of a course that ships with identity only.
    private func confirmedWolfCreekParse() -> ParsedScorecard {
        let pars = [4, 3, 5, 4, 3, 4, 5, 3, 4, 4, 3, 4, 5, 3, 4, 4, 3, 4]
        let handicaps = [5, 15, 1, 7, 17, 9, 3, 13, 11, 6, 16, 8, 2, 18, 4, 10, 14, 12]
        let yards = [380, 165, 510, 410, 175, 395, 530, 150, 420, 400, 180, 365, 520, 155, 405, 340, 190, 430]

        let holes = (1...18).map { number -> ParsedHole in
            var hole = ParsedHole(holeNumber: number)
            hole.par = .ocr(pars[number - 1], confidence: 0.94)
            hole.handicapIndex = .ocr(handicaps[number - 1], confidence: 0.93)
            hole.yardage = .ocr(yards[number - 1], confidence: 0.92)
            hole.playerScore = .ocr(5, confidence: 0.6)
            return hole
        }

        var parsed = ParsedScorecard(
            candidateCourse: GeorgiaCourseCatalog.template(withID: "ga-wolf-creek")?.identity,
            candidateTee: "Blue",
            teeConfidence: 0.9,
            courseConfidence: 0.95,
            holeCount: 18,
            holes: holes
        )
        parsed.appliedTemplateID = "ga-wolf-creek"
        return parsed
    }

    func testAConfirmedScanBecomesAReusableTemplate() throws {
        let parsed = confirmedWolfCreekParse()
        XCTAssertTrue(LearnedTemplateBuilder.canBuildTemplate(from: parsed))

        let existing = GeorgiaCourseCatalog.template(withID: "ga-wolf-creek")
        let learned = try LearnedTemplateBuilder.build(from: parsed, improving: existing)

        XCTAssertEqual(learned.identity.id, "ga-wolf-creek")
        XCTAssertEqual(learned.holeCount, 18)
        XCTAssertEqual(learned.pars.map { $0 ?? -1 }, [4, 3, 5, 4, 3, 4, 5, 3, 4, 4, 3, 4, 5, 3, 4, 4, 3, 4])
        XCTAssertEqual(learned.totalPar, 69)
        XCTAssertEqual(learned.teeSets.map(\.name), ["Blue"])
        XCTAssertEqual(learned.teeSets.first?.totalYardage, 6120)
        XCTAssertEqual(learned.verification, .userConfirmed)
        XCTAssertTrue(learned.mayRestoreStaticData, "A confirmed template is now useful for later scans")
        XCTAssertGreaterThan(learned.templateVersion, existing?.templateVersion ?? 0)
    }

    func testALearnedTemplateImprovesTheNextScanOfTheSameCourse() async throws {
        let learned = try LearnedTemplateBuilder.build(from: confirmedWolfCreekParse(), improving: GeorgiaCourseCatalog.template(withID: "ga-wolf-creek"))

        // The same course scanned again, this time with the name unreadable and two pars lost.
        var card = ScorecardFixtureBuilder.Card(
            titleLines: ["\u{2022}\u{2022}\u{2022}"],
            holeNumbers: Array(1...18),
            rows: [
                ScorecardFixtureBuilder.Row.printed(
                    label: "BLUE",
                    values: [380, 165, 510, 410, 175, 395, 530, 150, 420, 400, 180, 365, 520, 155, 405, 340, 190, 430].map { Optional($0) }
                ),
                ScorecardFixtureBuilder.Row.printed(
                    label: "PAR",
                    values: [4, 3, 5, 4, 3, 4, 5, 3, 4, 4, 3, 4, 5, 3, 4, 4, 3, 4].map { Optional($0) }
                ),
                ScorecardFixtureBuilder.Row.printed(
                    label: "HCP",
                    values: [5, 15, 1, 7, 17, 9, 3, 13, 11, 6, 16, 8, 2, 18, 4, 10, 14, 12].map { Optional($0) }
                ),
                ScorecardFixtureBuilder.Row.handwritten(
                    label: "JP",
                    values: [5, 4, 6, 5, 3, 5, 6, 4, 5, 5, 4, 5, 6, 4, 5, 5, 4, 5].map { Optional($0) }
                )
            ]
        )
        card.rows[1] = card.rows[1].corruptingHole(3, to: "?").droppingHole(13)

        // Replace the identity-only catalog entry with the learned one, as the app does.
        let templates = GeorgiaCourseCatalog.templates.map { $0.id == "ga-wolf-creek" ? learned : $0 }
        let parsed = try await ParserTestSupport.parse(card, templates: templates)

        XCTAssertEqual(parsed.candidateCourse?.id, "ga-wolf-creek", "The learned sequences identify the course with no name")
        XCTAssertEqual(parsed.hole(3)?.par.value, 5, "The learned template repairs the par cell OCR could not read")
        XCTAssertEqual(parsed.hole(13)?.par.value, 5, "And fills the one that was never read")
        XCTAssertEqual(parsed.hole(3)?.par.provenance, .verifiedCourseTemplate)
    }

    func testATemplateIsNotBuiltFromAnIncompleteScan() {
        var parsed = confirmedWolfCreekParse()
        parsed.holes[4].par = .empty

        XCTAssertFalse(LearnedTemplateBuilder.canBuildTemplate(from: parsed))
        XCTAssertThrowsError(try LearnedTemplateBuilder.build(from: parsed, improving: nil)) { error in
            guard case LearnedTemplateBuilder.BuildFailure.insufficientStaticData(let missing) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(missing, [5])
        }
    }

    func testValuesThatCameFromAnotherTemplateAreNotRePromoted() throws {
        // A value restored from a template is not independent evidence; promoting it would launder one
        // template's error into a second "source".
        var parsed = confirmedWolfCreekParse()
        parsed.holes[2].handicapIndex = .template(1)
        parsed.holes[2].yardage = .template(510)

        let learned = try LearnedTemplateBuilder.build(from: parsed, improving: nil)
        XCTAssertNil(learned.handicapIndices[2], "A template-supplied stroke index must not be re-promoted")
        XCTAssertNil(learned.teeSets.first?.yardages[2])
        XCTAssertEqual(learned.verification, .partial, "An incomplete promotion is marked partial, not confirmed")
    }

    func testAScoreCanNeverEnterATemplate() throws {
        let parsed = confirmedWolfCreekParse()
        let learned = try LearnedTemplateBuilder.build(from: parsed, improving: nil)

        // There is nowhere in CourseTemplate for a score to live, and the encoded form proves it.
        let encoded = try JSONEncoder().encode(learned)
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(json.lowercased().contains("playerscore"))
        XCTAssertFalse(json.lowercased().contains("\"score\""))
    }

    // MARK: - Partial catalog gap-fill

    /// A partial Wolf Creek entry: pars on file, no handicaps or tees — still `mayRestoreStaticData`.
    private func partialWolfCreekTemplate() throws -> CourseTemplate {
        let seed = try XCTUnwrap(GeorgiaCourseCatalog.template(withID: "ga-wolf-creek"))
        let pars: [Int?] = [4, 3, 5, 4, 3, 4, 5, 3, 4, 4, 3, 4, 5, 3, 4, 4, 3, 4]
        return CourseTemplate(
            identity: seed.identity,
            holeCount: 18,
            pars: pars,
            handicapIndices: [],
            teeSets: [],
            verification: .partial,
            source: "Test partial",
            templateVersion: 2
        )
    }

    func testGapFillAddsMissingHandicapsAndYardagesWithoutTouchingKnownPars() throws {
        let existing = try partialWolfCreekTemplate()
        XCTAssertTrue(existing.mayRestoreStaticData)
        XCTAssertEqual(existing.holeDataCompleteness, .partial)

        var parsed = confirmedWolfCreekParse()
        // Simulate post-reparse: pars already restored from the partial template.
        for index in parsed.holes.indices {
            if let par = existing.par(forHole: parsed.holes[index].holeNumber) {
                parsed.holes[index].par = .template(par)
            }
        }
        XCTAssertFalse(
            LearnedTemplateBuilder.canBuildTemplate(from: parsed),
            "Template-provenance pars must block a full rebuild"
        )
        XCTAssertTrue(LearnedTemplateBuilder.canFillGaps(in: existing, from: parsed))

        let filled = try LearnedTemplateBuilder.fillGaps(in: existing, from: parsed)
        XCTAssertEqual(filled.pars, existing.pars, "Known pars must not be overwritten")
        XCTAssertEqual(filled.handicapIndices.compactMap { $0 }.count, 18)
        XCTAssertEqual(filled.teeSets.map(\.name), ["Blue"])
        XCTAssertEqual(filled.teeSets.first?.totalYardage, 6120)
        XCTAssertEqual(filled.verification, .userConfirmed)
        XCTAssertEqual(filled.holeDataCompleteness, .complete)
        XCTAssertGreaterThan(filled.templateVersion, existing.templateVersion)

        let encoded = try JSONEncoder().encode(filled)
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(json.lowercased().contains("playerscore"))
    }

    func testGapFillUsesPreReparseSnapshotWhenLiveCardLostOCRProvenance() throws {
        let existing = try partialWolfCreekTemplate()
        let beforeReparse = confirmedWolfCreekParse()
        let snapshot = LearnedTemplateBuilder.PromotableStaticSnapshot.capturingPromotable(from: beforeReparse)
        XCTAssertFalse(snapshot.isEmpty)

        // After re-parse every static field is template-sourced — live card cannot promote.
        var afterReparse = beforeReparse
        for index in afterReparse.holes.indices {
            afterReparse.holes[index].par = .template(existing.par(forHole: index + 1) ?? 4)
            afterReparse.holes[index].handicapIndex = .template(index + 1)
            afterReparse.holes[index].yardage = .template(350)
        }
        XCTAssertFalse(LearnedTemplateBuilder.canFillGaps(in: existing, from: afterReparse))
        XCTAssertTrue(LearnedTemplateBuilder.canFillGaps(in: existing, from: snapshot))

        let filled = try LearnedTemplateBuilder.fillGaps(in: existing, from: snapshot)
        XCTAssertEqual(filled.handicapIndices[0], 5)
        XCTAssertEqual(filled.teeSets.first?.yardages[0], 380)
        XCTAssertEqual(
            LearnedTemplateBuilder.gapFillSummary(existing: existing, from: snapshot)?.lowercased().contains("handicap"),
            true
        )
    }

    func testGapFillNeverOverwritesAnExistingYardage() throws {
        let seed = try XCTUnwrap(GeorgiaCourseCatalog.template(withID: "ga-wolf-creek"))
        var existingYardages = Array(repeating: Optional(300), count: 18)
        existingYardages[0] = 999
        existingYardages[1] = nil
        let existing = CourseTemplate(
            identity: seed.identity,
            holeCount: 18,
            pars: [4, 3, 5, 4, 3, 4, 5, 3, 4, 4, 3, 4, 5, 3, 4, 4, 3, 4],
            handicapIndices: Array(1...18).map { Optional($0) },
            teeSets: [TeeSetTemplate(name: "Blue", colorName: "blue", yardages: existingYardages)],
            verification: .partial,
            templateVersion: 3
        )

        let snapshot = LearnedTemplateBuilder.PromotableStaticSnapshot(
            holes: (1...18).map { number in
                .init(holeNumber: number, par: nil, handicapIndex: nil, yardage: 400)
            },
            teeName: "Blue"
        )
        let filled = try LearnedTemplateBuilder.fillGaps(in: existing, from: snapshot)
        XCTAssertEqual(filled.teeSets.first?.yardages[0], 999, "Known yardage stays")
        XCTAssertEqual(filled.teeSets.first?.yardages[1], 400, "Missing yardage fills from the card")
    }

    func testGapFillRefusesACompleteCatalogEntry() throws {
        let steel = SteelCanyonTemplate.template
        XCTAssertEqual(steel.holeDataCompleteness, .complete)
        let parsed = confirmedWolfCreekParse()
        XCTAssertFalse(LearnedTemplateBuilder.canFillGaps(in: steel, from: parsed))
        XCTAssertThrowsError(try LearnedTemplateBuilder.fillGaps(in: steel, from: parsed)) { error in
            guard case LearnedTemplateBuilder.BuildFailure.noGapsToFill = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testOneCompleteTeeDoesNotMarkTheCardFullOrBlockSiblingTeeGapFill() throws {
        let seed = try XCTUnwrap(GeorgiaCourseCatalog.template(withID: "ga-wolf-creek"))
        let pars: [Int?] = [4, 3, 5, 4, 3, 4, 5, 3, 4, 4, 3, 4, 5, 3, 4, 4, 3, 4]
        let handicaps: [Int?] = Array(1...18).map { Optional($0) }
        var whiteYardages = Array(repeating: Optional(350), count: 18)
        whiteYardages[0] = nil
        whiteYardages[3] = nil
        let existing = CourseTemplate(
            identity: seed.identity,
            holeCount: 18,
            pars: pars,
            handicapIndices: handicaps,
            teeSets: [
                TeeSetTemplate(name: "Blue", colorName: "blue", yardages: Array(repeating: Optional(380), count: 18)),
                TeeSetTemplate(name: "White", colorName: "white", yardages: whiteYardages)
            ],
            verification: .partial,
            templateVersion: 4
        )

        XCTAssertEqual(
            existing.holeDataCompleteness,
            .partial,
            "One complete tee must not earn a Full card badge while another tee still has nils"
        )
        XCTAssertFalse(existing.hasCompleteHoleData)
        XCTAssertEqual(HoleDataCompleteness.partial.badgeTitle, "Partial card")

        let snapshot = LearnedTemplateBuilder.PromotableStaticSnapshot(
            holes: (1...18).map { number in
                .init(holeNumber: number, par: nil, handicapIndex: nil, yardage: 320)
            },
            teeName: "White"
        )
        XCTAssertTrue(LearnedTemplateBuilder.canFillGaps(in: existing, from: snapshot))

        let filled = try LearnedTemplateBuilder.fillGaps(in: existing, from: snapshot)
        XCTAssertEqual(filled.teeSets.first { $0.name == "Blue" }?.yardages, existing.teeSets[0].yardages)
        XCTAssertEqual(filled.teeSets.first { $0.name == "White" }?.yardages[0], 320)
        XCTAssertEqual(filled.teeSets.first { $0.name == "White" }?.yardages[3], 320)
        XCTAssertEqual(filled.teeSets.first { $0.name == "White" }?.yardages[1], 350, "Known White yardages stay")
        XCTAssertEqual(filled.verification, .userConfirmed)
        XCTAssertEqual(filled.holeDataCompleteness, .complete)
    }

    func testPreservingPrintedSnapshotKeepsOCRAcrossEmptyCourseRecapture() {
        let before = confirmedWolfCreekParse()
        let printed = LearnedTemplateBuilder.PromotableStaticSnapshot.capturingPromotable(from: before)
        XCTAssertFalse(printed.isEmpty)

        var afterTemplateApply = before
        for index in afterTemplateApply.holes.indices {
            afterTemplateApply.holes[index].par = .template(4)
            afterTemplateApply.holes[index].handicapIndex = .template(index + 1)
            afterTemplateApply.holes[index].yardage = .template(350)
        }
        let preserved = LearnedTemplateBuilder.PromotableStaticSnapshot.preservingPrinted(
            existing: printed,
            capturingFrom: afterTemplateApply
        )
        XCTAssertEqual(preserved, printed)

        let fresh = LearnedTemplateBuilder.PromotableStaticSnapshot.preservingPrinted(
            existing: printed,
            capturingFrom: before
        )
        XCTAssertEqual(fresh, printed)
    }

    func testTemplatesForMatchingStyleReplacementKeepsSeedCompletenessElsewhere() throws {
        // Mirrors CourseRepository.templatesForMatching: learned replaces seed for one id only.
        let learned = try LearnedTemplateBuilder.build(
            from: confirmedWolfCreekParse(),
            improving: GeorgiaCourseCatalog.template(withID: "ga-wolf-creek")
        )
        let merged = GeorgiaCourseCatalog.templates.map { $0.id == "ga-wolf-creek" ? learned : $0 }
        XCTAssertEqual(
            merged.first { $0.id == "ga-wolf-creek" }?.holeDataCompleteness,
            HoleDataCompleteness.complete
        )
        XCTAssertEqual(
            CourseCatalogSearch.coursesWithCompleteHoleData(in: merged).map(\.id).sorted(),
            ["ga-steel-canyon", "ga-wolf-creek"]
        )
        // Qualify `.none` — optional context would otherwise bind Optional.none.
        XCTAssertEqual(
            merged.first { $0.id == "ga-bobby-jones" }?.holeDataCompleteness,
            HoleDataCompleteness.none,
            "Unrelated identity-only seeds must stay untouched"
        )
    }

    // MARK: - Remote service

    func testTheShippingRemoteServiceIsDisabledAndTheAppStillWorks() async throws {
        let service = LocalOnlyRemoteVisionService()
        XCTAssertFalse(service.isConfigured)
        XCTAssertFalse(service.hasUserConsent)

        do {
            _ = try await service.parseScorecard(imageData: Data(), holeCount: 18)
            XCTFail("The local-only service must not pretend to parse")
        } catch let error as RemoteScorecardVisionError {
            guard case .notConfigured = error else { return XCTFail("Unexpected error: \(error)") }
        }

        // And a full parse succeeds without it.
        let parsed = try await ParserTestSupport.parse(
            ScorecardFixtureBuilder.steelCanyonCard(scores: ParserTestSupport.steelCanyonScores)
        )
        XCTAssertEqual(parsed.candidateCourse?.id, "ga-steel-canyon")
    }

    func testARemoteReadingOnlyFillsScoresTheLocalParserWasUnsureOf() async throws {
        var card = ScorecardFixtureBuilder.steelCanyonCard(scores: ParserTestSupport.steelCanyonScores)
        card.rows[5] = card.rows[5].corruptingHole(4, to: "~")
        let parsed = try await ParserTestSupport.parse(card)
        XCTAssertNil(parsed.hole(4)?.playerScore.value)

        let localHole1Confidence = try XCTUnwrap(parsed.hole(1)?.playerScore.confidence)

        let payload = RemoteScorecardPayload(
            courseName: "Steel Canyon Golf Club",
            teeName: "White",
            playerName: "J. PEARLMAN",
            holes: [
                .init(holeNumber: 4, playerScore: 4, confidence: 0.91),   // local read nothing at all
                // Clears the minimum, but not by the margin over what the local parser already read.
                .init(holeNumber: 1, playerScore: 8, confidence: localHole1Confidence + 0.05),
                .init(holeNumber: 2, playerScore: 7, confidence: 0.20),   // below the minimum entirely
                .init(holeNumber: 3, playerScore: 99, confidence: 0.99)   // not a golf score
            ]
        )
        let (merged, updated) = RemoteParseMerger.merge(payload: payload, into: parsed)

        XCTAssertEqual(updated, [4], "Only the hole the local parser could not read should change")
        XCTAssertEqual(merged.hole(4)?.playerScore.value, 4)
        XCTAssertEqual(merged.hole(4)?.playerScore.provenance, .multimodalFallback)
        XCTAssertEqual(merged.hole(1)?.playerScore.value, 5, "A marginal improvement is not enough to overwrite")
        XCTAssertEqual(merged.hole(2)?.playerScore.value, 4, "A low-confidence remote reading is ignored")
        XCTAssertNotEqual(merged.hole(3)?.playerScore.value, 99, "An implausible remote reading is rejected")
    }

    func testAClearlyBetterRemoteReadingDoesReplaceAWeakLocalOne() async throws {
        var card = ScorecardFixtureBuilder.steelCanyonCard(scores: ParserTestSupport.steelCanyonScores)
        card.rows[5] = card.rows[5].corruptingHole(7, to: "3")
        let parsed = try await ParserTestSupport.parse(card)
        let localConfidence = try XCTUnwrap(parsed.hole(7)?.playerScore.confidence)
        XCTAssertLessThan(localConfidence, 0.8, "Handwriting is never read confidently")

        let payload = RemoteScorecardPayload(
            courseName: nil, teeName: nil, playerName: nil,
            holes: [.init(holeNumber: 7, playerScore: 6, confidence: localConfidence + 0.3)]
        )
        let (merged, updated) = RemoteParseMerger.merge(payload: payload, into: parsed)

        XCTAssertEqual(updated, [7])
        XCTAssertEqual(merged.hole(7)?.playerScore.value, 6)
        XCTAssertEqual(merged.hole(7)?.playerScore.provenance, .multimodalFallback)
    }

    func testARemoteReadingNeverOverwritesTheGolfersOwnEdit() async throws {
        var parsed = try await ParserTestSupport.parse(
            ScorecardFixtureBuilder.steelCanyonCard(scores: ParserTestSupport.steelCanyonScores)
        )
        parsed.setScore(6, forHole: 4)

        let payload = RemoteScorecardPayload(
            courseName: nil, teeName: nil, playerName: nil,
            holes: [.init(holeNumber: 4, playerScore: 3, confidence: 0.99)]
        )
        let (merged, updated) = RemoteParseMerger.merge(payload: payload, into: parsed)

        XCTAssertTrue(updated.isEmpty)
        XCTAssertEqual(merged.hole(4)?.playerScore.value, 6)
        XCTAssertEqual(merged.hole(4)?.playerScore.provenance, .userEdited)
    }
}
