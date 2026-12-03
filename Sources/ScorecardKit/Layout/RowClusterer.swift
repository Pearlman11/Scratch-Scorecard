import Foundation

/// Groups OCR observations into table rows, correcting for page skew first.
///
/// Photographs of a scorecard held in one hand are rarely square to the camera. Even one or two degrees of
/// rotation is enough to make hole 1's cell sit in a different y-band than hole 18's, which silently
/// splits a single row into two and destroys the table. Deskewing before clustering is therefore not a
/// polish step — it is what makes row clustering work at all.
public struct RowClusterer: Sendable {

    public struct Configuration: Sendable {
        /// Row band tolerance as a multiple of the median glyph height.
        public var rowToleranceFactor: Double
        /// Minimum vertical overlap that forces two observations into the same row regardless of centres.
        public var forcedOverlapRatio: Double
        /// Largest skew we will attempt to correct, in radians (about 12°).
        public var maxSkewRadians: Double
        /// Skew below this is ignored as noise (about 0.2°).
        public var minSkewRadians: Double
        /// Largest horizontal gap, in normalized units, that still counts as "the next cell to the right"
        /// when estimating skew.
        public var neighbourMaxGap: Double

        /// Extra slack, as a multiple of median glyph height, used only when merging horizontally
        /// complementary fragments of one handwritten row that the first pass split apart.
        public var fragmentMergeToleranceFactor: Double
        /// Maximum horizontal overlap ratio at which two nearby clusters are still treated as
        /// complementary fragments of one row rather than two stacked rows.
        public var fragmentMaxHorizontalOverlap: Double

        public init(
            rowToleranceFactor: Double = 0.62,
            forcedOverlapRatio: Double = 0.40,
            maxSkewRadians: Double = 0.21,
            minSkewRadians: Double = 0.0035,
            neighbourMaxGap: Double = 0.14,
            fragmentMergeToleranceFactor: Double = 0.85,
            fragmentMaxHorizontalOverlap: Double = 0.35
        ) {
            self.rowToleranceFactor = rowToleranceFactor
            self.forcedOverlapRatio = forcedOverlapRatio
            self.maxSkewRadians = maxSkewRadians
            self.minSkewRadians = minSkewRadians
            self.neighbourMaxGap = neighbourMaxGap
            self.fragmentMergeToleranceFactor = fragmentMergeToleranceFactor
            self.fragmentMaxHorizontalOverlap = fragmentMaxHorizontalOverlap
        }
    }

    public var configuration: Configuration

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    public struct Result: Sendable {
        public var rows: [DetectedRow]
        public var skewRadians: Double
        public var medianTextHeight: Double
        /// Observations after deskew, in the same order as the input.
        public var deskewedObservations: [TextObservation]
        /// The point the deskew rotation was applied about. Needed to map a rect derived from the
        /// deskewed grid back onto the original photograph, which is what a targeted re-read of a single
        /// cell has to do before it can crop the image.
        public var skewPivotX: Double
        public var skewPivotY: Double
    }

    public func clusterRows(from observations: [TextObservation]) -> Result {
        guard !observations.isEmpty else {
            return Result(rows: [], skewRadians: 0, medianTextHeight: 0, deskewedObservations: [], skewPivotX: 0.5, skewPivotY: 0.5)
        }

        let skew = estimateSkew(observations)
        let pivot = centroid(of: observations)
        let deskewed: [TextObservation]
        if abs(skew) >= configuration.minSkewRadians {
            deskewed = observations.map { $0.rotated(by: -skew, around: pivot) }
        } else {
            deskewed = observations
        }

        let medianHeight = median(deskewed.map(\.rect.height)) ?? 0.02
        let rows = buildRows(from: deskewed, medianHeight: medianHeight)
        return Result(
            rows: rows,
            skewRadians: abs(skew) >= configuration.minSkewRadians ? skew : 0,
            medianTextHeight: medianHeight,
            deskewedObservations: deskewed,
            skewPivotX: pivot.x,
            skewPivotY: pivot.y
        )
    }

    // MARK: - Skew

    /// Median angle from each observation to its nearest right-hand neighbour on the same visual line.
    ///
    /// The median is used rather than a fit because a scorecard contains vertical labels, logos and stray
    /// marks whose pairings would drag a least-squares estimate off by several degrees.
    public func estimateSkew(_ observations: [TextObservation]) -> Double {
        guard observations.count >= 4 else { return 0 }
        let sorted = observations.sorted { $0.rect.minX < $1.rect.minX }
        var angles: [Double] = []
        angles.reserveCapacity(sorted.count)

        for (index, observation) in sorted.enumerated() {
            var best: TextObservation?
            var bestGap = Double.greatestFiniteMagnitude
            // Only look forward: `sorted` is by minX, so the neighbour is always later in the array.
            for candidate in sorted[(index + 1)...] {
                let gap = candidate.rect.minX - observation.rect.maxX
                if gap > configuration.neighbourMaxGap { break }
                guard gap > -observation.rect.width * 0.5 else { continue }
                guard observation.rect.verticalOverlapRatio(with: candidate.rect) > 0.35 else { continue }
                if gap < bestGap {
                    bestGap = gap
                    best = candidate
                }
            }
            guard let neighbour = best else { continue }
            let dx = neighbour.rect.midX - observation.rect.midX
            let dy = neighbour.rect.midY - observation.rect.midY
            guard dx > 1e-6 else { continue }
            let angle = atan2(dy, dx)
            guard abs(angle) <= configuration.maxSkewRadians else { continue }
            angles.append(angle)
        }

        guard angles.count >= 3, let value = median(angles) else { return 0 }
        return value
    }

    private func centroid(of observations: [TextObservation]) -> (x: Double, y: Double) {
        let count = Double(observations.count)
        let x = observations.map(\.rect.midX).reduce(0, +) / count
        let y = observations.map(\.rect.midY).reduce(0, +) / count
        return (x, y)
    }

    // MARK: - Rows

    private func buildRows(from observations: [TextObservation], medianHeight: Double) -> [DetectedRow] {
        let tolerance = max(medianHeight * configuration.rowToleranceFactor, 0.004)
        let sorted = observations.sorted { lhs, rhs in
            if abs(lhs.rect.midY - rhs.rect.midY) > 1e-9 { return lhs.rect.midY < rhs.rect.midY }
            return lhs.rect.minX < rhs.rect.minX
        }

        var clusters: [[TextObservation]] = []
        var currentCluster: [TextObservation] = []
        var currentSum = 0.0
        var currentRect: CardRect?

        for observation in sorted {
            guard let rect = currentRect else {
                currentCluster = [observation]
                currentSum = observation.rect.midY
                currentRect = observation.rect
                continue
            }
            let mean = currentSum / Double(currentCluster.count)
            let withinTolerance = abs(observation.rect.midY - mean) <= tolerance
            let stronglyOverlapping = rect.verticalOverlapRatio(with: observation.rect) >= configuration.forcedOverlapRatio

            if withinTolerance || stronglyOverlapping {
                currentCluster.append(observation)
                currentSum += observation.rect.midY
                currentRect = rect.union(observation.rect)
            } else {
                clusters.append(currentCluster)
                currentCluster = [observation]
                currentSum = observation.rect.midY
                currentRect = observation.rect
            }
        }
        if !currentCluster.isEmpty { clusters.append(currentCluster) }

        // Handwriting varies in glyph height enough that cells of one score row can land in two y-bands
        // after the first greedy pass. A second pass reunites horizontally complementary fragments
        // without gluing a player row onto the printed row above it (those occupy the same x-range).
        let merged = mergeFragmentedRows(clusters, medianHeight: medianHeight)

        return merged.enumerated().map { index, cluster in
            let ordered = cluster.sorted { $0.rect.minX < $1.rect.minX }
            let rect = ordered.dropFirst().reduce(ordered[0].rect) { $0.union($1.rect) }
            return DetectedRow(index: index, observations: ordered, rect: rect)
        }
    }

    /// Rejoins adjacent clusters that look like pieces of one row rather than two stacked rows.
    func mergeFragmentedRows(
        _ clusters: [[TextObservation]],
        medianHeight: Double
    ) -> [[TextObservation]] {
        guard clusters.count >= 2 else { return clusters }
        let mergeTolerance = max(medianHeight * configuration.fragmentMergeToleranceFactor, 0.006)

        var result: [[TextObservation]] = []
        var index = 0
        while index < clusters.count {
            var current = clusters[index]
            var currentMean = meanY(current)
            var nextIndex = index + 1
            while nextIndex < clusters.count {
                let candidate = clusters[nextIndex]
                let candidateMean = meanY(candidate)
                guard abs(candidateMean - currentMean) <= mergeTolerance else { break }
                guard areHorizontallyComplementary(current, candidate) else { break }
                current += candidate
                currentMean = meanY(current)
                nextIndex += 1
            }
            result.append(current)
            index = nextIndex
        }
        return result
    }

    /// Two clusters belong to one row when they sit in roughly the same band but cover different
    /// horizontal spans — the classic "holes 1–8 in one band, 9–18 a hair lower" handwriting split.
    /// Stacked rows (par above player, two golfers) share nearly the same x-range and must not merge.
    func areHorizontallyComplementary(
        _ lhs: [TextObservation],
        _ rhs: [TextObservation]
    ) -> Bool {
        guard let left = unionRect(of: lhs), let right = unionRect(of: rhs) else { return false }
        let overlap = max(0, min(left.maxX, right.maxX) - max(left.minX, right.minX))
        let smallerWidth = min(left.width, right.width)
        guard smallerWidth > 1e-9 else { return false }
        return (overlap / smallerWidth) <= configuration.fragmentMaxHorizontalOverlap
    }

    func meanY(_ observations: [TextObservation]) -> Double {
        guard !observations.isEmpty else { return 0 }
        return observations.map(\.rect.midY).reduce(0, +) / Double(observations.count)
    }

    func unionRect(of observations: [TextObservation]) -> CardRect? {
        guard let first = observations.first else { return nil }
        return observations.dropFirst().reduce(first.rect) { $0.union($1.rect) }
    }

    // MARK: - Helpers

    func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[middle] }
        return (sorted[middle - 1] + sorted[middle]) / 2
    }
}
