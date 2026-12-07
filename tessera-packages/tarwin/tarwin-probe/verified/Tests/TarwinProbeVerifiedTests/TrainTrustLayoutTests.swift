import TarwinProbe
import TarwinProbeVerified
import TarwinSecurity
import Testing

func layoutTrainWire(
  year: UInt8 = 26, month: UInt8 = 1, week: UInt8 = 1,
  identifiers: Int = 0
) -> [UInt8] {
  var bytes: [UInt8] = [0x54, 0x52, 0x56, 0x31, year, month, week, 0]
  func appendCount(_ value: Int) {
    var shift = 0
    while shift < 32 {
      bytes.append(UInt8(truncatingIfNeeded: UInt32(value) >> UInt32(shift)))
      shift += 8
    }
  }
  appendCount(identifiers)
  appendCount(0)
  appendCount(0)
  if identifiers > 0 {
    for value in 1...identifiers {
      var identifier = [UInt8](repeating: 0, count: 32)
      for index in 0..<8 {
        identifier[index] = UInt8(truncatingIfNeeded: UInt64(value) >> UInt64(index * 8))
      }
      bytes.append(contentsOf: identifier)
    }
  }
  return bytes
}

@Test func trainTrustLayoutSizesDisjointBackingAndInstallsLiveTrust() throws {
  let wire = layoutTrainWire(identifiers: 2)
  let layout = try #require(ProbeTrainRevocationStorageLayout(
    capacity: wire.count, serialBytes: 4))
  #expect(layout.capacity == wire.count)
  #expect(layout.serialBytes == 4)
  #expect(layout.totalBytes % 4096 == 0)
  #expect(ProbeTrainRevocationStorageLayout(capacity: 0, serialBytes: 4) == nil)
  #expect(ProbeTrainRevocationStorageLayout(capacity: wire.count, serialBytes: 0) == nil)
  #expect(ProbeTrainRevocationStorageLayout(capacity: wire.count, serialBytes: 21) == nil)

  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }
  #expect(layout.valid(storage: storage))
  #expect(!layout.valid(storage: UnsafeMutableRawBufferPointer(
    start: storage.baseAddress, count: layout.totalBytes - 1)))

  let first = try #require(layout.firstWire(in: storage))
  let second = try #require(layout.secondWire(in: storage))
  let ed = try #require(layout.ed25519Key(in: storage))
  let ml = try #require(layout.mldsa65Key(in: storage))
  let serialMemory = try #require(layout.deviceSerial(in: storage))
  #expect(first.count == wire.count)
  #expect(second.count == wire.count)
  #expect(ed.count == 32)
  #expect(ml.count == mldsa65PublicKeyByteCount)
  #expect(serialMemory.count == 4)

  ([7, 8, 9] as [UInt8]).withUnsafeBytes { serial in
    #expect(!layout.installDeviceSerial(in: storage, serial: serial))
  }
  ([1, 2, 3, 4] as [UInt8]).withUnsafeBytes { serial in
    #expect(layout.installDeviceSerial(in: storage, serial: serial))
  }
  #expect(Array(serialMemory) == [1, 2, 3, 4])

  let directoryMemory = UnsafeMutablePointer<ProbeTrainRevocationDirectory>.allocate(capacity: 1)
  defer { directoryMemory.deallocate() }
  let directory = try #require(layout.install(
    storage: storage, directoryAt: directoryMemory))
  defer { directoryMemory.deinitialize(count: 1) }
  #expect(directory == directoryMemory)
  #expect(directory.pointee.currentTrain() == nil)

  wire.withUnsafeBytes { update in
    #expect(directory.pointee.install(update) == .installed(
      TarwinTrainVersion(year: 26, month: 1, week: 1)!))
  }
  let keys = try #require(VerifiedDeviceKeyFixture())
  keys.edPublic.withUnsafeBytes { key in
    ed.copyMemory(from: key)
  }
  keys.mlPublic.withUnsafeBytes { key in
    ml.copyMemory(from: key)
  }
  let trust = try #require(layout.trust(
    in: storage, directory: UnsafePointer(directory), thisDevice: true))
  #expect(trust.probeDeviceKeyIsLocal())
  #expect(!trust.probeDeviceKeyRevoked())
  #expect(trust.probeAdmissionTrain() == verifiedTestTrain)
  #expect(trust.probeImageRevoked(ProbeBuildIdentifier(w0: 1, w1: 0, w2: 0, w3: 0)))
  #expect(!trust.probeImageRevoked(ProbeBuildIdentifier(w0: 3, w1: 0, w2: 0, w3: 0)))
}

@Test func trainTrustLayoutRejectsObjectAndTypedStorageOverlap() throws {
  let wire = layoutTrainWire()
  let layout = try #require(ProbeTrainRevocationStorageLayout(
    capacity: wire.count, serialBytes: 4))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }

  // A directory object inside backing memory would be corrupted by wire or
  // identity writes. Installation refuses before touching either object or
  // backing.
  let inside = storage.baseAddress!.assumingMemoryBound(
    to: ProbeTrainRevocationDirectory.self)
  #expect(layout.install(storage: storage, directoryAt: inside) == nil)

  // The lower directory initializer has the same root invariant when used
  // without the layout: typed validated-list slots may not overlap either
  // wire copy.
  let raw = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16)
  defer { raw.deallocate() }
  let first = UnsafeMutableRawBufferPointer(start: raw, count: wire.count)
  let second = UnsafeMutableRawBufferPointer(
    start: raw.advanced(by: 2048), count: wire.count)
  let overlappingLists = UnsafeMutableBufferPointer<ProbeTrainRevocationListSlot>(
    start: raw.assumingMemoryBound(to: ProbeTrainRevocationListSlot.self), count: 2)
  let overlappingDirectory = ProbeTrainRevocationDirectory(
    first: first, second: second, listStorage: overlappingLists)
  var overlapRefused = false
  if case .none = overlappingDirectory { overlapRefused = true }
  #expect(overlapRefused)
}
