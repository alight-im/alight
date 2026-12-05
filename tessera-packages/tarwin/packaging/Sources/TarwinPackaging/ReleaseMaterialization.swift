import Foundation

// Validated transport materialization. A macOS transport is useful to an
// operator only when it becomes the release layout again; unpacking it with a
// general-purpose host tool would separate transport decoding from the
// installation-trust validation that gives the bytes meaning. Materialization
// therefore uses the same canonical extraction as transport validation, but
// writes into a private sibling of the caller's output, validates that exact
// tree end to end, synchronizes it and renames it only after authentication
// succeeds. The final path is renamed into place only after authentication
// succeeds, so it never contains a partially decoded or unauthenticated release.
func materializeValidatedReleaseTree(
  output: String,
  extract: (URL) throws -> Void,
  validate: (String) throws -> TrainReleaseLayoutReport
) throws -> TrainReleaseLayoutReport {
  let finalRoot = URL(fileURLWithPath: output, isDirectory: true)
  guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
    throw TrainReleaseLayoutError.outputConflict(output)
  }
  let parent = finalRoot.deletingLastPathComponent()
  do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
  catch { throw TrainReleaseLayoutError.unwritable(output) }
  let staging = atomicStagingURL(for: finalRoot)
  var moved = false
  defer { if !moved { try? FileManager.default.removeItem(at: staging) } }

  try extract(staging)
  let report = try validate(staging.path)
  guard !FileManager.default.fileExists(atPath: finalRoot.path) else {
    throw TrainReleaseLayoutError.outputConflict(output)
  }
  guard moveAtomicTreeIntoPlace(staging: staging, final: finalRoot) else {
    throw TrainReleaseLayoutError.unwritable(output)
  }
  moved = true
  return report
}
