import Foundation
import ProbeBuild
import TarwinProbe

// tarwin-probe-build: one probe source to its verified, linked text.
//
//   tarwin-probe-build --architecture aarch64|x64|rv64 --hook <hook>
//       --kit <ProbeKit.swift> [--map array|hash|percpu|ring:<capacity>:<element bytes>]...
//       --output <text file> <source.swift>
//
// Maps are given in manifest order. On success the text is written and one
// line reports the entry offset, the verified cost bound and stack bound;
// otherwise nothing is written and the exit status is 1.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-probe-build: \(message)\n".utf8))
  exit(1)
}

let architectures: [String: ProbeArchitecture] = ["aarch64": .aarch64, "x64": .x64, "rv64": .rv64]
let hooks: [String: ProbeHook] = [
  "tracepoint": .tracepoint, "entry": .entry, "exit": .exit, "scheduler": .scheduler,
  "sys-enter": .sysEnter, "sys-exit": .sysExit, "block": .block, "file-event": .fileEvent,
  "packet": .packet, "endpoint": .endpoint, "audit": .audit,
]
let kinds: [String: ProbeMapKind] = [
  "array": .arrayMap, "hash": .hashTable, "percpu": .perCpu, "ring": .ring,
]

var architecture: ProbeArchitecture?
var hook: ProbeHook?
var kit: String?
var output: String?
var source: String?
var maps: [ProbeMapShape] = []

var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
  func value() -> String {
    guard let value = arguments.next() else { fail("\(argument) needs a value") }
    return value
  }
  switch argument {
  case "--architecture":
    let name = value()
    guard let known = architectures[name] else { fail("unknown architecture \(name)") }
    architecture = known
  case "--hook":
    let name = value()
    guard let known = hooks[name] else { fail("unknown hook \(name)") }
    hook = known
  case "--kit": kit = value()
  case "--output": output = value()
  case "--map":
    let text = value()
    let parts = text.split(separator: ":")
    guard parts.count == 3, let kind = kinds[String(parts[0])], let capacity = UInt64(parts[1]),
      let element = UInt64(parts[2])
    else { fail("bad map \(text)") }
    maps.append(ProbeMapShape(kind: kind, capacity: capacity, elementSize: element))
  default:
    guard !argument.hasPrefix("--"), source == nil else { fail("unexpected \(argument)") }
    source = argument
  }
}
guard let architecture, let hook, let kit, let output, let source else {
  fail("--architecture, --hook, --kit, --output and a source file are required")
}

switch buildProbe(source: source, kit: kit, architecture: architecture, hook: hook, maps: maps) {
case .success(let build):
  do {
    try Data(build.text).write(to: URL(fileURLWithPath: output))
  } catch {
    fail("cannot write \(output)")
  }
  print(
    "entry \(build.entryOffset) bytes \(build.text.count) cost \(build.worstCaseCost) stack \(build.stackBytes)"
  )
case .failure(.environment(let message)): fail(message)
case .failure(.compiler(let diagnostics)): fail("the compiler refused the source\n\(diagnostics)")
case .failure(.unreadable(let error)): fail("the module is unreadable: \(error)")
case .failure(.refused(let findings)):
  fail(
    "outside the probe profile:\n"
      + findings.map { "  \($0.function): \($0.refusal) (module line \($0.line))" }
      .joined(separator: "\n"))
case .failure(.rejected(let failure)): fail("rejected by the analysis: \(failure)")
case .failure(.link(let refusal)): fail("cannot link: \(refusal)")
case .failure(.evidence), .failure(.signing):
  fail("internal error: unsigned text construction reached the signing pipeline")
}
