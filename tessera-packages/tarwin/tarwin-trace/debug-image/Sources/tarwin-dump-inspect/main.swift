import Foundation
import TarwinDumpInspect

// tarwin-dump-inspect: validate a committed kernel memory dump copied off a
// dump partition and render its structure, or memory within one of its
// extents, through the canonical writer-side readers. Exit 0 means every
// stored byte validated; exit 1 means the input is not a whole committed
// dump or the requested range is not memory the dump holds.

let usage = "usage: tarwin-dump-inspect <dump-image> [<base> <count>]\n"

func fail(_ text: String, _ status: Int32) -> Never {
  FileHandle.standardError.write(Data(("tarwin-dump-inspect: " + text + "\n").utf8))
  exit(status)
}

func number(_ text: String) -> UInt64? {
  if text.hasPrefix("0x") {
    return UInt64(text.dropFirst(2), radix: 16)
  }
  return UInt64(text)
}

guard CommandLine.arguments.count == 2 || CommandLine.arguments.count == 4 else {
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
guard !data.isEmpty else {
  fail("the input is empty", 2)
}
guard
  let inspection = KernelDumpInspection(
    capacity: UInt64(data.count),
    bytes: { offset, into in
      guard offset <= UInt64(data.count), UInt64(into.count) <= UInt64(data.count) - offset
      else { return false }
      if into.count != 0, let base = into.baseAddress {
        data.copyBytes(
          to: base.assumingMemoryBound(to: UInt8.self),
          from: Int(offset)..<(Int(offset) + into.count))
      }
      return true
    })
else {
  fail("not a whole committed kernel memory dump", 1)
}
if CommandLine.arguments.count == 2 {
  print(inspection.renderStructure(), terminator: "")
} else {
  guard let base = number(CommandLine.arguments[2]), let count = number(CommandLine.arguments[3])
  else {
    fail("base and count are decimal or 0x-prefixed hexadecimal numbers", 2)
  }
  guard let rendered = inspection.renderMemory(base: base, count: count) else {
    fail("the range is not memory the dump holds", 1)
  }
  print(rendered, terminator: "")
}
