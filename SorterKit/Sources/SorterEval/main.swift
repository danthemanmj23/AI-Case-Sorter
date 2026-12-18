//
//  SorterEval — run the case locator over captured raw frames and report how it did.
//
//  Usage: SorterEval <frames-folder> [--out <dir>] [--radius <calibrated R px>]
//  Frames are the app's Debug/Frames/<session>/<seq>_<label>_<burst>.jpg files.
//  Writes results.csv and contact sheets (failures first) to --out (default <folder>/eval).
//

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import SorterKit

let allArgs = Array(CommandLine.arguments.dropFirst())
guard let folderArg = allArgs.first else {
    print("usage: SorterEval <frames-folder> [--out <dir>] [--radius <px>]")
    exit(2)
}
let args = Array(allArgs.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
let folder = URL(fileURLWithPath: (folderArg as NSString).expandingTildeInPath)
let out = option("--out").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    ?? folder.appendingPathComponent("eval")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var config = LocatorConfig()
if let r = option("--radius").flatMap(Double.init) { config.calibratedRadius = r }
let locator = CaseLocator(config: config)

struct Row {
    var file: String
    var seq: Int
    var label: String
    var burst: Int
    var loc: CaseLocation
    var image: CGImage
    var isEmptyLabel: Bool { label.lowercased().hasPrefix("empty") }
}

let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    .filter { ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
print("Locating \(files.count) frames in \(folder.path)…")
var rows: [Row] = []
for url in files {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
    let parts = url.deletingPathExtension().lastPathComponent.split(separator: "_").map(String.init)
    let seq = Int(parts.first ?? "") ?? 0
    let burst = Int(parts.last ?? "") ?? 0
    let label = parts.count >= 3 ? parts[1..<(parts.count - 1)].joined(separator: "_") : "unknown"
    // Frames labelled "skip…" (e.g. while cases travel from the tube to the camera station) are ignored.
    if label.lowercased().hasPrefix("skip") { continue }
    rows.append(Row(file: url.lastPathComponent, seq: seq, label: label, burst: burst, loc: locator.locate(img), image: img))
}

// MARK: CSV
var csv = "file,label,burst,verdict,confidence,x,y,r,primer_ratio,rms,inliers,max_gap,coverage,contrast,sharpness,ms\n"
for r in rows {
    let l = r.loc
    csv += [r.file, r.label, "\(r.burst)", l.verdict.rawValue, String(format: "%.3f", l.confidence),
            l.rim.map { String(format: "%.2f", $0.x) } ?? "", l.rim.map { String(format: "%.2f", $0.y) } ?? "",
            l.rim.map { String(format: "%.2f", $0.r) } ?? "", l.primerRatio.map { String(format: "%.3f", $0) } ?? "",
            String(format: "%.2f", l.rms), String(format: "%.2f", l.inlierFraction), String(format: "%.0f", l.maxGapDegrees),
            String(format: "%.2f", l.frameCoverage), String(format: "%.1f", l.contrast),
            String(format: "%.2f", l.sharpness), String(format: "%.1f", l.milliseconds)].joined(separator: ",") + "\n"
}
try csv.write(to: out.appendingPathComponent("results.csv"), atomically: true, encoding: .utf8)

// MARK: Metrics
func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "n/a" : String(format: "%.1f%% (%d/%d)", 100 * Double(a) / Double(b), a, b) }
func std(_ v: [Double]) -> Double {
    guard v.count > 1 else { return 0 }
    let m = v.reduce(0, +) / Double(v.count)
    return sqrt(v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count - 1))
}
let cases = rows.filter { !$0.isEmptyLabel }
let empties = rows.filter { $0.isEmptyLabel }
print("\n== Detection")
print("  case frames detected (present):   \(pct(cases.filter { $0.loc.verdict == .present }.count, cases.count))")
print("  case frames ambiguous:            \(pct(cases.filter { $0.loc.verdict == .ambiguous }.count, cases.count))")
print("  empty pockets rejected:           \(pct(empties.filter { $0.loc.verdict != .present }.count, empties.count))")
if let worstEmpty = empties.map(\.loc.confidence).max(), let weakestCase = cases.filter({ $0.loc.verdict == .present }).map(\.loc.confidence).min() {
    print(String(format: "  score gap: highest empty %.2f vs lowest detected case %.2f", worstEmpty, weakestCase))
}
let primerFound = cases.filter { $0.loc.verdict == .present && $0.loc.primer != nil }
print("  primer found on detected cases:   \(pct(primerFound.count, cases.filter { $0.loc.verdict == .present }.count))")
let ratios = primerFound.compactMap(\.loc.primerRatio)
if !ratios.isEmpty {
    print(String(format: "  primer/rim ratio: median %.3f, σ %.3f", ratios.sorted()[ratios.count / 2], std(ratios)))
}

// Bursts: consecutive seq numbers with the same label and burst 0…n-1.
var groups: [[Row]] = []
for r in rows.sorted(by: { $0.seq < $1.seq }) {
    if let last = groups.last?.last, last.label == r.label, r.burst == last.burst + 1, r.seq == last.seq + 1 {
        groups[groups.count - 1].append(r)
    } else {
        groups.append([r])
    }
}
let bursts = groups.filter { $0.count >= 3 && !$0[0].isEmptyLabel }
var centerSigmas: [Double] = [], radiusSigmas: [Double] = []
for g in bursts {
    let rims = g.compactMap { $0.loc.verdict == .present ? $0.loc.rim : nil }
    guard rims.count >= 3 else { continue }
    centerSigmas.append(hypot(std(rims.map(\.x)), std(rims.map(\.y))))
    radiusSigmas.append(std(rims.map(\.r)))
}
if !centerSigmas.isEmpty {
    print("\n== Burst stability (\(centerSigmas.count) static bursts)")
    print(String(format: "  center σ: median %.2f px, worst %.2f px", centerSigmas.sorted()[centerSigmas.count / 2], centerSigmas.max()!))
    print(String(format: "  radius σ: median %.2f px, worst %.2f px", radiusSigmas.sorted()[radiusSigmas.count / 2], radiusSigmas.max()!))
}
let radii = cases.compactMap { $0.loc.verdict == .present ? $0.loc.rim?.r : nil }
if !radii.isEmpty {
    let sorted = radii.sorted()
    print(String(format: "\n== Rim radius across all detected cases: median %.1f px, 5–95%% %.1f–%.1f px",
                 sorted[sorted.count / 2], sorted[sorted.count / 20], sorted[sorted.count * 19 / 20]))
}
let times = rows.map(\.loc.milliseconds).sorted()
if !times.isEmpty {
    print(String(format: "\n== Time per frame: median %.1f ms, p95 %.1f ms", times[times.count / 2], times[min(times.count - 1, times.count * 95 / 100)]))
}

// MARK: Contact sheets (failures first)
func badness(_ r: Row) -> Int {
    switch (r.isEmptyLabel, r.loc.verdict) {
    case (true, .present): return 0          // false detection on an empty pocket
    case (false, .empty), (false, .wrongSize): return 1
    case (false, .ambiguous): return 2
    case (false, .present) where r.loc.primer == nil: return 3
    default: return 4
    }
}
let ordered = rows.sorted { (badness($0), $0.loc.confidence, $0.seq) < (badness($1), $1.loc.confidence, $1.seq) }
let tile = 256, columns = 8, perSheet = 64
for (sheetIndex, chunk) in stride(from: 0, to: ordered.count, by: perSheet).map({ Array(ordered[$0..<min($0 + perSheet, ordered.count)]) }).enumerated() {
    let rowsCount = (chunk.count + columns - 1) / columns
    guard let ctx = CGContext(data: nil, width: tile * columns, height: tile * rowsCount, bitsPerComponent: 8,
                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
    ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: tile * columns, height: tile * rowsCount))
    for (i, r) in chunk.enumerated() {
        let col = i % columns, row = i / columns
        let originX = CGFloat(col * tile), originY = CGFloat((rowsCount - 1 - row) * tile)  // CG origin bottom-left
        // Crop region: around the rim (1.4R) if found, else the whole frame.
        let w = CGFloat(r.image.width), h = CGFloat(r.image.height)
        let region: CGRect
        if let rim = r.loc.rim {
            let half = CGFloat(rim.r) * 1.4
            region = CGRect(x: CGFloat(rim.x) - half, y: CGFloat(rim.y) - half, width: 2 * half, height: 2 * half)
        } else {
            region = CGRect(x: 0, y: (h - w) / 2, width: w, height: w)
        }
        let s = CGFloat(tile) / region.width
        ctx.saveGState()
        ctx.clip(to: CGRect(x: originX, y: originY, width: CGFloat(tile), height: CGFloat(tile)))
        // Map frame pixel (top-left origin) → tile.
        ctx.translateBy(x: originX - region.minX * s, y: originY + CGFloat(tile) + region.minY * s)
        ctx.scaleBy(x: s, y: -s)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(r.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.restoreGState()
        if let rim = r.loc.rim {
            ctx.setLineWidth(2 / s)
            ctx.setStrokeColor(CGColor(red: 0.2, green: 1, blue: 0.3, alpha: 0.9))
            ctx.strokeEllipse(in: CGRect(x: rim.x - rim.r, y: rim.y - rim.r, width: 2 * rim.r, height: 2 * rim.r))
            if let p = r.loc.primer {
                ctx.setStrokeColor(CGColor(red: 0.2, green: 0.9, blue: 1, alpha: 0.9))
                ctx.strokeEllipse(in: CGRect(x: p.x - p.r, y: p.y - p.r, width: 2 * p.r, height: 2 * p.r))
            }
        }
        ctx.restoreGState()
        // Border color = verdict (red: empty-labelled frame detected as a case, or a case missed).
        let color: CGColor
        switch badness(r) {
        case 0, 1: color = CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 1)
        case 2: color = CGColor(red: 1, green: 0.75, blue: 0.1, alpha: 1)
        case 3: color = CGColor(red: 0.3, green: 0.6, blue: 1, alpha: 1)
        default: color = CGColor(red: 0.2, green: 0.8, blue: 0.3, alpha: 1)
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(4)
        ctx.stroke(CGRect(x: originX + 2, y: originY + 2, width: CGFloat(tile) - 4, height: CGFloat(tile) - 4))
    }
    if let image = ctx.makeImage() {
        let url = out.appendingPathComponent(String(format: "contact-%02d.png", sheetIndex + 1))
        if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
        }
    }
}
print("\nWrote \(out.appendingPathComponent("results.csv").path) and contact sheets.")
print("Border colors: red = miss / false detection, amber = ambiguous, blue = no primer found, green = good.")
