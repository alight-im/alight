import Foundation

/// Read a format-bounded small object without allowing its host file size to
/// determine allocation. One byte past the format maximum is enough to reject
/// oversize input, and the read error is deliberately the same unreadable
/// failure a truncated or absent object produces: validation must not expose
/// host I/O details as part of an artifact contract.
func readBoundedSmallObject(
  path: String,
  maximumBytes: Int,
  unreadable: (String) -> Error,
  oversized: () -> Error
) throws -> [UInt8] {
  guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
    throw unreadable(path)
  }
  defer { try? handle.close() }
  guard maximumBytes < Int.max else { throw oversized() }
  var data = Data()
  do {
    // `read(upToCount:)` is a maximum, not a promise to fill the request.
    // Keep reading to the one-byte oversize witness: accepting after one
    // short read would make the allocation bound depend on host scheduling
    // rather than the artifact's actual size.
    while data.count <= maximumBytes {
      let amount = maximumBytes + 1 - data.count
      guard let piece = try handle.read(upToCount: amount), !piece.isEmpty else { break }
      data.append(piece)
    }
  } catch {
    throw unreadable(path)
  }
  guard data.count <= maximumBytes else { throw oversized() }
  return [UInt8](data)
}
