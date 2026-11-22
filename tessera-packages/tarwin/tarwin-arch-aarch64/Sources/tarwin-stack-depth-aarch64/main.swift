// Section 8.3 build check: fail with TARWIN-K0002 when any call path of a
// linked aarch64 image needs more than 80% of its stack.
//
//     tarwin-stack-depth-aarch64 <image.elf> [--annotations <file>] [--stack-bytes <n>]
import Foundation
import TarwinStackDepthAarch64

var imagePath: String?
var annotationPath: String?
var stackBytes: UInt64 = 32768  // section 8.3: 32 KiB on aarch64
var arguments = CommandLine.arguments.dropFirst().makeIterator()
func usage() -> Never {
  FileHandle.standardError.write(
    Data("usage: tarwin-stack-depth-aarch64 <image.elf> [--annotations <file>] [--stack-bytes <n>]\n".utf8))
  exit(2)
}
while let argument = arguments.next() {
  switch argument {
  case "--annotations":
    guard let value = arguments.next() else { usage() }
    annotationPath = value
  case "--stack-bytes":
    guard let value = arguments.next(), let bytes = UInt64(value), bytes > 0 else { usage() }
    stackBytes = bytes
  default:
    guard imagePath == nil, !argument.hasPrefix("--") else { usage() }
    imagePath = argument
  }
}
guard let imagePath else { usage() }

func fail(_ messages: [String]) -> Never {
  for message in messages {
    FileHandle.standardError.write(Data("error: TARWIN-K0002: \(message)\n".utf8))
  }
  exit(1)
}

guard let image = FileManager.default.contents(atPath: imagePath) else {
  fail(["cannot read \(imagePath)"])
}
var annotations = StackAnnotations()
if let annotationPath {
  guard let data = FileManager.default.contents(atPath: annotationPath),
    let parsed = StackAnnotations(text: String(decoding: data, as: UTF8.self))
  else { fail(["cannot read annotations \(annotationPath)"]) }
  annotations = parsed
}
let functions: [StackFunction]
do {
  functions = try stackFunctions(elf: [UInt8](image))
} catch {
  fail(["\(imagePath) is not a readable aarch64 ELF64 image with a symbol table (\(error))"])
}
switch stackVerdict(functions: functions, annotations: annotations, stackBytes: stackBytes) {
case .within(let report):
  print(
    "stack depth \(report.maximumDepth) of \(stackBytes) bytes, deepest from \(report.deepest); "
      + "\(report.functionCount) functions, \(report.edgeCount) call edges")
case .violations(let violations):
  fail(violations.map(\.message))
}
