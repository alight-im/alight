import CLZFSE
import Foundation

/// Uses the reference codec on platforms without Apple's Compression framework.
enum PortableLzfse {
  static func compress(_ data: Data) throws(PackCompressionError) -> Data {
    // An uncompressed LZFSE block needs an eight-byte header and a four-byte end marker.
    let (capacity, overflow) = data.count.addingReportingOverflow(12)
    guard !overflow else { throw .unavailable }
    var output = Data(count: capacity)
    let written = output.withUnsafeMutableBytes { destination in
      data.withUnsafeBytes { source in
        var empty: UInt8 = 0
        return withUnsafePointer(to: &empty) { emptyInput in
          cairn_lzfse_encode(
            destination.bindMemory(to: UInt8.self).baseAddress, capacity,
            source.bindMemory(to: UInt8.self).baseAddress ?? emptyInput, data.count
          )
        }
      }
    }
    guard written > 0 else { throw .unavailable }
    output.count = written
    return output
  }

  /// Tries geometrically larger buffers, bounded by the caller's limit plus one byte.
  static func decompress(_ data: Data, upTo limit: Int) throws(PackCompressionError) -> Data {
    guard limit >= 0 else { throw .overLimit(limit) }
    guard !data.isEmpty else { throw .cutShort }
    let maximumCapacity = min(limit, Int.max - 1) + 1
    var capacity = min(maximumCapacity, 64 * 1024)
    while true {
      var output = Data(count: capacity)
      var written = 0
      let status = output.withUnsafeMutableBytes { destination in
        data.withUnsafeBytes { source in
          cairn_lzfse_decode(
            destination.bindMemory(to: UInt8.self).baseAddress, capacity,
            source.bindMemory(to: UInt8.self).baseAddress, data.count, &written
          )
        }
      }
      switch status {
      case cairn_lzfse_decoded:
        guard written <= limit else { throw .overLimit(limit) }
        output.count = written
        return output
      case cairn_lzfse_needs_output:
        guard capacity < maximumCapacity else { throw .overLimit(limit) }
        capacity += min(capacity, maximumCapacity - capacity)
      case cairn_lzfse_truncated: throw .cutShort
      case cairn_lzfse_trailing: throw .trailingData
      case cairn_lzfse_unavailable: throw .unavailable
      default: throw .damaged
      }
    }
  }
}
