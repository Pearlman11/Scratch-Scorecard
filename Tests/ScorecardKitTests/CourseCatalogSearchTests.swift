import XCTest
@testable import ScorecardKit

final class CourseCatalogSearchTests: XCTestCase {

    private var catalog: [CourseTemplate] { GeorgiaCourseCatalog.templates }

    func testEmptyQueryReturnsTheFullCatalog() {
        let hits = CourseCatalogSearch.search(query: "   ", in: catalog)
        XCTAssertEqual(hits.count, catalog.count)
        XCTAssertTrue(hits.allSatisfy { $0.score == 0 })
    }

    func testFilterFindsCoursesByCity() {
        let atlanta = CourseCatalogSearch.filter(query: "Atlanta", in: catalog)
        XCTAssertFalse(atlanta.isEmpty)
        // Every Atlanta-city seed must appear…
        let atlantaCityIDs = Set(catalog.filter { $0.identity.city == "Atlanta" }.map(\.id))
        XCTAssertTrue(atlantaCityIDs.isSubset(of: Set(atlanta.map(\.id))))
        // …and name hits are valid too (Bear's Best Atlanta is in Suwanee).
        XCTAssertTrue(atlanta.contains { $0.id == "ga-bears-best" })
        XCTAssertTrue(atlanta.allSatisfy { template in
            CourseCatalogSearch.searchableFields(for: template).contains {
                TextNormalizer.normalizeName($0).contains("atlanta")
            }
        })
    }

    func testSearchFindsAliasAndLayoutNames() {
        let tup = CourseCatalogSearch.search(query: "Tup Holmes", in: catalog)
        XCTAssertEqual(tup.first?.template.id, "ga-tup-holmes")

        let stonemont = CourseCatalogSearch.search(query: "Stonemont", in: catalog)
        XCTAssertEqual(stonemont.first?.template.id, "ga-stone-mountain-stonemont")
    }

    func testFuzzySearchSurfacesNearMisses() {
        let hits = CourseCatalogSearch.search(query: "steel canyn", in: catalog, minimumScore: 0.45)
        XCTAssertEqual(hits.first?.template.id, "ga-steel-canyon")
    }

    func testSearchDoesNotInventUnrelatedCoursesAboveTheFloor() {
        let hits = CourseCatalogSearch.search(query: "zzzz-not-a-course", in: catalog, minimumScore: 0.45)
        XCTAssertTrue(hits.isEmpty)
    }

    func testSteelCanyonIsTheOnlySeedCourseWithCompleteHoleData() {
        let complete = CourseCatalogSearch.coursesWithCompleteHoleData(in: catalog)
        XCTAssertEqual(complete.map(\.id), ["ga-steel-canyon"])

        let grouped = CourseCatalogSearch.groupedByHoleDataCompleteness(catalog)
        XCTAssertEqual(grouped[.complete]?.count, 1)
        XCTAssertEqual(grouped[.complete]?.first?.id, "ga-steel-canyon")
        XCTAssertEqual(grouped[.none]?.count, catalog.count - 1)
        XCTAssertNil(grouped[.partial])
    }

    func testHoleDataCompletenessNeverDependsOnPlayerScores() {
        // Templates have nowhere to put a score; completeness is layout-only.
        for template in catalog {
            let encoded = try! JSONEncoder().encode(template)
            let json = String(data: encoded, encoding: .utf8)!
            XCTAssertFalse(json.lowercased().contains("playerscore"))
        }
        XCTAssertTrue(SteelCanyonTemplate.template.hasCompleteHoleData)
        XCTAssertEqual(SteelCanyonTemplate.template.holeDataCompleteness, .complete)
        XCTAssertFalse(GeorgiaCourseCatalog.template(withID: "ga-wolf-creek")!.hasCompleteHoleData)
    }

    func testCatalogFillSummaryNeverMentionsScores() throws {
        let pars = [4, 3, 5, 4, 3, 4, 5, 3, 4, 4, 3, 4, 5, 3, 4, 4, 3, 4]
        let handicaps = Array(1...18)
        let yards = Array(repeating: 350, count: 18)
        let holes = (1...18).map { number -> ParsedHole in
            var hole = ParsedHole(holeNumber: number)
            hole.par = .ocr(pars[number - 1], confidence: 0.9)
            hole.handicapIndex = .ocr(handicaps[number - 1], confidence: 0.9)
            hole.yardage = .ocr(yards[number - 1], confidence: 0.9)
            hole.playerScore = .ocr(5, confidence: 0.5)
            return hole
        }
        var parsed = ParsedScorecard(
            candidateCourse: GeorgiaCourseCatalog.template(withID: "ga-wolf-creek")?.identity,
            candidateTee: "Blue",
            holeCount: 18,
            holes: holes
        )
        parsed.appliedTemplateID = "ga-wolf-creek"

        let summary = try XCTUnwrap(LearnedTemplateBuilder.catalogFillSummary(from: parsed))
        let lower = summary.lowercased()
        XCTAssertTrue(lower.contains("par"))
        XCTAssertTrue(lower.contains("yard"))
        // "Player scores are never stored" is the required refusal — scores must not be a fill category.
        XCTAssertTrue(lower.contains("player scores are never stored"))
        XCTAssertFalse(lower.contains("saves the printed") && lower.contains("scores and"))
        XCTAssertFalse(lower.hasPrefix("saves the printed scores"))
    }

    func testMultiLayoutFacilitySearchRanksTheRequestedLayoutFirst() {
        let stonemont = CourseCatalogSearch.search(query: "Stone Mountain Stonemont", in: catalog)
        XCTAssertEqual(stonemont.first?.template.id, "ga-stone-mountain-stonemont")

        let lakemont = CourseCatalogSearch.search(query: "Lakemont", in: catalog)
        XCTAssertEqual(lakemont.first?.template.id, "ga-stone-mountain-lakemont")

        let facility = CourseCatalogSearch.filter(query: "Stone Mountain", in: catalog)
        XCTAssertEqual(Set(facility.map(\.id)).count, 2)
        XCTAssertTrue(facility.allSatisfy { $0.identity.facilityName == "Stone Mountain Golf Club" })
    }

    func testChateauElanLayoutsAreIndependentlySearchable() {
        let woodlands = CourseCatalogSearch.search(query: "Woodlands", in: catalog)
        XCTAssertEqual(woodlands.first?.template.identity.facilityName, "Chateau Elan Golf Club")
        XCTAssertNotNil(woodlands.first?.template.identity.layoutName)

        let chateau = CourseCatalogSearch.filter(query: "Chateau Elan", in: catalog)
        XCTAssertGreaterThanOrEqual(chateau.count, 2)
        XCTAssertEqual(Set(chateau.map(\.id)).count, chateau.count)
    }

    func testPunctuationInsensitiveNameMatch() {
        let bears = CourseCatalogSearch.search(query: "bears best", in: catalog)
        XCTAssertEqual(bears.first?.template.id, "ga-bears-best")

        let apostrophe = CourseCatalogSearch.search(query: "Bear's Best", in: catalog)
        XCTAssertEqual(apostrophe.first?.template.id, "ga-bears-best")
    }

    func testStateIsNotASearchableField() {
        for template in catalog {
            let fields = CourseCatalogSearch.searchableFields(for: template)
            XCTAssertFalse(
                fields.contains { TextNormalizer.normalizeName($0) == "ga" },
                "State must not be searchable — every Georgia seed is GA"
            )
            XCTAssertEqual(template.identity.state, "GA")
        }
    }

    func testShortStateFragmentsDoNotReturnTheEntireCatalog() {
        // Single-letter queries are prefix-only; `ga` is a normal contains query but must not
        // match via identity.state (state is not searchable).
        for query in ["g", "a", "ga", "GA"] {
            let filtered = CourseCatalogSearch.filter(query: query, in: catalog)
            XCTAssertLessThan(
                filtered.count,
                catalog.count,
                "Query \(query) must not dump the entire catalog"
            )
            let searched = CourseCatalogSearch.search(query: query, in: catalog, minimumScore: 0.45)
            XCTAssertLessThan(
                searched.count,
                catalog.count,
                "Ranked search for \(query) must not surface the whole catalog"
            )
        }
    }

    func testSingleCharacterQueriesRequireFieldPrefix() {
        let aFilter = CourseCatalogSearch.filter(query: "a", in: catalog)
        XCTAssertFalse(aFilter.isEmpty, "Prefix hits like Atlanta / Acworth / Alfred should still appear")
        XCTAssertTrue(aFilter.allSatisfy { template in
            CourseCatalogSearch.searchableFields(for: template).contains {
                TextNormalizer.normalizeName($0).hasPrefix("a")
            }
        })

        let gFilter = CourseCatalogSearch.filter(query: "g", in: catalog)
        XCTAssertTrue(gFilter.allSatisfy { template in
            CourseCatalogSearch.searchableFields(for: template).contains {
                TextNormalizer.normalizeName($0).hasPrefix("g")
            }
        })

        // Multi-character contains still works (e.g. city / name "Atlanta").
        let atlanta = CourseCatalogSearch.filter(query: "at", in: catalog)
        XCTAssertTrue(atlanta.contains { $0.identity.city == "Atlanta" })
    }

    func testPartialCompletenessIsBetweenNoneAndComplete() throws {
        let seed = try XCTUnwrap(GeorgiaCourseCatalog.template(withID: "ga-heritage-golf-links"))
        let partial = CourseTemplate(
            identity: seed.identity,
            holeCount: 18,
            pars: Array(repeating: Optional(4), count: 18),
            handicapIndices: [],
            teeSets: [],
            verification: .partial
        )
        XCTAssertEqual(partial.holeDataCompleteness, .partial)
        XCTAssertFalse(partial.hasCompleteHoleData)
        XCTAssertGreaterThan(partial.holeDataCompleteness, HoleDataCompleteness.none)
        XCTAssertLessThan(partial.holeDataCompleteness, HoleDataCompleteness.complete)

        let grouped = CourseCatalogSearch.groupedByHoleDataCompleteness([SteelCanyonTemplate.template, partial, seed])
        XCTAssertEqual(grouped[.complete]?.count, 1)
        XCTAssertEqual(grouped[.partial]?.count, 1)
        XCTAssertEqual(grouped[.none]?.count, 1)
    }
}
