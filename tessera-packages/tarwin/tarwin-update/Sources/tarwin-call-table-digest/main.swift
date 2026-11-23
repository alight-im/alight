// Tarwin §29.2: states the digest of the train's system-call table where the
// kernel reports it and the release tooling records it in a train manifest.
//
//   tarwin-call-table-digest            rewrite RunningCallTable.swift
//   tarwin-call-table-digest --check    exit 1 when it is out of date
//   tarwin-call-table-digest --print    print the digest, write nothing
//
// The table is `tarwin-syscall`'s generated `CallNumbers.swift`, found beside
// this package.

import Foundation
import TarwinCallTableSource
import TarwinUpdate

func stop(_ status: Int32, _ message: String) -> Never {
  FileHandle.standardError.write(Data(("tarwin-call-table-digest: " + message + "\n").utf8))
  exit(status)
}

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count <= 1, arguments.allSatisfy({ $0 == "--check" || $0 == "--print" }) else {
  stop(2, "usage: tarwin-call-table-digest [--check | --print]")
}
let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()
let table = package.deletingLastPathComponent()
  .appendingPathComponent("tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift")
let output = package.appendingPathComponent("Sources/TarwinUpdate/RunningCallTable.swift")

guard let source = try? String(contentsOf: table, encoding: .utf8) else {
  stop(1, "cannot read \(table.path)")
}
let calls: [NumberedSystemCall]
do { calls = try systemCalls(inGeneratedSource: source) } catch {
  stop(1, "\(table.lastPathComponent): \(error)")
}
guard let digest = systemCallTableDigest(calls) else { stop(1, "the calls are not a table") }
let text = runningCallTableSource(digest)

switch arguments.first {
case "--print":
  print((0..<32).map { String(format: "%02x", digest.byte($0)) }.joined())
case "--check":
  guard (try? String(contentsOf: output, encoding: .utf8)) == text else {
    stop(1, "\(output.lastPathComponent) does not state the table of \(calls.count) calls; run tarwin-call-table-digest")
  }
  print("\(output.lastPathComponent): states the table of \(calls.count) calls")
default:
  do { try text.write(to: output, atomically: true, encoding: .utf8) } catch {
    stop(1, "cannot write \(output.path)")
  }
  print("\(output.lastPathComponent): \(calls.count) calls")
}
