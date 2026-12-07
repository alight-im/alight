import Foundation

import Acceptance

// Adapter-facing QEMU-suite evidence preflight. This executable performs no
// emulation and emits no evidence; it checks whether the artifacts written by
// one adapter execution are bound together exactly before the archive is
// offered to the acceptance controller.
//
// Usage:
//   tarwin-qemu-evidence-preflight <archive-root> <machine-serial>
//
// Exit 0 means the machine-checkable execution handoff is internally valid.
// Exit 1 is malformed or incomplete evidence. Exit 2 is invocation failure.
let arguments = CommandLine.arguments
guard arguments.count == 3 else {
  FileHandle.standardError.write(
    Data("usage: tarwin-qemu-evidence-preflight <archive-root> <machine-serial>\n".utf8))
  exit(2)
}

let diagnostics = QemuSuiteEvidenceKit.validateArchive(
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
