//
//  CircleFit.swift
//  SorterKit
//
//  Least-squares and RANSAC circle fitting for edge points.
//

import Foundation

public struct Circle: Sendable, Equatable, Codable {
    public var x: Double
    public var y: Double
    public var r: Double
    public init(x: Double, y: Double, r: Double) {
        self.x = x
        self.y = y
        self.r = r
    }

    @inline(__always) func residual(_ p: EdgePoint) -> Double {
        abs(hypot(p.x - x, p.y - y) - r)
    }
}

public struct EdgePoint: Sendable, Equatable {
    public var x: Double
    public var y: Double
    /// Which ray (angle index) the point came from; RANSAC keeps at most one per ray.
    public var ray: Int
    public var strength: Double
    public init(x: Double, y: Double, ray: Int, strength: Double = 1) {
        self.x = x
        self.y = y
        self.ray = ray
        self.strength = strength
    }
}

public enum CircleFit {
    /// Kåsa algebraic fit: minimizes Σ(x²+y²+Dx+Ey+F)². Fast, slightly biased on short arcs.
    public static func algebraic(_ points: [EdgePoint]) -> Circle? {
        guard points.count >= 3 else { return nil }
        // Center the data for numerical stability.
        let mx = points.reduce(0) { $0 + $1.x } / Double(points.count)
        let my = points.reduce(0) { $0 + $1.y } / Double(points.count)
        var suu = 0.0, svv = 0.0, suv = 0.0, suuu = 0.0, svvv = 0.0, suvv = 0.0, svuu = 0.0
        for p in points {
            let u = p.x - mx, v = p.y - my
            suu += u * u; svv += v * v; suv += u * v
            suuu += u * u * u; svvv += v * v * v
            suvv += u * v * v; svuu += v * u * u
        }
        let det = suu * svv - suv * suv
        guard abs(det) > 1e-9 else { return nil }
        let b1 = 0.5 * (suuu + suvv), b2 = 0.5 * (svvv + svuu)
        let uc = (b1 * svv - b2 * suv) / det
        let vc = (suu * b2 - suv * b1) / det
        let r = sqrt(uc * uc + vc * vc + (suu + svv) / Double(points.count))
        guard r.isFinite else { return nil }
        return Circle(x: uc + mx, y: vc + my, r: r)
    }

    /// Geometric (orthogonal-distance) refinement by Gauss–Newton.
    public static func geometric(_ points: [EdgePoint], initial: Circle, iterations: Int = 10) -> Circle {
        guard points.count >= 3 else { return initial }
        var c = initial
        for _ in 0..<iterations {
            var jtj = [[Double]](repeating: [0, 0, 0], count: 3)
            var jtr = [0.0, 0.0, 0.0]
            for p in points {
                let dx = c.x - p.x, dy = c.y - p.y
                let d = max(hypot(dx, dy), 1e-9)
                let res = d - c.r
                let j = [dx / d, dy / d, -1.0]
                for a in 0..<3 {
                    jtr[a] += j[a] * res
                    for b in 0..<3 { jtj[a][b] += j[a] * j[b] }
                }
            }
            guard let step = solve3(jtj, jtr) else { break }
            c.x -= step[0]; c.y -= step[1]; c.r -= step[2]
            if abs(step[0]) + abs(step[1]) + abs(step[2]) < 1e-4 { break }
        }
        return c
    }

    public struct RansacResult: Sendable {
        public var circle: Circle
        public var inliers: [EdgePoint]
        /// Root-mean-square residual of the inliers (px).
        public var rms: Double
    }

    /// RANSAC over 3-point circles, at most one inlier per ray, then algebraic + geometric refit.
    /// Deterministic (seeded) so the same frame always gives the same answer.
    public static func ransac(_ points: [EdgePoint], tolerance: Double = 1.0, iterations: Int = 300,
                              radiusRange: ClosedRange<Double>? = nil, seed: UInt64 = 0x5EED) -> RansacResult? {
        guard points.count >= 3 else { return nil }
        var rng = SplitMix64(seed: seed)
        var best: (circle: Circle, score: Double)?
        for _ in 0..<iterations {
            let a = points[Int(rng.next() % UInt64(points.count))]
            let b = points[Int(rng.next() % UInt64(points.count))]
            let c = points[Int(rng.next() % UInt64(points.count))]
            guard a.ray != b.ray, b.ray != c.ray, a.ray != c.ray,
                  let circle = circleThrough(a, b, c) else { continue }
            if let range = radiusRange, !range.contains(circle.r) { continue }
            let score = inlierScore(points, circle, tolerance)
            if score > (best?.score ?? 0) { best = (circle, score) }
        }
        guard var circle = best?.circle else { return nil }
        var inliers: [EdgePoint] = []
        for _ in 0..<2 {
            inliers = bestPerRay(points, circle, tolerance: tolerance * 1.5)
            guard inliers.count >= 3, let alg = algebraic(inliers) else { break }
            circle = geometric(inliers, initial: alg)
        }
        inliers = bestPerRay(points, circle, tolerance: tolerance * 1.5)
        guard !inliers.isEmpty else { return nil }
        let rms = sqrt(inliers.reduce(0) { $0 + pow(circle.residual($1), 2) } / Double(inliers.count))
        return RansacResult(circle: circle, inliers: inliers, rms: rms)
    }

    /// Sum over rays of the strongest inlier edge on that ray (so a strong outer rim beats a
    /// weaker concentric edge such as a bevel, even though both span every ray).
    static func inlierScore(_ points: [EdgePoint], _ circle: Circle, _ tolerance: Double) -> Double {
        var best: [Int: Double] = [:]
        for p in points where circle.residual(p) <= tolerance {
            best[p.ray] = max(best[p.ray] ?? 0, p.strength)
        }
        return best.values.reduce(0, +)
    }

    static func bestPerRay(_ points: [EdgePoint], _ circle: Circle, tolerance: Double) -> [EdgePoint] {
        var best: [Int: (EdgePoint, Double)] = [:]
        for p in points {
            let r = circle.residual(p)
            guard r <= tolerance else { continue }
            if let current = best[p.ray], current.1 <= r { continue }
            best[p.ray] = (p, r)
        }
        return best.values.map(\.0)
    }

    static func circleThrough(_ a: EdgePoint, _ b: EdgePoint, _ c: EdgePoint) -> Circle? {
        let d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
        guard abs(d) > 1e-6 else { return nil }
        let a2 = a.x * a.x + a.y * a.y, b2 = b.x * b.x + b.y * b.y, c2 = c.x * c.x + c.y * c.y
        let ux = (a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d
        let uy = (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d
        return Circle(x: ux, y: uy, r: hypot(a.x - ux, a.y - uy))
    }

    static func solve3(_ m: [[Double]], _ v: [Double]) -> [Double]? {
        let det = m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1])
            - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
            + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
        guard abs(det) > 1e-12 else { return nil }
        func replaced(_ col: Int) -> Double {
            var mm = m
            for r in 0..<3 { mm[r][col] = v[r] }
            return mm[0][0] * (mm[1][1] * mm[2][2] - mm[1][2] * mm[2][1])
                - mm[0][1] * (mm[1][0] * mm[2][2] - mm[1][2] * mm[2][0])
                + mm[0][2] * (mm[1][0] * mm[2][1] - mm[1][1] * mm[2][0])
        }
        return [replaced(0) / det, replaced(1) / det, replaced(2) / det]
    }
}

/// Small deterministic PRNG.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
