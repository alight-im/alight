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
    /// Every entry of every recovered block, in table order.
    var entries: [Entry]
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
  static func recover(at url: URL) throws -> Recovered {
    let bytes: [UInt8]
    do { bytes = Array(try Data(contentsOf: url)) }
    catch { throw KwiftDBError.io("could not read \(url.path): \(error)") }
    guard bytes.count >= TableCodec.footerBytes else {
      throw KwiftDBError.corruptStorage("table is shorter than its footer")
    }
    let footer = Array(bytes.suffix(TableCodec.footerBytes))
    let format = try TableCodec.format(magic: Array(footer[16...]))
    let filterOffset = Int(footer[0]) << 24 | Int(footer[1]) << 16 | Int(footer[2]) << 8 | Int(footer[3])
    let dataEnd = min(filterOffset, bytes.count - TableCodec.footerBytes)

    var entries: [Entry] = []
    var blocks = 0
    var start = 0
    walk: while start < dataEnd {
      var state = CRC32C.initialState
      let limit = min(dataEnd, start + longestBlock + 4)
      var end = start
      while end + 4 <= limit {
        if end > start {
          let stored = UInt32(bytes[end]) << 24 | UInt32(bytes[end + 1]) << 16 | UInt32(bytes[end + 2]) << 8 | UInt32(bytes[end + 3])
          if ~state == stored, let decoded = decode(bytes[start..<end], format: format, after: entries.last) {
            entries.append(contentsOf: decoded)
            blocks += 1
            start = end + 4
            continue walk
          }
        }
        state = CRC32C.advance(state, with: bytes[end])
        end += 1
      }
      break
    }
    return Recovered(entries: entries, blocks: blocks, stoppedAt: start, dataEnd: dataEnd)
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
