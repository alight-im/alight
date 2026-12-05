import Foundation
import TarbootSet

// tarboot-set <archive> [--complete --driver <member path>...] <member path>=<file>...
//
// Packs a boot-set archive of Tarwin §6.3 from files. Plain mode stays
// available for deliberately partial or invalid fixtures. `--complete` packs
// a production boot set; each repeatable `--driver` then declares the
// installation's ordered boot-driver policy and every declared member must
// be present. The archive is then signed as a whole by the release signer;
// this tool holds no key.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarboot-set: \(message)\n".utf8))
  exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else {
  fail("usage: tarboot-set <archive> [--complete --driver <member path>...] <member path>=<file>...")
}
var complete = false
var driverNames: [String] = []
var memberArguments: [String] = []
var index = 1
while index < arguments.count {
  if arguments[index] == "--complete" {
    complete = true
  } else if arguments[index] == "--driver" {
    index += 1
    guard index < arguments.count else { fail("--driver without a member path") }
    driverNames.append(arguments[index])
  } else {
    memberArguments.append(arguments[index])
  }
  index += 1
}
var members: [BootSetMember] = []
for argument in memberArguments {
  guard let equals = argument.firstIndex(of: "=") else { fail("\(argument): expected path=file") }
  let file = String(argument[argument.index(after: equals)...])
  guard let data = FileManager.default.contents(atPath: file) else { fail("cannot read \(file)") }
  members.append(BootSetMember(path: String(argument[..<equals]), bytes: [UInt8](data)))
}
do {
  if !complete, !driverNames.isEmpty { fail("--driver requires --complete") }
  let archive = complete
    ? try packCompleteBootSetArchive(members, driverNames: driverNames)
    : try packBootSetArchive(members)
  try Data(archive).write(to: URL(fileURLWithPath: arguments[0]), options: .atomic)
} catch {
  fail("\(error)")
}
