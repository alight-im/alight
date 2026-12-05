import Foundation
import TarwinPanicInspect
import TarwinTrace

// tarwin-panic-inspect: render an exported panic record through the canonical
// evidence reader. Exit 0 means every committed byte validated and was
// rendered; exit 1 means the input is not exact panic evidence.

let usage = "usage: tarwin-panic-inspect <panic-record>\n"

func fail(_ text: String, _ status: Int32) -> Never {
  FileHandle.standardError.write(Data(("tarwin-panic-inspect: " + text + "\n").utf8))
  exit(status)
}

guard CommandLine.arguments.count == 2 else {
  FileHandle.standardError.write(Data(usage.utf8))
  exit(2)
}
let path = CommandLine.arguments[1]
let data: Data
do {
  data = try Data(contentsOf: URL(fileURLWithPath: path))
} catch {
  fail("cannot read \(path): \(error.localizedDescription)", 2)
}
guard !data.isEmpty, UInt64(data.count) <= PanicLayout.maxBytes else {
  fail("the input is empty or larger than a panic record", 2)
}
let evidence = renderPanicEvidence(capacity: UInt64(data.count)) { data[Int($0)] }
guard let rendered = evidence else {
  fail("not exact panic evidence", 1)
}
print(rendered, terminator: "")
