import Foundation

/// Promotes a reviewed scan into a reusable `CourseTemplate`.
///
/// This is how the catalog grows without anyone inventing data. The seed catalog ships fifteen Georgia
/// courses with no hole-level data, because that data was not available to transcribe. After a golfer
/// scans one of those courses and confirms the card on the review screen, the printed values on that card
/// *are* authoritative — a golfer looking at the physical card is a better source than a guess — so they
/// are saved as a `.userConfirmed` template and improve every later scan of that course.
///
/// The safeguards that keep this from becoming a fabrication channel:
///
/// - Only static fields are promoted. Scores are never part of a template.
/// - A field is promoted only if it was read from the card or typed by the golfer; a value that came from
///   another template is not re-promoted, so an error cannot be laundered into a second source.
/// - A template is built only when the static data is complete enough to be useful, so a half-read card
///   cannot displace a better read later.
/// - Gap-fill against a partial catalog entry never overwrites a value already on file; it only fills
///   holes the catalog still lacks, using a pre-reparse snapshot when needed so template provenance
///   cannot erase the card's OCR evidence.
public enum LearnedTemplateBuilder {

    public enum BuildFailure: Error, LocalizedError, Sendable {
        case noCourseSelected
        case insufficientStaticData(missingPars: [Int])
        case noGapsToFill

        public var errorDescription: String? {
            switch self {
            case .noCourseSelected:
                return "Choose which course this card belongs to before saving it as a template."
            case .insufficientStaticData(let missing):
                return "Par is still missing for hole\(missing.count == 1 ? "" : "s") \(missing.map(String.init).joined(separator: ", "))."
            case .noGapsToFill:
                return "This card has no new printed layout values that the catalog is missing."
            }
        }
    }

    /// Printed static rows captured before a template-restoring re-parse replaces OCR provenance.
    ///
    /// Scores are intentionally absent — a snapshot is only ever used to fill catalog gaps.
    public struct PromotableStaticSnapshot: Sendable, Equatable {
        public struct Hole: Sendable, Equatable {
            public var holeNumber: Int
            public var par: Int?
            public var handicapIndex: Int?
            public var yardage: Int?

            public init(holeNumber: Int, par: Int?, handicapIndex: Int?, yardage: Int?) {
                self.holeNumber = holeNumber
                self.par = par
                self.handicapIndex = handicapIndex
                self.yardage = yardage
            }
        }

        public var holes: [Hole]
        public var teeName: String?

        public init(holes: [Hole], teeName: String? = nil) {
            self.holes = holes.sorted { $0.holeNumber < $1.holeNumber }
            self.teeName = teeName
        }

        public var isEmpty: Bool {
            holes.allSatisfy { $0.par == nil && $0.handicapIndex == nil && $0.yardage == nil }
        }

        /// Keeps only `.ocr` / `.userEdited` static fields from the live card.
        public static func capturingPromotable(from scorecard: ParsedScorecard) -> PromotableStaticSnapshot {
            let holes = scorecard.holes.map { hole in
                Hole(
                    holeNumber: hole.holeNumber,
                    par: LearnedTemplateBuilder.isPromotable(hole.par) ? hole.par.value : nil,
                    handicapIndex: LearnedTemplateBuilder.isPromotable(hole.handicapIndex) ? hole.handicapIndex.value : nil,
                    yardage: LearnedTemplateBuilder.isPromotable(hole.yardage) ? hole.yardage.value : nil
                )
            }
            return PromotableStaticSnapshot(holes: holes, teeName: scorecard.candidateTee)
        }

        /// Prefer a fresh printed capture when the live card still has OCR/userEdited static rows;
        /// otherwise keep the earlier snapshot so a later course pick cannot erase printed evidence.
        public static func preservingPrinted(
            existing: PromotableStaticSnapshot?,
            capturingFrom scorecard: ParsedScorecard
        ) -> PromotableStaticSnapshot? {
            let capture = capturingPromotable(from: scorecard)
            if !capture.isEmpty { return capture }
            return existing
        }
    }

    /// Whether this parse could be saved as a template for `identity`.
    public static func canBuildTemplate(from scorecard: ParsedScorecard) -> Bool {
        guard scorecard.candidateCourse != nil, scorecard.holeCount > 0 else { return false }
        return scorecard.holes.allSatisfy { $0.par.hasValue && isPromotable($0.par) }
    }

    /// Whether the card (or a pre-reparse snapshot) can fill missing static fields on `existing`.
    ///
    /// Used when the catalog entry already `mayRestoreStaticData` but is still incomplete: a re-parse
    /// would replace OCR rows with template provenance, so gap-fill reads either surviving OCR fields or
    /// an earlier snapshot — never player scores, never overwriting known catalog values.
    public static func canFillGaps(
        in existing: CourseTemplate,
        from scorecard: ParsedScorecard
    ) -> Bool {
        canFillGaps(in: existing, from: PromotableStaticSnapshot.capturingPromotable(from: scorecard))
    }

    public static func canFillGaps(
        in existing: CourseTemplate,
        from snapshot: PromotableStaticSnapshot
    ) -> Bool {
        // `.complete` now means every tee on file is full, so this gate no longer blocks gap-fill of
        // sibling tees that still have nils (those templates stay `.partial`).
        guard existing.holeDataCompleteness != .complete else { return false }
        guard !snapshot.isEmpty else { return false }
        return !gapFillPlan(existing: existing, snapshot: snapshot).isEmpty
    }

    /// What static fields on this card are eligible to fill the catalog — never player scores.
    ///
    /// Used by the review screen to explain the "save printed layout" offer without inventing numbers.
    public static func catalogFillSummary(from scorecard: ParsedScorecard) -> String? {
        guard canBuildTemplate(from: scorecard) else { return nil }

        var parts: [String] = ["pars"]
        let promotableHandicaps = scorecard.holes.filter { isPromotable($0.handicapIndex) }.count
        if promotableHandicaps > 0 {
            parts.append("handicaps")
        }
        let promotableYardages = scorecard.holes.filter { isPromotable($0.yardage) }.count
        if promotableYardages > 0 {
            let tee = scorecard.candidateTee.map { "\($0) yardages" } ?? "yardages"
            parts.append(tee)
        }

        return summarySentence(parts: parts, prefix: "Saves the printed")
    }

    /// Explains a gap-fill offer against a partial catalog entry.
    public static func gapFillSummary(
        existing: CourseTemplate,
        from scorecard: ParsedScorecard
    ) -> String? {
        gapFillSummary(
            existing: existing,
            from: PromotableStaticSnapshot.capturingPromotable(from: scorecard)
        )
    }

    public static func gapFillSummary(
        existing: CourseTemplate,
        from snapshot: PromotableStaticSnapshot
    ) -> String? {
        let plan = gapFillPlan(existing: existing, snapshot: snapshot)
        guard !plan.isEmpty else { return nil }
        return summarySentence(parts: plan, prefix: "Fills missing") + " Known catalog values stay put; player scores are never stored."
    }

    /// Builds a `.userConfirmed` template from a reviewed card.
    ///
    /// - Parameters:
    ///   - scorecard: the card as the golfer confirmed it.
    ///   - existing: the catalog entry being improved, when there is one. Its identity and version are
    ///     carried forward so the improved template replaces rather than duplicates it.
    public static func build(
        from scorecard: ParsedScorecard,
        improving existing: CourseTemplate?
    ) throws -> CourseTemplate {
        guard let identity = scorecard.candidateCourse ?? existing?.identity else {
            throw BuildFailure.noCourseSelected
        }
        let holeCount = scorecard.holeCount
        guard holeCount > 0 else { throw BuildFailure.insufficientStaticData(missingPars: []) }

        let missingPars = scorecard.holes
            .filter { !$0.par.hasValue || !isPromotable($0.par) }
            .map(\.holeNumber)
        guard missingPars.isEmpty else {
            throw BuildFailure.insufficientStaticData(missingPars: missingPars)
        }

        let pars: [Int?] = scorecard.holes.sorted { $0.holeNumber < $1.holeNumber }.map { $0.par.value }
        let handicaps: [Int?] = scorecard.holes
            .sorted { $0.holeNumber < $1.holeNumber }
            .map { isPromotable($0.handicapIndex) ? $0.handicapIndex.value : nil }

        // Only the tee that was actually on the card gets yardages. Other tees stay unknown rather than
        // being back-filled from a rating or a ratio.
        var teeSets = existing?.teeSets ?? []
        if let teeName = scorecard.candidateTee {
            let yardages: [Int?] = scorecard.holes
                .sorted { $0.holeNumber < $1.holeNumber }
                .map { isPromotable($0.yardage) ? $0.yardage.value : nil }
            if yardages.contains(where: { $0 != nil }) {
                let colorName = RowLabelLexicon.teeNames[TextNormalizer.normalizeLabel(teeName)] ?? nil
                let newTee = TeeSetTemplate(name: teeName, colorName: colorName, yardages: yardages)
                if let index = teeSets.firstIndex(where: { TextNormalizer.normalizeName($0.name) == TextNormalizer.normalizeName(teeName) }) {
                    teeSets[index] = mergeTee(existing: teeSets[index], incoming: newTee)
                } else {
                    teeSets.append(newTee)
                }
            }
        }

        let allTeesComplete = !teeSets.isEmpty && teeSets.allSatisfy(\.hasCompleteYardages)
        let handicapsComplete = !handicaps.contains(where: { $0 == nil })
        let verification: TemplateVerificationStatus = (allTeesComplete && handicapsComplete) ? .userConfirmed : .partial

        return CourseTemplate(
            identity: identity,
            holeCount: holeCount,
            pars: pars,
            handicapIndices: handicaps,
            teeSets: teeSets,
            verification: verification,
            source: "Confirmed by the golfer from a scanned scorecard on \(Self.dateFormatter.string(from: Date())).",
            templateVersion: (existing?.templateVersion ?? 0) + 1,
            latitude: existing?.latitude,
            longitude: existing?.longitude
        )
    }

    /// Fills only the static fields `existing` still lacks, using promotable values from the live card.
    public static func fillGaps(
        in existing: CourseTemplate,
        from scorecard: ParsedScorecard
    ) throws -> CourseTemplate {
        try fillGaps(in: existing, from: PromotableStaticSnapshot.capturingPromotable(from: scorecard))
    }

    /// Fills only the static fields `existing` still lacks, using a pre-reparse OCR snapshot.
    ///
    /// Known catalog values win hole-by-hole. Player scores are never read from the snapshot (it does not
    /// carry them). Throws `noGapsToFill` when the catalog is already complete or the snapshot has
    /// nothing missing (a new tee name alone must not rewrite a full card).
    public static func fillGaps(
        in existing: CourseTemplate,
        from snapshot: PromotableStaticSnapshot
    ) throws -> CourseTemplate {
        guard existing.holeDataCompleteness != .complete else {
            throw BuildFailure.noGapsToFill
        }
        let plan = gapFillPlan(existing: existing, snapshot: snapshot)
        guard !plan.isEmpty else { throw BuildFailure.noGapsToFill }

        let holeCount = max(existing.holeCount, snapshot.holes.map(\.holeNumber).max() ?? 0)
        guard holeCount > 0 else { throw BuildFailure.insufficientStaticData(missingPars: []) }

        var pars = padded(existing.pars, count: holeCount)
        var handicaps = padded(existing.handicapIndices, count: holeCount)
        for hole in snapshot.holes {
            let index = hole.holeNumber - 1
            guard index >= 0, index < holeCount else { continue }
            if pars[index] == nil, let par = hole.par {
                pars[index] = par
            }
            if handicaps[index] == nil, let handicap = hole.handicapIndex {
                handicaps[index] = handicap
            }
        }

        var teeSets = existing.teeSets
        if let teeName = snapshot.teeName {
            let yardages: [Int?] = (1...holeCount).map { number in
                snapshot.holes.first(where: { $0.holeNumber == number })?.yardage
            }
            if yardages.contains(where: { $0 != nil }) {
                let colorName = RowLabelLexicon.teeNames[TextNormalizer.normalizeLabel(teeName)] ?? nil
                let incoming = TeeSetTemplate(name: teeName, colorName: colorName, yardages: yardages)
                if let index = teeSets.firstIndex(where: {
                    TextNormalizer.normalizeName($0.name) == TextNormalizer.normalizeName(teeName)
                }) {
                    // Gap-fill keeps known yardages; only nils accept the card.
                    teeSets[index] = fillTeeGaps(existing: teeSets[index], incoming: incoming)
                } else {
                    teeSets.append(incoming)
                }
            }
        }

        let allTeesComplete = !teeSets.isEmpty && teeSets.allSatisfy(\.hasCompleteYardages)
        let handicapsComplete = handicaps.count == holeCount && !handicaps.contains(where: { $0 == nil })
        let parsComplete = pars.count == holeCount && !pars.contains(where: { $0 == nil })
        let verification: TemplateVerificationStatus =
            (parsComplete && handicapsComplete && allTeesComplete) ? .userConfirmed : .partial

        return CourseTemplate(
            identity: existing.identity,
            holeCount: holeCount,
            pars: pars,
            handicapIndices: handicaps,
            teeSets: teeSets,
            verification: verification,
            source: "Gap-filled from a scanned scorecard on \(Self.dateFormatter.string(from: Date())).",
            templateVersion: existing.templateVersion + 1,
            latitude: existing.latitude,
            longitude: existing.longitude
        )
    }

    /// A field may be promoted when the golfer read it off this card, not when another template supplied it.
    ///
    /// `.solvedFromSubtotal` is excluded for a different reason than the rest: it is not untrustworthy, it
    /// is simply never course data. That provenance only ever attaches to a player's score, derived from
    /// their written OUT or IN total. A par or yardage carrying it would mean something had gone badly
    /// wrong upstream, and promoting it into a template would turn one card's arithmetic into a claim
    /// about the course itself.
    fileprivate static func isPromotable(_ field: ParsedField<Int>) -> Bool {
        switch field.provenance {
        case .ocr, .userEdited:
            return field.hasValue
        case .verifiedCourseTemplate, .inferredFromLayout, .multimodalFallback, .solvedFromSubtotal, .none:
            return false
        }
    }

    /// Keeps a known yardage over an unknown one, hole by hole (incoming wins when building fresh).
    private static func mergeTee(existing: TeeSetTemplate, incoming: TeeSetTemplate) -> TeeSetTemplate {
        var merged = existing
        let count = max(existing.yardages.count, incoming.yardages.count)
        var yardages = [Int?](repeating: nil, count: count)
        for index in 0..<count {
            let existingValue = existing.yardages.indices.contains(index) ? existing.yardages[index] : nil
            let incomingValue = incoming.yardages.indices.contains(index) ? incoming.yardages[index] : nil
            yardages[index] = incomingValue ?? existingValue
        }
        merged.yardages = yardages
        merged.colorName = existing.colorName ?? incoming.colorName
        return merged
    }

    /// Gap-fill tee merge: catalog values win; the card only supplies nils.
    private static func fillTeeGaps(existing: TeeSetTemplate, incoming: TeeSetTemplate) -> TeeSetTemplate {
        var merged = existing
        let count = max(existing.yardages.count, incoming.yardages.count)
        var yardages = [Int?](repeating: nil, count: count)
        for index in 0..<count {
            let existingValue = existing.yardages.indices.contains(index) ? existing.yardages[index] : nil
            let incomingValue = incoming.yardages.indices.contains(index) ? incoming.yardages[index] : nil
            yardages[index] = existingValue ?? incomingValue
        }
        merged.yardages = yardages
        merged.colorName = existing.colorName ?? incoming.colorName
        return merged
    }

    private static func padded(_ values: [Int?], count: Int) -> [Int?] {
        if values.count >= count { return Array(values.prefix(count)) }
        return values + Array(repeating: nil, count: count - values.count)
    }

    /// Which printed-layout categories the snapshot can still teach `existing`.
    private static func gapFillPlan(
        existing: CourseTemplate,
        snapshot: PromotableStaticSnapshot
    ) -> [String] {
        let holeCount = max(existing.holeCount, snapshot.holes.map(\.holeNumber).max() ?? 0)
        guard holeCount > 0 else { return [] }

        var parts: [String] = []
        let pars = padded(existing.pars, count: holeCount)
        let handicaps = padded(existing.handicapIndices, count: holeCount)

        let canFillPar = snapshot.holes.contains { hole in
            let index = hole.holeNumber - 1
            guard pars.indices.contains(index) else { return hole.par != nil }
            return pars[index] == nil && hole.par != nil
        }
        if canFillPar { parts.append("pars") }

        let canFillHandicap = snapshot.holes.contains { hole in
            let index = hole.holeNumber - 1
            guard handicaps.indices.contains(index) else { return hole.handicapIndex != nil }
            return handicaps[index] == nil && hole.handicapIndex != nil
        }
        if canFillHandicap { parts.append("handicaps") }

        if let teeName = snapshot.teeName {
            let existingTee = existing.teeSet(named: teeName)
            let canFillYardage = snapshot.holes.contains { hole in
                guard hole.yardage != nil else { return false }
                let index = hole.holeNumber - 1
                guard let existingTee, existingTee.yardages.indices.contains(index) else { return true }
                return existingTee.yardages[index] == nil
            }
            if canFillYardage {
                parts.append("\(teeName) yardages")
            }
        }

        return parts
    }

    private static func summarySentence(parts: [String], prefix: String) -> String {
        if parts == ["pars"], prefix == "Saves the printed" {
            return "Saves the printed par row so later scans of this course can fill missing cells."
        }
        let joined: String
        switch parts.count {
        case 0:
            return "\(prefix) layout from this card into the catalog."
        case 1:
            joined = parts[0]
        case 2:
            joined = "\(parts[0]) and \(parts[1])"
        default:
            joined = parts.dropLast().joined(separator: ", ") + ", and \(parts.last!)"
        }
        if prefix == "Saves the printed" {
            return "\(prefix) \(joined) from this card into the catalog. Player scores are never stored."
        }
        return "\(prefix) \(joined) from this card into the catalog."
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}
