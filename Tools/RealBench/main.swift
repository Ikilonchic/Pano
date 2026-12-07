// Method comparison bench: prints the tables behind the comparison of methods and writes them as CSV.
// The checks themselves live in PanoTests; the bench measures (including time) and saves panoramas.
//
// Build (from the repository root):
//   swiftc -O -o /tmp/realbench Pano/Imaging/*/*.swift Pano/Project/*.swift Pano/Developer/*.swift PanoTests/Support/*.swift Tools/RealBench/main.swift
// Run:
//   /tmp/realbench synthetic alignment|blending|objects
//   /tmp/realbench passta <folder with img01…> <fx> <k1> <k2> <p1> <p2> [frame step] [frame count]
//   /tmp/realbench mendeley <folder with cameras.sfm and imagem_*.png> [step] [count]
//   /tmp/realbench project <Pano project folder with project.json and frames/>
//   /tmp/realbench tum <rgbd_dataset_freiburgN_… folder> [step, °] [frame count] [max sequences]
//   /tmp/realbench folder <folder with ordered photos> [35 mm focal length] [frame count] [first photo]
//
// For each sequence of photos: alignment with three methods (error vs. reference angle, photometric
// residual, time) and rendering with every seam + blending combination (excess seam gradient, time).
// `synthetic` runs the scenarios with known geometry (PanoTests/Support/SyntheticScene.swift).
// Results are written as CSV (CSVTable format) to the current directory.

import Foundation
import simd

// MARK: - Photo sequences

var alignmentTable = CSVTable(header: ["sequence", "reference", "method", "pair", "ref_deg", "est_deg", "err_deg",
                                       "err_px", "roll_deg", "rms", "time_ms"])
var renderTable = CSVTable(header: ["sequence", "seam", "blend", "seam_excess", "seam_s", "blend_s", "total_s"])

func evaluate(_ sequence: BenchSequence, savePrefix: String?) throws {
    guard sequence.frames.count >= 2 else { print("skipped \(sequence.name)"); return }
    let focal = sequence.frames[0].focalLength
    let size = sequence.frames[0].image
    print("\(sequence.name): \(sequence.frames.count) frames \(size.width)×\(size.height), f = \(CSVTable.number(focal, digits: 1)) px")
    let measures = try Comparison.alignPairs(sequence.frames)
    for k in 0..<(sequence.frames.count - 1) where !measures.contains(where: { $0.pair == k }) {
        print("  pair \(k + 1): no initial estimate")
    }
    /// Deviation of the estimated turn (cylinder offset / f) from the reference angle, radians.
    func deviation(_ measure: PairMeasure) -> Double? {
        sequence.referenceAngles.map { abs(Double(simd_length(measure.shift) / focal) - $0[measure.pair]) }
    }
    for measure in measures {
        let estimate = Double(simd_length(measure.shift) / focal)
        let referenceAngle = sequence.referenceAngles.map { $0[measure.pair] }
        alignmentTable.append([sequence.name, sequence.referenceLabel, measure.method.rawValue, "\(measure.pair + 1)",
                               CSVTable.number(referenceAngle.map { $0 * 180 / .pi }, digits: 3),
                               CSVTable.number(estimate * 180 / .pi, digits: 3),
                               CSVTable.number(deviation(measure).map { $0 * 180 / .pi }, digits: 3),
                               CSVTable.number(deviation(measure).map { $0 * Double(focal) }, digits: 2),
                               CSVTable.number(Double(measure.angle) * 180 / .pi, digits: 3),
                               CSVTable.number(measure.rms, digits: 4), CSVTable.number(measure.milliseconds, digits: 1)])
    }
    for method in AlignmentMethod.allCases where measures.contains(where: { $0.method == method }) {
        let error = Comparison.mean(measures, method) { deviation($0).map { $0 * Double(focal) } }
        let roll = Comparison.mean(measures, method) { abs(Double($0.angle) * 180 / .pi) } ?? 0
        let rms = Comparison.mean(measures, method) { Double($0.rms ?? 0) } ?? 0
        let ms = Comparison.mean(measures, method) { $0.milliseconds } ?? 0
        print("  \(method.rawValue): error \(error.map { "\(CSVTable.number($0, digits: 2)) px" } ?? "n/a"), " +
              "|roll| \(CSVTable.number(roll, digits: 3))°, RMS \(CSVTable.number(rms, digits: 4)), " +
              "\(CSVTable.number(ms, digits: 1)) ms")
    }

    // Render every combination on the same alignment (Gauss–Newton).
    let analysis = try SyntheticRuns.analysis(sequence.frames)
    for render in try Comparison.renderAll(analysis, yaws: sequence.frames.map(\.yaw)) {
        let excess = Metrics.seamExcess(render.result)
        let seamTime = render.result.timings.first { $0.stage == .seams }?.seconds ?? 0
        let blendTime = render.result.timings.first { $0.stage == .blending }?.seconds ?? 0
        renderTable.append([sequence.name, render.seam.rawValue, render.blend.rawValue, CSVTable.number(excess, digits: 3),
                            CSVTable.number(seamTime, digits: 3), CSVTable.number(blendTime, digits: 3),
                            CSVTable.number(render.seconds, digits: 3)])
        print("  \(render.seam.rawValue)+\(render.blend.rawValue): seam excess \(CSVTable.number(excess, digits: 2)), " +
              "\(CSVTable.number(render.seconds, digits: 2)) s")
        if let savePrefix {
            try ImageFile.write(render.result.image, to: URL(fileURLWithPath: "\(savePrefix)_\(render.seam.rawValue)_\(render.blend.rawValue).png"),
                                format: .png)
        }
    }
}

// MARK: - Synthetic scenarios

func synthetic(_ part: String) throws {
    switch part {
    case "alignment":
        var table = CSVTable(header: ["scenario", "method", "pair", "initial", "err_shift_px", "true_roll_deg", "roll_deg", "rms", "time_ms"])
        for scenario in [Scenario.a1, .a2, .a3, .a4, .a5] {
            let pairs = try SyntheticRuns.alignment(scenario)
            print(scenario.name)
            for pair in pairs {
                table.append([scenario.name, pair.measure.method.rawValue, "\(pair.measure.pair + 1)", pair.measure.initial.rawValue,
                              CSVTable.number(pair.shiftError, digits: 3), CSVTable.number(pair.trueRoll, digits: 3),
                              CSVTable.number(pair.estimatedRoll, digits: 3), CSVTable.number(pair.measure.rms, digits: 4),
                              CSVTable.number(pair.measure.milliseconds, digits: 1)])
            }
            for method in AlignmentMethod.allCases {
                let own = pairs.filter { $0.measure.method == method }
                func mean(_ value: (SyntheticPair) -> Double) -> Double { own.map(value).reduce(0, +) / Double(max(own.count, 1)) }
                print("  \(method.rawValue): shift error \(CSVTable.number(mean(\.shiftError), digits: 3)) px, " +
                      "roll error \(CSVTable.number(mean(\.rollError), digits: 3))°, " +
                      "RMS \(CSVTable.number(mean { Double($0.measure.rms ?? 0) }, digits: 4)), " +
                      "\(CSVTable.number(mean(\.measure.milliseconds), digits: 1)) ms")
            }
        }
        try table.write(to: URL(fileURLWithPath: "alignment_synthetic.csv"))
    case "blending":
        var table = CSVTable(header: ["scenario", "seam", "blend", "psnr_db", "seam_jump", "seam_excess", "total_s"])
        let scenarios: [(Scenario, Bool, String)] = [(.b1, true, "B1"), (.b2, true, "B2"), (.b2, false, "B3")]
        for (scenario, compensation, tag) in scenarios {
            let name = compensation ? scenario.name : "B3 smooth, exposure ±8 %, no exposure compensation"
            print(name)
            for render in try SyntheticRuns.blending(scenario, exposureCompensation: compensation) {
                table.append([name, render.seam.rawValue, render.blend.rawValue, CSVTable.number(render.psnr, digits: 2),
                              CSVTable.number(render.seamJump, digits: 2), CSVTable.number(render.seamExcess, digits: 2),
                              CSVTable.number(render.seconds, digits: 3)])
                print("  \(render.seam.rawValue)+\(render.blend.rawValue): PSNR \(CSVTable.number(render.psnr, digits: 2)) dB, " +
                      "seam jump \(CSVTable.number(render.seamJump, digits: 2)), seam excess \(CSVTable.number(render.seamExcess, digits: 2)), " +
                      "\(CSVTable.number(render.seconds, digits: 2)) s")
                try ImageFile.write(render.result.image, to: URL(fileURLWithPath: "out_\(tag)_\(render.seam.rawValue)_\(render.blend.rawValue).png"),
                                    format: .png)
            }
        }
        try table.write(to: URL(fileURLWithPath: "blending_synthetic.csv"))
    case "objects":
        var table = CSVTable(header: ["scene", "seam", "blend", "mask", "object_pct", "background_pct", "ghost_pct", "cut_rows_pct"])
        for (scene, name) in [(SyntheticScene.textured, "textured"), (SyntheticScene.smooth, "smooth")] {
            for render in try SyntheticRuns.movingObject(.b5(scene, name: name), blends: [.poisson, .feather, .multiband]) {
                let row = [name, render.seam.rawValue, render.blend.rawValue, render.mask ? "on" : "off",
                           CSVTable.number(render.object, digits: 1), CSVTable.number(render.background, digits: 1),
                           CSVTable.number(render.ghost, digits: 1), CSVTable.number(render.cutRows, digits: 1)]
                table.append(row)
                print(row.joined(separator: "  "))
                try ImageFile.write(render.result.image, to: URL(fileURLWithPath: "out_B5_\(name)_\(render.seam.rawValue)_\(render.blend.rawValue)_\(render.mask ? "on" : "off").png"),
                                    format: .png)
            }
        }
        try table.write(to: URL(fileURLWithPath: "objects_synthetic.csv"))
    default:
        usage()
    }
}

// MARK: - Command line

func usage() -> Never {
    print("""
    Usage:
      realbench synthetic alignment|blending|objects
      realbench passta <folder> <fx> <k1> <k2> <p1> <p2> [frame step] [frame count]
      realbench mendeley <folder> [step] [count]
      realbench project <project folder>
      realbench tum <folder> [step, °] [frame count] [max sequences]
      realbench folder <folder> [35 mm focal length] [frame count] [first photo]
    """)
    exit(1)
}

func integer(_ index: Int, default value: Int) -> Int {
    guard CommandLine.arguments.count > index else { return value }
    guard let parsed = Int(CommandLine.arguments[index]), parsed > 0 else { usage() }
    return parsed
}

let args = CommandLine.arguments
guard args.count >= 3 else { usage() }
switch args[1] {
case "synthetic":
    try synthetic(args[2])
    exit(0)
case "passta":
    guard args.count >= 8, let fx = Float(args[3]) else { usage() }
    let distortion = (4...7).compactMap { Float(args[$0]) }
    guard distortion.count == 4 else { usage() }
    let step = integer(8, default: 6)
    let count = integer(9, default: 6)
    for start in stride(from: 0, to: step, by: passtaStartStride) {
        try evaluate(loadPASSTA(args[2], fx: fx, dist: distortion, step: step, count: count, start: start),
                     savePrefix: start == 0 ? "out_\((args[2] as NSString).lastPathComponent)" : nil)
    }
case "mendeley":
    try evaluate(loadMendeley(args[2], step: integer(3, default: 1), count: integer(4, default: 6), start: 0),
                 savePrefix: "out_\((args[2] as NSString).lastPathComponent)")
case "project":
    guard let sequence = loadProject(args[2]) else { print("cannot read the project"); exit(1) }
    try evaluate(sequence, savePrefix: "out_project")
case "tum":
    let sequences = loadTUM(args[2], step: Double(integer(3, default: 10)), count: integer(4, default: 6),
                            limit: integer(5, default: 8))
    if sequences.isEmpty { print("no sequences within the model's scope") }
    for (number, sequence) in sequences.enumerated() {
        try evaluate(sequence, savePrefix: number == 0 ? "out_\((args[2] as NSString).lastPathComponent)" : nil)
    }
case "folder":
    var equivalentFocal: Float?
    if args.count > 3 {
        guard let value = Float(args[3]), value > 0 else { usage() }
        equivalentFocal = value
    }
    let sequence = loadFolder(args[2], equivalentFocal: equivalentFocal, count: args.count > 4 ? integer(4, default: 1) : nil,
                              first: integer(5, default: 1))
    try evaluate(sequence, savePrefix: "out_\((args[2] as NSString).lastPathComponent)")
default:
    usage()
}
let tag = (args[2] as NSString).lastPathComponent
try alignmentTable.write(to: URL(fileURLWithPath: "alignment_\(tag).csv"))
try renderTable.write(to: URL(fileURLWithPath: "render_\(tag).csv"))
