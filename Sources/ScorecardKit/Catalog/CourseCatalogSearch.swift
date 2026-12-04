import Foundation

/// Search and filter helpers over a course catalog.
///
/// Used by the review course picker and the map catalog list. Matching is deliberately forgiving of
/// punctuation and casing (`Bear's Best` ≈ `bears best`) and also hits aliases and layout names, because
/// those are what appear on cards and in casual search.
public enum CourseCatalogSearch {

    /// One hit from a catalog search, with a score so callers can rank suggestions.
    public struct Hit: Sendable, Identifiable {
        public var id: String { template.id }
        public var template: CourseTemplate
        /// `0...1`. Higher is a better match for the query.
        public var score: Double
        /// Which name string produced the best score (display name, alias, city, …).
        public var matchedField: String?

        public init(template: CourseTemplate, score: Double, matchedField: String?) {
            self.template = template
            self.score = score
            self.matchedField = matchedField
        }
    }

    /// Filters `templates` to those whose searchable fields match `query`.
    ///
    /// Empty / whitespace-only queries return the full list unchanged (catalog browse mode).
    /// Single-character queries require a field **prefix** (not a mid-string `contains`) so letters
    /// like `a` / `g` do not dump every Georgia seed whose name happens to include that letter.
    public static func filter(query: String, in templates: [CourseTemplate]) -> [CourseTemplate] {
        let normalizedQuery = TextNormalizer.normalizeName(query)
        guard !normalizedQuery.isEmpty else { return templates }

        return templates.filter { template in
            searchableFields(for: template).contains { field in
                fieldMatches(TextNormalizer.normalizeName(field), query: normalizedQuery)
            }
        }
    }

    /// Ranks catalog courses against a free-text query.
    ///
    /// Substring hits score highly; otherwise fuzzy name similarity is used so a mistyped
    /// `steel canyn` still surfaces Steel Canyon. Returns only hits at or above `minimumScore`,
    /// sorted best-first. Empty queries return every template at score `0` in the input order.
    /// Single-character queries only earn the contains-tier score on a field **prefix**, matching `filter`.
    public static func search(
        query: String,
        in templates: [CourseTemplate],
        minimumScore: Double = 0.45
    ) -> [Hit] {
        let normalizedQuery = TextNormalizer.normalizeName(query)
        guard !normalizedQuery.isEmpty else {
            return templates.map { Hit(template: $0, score: 0, matchedField: nil) }
        }

        var hits: [Hit] = []
        for template in templates {
            var bestScore = 0.0
            var bestField: String?
            for field in searchableFields(for: template) {
                let normalizedField = TextNormalizer.normalizeName(field)
                guard !normalizedField.isEmpty else { continue }

                var score: Double
                if normalizedField == normalizedQuery {
                    score = 1.0
                } else if fieldMatches(normalizedField, query: normalizedQuery) {
                    // Prefer earlier / shorter contains matches (e.g. city "Atlanta" over a long alias).
                    let coverage = Double(normalizedQuery.count) / Double(normalizedField.count)
                    score = 0.82 + (0.17 * coverage)
                } else {
                    score = FuzzyText.similarity(normalizedQuery, normalizedField)
                }

                if score > bestScore {
                    bestScore = score
                    bestField = field
                }
            }
            if bestScore >= minimumScore {
                hits.append(Hit(template: template, score: bestScore, matchedField: bestField))
            }
        }
        return hits.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.template.identity.displayName.localizedCaseInsensitiveCompare(
                rhs.template.identity.displayName
            ) == .orderedAscending
        }
    }

    /// Courses whose hole-level data is complete enough for a map/list "full card" badge.
    public static func coursesWithCompleteHoleData(in templates: [CourseTemplate]) -> [CourseTemplate] {
        templates.filter(\.hasCompleteHoleData)
    }

    /// Groups templates by hole-data completeness for catalog summaries.
    public static func groupedByHoleDataCompleteness(
        _ templates: [CourseTemplate]
    ) -> [HoleDataCompleteness: [CourseTemplate]] {
        Dictionary(grouping: templates, by: \.holeDataCompleteness)
    }

    // MARK: - Internals

    /// Every string a golfer might type when hunting for a course.
    ///
    /// Name, aliases, layout, and city only — not `identity.state`. Every Georgia seed is `GA`, so short
    /// queries like `g` / `a` / `ga` would otherwise match the entire catalog.
    static func searchableFields(for template: CourseTemplate) -> [String] {
        var fields = template.identity.matchableNames
        fields.append(template.identity.displayName)
        fields.append(template.identity.city)
        if let layout = template.identity.layoutName {
            fields.append(layout)
        }
        return Array(Set(fields))
    }

    /// Substring match for multi-character queries; prefix-only for a single character.
    ///
    /// Without the prefix rule, `a` matches every Atlanta/Acworth/Athens seed (and nearly every name
    /// that contains the letter), and `g` matches every `Golf …` name — flooding the picker.
    static func fieldMatches(_ normalizedField: String, query normalizedQuery: String) -> Bool {
        if normalizedQuery.count <= 1 {
            return normalizedField.hasPrefix(normalizedQuery)
        }
        return normalizedField.contains(normalizedQuery)
    }
}
