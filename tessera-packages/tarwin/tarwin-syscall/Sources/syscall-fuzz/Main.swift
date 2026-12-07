import Foundation
import TarwinSyscallFuzz

struct FuzzCLIError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

private func safeID(_ value: String) -> Bool {
  !value.isEmpty && value.utf8.count <= 128 && value != "." && value != ".."
    && value.utf8.allSatisfy {
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        || [45, 46, 95].contains($0)
    }
}

private func writeSnapshot(_ text: String, to path: String?) throws {
  if let path {
    try text.write(toFile: path, atomically: true, encoding: .utf8)
  } else {
    print(text, terminator: "")
  }
}

/// Read strict continuity evidence. Continuous mode's own health path may be
/// absent on first launch, but an explicitly named `--restore` file may not:
/// that is an operator mistake, not a fresh campaign. An existing malformed or
/// foreign file is never ignored, because silently dropping it would turn a
/// supervisor restart into coverage regression without operator evidence.
private func restoreInputs(
  at path: String, collection: String, arch: String, allowMissing: Bool
) throws -> [SyscallFuzzInput] {
  guard FileManager.default.fileExists(atPath: path) else {
    if allowMissing { return [] }
    throw FuzzCLIError("explicit restore evidence does not exist: \(path)")
  }
  return try SyscallFuzzSnapshot.restoreInputs(
    from: String(contentsOfFile: path, encoding: .utf8), collection: collection, arch: arch)
}

@main enum SyscallFuzzMain {
  static func main() throws {
    var seed = UInt64.random(in: UInt64.min...UInt64.max)
    var iterations = 10_000
    var continuous = false
    var healthPath: String? = nil
    var restorePath: String? = nil
    var replayHex: String? = nil
    var collection = UUID().uuidString
    var arch = "x64"
    var build = "host"
    var run = UUID().uuidString

    var args = Array(CommandLine.arguments.dropFirst())
    while !args.isEmpty {
      let arg = args.removeFirst()
      func value() throws -> String {
        guard !args.isEmpty else { throw FuzzCLIError("missing value for \(arg)") }
        return args.removeFirst()
      }
      switch arg {
      case "--seed":
        guard let parsed = UInt64(try value()) else { throw FuzzCLIError("bad --seed") }
        seed = parsed
      case "--iterations":
        guard let parsed = Int(try value()), parsed >= 0 else {
          throw FuzzCLIError("bad --iterations")
        }
        iterations = parsed
      case "--continuous": continuous = true
      case "--replay": replayHex = try value()
      case "--health": healthPath = try value()
      case "--restore": restorePath = try value()
      case "--collection": collection = try value()
      case "--arch": arch = try value()
      case "--build": build = try value()
      case "--run": run = try value()
      default:
        throw FuzzCLIError(
          "usage: syscall-fuzz [--seed N] [--iterations N] [--continuous] [--replay HEX] [--health PATH] [--restore PATH] [--collection ID] [--arch aarch64|x64|rv64] [--build ID] [--run ID]")
      }
    }
    guard ["aarch64", "x64", "rv64"].contains(arch), safeID(build), safeID(run),
      UUID(uuidString: collection)?.uuidString == collection
    else { throw FuzzCLIError("collection, arch, build and run must be safe evidence identifiers") }
    if continuous && healthPath == nil {
      throw FuzzCLIError("--continuous requires --health so the current health prefix is preserved")
    }
    if replayHex != nil && restorePath != nil {
      throw FuzzCLIError("--replay evaluates one input and cannot restore a corpus")
    }

    if let replayHex {
      guard let input = SyscallFuzzSnapshot.input(fromHex: replayHex) else {
        throw FuzzCLIError("--replay must be exactly \(SyscallFuzzInput.byteCount * 2) hexadecimal digits")
      }
      let evaluation = evaluateSyscallFuzzInput(input)
      print("outcome\t\(evaluation.outcome.rawValue)")
      print("status\t\(evaluation.resultStatus.map(String.init) ?? "-")")
      print("provider-invoked\t\(evaluation.providerInvoked)")
      print("copy-calls\t\(evaluation.copyCalls)")
      print("counterexample\t\(evaluation.counterexample)")
      print("failures\t\(evaluation.failures.isEmpty ? "none" : evaluation.failures.sorted().joined(separator: ","))")
      for edge in evaluation.coverageEdges.sorted() { print("coverage\t\(edge)") }
      return
    }

    var engine = SyscallFuzzEngine(seed: seed)
    // Continuous mode treats its health snapshot as its own continuity record:
    // after a restart it restores the coverage-earned corpus that the prior
    // process published at the same path. `--restore` can instead seed any
    // campaign, including a one-shot run, from explicit evidence.
    let restoreSource = restorePath ?? (continuous ? healthPath : nil)
    if let restoreSource {
      engine.restoreCorpus(
        try restoreInputs(
          at: restoreSource, collection: collection, arch: arch,
          allowMissing: restorePath == nil))
    }

    if !continuous {
      engine.run(iterations: iterations)
      try writeSnapshot(
        SyscallFuzzSnapshot.document(
          engine: engine, collection: collection, arch: arch, build: build, run: run,
          active: false),
        to: healthPath)
      if !engine.failures.isEmpty || engine.counterexamples != 0 {
        throw FuzzCLIError("fuzzing found \(engine.counterexamples) counterexamples")
      }
      return
    }

    // Publish only after the seed corpus, any restored continuity evidence and
    // a warm-up have accumulated real coverage. Every later generation rewrites
    // the bounded evidence corpus with a fresh health prefix; the fuzzer
    // remains active while doing so.
    engine.run(iterations: max(4_096, iterations))
    while true {
      try writeSnapshot(
        SyscallFuzzSnapshot.document(
          engine: engine, collection: collection, arch: arch, build: build, run: run,
          active: true),
        to: healthPath)
      engine.run(iterations: 16_384)
    }
  }
}
