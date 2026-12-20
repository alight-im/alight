import Foundation

/// journald's export format (`journalctl --output=export`): entries apart by
/// a blank line, each field `NAME=value` on a line of its own, or, for a
/// value that is not text, `NAME`, a newline, eight bytes of little-endian
/// length, the bytes and a newline. Not JSON, so it is read as it is.
enum JournalExport {
  /// Every whole entry in `data`; an entry cut short at the end is left out.
  static func entries(_ data: Data) -> [[String: String]] {
    let bytes = [UInt8](data)
    var entries: [[String: String]] = []
    var fields: [String: String] = [:]
    var index = 0
    while index < bytes.count {
      if bytes[index] == 0x0A {
        if !fields.isEmpty { entries.append(fields) }
        fields = [:]
        index += 1
        continue
      }
      guard let end = bytes[index...].firstIndex(of: 0x0A) else { break }
      let line = bytes[index..<end]
      if let equals = line.firstIndex(of: 0x3D) {
        fields[String(decoding: line[..<equals], as: UTF8.self)] = String(decoding: line[(equals + 1)...], as: UTF8.self)
        index = end + 1
      } else {
        // A binary field: its length, then its bytes.
        let name = String(decoding: line, as: UTF8.self)
        let start = end + 1
        guard start + 8 <= bytes.count else { break }
        var length = 0
        for offset in 0..<8 { length |= Int(bytes[start + offset]) << (8 * offset) }
        let valueStart = start + 8
        guard length >= 0, valueStart + length + 1 <= bytes.count else { break }
        fields[name] = String(decoding: bytes[valueStart..<(valueStart + length)], as: UTF8.self)
        index = valueStart + length + 1
      }
    }
    return entries
  }
}
