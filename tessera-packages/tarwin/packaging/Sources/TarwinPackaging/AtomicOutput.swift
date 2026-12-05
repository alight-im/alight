import Foundation

// Release artifacts are operator-visible outputs: a partially written archive,
// metadata record or extracted tree must never appear under its final name.
// Outputs are therefore written below a random sibling and renamed only after
// their bytes are complete and synchronized. The final path must not exist;
// rename failure never replaces whatever appeared there.
enum AtomicOutputError: Error {
  case conflict
  case unwritable
}

func atomicStagingURL(for finalURL: URL) -> URL {
  finalURL.deletingLastPathComponent()
    .appendingPathComponent(".tarwin-output-\(UUID().uuidString)")
}

struct AtomicFileOutput {
  var finalURL: URL
  var stagingURL: URL
  var handle: FileHandle
  private var closed = false
  private var moved = false

  mutating func finish() throws {
    do { try handle.synchronize() } catch { throw AtomicOutputError.unwritable }
    do {
      try handle.close()
      closed = true
    } catch { throw AtomicOutputError.unwritable }
    do { try FileManager.default.moveItem(at: stagingURL, to: finalURL) }
    catch { throw AtomicOutputError.unwritable }
    moved = true
  }

  mutating func abandon() {
    if !closed {
      try? handle.close()
      closed = true
    }
    if !moved { try? FileManager.default.removeItem(at: stagingURL) }
  }
}

func openAtomicFileOutput(_ output: String) throws -> AtomicFileOutput {
  let finalURL = URL(fileURLWithPath: output)
  guard !FileManager.default.fileExists(atPath: finalURL.path) else {
    throw AtomicOutputError.conflict
  }
  let stagingURL = atomicStagingURL(for: finalURL)
  guard FileManager.default.createFile(atPath: stagingURL.path, contents: nil),
    let handle = try? FileHandle(forWritingTo: stagingURL)
  else {
    try? FileManager.default.removeItem(at: stagingURL)
    throw AtomicOutputError.unwritable
  }
  return AtomicFileOutput(finalURL: finalURL, stagingURL: stagingURL, handle: handle)
}
