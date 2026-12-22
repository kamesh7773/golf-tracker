import Foundation
import GolfTrackCore

let help = """
Finds the golf ball in your videos with two methods and marks it.

  ./track                      check every video in the clips folder
  ./track my-shot.mov          check one video
  ./track some-folder          check every video in that folder

Extra options:
  --out FOLDER                 where to save results (default: results)
  --region x,y,w,h             only look in this part of the picture, 0 to 1 from the top left
  --start S --end S            only look between these seconds
  --no-video                   skip the marked video, just print the numbers

  ./track synth OUT.mov [--trees] [--shake] [--portrait] [--no-ball]
                        [--fps N] [--shutter N] [--seed N] [--seconds N]
                               make a fake test video (--shutter 1000 means 1/1000 s)
"""

func number(_ text: String?, _ name: String) throws -> Double {
    guard let text, let value = Double(text) else { throw ToolError("\(name) needs a number.") }
    return value
}

func run(_ arguments: [String]) async throws {
    var rest = arguments[...]
    var inputs: [String] = []
    var out = URL(fileURLWithPath: "results")
    var options = AnalyzeOptions()
    var synth = SynthOptions()
    let isSynth = rest.first == "synth"
    if isSynth { rest.removeFirst() }
    while let a = rest.popFirst() {
        switch (a, isSynth) {
        case ("--help", _), ("-h", _): print(help); return
        case ("--out", false):
            guard let folder = rest.popFirst() else { throw ToolError("--out needs a folder.") }
            out = URL(fileURLWithPath: folder)
        case ("--start", false): options.start = try number(rest.popFirst(), a)
        case ("--end", false): options.end = try number(rest.popFirst(), a)
        case ("--no-video", false): options.video = false
        case ("--region", false):
            let v = (rest.popFirst() ?? "").split(separator: ",").compactMap { Double($0) }
            guard v.count == 4 else { throw ToolError("--region needs four numbers, for example 0,0,1,0.7") }
            options.region = Region(x: v[0], y: v[1], w: v[2], h: v[3])
        case ("--trees", true): synth.trees = true
        case ("--shake", true): synth.shake = true
        case ("--no-ball", true): synth.ball = false
        case ("--portrait", true): (synth.width, synth.height) = (1080, 1920)
        case ("--fps", true): synth.fps = try number(rest.popFirst(), a)
        case ("--seconds", true): synth.seconds = try number(rest.popFirst(), a)
        case ("--shutter", true): synth.shutter = try 1 / number(rest.popFirst(), a)
        case ("--seed", true): synth.seed = try UInt64(number(rest.popFirst(), a))
        default:
            if a.hasPrefix("--") { throw ToolError("Unknown option \(a). Run ./track --help") }
            inputs.append(a)
        }
    }
    if isSynth {
        guard inputs.count == 1 else { throw ToolError("Say where to save the fake video, for example: ./track synth fake.mov") }
        let truth = try await synthesize(to: URL(fileURLWithPath: inputs[0]), synth)
        print("Saved \(inputs[0]) (ball in picture for \(truth.count) frames)")
        return
    }

    let clips = try findClips(inputs.isEmpty ? ["clips"] : inputs)
    var failed = 0
    for clip in clips {
        let folder = out.appendingPathComponent(clip.lastPathComponent)
        do {
            let report = try await analyze(clip, out: folder, options)
            var text = summary(report)
            if let data = try? Data(contentsOf: truthURL(for: clip)),
               let truth = try? JSONDecoder().decode([TruthPoint].self, from: data) {
                text += "\n" + report.methods.map { check($0, against: truth) }.joined(separator: "\n")
                if let line = checkCalculated(report, against: truth) { text += "\n" + line }
            }
            try text.write(to: folder.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
            print(text)
            if options.video { print("Marked video: \(folder.appendingPathComponent("marked.mov").path)") }
        } catch {
            failed += 1
            print("Could not check \(clip.lastPathComponent): \((error as? ToolError)?.description ?? error.localizedDescription)")
        }
        print("")
    }
    if failed > 0 { throw ToolError("\(failed) of \(clips.count) videos could not be checked.") }
}

func findClips(_ inputs: [String]) throws -> [URL] {
    let kinds = ["mov", "mp4", "m4v"]
    var clips: [URL] = []
    for input in inputs {
        let url = URL(fileURLWithPath: input)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
            throw ToolError("Cannot find \(input).")
        }
        guard isFolder.boolValue else { clips.append(url); continue }
        clips += try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { kinds.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    if clips.isEmpty { throw ToolError("No videos found. Put .mov or .mp4 files in the clips folder and run ./track again.") }
    return clips
}

setvbuf(stdout, nil, _IOLBF, 0)
do { try await run(Array(CommandLine.arguments.dropFirst())) } catch {
    FileHandle.standardError.write(Data("\((error as? ToolError)?.description ?? error.localizedDescription)\n".utf8))
    exit(1)
}
