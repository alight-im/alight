import Foundation
import KwiftDB
import Testing

/// Write tuning changes what upkeep costs, never what the store holds: two
/// stores given the same writes read back the same, and the one tuned for
/// large values rewrites fewer bytes getting there.
@Suite("Store write tuning")
struct StoreWriteTuningTests {
  @Test("large-value tuning keeps the data and cuts upkeep writes", .timeLimit(.minutes(2)))
  func largeValueTuningCutsUpkeep() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-write-tuning-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let standard = try Store(directory: root.appending(path: "standard"))
    let tuned = try Store(directory: root.appending(path: "tuned"), writeTuning: .largeValueIngest)

    // 768 values of 64 KiB (48 MiB) under keys spread over the key space,
    // the way content digests are; upkeep runs inline in each store.
    let count = 768
    for batchStart in stride(from: 0, to: count, by: 16) {
      var batch = WriteBatch()
      for index in batchStart..<batchStart + 16 { batch.put(value(index), for: key(index)) }
      try await standard.write(batch)
      try await tuned.write(batch)
    }

    let standardUpkeep = await standard.upkeepBytesWritten
    let tunedUpkeep = await tuned.upkeepBytesWritten
    #expect(standardUpkeep > 0)
    #expect(tunedUpkeep < standardUpkeep, "tuned upkeep wrote \(tunedUpkeep) bytes, standard \(standardUpkeep)")

    try await standard.close()
    try await tuned.close()
    // Both reopen to the same contents.
    for name in ["standard", "tuned"] {
      let reopened = try Store(directory: root.appending(path: name))
      let rows = try await reopened.scan(from: [0], to: [255, 255, 255, 255, 255])
      #expect(rows.count == count, "\(name) holds \(rows.count) rows")
      for index in [0, count / 2, count - 1] {
        #expect(try await reopened.get(key(index)) == value(index), "\(name) row \(index)")
      }
      try await reopened.close()
    }
  }

  private func key(_ index: Int) -> [UInt8] {
    let spread = UInt32(truncatingIfNeeded: index &* 2_654_435_761)
    return withUnsafeBytes(of: spread.bigEndian) { Array($0) } + Array("-\(index)".utf8)
  }

  private func value(_ index: Int) -> [UInt8] {
    var state = UInt64(index) &+ 0x9E37_79B9_7F4A_7C15
    return (0..<(64 << 10)).map { _ in
      state ^= state << 13; state ^= state >> 7; state ^= state << 17
      return UInt8(truncatingIfNeeded: state)
    }
  }
}
