// swift-tools-version: 6.2
import PackageDescription

// The crash-consistency substrate of TRFS v1 (Tarwin section 20.3 and the
// Publication rules of TRFS.md): exact anchor recovery, ordered publication,
// writer fencing and append-only committed-sector admission. It is a package
// of its own so conformance and kernel composition can exercise the storage
// protocol without depending on the whole namespace implementation.
let package = Package(
  name: "TRFSJournal",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TRFSJournal", targets: ["TRFSJournal"])],
  targets: [
    .target(name: "TRFSJournal", swiftSettings: [.strictMemorySafety()]),
    .testTarget(name: "TRFSJournalTests", dependencies: ["TRFSJournal"]),
  ])
