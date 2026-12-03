import Foundation
import TarbootSet

// tarboot-set <archive> <member path>=<file>...
//
// Packs the boot-set archive of Tarwin §6.3 from files. The archive is then
// signed as a whole by the release signer; this tool holds no key.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarboot-set: \(message)\n".utf8))
  exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else { fail("usage: tarboot-set <archive> <member path>=<file>...") }
var members: [BootSetMember] = []
for argument in arguments.dropFirst() {
  guard let equals = argument.firstIndex(of: "=") else { fail("\(argument): expected path=file") }
  let file = String(argument[argument.index(after: equals)...])
  guard let data = FileManager.default.contents(atPath: file) else { fail("cannot read \(file)") }
  members.append(BootSetMember(path: String(argument[..<equals]), bytes: [UInt8](data)))
}
do {
  let archive = try packBootSetArchive(members)
  try Data(archive).write(to: URL(fileURLWithPath: arguments[0]), options: .atomic)
} catch {
  fail("\(error)")
}
