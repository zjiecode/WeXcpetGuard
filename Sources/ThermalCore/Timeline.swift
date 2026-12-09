import Foundation

public struct TimelinePoint: Identifiable {
    public var id: Date { date }
    public let date: Date
    public let temperature: Temperature
    public let segment: Int
}

public enum Timeline {
    public static func points(samples: [Sample], bucketSeconds: TimeInterval = 0) -> [TimelinePoint] {
        var result: [TimelinePoint] = []
        var previousDate: Date?
        var segment = 0
        for sample in samples {
            guard let temperature = sample.temperature else {
                previousDate = nil
                continue
            }
            if sample.startsNewSegment == true
                || (previousDate.map({ sample.date.timeIntervalSince($0) > AlertRules.maxSampleGap }) ?? true) {
                segment += 1
            }
            result.append(TimelinePoint(date: sample.date, temperature: temperature, segment: segment))
            previousDate = sample.date
        }
        guard bucketSeconds > 0 else { return result }
        var bucket: [TimelinePoint] = []
        var reduced: [TimelinePoint] = []
        for point in result {
            if let first = bucket.first, first.segment != point.segment
                || bucketIndex(first.date, seconds: bucketSeconds) != bucketIndex(point.date, seconds: bucketSeconds) {
                reduced.append(contentsOf: extremes(bucket))
                bucket.removeAll(keepingCapacity: true)
            }
            bucket.append(point)
        }
        reduced.append(contentsOf: extremes(bucket))
        return reduced
    }

    private static func bucketIndex(_ date: Date, seconds: TimeInterval) -> Double {
        floor(date.timeIntervalSince1970 / seconds)
    }

    private static func extremes(_ points: [TimelinePoint]) -> [TimelinePoint] {
        guard let first = points.first, let last = points.last else { return [] }
        let low = points.min { $0.temperature.celsius < $1.temperature.celsius } ?? first
        let high = points.max { $0.temperature.celsius < $1.temperature.celsius } ?? last
        var seen = Set<Date>()
        return [first, low, high, last].sorted { $0.date < $1.date }.filter { seen.insert($0.date).inserted }
    }
}
