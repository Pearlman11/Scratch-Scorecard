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
        XCTAssertTrue(atlanta.allSatisfy { $0.identity.city == "Atlanta" })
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
        XCTAssertTrue(summary.lowercased().contains("par"))
        XCTAssertTrue(summary.lowercased().contains("yard"))
        XCTAssertFalse(summary.lowercased().contains("score"))
    }
}
