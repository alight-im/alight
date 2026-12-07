import Foundation

import Acceptance

// Adapter-facing reference-evidence preflight. This executable deliberately
// performs no target discovery and emits no evidence; it checks whether the
// immutable artifacts a laboratory adapter has already written satisfy the
// machine-checkable physical-reference contract before an expensive run.
//
// Usage:
//   tarwin-reference-preflight <archive-root> <machine-serial>
//
// Exit 0 means the machine-checkable evidence is internally valid. Exit 1 is
// malformed or incomplete evidence. Exit 2 is invocation failure.
let arguments = CommandLine.arguments
guard arguments.count == 3 else {
  FileHandle.standardError.write(
    Data("usage: tarwin-reference-preflight <archive-root> <machine-serial>\n".utf8))
  exit(2)
}

let diagnostics = ReferenceEvidenceKit.validateArchive(
  archiveRoot: arguments[1], serial: arguments[2])
if diagnostics.isEmpty {
  print("valid\t" + arguments[2])
} else {
  for diagnostic in diagnostics {
    print(
      "invalid\t" + arguments[2] + "\t" + diagnostic.component + "\t" + diagnostic.issue)
  }
  exit(1)
}
