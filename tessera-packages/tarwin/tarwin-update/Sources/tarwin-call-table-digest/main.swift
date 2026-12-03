// Tarwin §29.2: states the digest of the train's system-call table where the
// kernel reports it and the release tooling records it in a train manifest.
//
//   tarwin-call-table-digest <CallNumbers.swift> <output.swift>
//       write the source that states the table's digest; the build of
//       `TarwinUpdate` runs this (`Plugins/CallTableDigest`)
//   tarwin-call-table-digest --print [CallNumbers.swift]
//       print the digest, write nothing
//
// Without a path, the table is `tarwin-syscall`'s generated
// `CallNumbers.swift`, found beside this package.

import Foundation
import TarwinCallTableSource
import TarwinUpdateDigest

func stop(_ status: Int32, _ message: String) -> Never {
  FileHandle.standardError.write(Data(("tarwin-call-table-digest: " + message + "\n").utf8))
  exit(status)
}

var arguments = Array(CommandLine.arguments.dropFirst())
let printing = arguments.first == "--print"
if printing { arguments.removeFirst() }
guard printing ? arguments.count <= 1 : arguments.count == 2,
  !arguments.contains(where: { $0.hasPrefix("--") })
else {
  stop(
    2,
    "usage: tarwin-call-table-digest <CallNumbers.swift> <output.swift> | --print [CallNumbers.swift]"
  )
}
let table =
  arguments.first.map { URL(fileURLWithPath: $0) }
  ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift")

guard let source = try? String(contentsOf: table, encoding: .utf8) else {
  stop(1, "cannot read \(table.path)")
}
let calls: [NumberedSystemCall]
do { calls = try systemCalls(inGeneratedSource: source) } catch {
  stop(1, "\(table.lastPathComponent): \(error)")
}
guard let digest = systemCallTableDigest(calls) else { stop(1, "the calls are not a table") }

if printing {
  print((0..<32).map { String(format: "%02x", digest.byte($0)) }.joined())
} else {
  let output = URL(fileURLWithPath: arguments[1])
  do {
    try runningCallTableSource(digest).write(to: output, atomically: true, encoding: .utf8)
  } catch { stop(1, "cannot write \(output.path)") }
}
