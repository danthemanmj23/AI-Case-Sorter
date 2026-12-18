//
//  RunModes.swift
//  SorterKit
//
//  How several predictions of the same case (e.g. the crop rotated N times)
//  combine into one decision. Mirrors the PC app's run modes.
//

import Foundation

public struct Classification: Sendable, Equatable {
    public var label: String
    public var confidence: Double
    public init(label: String, confidence: Double) {
        self.label = label
        self.confidence = confidence
    }
}

public enum RunMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Use only the unrotated image.
    case singleImage = "Single Image"
    /// The single most confident prediction across all samples.
    case multiImageHighest = "Highest Confidence"
    /// Per label, average the confidence of samples that predicted it; take the best average.
    case highestAverage = "Highest Average"
    /// The label predicted most often; ties broken by highest average.
    case popularHighestAverage = "Most Popular"

    public var id: String { rawValue }

    public var usesRotations: Bool { self != .singleImage }

    /// Combines top-1 predictions from each sample. `samples[0]` must be the unrotated image.
    public func combine(_ samples: [Classification]) -> Classification? {
        guard let first = samples.first else { return nil }
        switch self {
        case .singleImage:
            return first
        case .multiImageHighest:
            return samples.max { $0.confidence < $1.confidence }
        case .highestAverage, .popularHighestAverage:
            var groups: [String: [Double]] = [:]
            var order: [String] = []
            for s in samples {
                if groups[s.label] == nil { order.append(s.label) }
                groups[s.label, default: []].append(s.confidence)
            }
            let stats = order.map { label -> (label: String, count: Int, mean: Double) in
                let values = groups[label]!
                return (label, values.count, values.reduce(0, +) / Double(values.count))
            }
            let best: (label: String, count: Int, mean: Double)?
            if self == .highestAverage {
                best = stats.max { $0.mean < $1.mean }
            } else {
                best = stats.max { ($0.count, $0.mean) < ($1.count, $1.mean) }
            }
            return best.map { Classification(label: $0.label, confidence: $0.mean) }
        }
    }
}

/// Bin-level decision: several headstamps can share a bin (e.g. FC, FC 20, FC 21), so their
/// probabilities are added up. A confusion between siblings then costs nothing, and the bin's
/// combined confidence is what the floor is compared against.
public enum BinDecision {
    /// - Parameters:
    ///   - distributions: one full probability distribution per sample (e.g. per rotation).
    ///   - bins: headstamp → bin; headstamps not listed belong to the catch-all (0).
    /// - Returns: the winning bin's most likely headstamp, with the bin's summed probability as
    ///   confidence. When the catch-all wins, the confidence is that headstamp's own probability
    ///   (so "confidently an unbinned headstamp" stays distinguishable from "unsure").
    public static func decide(_ distributions: [[String: Double]], bins: [String: Int]) -> Classification? {
        guard !distributions.isEmpty else { return nil }
        var mean: [String: Double] = [:]
        for d in distributions { for (label, p) in d { mean[label, default: 0] += p / Double(distributions.count) } }
        guard !mean.isEmpty else { return nil }
        var binScore: [Int: Double] = [:]
        for (label, p) in mean { binScore[bins[label] ?? 0, default: 0] += p }
        let winner = binScore.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }!.key
        let members = mean.filter { (bins[$0.key] ?? 0) == winner }
        let top = members.max { $0.value < $1.value }!
        let confidence = winner == 0 ? top.value : binScore[winner]!
        return Classification(label: top.key, confidence: confidence)
    }
}
