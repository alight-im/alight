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

private func hex(_ input: SyscallFuzzInput) -> String {
  let digits = Array("0123456789abcdef".utf8)
  var out = String()
  out.reserveCapacity(SyscallFuzzInput.byteCount * 2)
  for byte in input.bytes {
    out.append(Character(UnicodeScalar(digits[Int(byte >> 4)])))
    out.append(Character(UnicodeScalar(digits[Int(byte & 15)])))
  }
  return out
}

private func inputFromHex(_ text: String) -> SyscallFuzzInput? {
  guard text.utf8.count == SyscallFuzzInput.byteCount * 2 else { return nil }
  var bytes = [UInt8](repeating: 0, count: SyscallFuzzInput.byteCount)
  var nibbleIndex = 0
  for character in text.utf8 {
    let value: UInt8
    switch character {
    case 48...57: value = character - 48
    case 65...70: value = character - 65 + 10
    case 97...102: value = character - 97 + 10
    default: return nil
    }
    if nibbleIndex & 1 == 0 {
      bytes[nibbleIndex / 2] = value << 4
    } else {
      bytes[nibbleIndex / 2] |= value
    }
    nibbleIndex += 1
  }
  return SyscallFuzzInput(bytes: bytes)
}

private func snapshot(
  engine: SyscallFuzzEngine, collection: String, arch: String, build: String, run: String,
  active: Bool
) -> String {
  var text = engine.healthPrefix(
    collection: collection, arch: arch, build: build, run: run, active: active)
  for (index, input) in engine.corpus.enumerated() {
    text += "corpus\t\(index)\t\(hex(input))\n"
  }
  for (index, input) in engine.counterexampleInputs.enumerated() {
    text += "counterexample\t\(index)\t\(hex(input))\n"
  }
  return text
}

private func writeSnapshot(_ text: String, to path: String?) throws {
  if let path {
    try text.write(toFile: path, atomically: true, encoding: .utf8)
  } else {
    print(text, terminator: "")
  }
}

@main enum SyscallFuzzMain {
  static func main() throws {
    var seed = UInt64.random(in: UInt64.min...UInt64.max)
    var iterations = 10_000
    var continuous = false
    var healthPath: String? = nil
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
      case "--collection": collection = try value()
      case "--arch": arch = try value()
      case "--build": build = try value()
      case "--run": run = try value()
      default:
        throw FuzzCLIError(
          "usage: syscall-fuzz [--seed N] [--iterations N] [--continuous] [--replay HEX] [--health PATH] [--collection ID] [--arch aarch64|x64|rv64] [--build ID] [--run ID]")
      }
    }
    guard ["aarch64", "x64", "rv64"].contains(arch), safeID(build), safeID(run),
      UUID(uuidString: collection)?.uuidString == collection
    else { throw FuzzCLIError("collection, arch, build and run must be safe evidence identifiers") }
    if continuous && healthPath == nil {
      throw FuzzCLIError("--continuous requires --health so the current health prefix is preserved")
    }

    if let replayHex {
      guard let input = inputFromHex(replayHex) else {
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
    if !continuous {
      engine.run(iterations: iterations)
      try writeSnapshot(
        snapshot(
          engine: engine, collection: collection, arch: arch, build: build, run: run,
          active: false),
        to: healthPath)
      if !engine.failures.isEmpty || engine.counterexamples != 0 {
        throw FuzzCLIError("fuzzing found \(engine.counterexamples) counterexamples")
      }
      return
    }

    // Publish only after the seed corpus and a warm-up have accumulated real
    // coverage. Every later generation rewrites the bounded evidence corpus
    // with a fresh health prefix; the fuzzer remains active while doing so.
    engine.run(iterations: max(4_096, iterations))
    while true {
      try writeSnapshot(
        snapshot(
          engine: engine, collection: collection, arch: arch, build: build, run: run,
          active: true),
        to: healthPath)
      engine.run(iterations: 16_384)
    }
  }
}
