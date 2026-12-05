import TarwinTrace
import Testing

private struct Frozen: PanicSnapshots {
  var cpuCount: UInt32 = 2
  var frames: UInt16 = 1
  var firstStatus: UInt8? = nil
  func registerByteCount(cpu: UInt32) -> UInt32 { 2 }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    if offset == 0 { return firstStatus ?? (cpu == 0 ? 1 : 2) }
    return UInt8(truncatingIfNeeded: cpu + offset)
  }
  func frameCount(cpu: UInt32) -> UInt16 { frames }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 { UInt64(cpu + 77) }
  let logBytes: UInt64 = 10, traceBytes: UInt64 = 8
  func logByte(_ offset: UInt64) -> UInt8 { UInt8(offset) }
  func traceByte(_ offset: UInt64) -> UInt8 { UInt8(offset + 20) }
}

@Test func captureFitsMaximumPhysicalCpuCountWithoutDroppingACpuOrEitherTail() {
  let snapshots = Frozen(cpuCount: 4096, frames: 256)
  // Cause TLV, then two registers and two frames per CPU, then two one-byte tails.
  let count = 12 + 17 + 4096 * 36 + 12
  var bytes = Array(repeating: UInt8(0), count: count)
  #expect(capturePanic(
    .lockupDetected, snapshots, capacity: UInt64(count), put: { bytes[Int($0)] = $1 },
    persist: {}, mirrorCommitted: { _ in false }) == .ramOnly)
  #expect(panicSize(UInt64(count), { bytes[Int($0)] }) == UInt64(count))
  #expect(panicRecordCause(UInt64(count), { bytes[Int($0)] }) == .lockupDetected)
  #expect(bytes[2] == 0 && bytes[3] == 16)  // 4,096 CPU slots in the fixed header
  #expect(bytes[12] == 5 && bytes[13] == 12)
  #expect(Array(bytes[17..<29]) == Array("TARWIN-P0006".utf8))
  for cpu in [0, 512, 4095] {
    let record = 12 + 17 + cpu * 36
    #expect(bytes[record] == 1 && bytes[record + 1] == 6)
    #expect(Int(bytes[record + 5]) + 256 * Int(bytes[record + 6]) == cpu)
    #expect(bytes[record + 11] == 2 && bytes[record + 12] == 20)
  }
  #expect(Array(bytes.suffix(12)) == [3, 1, 0, 0, 0, 9, 4, 1, 0, 0, 0, 27])
  #expect(capturePanic(
    .lockupDetected, Frozen(cpuCount: 4097), capacity: PanicLayout.maxBytes,
    put: { _, _ in Issue.record("unexpected write") }, persist: {},
    mirrorCommitted: { _ in true }) == .unavailable)
  var forbiddenWrites = 0
  #expect(capturePanic(
    .entitlementMissing, snapshots, capacity: UInt64(count),
    put: { _, _ in forbiddenWrites += 1 }, persist: {},
    mirrorCommitted: { _ in true }) == .unavailable)
  #expect(forbiddenWrites == 0)
  #expect(capturePanic(
    .lockupDetected, Frozen(cpuCount: 1, firstStatus: 0), capacity: UInt64(count),
    put: { _, _ in forbiddenWrites += 1 }, persist: {},
    mirrorCommitted: { _ in true }) == .unavailable)
  #expect(forbiddenWrites == 0)
}

@Test func fullCpuCapturePrioritizesRegistersAndArchivesBeforeClearing() {
  var bytes = Array(repeating: UInt8(0), count: 101)
  func read(_ i: UInt64) -> UInt8 { bytes[Int(i)] }
  func put(_ i: UInt64, _ b: UInt8) { bytes[Int(i)] = b }
  var mirrors = 0
  func store(_ capacity: UInt64) -> PanicCaptureResult {
    capturePanic(
      .kernelMemoryCorruption, Frozen(), capacity: capacity, put: put, persist: {},
      mirrorCommitted: { n in
        #expect(n == 101 && panicSize(101, read) == n)
        mirrors += 1
        return false
      })
  }
  #expect(store(101) == .ramOnly)
  // 12 header + 17 cause bytes + 56 CPU bytes (two pairs of TLVs);
  // 16 bytes for tails and TLV headers.
  #expect(panicRecordCause(101, read) == .kernelMemoryCorruption)
  #expect(bytes[85] == 3 && Array(bytes[90..<93]) == [7, 8, 9])
  #expect(bytes[93] == 4 && Array(bytes[98..<101]) == [25, 26, 27])
  #expect(store(94) == .unavailable && mirrors == 1)
  #expect(!collectPanic(
    101, read, beginArchive: { _ in false }, archiveByte: { _, _ in true },
    finishArchive: { true }, put, {}))
  #expect(panicSize(101, read) == 101)
  #expect(!collectPanic(
    101, read, beginArchive: { _ in true }, archiveByte: { _, _ in false },
    finishArchive: { true }, put, {}))
  #expect(!collectPanic(
    101, read, beginArchive: { _ in true }, archiveByte: { _, _ in true },
    finishArchive: { false }, put, {}))
  #expect(panicSize(101, read) == 101)
  // The fixed header carries the machine's CPU-slot count and the checksum
  // covers it, so rewriting that count is torn evidence rather than a complete
  // smaller-machine capture.
  #expect(bytes[2] == 2 && bytes[3] == 0)
  bytes[2] = 1
  #expect(panicSize(101, read) == 0)
  bytes[2] = 2
  #expect(panicSize(101, read) == 101)
  let committedBytes = bytes
  var archived: [UInt8] = []
  var archiveSize: UInt64 = 0
  #expect(collectPanic(
    101, read,
    beginArchive: { size in
      archiveSize = size
      return true
    },
    archiveByte: { index, byte in
      guard index == UInt64(archived.count) else { return false }
      archived.append(byte)
      return true
    },
    finishArchive: { true }, put, {}))
  #expect(archiveSize == 101)
  #expect(archived == committedBytes)
  #expect(panicSize(101, read) == 0)
}
