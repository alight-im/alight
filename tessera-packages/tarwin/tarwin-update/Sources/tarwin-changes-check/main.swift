// Tarwin §33.6: the build step that refuses a train whose entry in
// `TARWIN-CHANGES.md` is missing or incomplete.
//
//   tarwin-changes-check <YY.M.W> [path to TARWIN-CHANGES.md]
//
// Without a path the log beside the kernel packages is checked. Exit status
// 0 when the log conforms, 1 when it does not, 2 for a usage error.

import Foundation
import TarwinBoot
import TarwinUpdate

func stop(_ status: Int32, _ message: String) -> Never {
  FileHandle.standardError.write(Data(("tarwin-changes-check: " + message + "\n").utf8))
  exit(status)
}

func text(_ train: TarwinTrainVersion) -> String { "\(train.year).\(train.month).\(train.week)" }

let arguments = CommandLine.arguments
guard arguments.count == 2 || arguments.count == 3 else {
  stop(2, "usage: tarwin-changes-check <YY.M.W> [path to TARWIN-CHANGES.md]")
}
guard let required = Array(arguments[1].utf8).withUnsafeBytes({ TarwinTrainVersion(text: $0) })
else { stop(2, "\"\(arguments[1])\" is not a train (YY.M.W)") }
let path =
  arguments.count == 3
  ? URL(fileURLWithPath: arguments[2])
  : URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("TARWIN-CHANGES.md")
guard let log = try? Data(contentsOf: path, options: .mappedIfSafe) else {
  stop(1, "cannot read \(path.path)")
}

switch log.withUnsafeBytes({ checkChangeLog($0, required: required) }) {
case .conforming(let entries):
  print("TARWIN-CHANGES.md: \(entries) train entries, \(text(required)) is complete")
case .malformedEntry(let line):
  stop(1, "line \(line): a \"## \" heading is not a train (YY.M.W)")
case .misorderedEntry(let train):
  stop(1, "the entry for \(text(train)) repeats a train or breaks the log's order")
case .missingHeading(let train, let heading):
  stop(1, "the entry for \(text(train)) has no \"\(heading.name):\" line")
case .missingEntry(let train):
  stop(1, "no entry for \(text(train)), the train being built")
case .nonTextBytes(let line):
  stop(1, "line \(line): bytes that are not text; the record is damaged")
}
