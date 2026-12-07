import Foundation

/// Recovers the data blocks of a sorted table whose index is unreadable.
///
/// Data blocks are written back to back from the start of the file, each
/// followed by the CRC-32C of its stored bytes. Without the index, a block's
/// end is found by walking its bytes with a running checksum: wherever the
/// running value equals the four bytes that follow, the bytes so far are a
/// candidate block, accepted when it decodes into entries that continue the
/// table's order. The walk stops at the first block it cannot end that way;
/// everything from there to the end of the data is lost.
enum SortedTableRecovery {
  /// What the walk recovered.
  struct Recovered {
    /// The recovered entries in table order, when requested for salvage.
    var entries: [Entry]
    /// The last recovered key, also available when inspecting without salvage.
    var lastKey: [UInt8]?
    /// How many blocks were recovered.
    var blocks: Int
    /// The byte offset the walk stopped at.
    var stoppedAt: Int
    /// Where the data blocks end (the filter's offset, from the footer).
    var dataEnd: Int
  }

  /// The longest block the walk tries: a block closes once its entries pass
  /// ``Tuning/blockBytes``, so only one entry larger than that makes a block
  /// longer, and Harmony's values stay far below this.
  static let longestBlock = 16 * 1_048_576

  /// Walks the table file at `url`, whose footer must still be readable.
  static func recover(at url: URL, keepingEntries: Bool) throws -> Recovered {
    let file = try StorageFile.openUncachedReader(at: url)
    let size = try file.size()
    guard size >= UInt64(TableCodec.footerBytes) else {
      throw KwiftDBError.corruptStorage("table is shorter than its footer")
    }
    let footerOffset = size - UInt64(TableCodec.footerBytes)
    let footer = Array(try file.read(at: footerOffset, count: TableCodec.footerBytes))
    let format = try TableCodec.format(magic: Array(footer[16...]))
    let filterOffset = UInt64(footer[0]) << 24 | UInt64(footer[1]) << 16 | UInt64(footer[2]) << 8 | UInt64(footer[3])
    guard let dataEnd = Int(exactly: min(filterOffset, footerOffset)) else {
      throw KwiftDBError.corruptStorage("table's data length exceeds this platform's file offsets")
    }

    var entries: [Entry] = []
    var previous: Entry?
    var blocks = 0
    var start = 0
    // Keep room for several blocks so inspecting a damaged index reads the
    // file sequentially without retaining the file or rereading each window.
    let blockReadLimit = longestBlock + 4
    var windowStart = 0
    var bytes: [UInt8] = []
    walk: while start < dataEnd {
      let candidateBytes = min(dataEnd - start, blockReadLimit)
      if start - windowStart + candidateBytes > bytes.count {
        windowStart = start
        let length = min(dataEnd - start, 2 * blockReadLimit)
        bytes = Array(try file.read(at: UInt64(start), count: length))
      }
      let blockStart = start - windowStart
      let limit = blockStart + candidateBytes
      var state = CRC32C.initialState
      var end = blockStart
      while end + 4 <= limit {
        if end > blockStart {
          let stored = UInt32(bytes[end]) << 24 | UInt32(bytes[end + 1]) << 16 | UInt32(bytes[end + 2]) << 8 | UInt32(bytes[end + 3])
          if ~state == stored, let decoded = decode(bytes[blockStart..<end], format: format, after: previous) {
            previous = decoded.last
            if keepingEntries { entries.append(contentsOf: decoded) }
            blocks += 1
            start = windowStart + end + 4
            continue walk
          }
        }
        state = CRC32C.advance(state, with: bytes[end])
        end += 1
      }
      break
    }
    try file.close()
    return Recovered(entries: entries, lastKey: previous?.key, blocks: blocks, stoppedAt: start, dataEnd: dataEnd)
  }

  /// The block's entries when the candidate bytes decode, in order, after
  /// `previous`; nil when they do not (a checksum coincidence).
  private static func decode(_ stored: ArraySlice<UInt8>, format: TableCodec.Format, after previous: Entry?) -> [Entry]? {
    do {
      let block: Data
      switch format {
      case .v1: block = Data(stored)
      case .v2: block = try BlockCompression.load(Data(stored))
      }
      let entries = try KeptBlocks.decode(block, format: format)
      guard let first = entries.first else { return nil }
      if let previous, !previous.precedes(key: first.key, sequence: first.sequence) { return nil }
      return entries
    } catch {
      // A candidate that does not decode is not a block; the walk goes on.
      return nil
    }
  }
}
