import SwiftUI
import ScorecardKit

/// Searchable Georgia catalog, opened from the map.
///
/// Complements the pin map: a golfer who knows the name can jump straight to a course, and every row
/// shows whether hole-level data is already on file so it is obvious which cards still need a confirmed
/// scan to fill the catalog.
struct CourseCatalogListView: View {
    let templates: [CourseTemplate]
    let coursesByCatalogID: [String: Course]
    let onSelect: (Course) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var hits: [CourseCatalogSearch.Hit] {
        CourseCatalogSearch.search(query: searchText, in: templates)
    }

    private var completeCount: Int {
        CourseCatalogSearch.coursesWithCompleteHoleData(in: templates).count
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("\(completeCount) of \(templates.count) courses have a full printed card on file.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }

                Section(searchText.isEmpty ? "All Georgia courses" : "Results") {
                    ForEach(hits) { hit in
                        let template = hit.template
                        Button {
                            if let course = coursesByCatalogID[template.id] {
                                onSelect(course)
                                dismiss()
                            }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(template.identity.displayName)
                                        .foregroundStyle(.primary)
                                    Text(template.identity.city + ", GA")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                HoleDataBadge(completeness: template.holeDataCompleteness)
                                if coursesByCatalogID[template.id]?.isPlayed == true {
                                    Image(systemName: "flag.fill")
                                        .font(.caption)
                                        .foregroundStyle(Theme.accent)
                                        .accessibilityLabel("Played")
                                }
                            }
                            .frame(minHeight: Theme.minimumTapTarget)
                        }
                        .buttonStyle(.plain)
                        .disabled(coursesByCatalogID[template.id] == nil)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search Georgia courses")
            .navigationTitle("Course Catalog")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// Compact badge for hole-data completeness on map pins and catalog rows.
struct HoleDataBadge: View {
    let completeness: HoleDataCompleteness
    var compact: Bool = false

    var body: some View {
        switch completeness {
        case .none:
            if !compact {
                Text(completeness.badgeTitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        case .partial, .complete:
            Label(completeness.badgeTitle, systemImage: completeness.symbolName)
                .labelStyle(.titleAndIcon)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(completeness == .complete ? Theme.accent : .secondary)
                .accessibilityLabel(completeness.badgeTitle)
        }
    }
}
