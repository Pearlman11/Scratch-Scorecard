import SwiftUI
import SwiftData
import ScorecardKit

/// The screen the golfer lands on after a scan: correct what is wrong, confirm, save.
///
/// Organised around the one question that matters — *what should I look at?* Warnings and low-confidence
/// scores come first, the grid is immediately editable, and the original photograph is one tap away so a
/// questionable cell can be checked against the card without leaving the screen.
struct ScorecardReviewView: View {

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var viewModel: ScorecardReviewModel
    @State private var showingPhoto = false
    @State private var showingCoursePicker = false
    @State private var showingTeePicker = false
    @State private var showingPlayerPicker = false
    @State private var showingRemoteSettings = false

    init(scan: ScorecardScanResult, templates: [CourseTemplate]) {
        _viewModel = State(initialValue: ScorecardReviewModel(scan: scan, templates: templates))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                identityCard
                if !viewModel.scorecard.warnings.isEmpty {
                    warningsCard
                }
                if viewModel.shouldShowRemoteParseCard {
                    remoteParseCard
                }
                if !viewModel.scorecard.detectedPlayers.isEmpty {
                    playerPickerCard
                }
                ScorecardGridView(scorecard: $viewModel.scorecard)
                photoCard
                saveSection
            }
            .padding(Theme.cardPadding)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Review Scorecard")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Discard", role: .destructive) { dismiss() }
            }
        }
        .sheet(isPresented: $viewModel.showingRemoteConsent) {
            RemoteParseConsentView {
                Task { await viewModel.acceptRemoteConsentAndRun() }
            }
        }
        .sheet(isPresented: $showingRemoteSettings) {
            RemoteParserSettingsView(settings: .shared)
        }
        .sheet(isPresented: $showingPhoto) {
            OriginalPhotoView(image: viewModel.originalImage, title: viewModel.courseDisplayName)
        }
        .sheet(isPresented: $showingCoursePicker) {
            CoursePickerView(
                templates: viewModel.templates,
                suggestedIDs: viewModel.suggestedCourseIDs,
                selectedID: viewModel.scorecard.candidateCourse?.id
            ) { template in
                Task { await viewModel.selectCourse(template) }
            }
        }
        .sheet(isPresented: $showingTeePicker) {
            TeePickerView(
                tees: viewModel.availableTees,
                selected: viewModel.scorecard.candidateTee
            ) { teeName in
                Task { await viewModel.selectTee(teeName) }
            }
        }
        .confirmationDialog("Which row is yours?", isPresented: $showingPlayerPicker, titleVisibility: .visible) {
            ForEach(viewModel.scorecard.detectedPlayers) { player in
                Button(playerButtonTitle(player)) { viewModel.selectPlayer(player) }
            }
        }
        .alert("Possible duplicate", isPresented: $viewModel.showingDuplicateWarning) {
            Button("Save anyway") { Task { await save(force: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(viewModel.duplicateMessage)
        }
        .alert("Couldn't save", isPresented: $viewModel.showingSaveError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.saveErrorMessage)
        }
        .task {
            viewModel.attach(modelContext: modelContext)
            if viewModel.scorecard.detectedPlayers.count > 1 && viewModel.scorecard.selectedPlayer == nil {
                showingPlayerPicker = true
            }
        }
    }

    // MARK: - AI read

    /// Offered, not applied.
    ///
    /// The single most valuable thing this app can do for a card whose handwriting went unread is ask a
    /// model that is good at handwriting — but that is also the only step that leaves the device, so it is
    /// a button the golfer presses rather than something that happens to them mid-scan. When no proxy is
    /// configured yet the same card still appears on sparse parses, pointing at Settings — ready to run
    /// the moment an endpoint is saved, without inventing any scores in the meantime.
    private var remoteParseCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Read the handwriting with AI", systemImage: "sparkles")
                .font(.headline)

            switch viewModel.remotePhase {
            case .idle:
                Text(viewModel.remoteParseRationale)
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if viewModel.remoteParseNeedsSetup {
                    Button {
                        showingRemoteSettings = true
                    } label: {
                        Text("Set up AI reading")
                            .frame(maxWidth: .infinity, minHeight: Theme.minimumTapTarget)
                    }
                    .buttonStyle(.bordered)
                    Text("Optional. Point Settings at your own HTTPS proxy — nothing leaves this phone until you tap Read with AI. Missing scores stay blank until then.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        Task { await viewModel.runRemoteParse() }
                    } label: {
                        Text("Read with AI")
                            .frame(maxWidth: .infinity, minHeight: Theme.minimumTapTarget)
                    }
                    .buttonStyle(.borderedProminent)
                    Text("Sends this photo to the server you configured. Everything else stays on your phone.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

            case .running:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Reading the handwriting…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: Theme.minimumTapTarget)

            case .finished(let summary):
                Label(summary, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.accent)
                Text("Every score it read is still yours to correct below.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                if viewModel.remoteParseNeedsSetup {
                    Button("Set up AI reading") { showingRemoteSettings = true }
                        .buttonStyle(.bordered)
                } else {
                    Button("Try again") {
                        Task { await viewModel.runRemoteParse() }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.cardPadding)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Theme.cornerRadius))
    }

    // MARK: - Identity

    private var identityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                showingCoursePicker = true
            } label: {
                editableRow(
                    title: "Course",
                    value: viewModel.courseDisplayName,
                    detail: courseDetailLine,
                    needsAttention: viewModel.scorecard.candidateCourse == nil || viewModel.scorecard.courseConfidence < 0.72
                )
            }
            .buttonStyle(.plain)

            Divider()

            Button {
                showingTeePicker = true
            } label: {
                editableRow(
                    title: "Tees",
                    value: viewModel.scorecard.candidateTee ?? "Choose",
                    detail: viewModel.teeDetailDescription,
                    needsAttention: viewModel.scorecard.teeNeedsConfirmation
                )
            }
            .buttonStyle(.plain)
            .disabled(viewModel.availableTees.isEmpty)

            Divider()

            DatePicker("Date played", selection: $viewModel.datePlayed, displayedComponents: .date)
                .font(.subheadline)
        }
        .padding(Theme.cardPadding)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
    }

    private func editableRow(title: String, value: String, detail: String?, needsAttention: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.headline)
                    .foregroundStyle(.primary)
                if let detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(needsAttention ? .orange : .secondary)
                }
            }
            Spacer()
            if needsAttention {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .frame(minHeight: Theme.minimumTapTarget)
    }

    // MARK: - Warnings

    private var warningsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(viewModel.sortedWarnings) { warning in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: warning.severity.symbolName)
                        .foregroundStyle(warning.severity.tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(warning.detail)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                        if !warning.holeNumbers.isEmpty {
                            Text("Holes \(warning.holeNumbers.map(String.init).joined(separator: ", "))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(Theme.cardPadding)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
    }

    // MARK: - Players

    /// The detected roster, shown whenever any scoring row was found.
    ///
    /// Confirming this up front removes a whole class of errors: once the app and the golfer agree on how
    /// many rows are theirs and which one is which, every later question is about a cell rather than about
    /// which row it belongs to. Shown even for a single row, because a foursome whose other three rows went
    /// unread is indistinguishable from a solo round without asking.
    private var playerPickerCard: some View {
        let players = viewModel.scorecard.detectedPlayers
        let count = players.count

        return Button {
            showingPlayerPicker = true
        } label: {
            editableRow(
                title: count == 1 ? "Scoring row" : "Your scores",
                value: viewModel.scorecard.selectedPlayer?.displayName
                    ?? (count == 1 ? players[0].displayName : "Choose which row is yours"),
                detail: count == 1
                    ? "Found 1 row — tap if more golfers were on this card"
                    : "Found \(count) rows: \(players.map(\.displayName).joined(separator: ", "))",
                needsAttention: viewModel.scorecard.selectedPlayer == nil
            )
        }
        .buttonStyle(.plain)
        .padding(Theme.cardPadding)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
    }

    private func playerButtonTitle(_ player: DetectedPlayer) -> String {
        let scored = player.holesWithScores
        let total = player.scoreValues.compactMap { $0 }.reduce(0, +)
        return "\(player.displayName) — \(scored) holes, \(total) strokes"
    }

    // MARK: - Photo

    private var photoCard: some View {
        Button {
            showingPhoto = true
        } label: {
            HStack(spacing: 12) {
                if let image = viewModel.originalImage {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 72, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Original photo")
                        .font(.headline)
                    Text("Tap to compare against the card")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(Theme.cardPadding)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
    }

    // MARK: - Save

    private var saveSection: some View {
        VStack(spacing: 10) {
            if !viewModel.scorecard.holesNeedingReview.isEmpty {
                Text("\(viewModel.scorecard.holesNeedingReview.count) score\(viewModel.scorecard.holesNeedingReview.count == 1 ? "" : "s") still need checking — you can save anyway.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button {
                Task { await save(force: false) }
            } label: {
                Text(viewModel.isSaving ? "Saving…" : "Save Round")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .frame(height: Theme.minimumTapTarget + 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(viewModel.isSaving || viewModel.scorecard.candidateCourse == nil)

            if viewModel.scorecard.candidateCourse == nil {
                Text("Choose a course before saving.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if viewModel.canOfferTemplateLearning {
                Toggle(isOn: $viewModel.shouldSaveLearnedTemplate) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Fill catalog from this card")
                            .font(.subheadline)
                        Text(viewModel.catalogFillDescription)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4)
                .accessibilityHint("Saves printed course data only. Player scores are never written to the catalog.")
            }
        }
    }

    private var courseDetailLine: String? {
        var parts: [String] = []
        if let confidence = viewModel.courseConfidenceDescription {
            parts.append(confidence)
        }
        if viewModel.scorecard.candidateCourse != nil {
            let completeness = viewModel.selectedCourseHoleDataCompleteness
            if completeness != .complete {
                parts.append(completeness.badgeTitle)
            } else {
                parts.append(HoleDataCompleteness.complete.badgeTitle)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func save(force: Bool) async {
        if await viewModel.save(force: force) {
            dismiss()
        }
    }
}
