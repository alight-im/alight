import KCore
@testable import TarwinBoot
import Testing

struct KernelInventoryBytes: ByteSource {
  var data: [UInt8]

  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func set(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
}

private struct KernelInventoryMember {
  var path: String
  var payload: [UInt8]
  var compressed = false
}

private func putLE32(_ value: UInt32, at offset: Int, into bytes: inout [UInt8]) {
  for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8)) }
}

private func putLE64(_ value: UInt64, at offset: Int, into bytes: inout [UInt8]) {
  for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
}

private func appendULEB(_ value: Int, to bytes: inout [UInt8]) {
  var remaining = value
  while true {
    let byte = UInt8(remaining & 127)
    remaining >>= 7
    if remaining == 0 {
      bytes.append(byte)
      return
    }
    bytes.append(byte | 128)
  }
}

/// Build one TIRA boot-set fixture and then fill every directory digest with
/// the production BLAKE3 implementation. Mutation of the result is therefore
/// detected as a digest failure rather than as an accidental shape failure.
func kernelBootInventoryTestArchive(
  extraMembers: [(String, [UInt8], Bool)] = [], omit: Set<String> = []
) -> [UInt8] {
  let configuration = Array("{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":7,\"slot\":\"A\"}".utf8)
  var members = [
    KernelInventoryMember(path: "kernel", payload: [1, 2, 3, 4]),
    KernelInventoryMember(path: "boot.json", payload: configuration),
    KernelInventoryMember(path: "tessera.init", payload: [5, 6, 7]),
    KernelInventoryMember(path: "devicekit.manager", payload: [8, 9]),
    KernelInventoryMember(path: "LibTessera", payload: [10, 11]),
    KernelInventoryMember(path: "system.trfs.root", payload: [1] + Array(repeating: 0, count: 31)),
  ]
  for replacement in extraMembers {
    members.removeAll { $0.path == replacement.0 }
    members.append(KernelInventoryMember(path: replacement.0, payload: replacement.1, compressed: replacement.2))
  }
  members.removeAll { omit.contains($0.path) }
  members.sort { Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8)) }

  var bytes = Array(repeating: UInt8(0), count: 24)
  bytes[0] = 84
  bytes[1] = 73
  bytes[2] = 82
  bytes[3] = 65
  bytes[4] = 1
  var offsets: [Int] = []
  for member in members {
    offsets.append(bytes.count)
    bytes.append(contentsOf: member.payload)
  }
  let table = bytes.count
  putLE32(UInt32(members.count), at: 8, into: &bytes)
  putLE64(UInt64(table), at: 16, into: &bytes)
  for (index, member) in members.enumerated() {
    appendULEB(member.path.utf8.count, to: &bytes)
    bytes.append(contentsOf: member.path.utf8)
    var record = Array(repeating: UInt8(0), count: 57)
    putLE64(UInt64(offsets[index]), at: 0, into: &record)
    putLE64(UInt64(member.payload.count), at: 8, into: &record)
    putLE64(UInt64(member.payload.count), at: 16, into: &record)
    record[24] = member.compressed ? 1 : 0
    bytes.append(contentsOf: record)
  }

  var archive = KernelInventoryBytes(data: bytes)
  var scratch = BootSetBlake3Scratch()
  for path in members.map(\.path) {
    let name = KernelInventoryBytes(data: Array(path.utf8))
    let member = findKernelBootSetMember(archive, name: name)
    if let digest = bootSetBlake3(
      archive, offset: member.offset, length: member.size, scratch: &scratch)
    {
      for index in 0..<32 { archive.set(member.digestAt + UInt64(index), value: digest[index]) }
    }
  }
  return archive.data
}

private func admitInventory(
  _ bytes: [UInt8], drivers: [[UInt8]] = [Array("drivers/nvme".utf8)]
) -> Result<KernelBootSetInventory, KernelBootSetInventoryFailure> {
  let archive = KernelInventoryBytes(data: bytes)
  var scratch = BootSetBlake3Scratch()
  var flat: [UInt8] = []
  var spans: [(offset: Int, count: Int)] = []
  for driver in drivers {
    spans.append((flat.count, driver.count))
    flat.append(contentsOf: driver)
  }
  return flat.withUnsafeBytes { storage in
    let raws = spans.map {
      UnsafeRawBufferPointer(start: storage.baseAddress!.advanced(by: $0.offset), count: $0.count)
    }
    return raws.withUnsafeBufferPointer { names in
      admitKernelBootSetInventory(
        archive: archive, driverNames: names, digestScratch: &scratch)
    }
  }
}

let kernelInventoryDriverMembers: [(String, [UInt8], Bool)] = [
  ("drivers/nvme", [21, 22], false),
]

func withKernelBootInventoryDriver<R>(_ body: (UnsafeBufferPointer<UnsafeRawBufferPointer>) -> R) -> R {
  let nvme = Array("drivers/nvme".utf8)
  return nvme.withUnsafeBytes { bytes in
    [bytes].withUnsafeBufferPointer { body($0) }
  }
}

@available(macOS 26, *)
@Test func bootSetBlake3MatchesIndependentChunkBoundaryVectors() {
  let expected: [Int: [UInt8]] = [
    0: [0xaf,0x13,0x49,0xb9,0xf5,0xf9,0xa1,0xa6,0xa0,0x40,0x4d,0xea,0x36,0xdc,0xc9,0x49,0x9b,0xcb,0x25,0xc9,0xad,0xc1,0x12,0xb7,0xcc,0x9a,0x93,0xca,0xe4,0x1f,0x32,0x62],
    1024: [0xd9,0x0d,0x40,0xe6,0x63,0xd3,0xe9,0xe0,0xc1,0x7f,0x11,0xbc,0x65,0x0c,0x54,0xbc,0xcb,0xad,0x69,0x5a,0x29,0x4c,0x52,0x85,0x78,0xcf,0xd3,0x4d,0x67,0x56,0x42,0x28],
    1025: [0x33,0x43,0x92,0xf7,0x5c,0x29,0x34,0xdb,0xf2,0x9e,0xa9,0x3d,0x0a,0xfa,0x95,0x2c,0x80,0x29,0x22,0x0a,0x74,0xd6,0x7c,0xc0,0x8b,0x33,0xf0,0x9c,0xe7,0x0e,0xd1,0xc4],
    10240: [0x6e,0x4f,0x3e,0x85,0xad,0x25,0x43,0xca,0x5f,0x33,0xc7,0x82,0xbe,0x92,0x40,0xfb,0x2f,0x0a,0xb2,0x39,0xc8,0xae,0xa4,0x30,0x1b,0xe1,0xc5,0x49,0xae,0x33,0x45,0x00],
  ]
  for (count, reference) in expected {
    var bytes = [UInt8](repeating: 0, count: count)
    for index in 0..<count { bytes[index] = UInt8((index * 37 + count) & 0xff) }
    var scratch = BootSetBlake3Scratch()
    let digest = bootSetBlake3(
      KernelInventoryBytes(data: bytes), offset: 0, length: UInt64(count), scratch: &scratch)
    #expect(digest.map { value in (0..<32).map { value[$0] } } == reference)
  }
}


@available(macOS 26, *)
@Test func byteSourceSHA256MatchesContiguousMeasurementAcrossPaddingBoundaries() {
  for count in [1, 3, 55, 56, 57, 63, 64, 65, 1024, 1025, 4097] {
    let input = (0..<count).map { UInt8(($0 * 31 + count) & 0xff) }
    let sourceDigest = bootSetByteSourceSHA256(
      KernelInventoryBytes(data: input), offset: 0, length: UInt64(count))
    let contiguousDigest = input.withUnsafeBytes { bootMeasurementSHA256($0) }
    guard let sourceDigest, let contiguousDigest else {
      Issue.record("a representable byte-source SHA-256 extent produced no digest")
      continue
    }
    #expect((0..<32).allSatisfy { sourceDigest[$0] == contiguousDigest[$0] })
    var stream = MeasurementSHA256Stream()
    for byte in input { stream.append(byte) }
    let streamedDigest = stream.finish()
    #expect((0..<32).allSatisfy { streamedDigest[$0] == contiguousDigest[$0] })
  }
}

@available(macOS 26, *)
@Test func kernelBootSetInventoryRetainsProcessMeasurementContinuityEvidence() throws {
  let archive = kernelBootInventoryTestArchive(extraMembers: kernelInventoryDriverMembers)
  let inventory = try admitInventory(archive).get()
  func digest(_ bytes: [UInt8]) -> [UInt8]? {
    bytes.withUnsafeBytes { bootMeasurementSHA256($0) }.map { digest in
      (0..<32).map { digest[$0] }
    }
  }
  func bytes(_ digest: InlineArray<32, UInt8>) -> [UInt8] {
    (0..<32).map { digest[$0] }
  }
  let initBinding = try #require(inventory.measurementBinding(for: .initProcess))
  #expect(bytes(initBinding.payloadSHA256) == digest([5, 6, 7]))
  #expect(bytes(initBinding.pathSHA256) == digest(Array("tessera.init".utf8)))
  let driverBinding = try #require(inventory.measurementBinding(for: .bootDriver(0)))
  #expect(bytes(driverBinding.payloadSHA256) == digest([21, 22]))
  #expect(bytes(driverBinding.pathSHA256) == digest(Array("drivers/nvme".utf8)))
  #expect(inventory.measurementBinding(for: .bootDriver(1)) == nil)
}

@Test func kernelBootSetInventoryBindsRolesDriversAndOverlays() throws {
  let archive = kernelBootInventoryTestArchive(extraMembers: kernelInventoryDriverMembers + [
    ("dtoverlays/a", [31], false), ("dtoverlays/b", [32], false),
  ])
  let inventory = try admitInventory(archive).get()
  #expect(
    inventory.kernel.size == 4 && inventory.initProcess.size == 3
      && inventory.deviceKitManager.size == 2 && inventory.libTessera.size == 2
      && inventory.systemImageRootHash[0] == 1 && inventory.driverCount == 1
      && inventory.bootDriver(0)?.size == 2 && inventory.deviceTreeOverlayCount == 2
      && inventory.deviceTreeOverlay(1)?.size == 1)
}

@Test func kernelBootSetInventoryRefusesATamperedMemberDigestExactly() {
  var archive = kernelBootInventoryTestArchive(extraMembers: kernelInventoryDriverMembers)
  let kernelName = KernelInventoryBytes(data: Array("kernel".utf8))
  let kernelOffset = Int(findKernelBootSetMember(KernelInventoryBytes(data: archive), name: kernelName).offset)
  archive[kernelOffset] ^= 1
  guard case .failure(let failure) = admitInventory(archive) else {
    Issue.record("a tampered kernel payload became inventory evidence")
    return
  }
  #expect(failure == .digestInvalid(.kernel))
}

@Test func kernelBootSetInventoryRefusesCompressedMissingAndBadPolicyEvidence() {
  let compressed = kernelBootInventoryTestArchive(
    extraMembers: kernelInventoryDriverMembers + [("kernel", [1, 2], true)])
  guard case .failure(let compressedFailure) = admitInventory(compressed) else {
    Issue.record("a compressed kernel became boot inventory")
    return
  }
  #expect(compressedFailure == .compressed(.kernel))
}

@Test func kernelBootSetInventoryNamesAMissingRequiredRoleExactly() {
  let archive = kernelBootInventoryTestArchive(
    extraMembers: kernelInventoryDriverMembers, omit: ["tessera.init"])
  guard case .failure(let failure) = admitInventory(archive) else {
    Issue.record("a boot set without init became inventory evidence")
    return
  }
  #expect(failure == .missing(.initProcess))
}

@Test func kernelBootSetInventoryRefusesDuplicateDriverPolicyExactly() {
  let archive = kernelBootInventoryTestArchive(extraMembers: kernelInventoryDriverMembers)
  let driver = Array("drivers/nvme".utf8)
  guard case .failure(let failure) = admitInventory(archive, drivers: [driver, driver]) else {
    Issue.record("duplicated installation policy became inventory evidence")
    return
  }
  #expect(failure == .invalidDriverPolicy)
}

@Test func kernelBootSetInventoryRefusesBeyondTheBoundedOverlayInventory() {
  let overlays = (0..<17).map { ("dtoverlays/o\($0)", [UInt8($0)], false) }
  let archive = kernelBootInventoryTestArchive(extraMembers: kernelInventoryDriverMembers + overlays)
  guard case .failure(let failure) = admitInventory(archive) else {
    Issue.record("an unbounded overlay inventory became boot evidence")
    return
  }
  #expect(failure == .tooManyDeviceTreeOverlays)
}

@Test func kernelBootSetInventoryScalesToTheBoundedInventoryAndLargeMembers() throws {
  var extras: [(String, [UInt8], Bool)] = []
  var drivers: [[UInt8]] = []
  for index in 0..<16 {
    let path = "drivers/d\(index)"
    drivers.append(Array(path.utf8))
    extras.append((path, [UInt8(index), 1], false))
  }
  for index in 0..<16 { extras.append(("dtoverlays/o\(index)", [UInt8(index)], false)) }
  extras.append(("payload/large", (0..<131072).map { UInt8($0 & 0xff) }, false))
  let inventory = try admitInventory(kernelBootInventoryTestArchive(extraMembers: extras), drivers: drivers).get()
  #expect(
    inventory.driverCount == 16 && inventory.deviceTreeOverlayCount == 16
      && inventory.bootDriver(15)?.size == 2 && inventory.deviceTreeOverlay(15)?.size == 1)
}

@Test func bootSetBlake3StreamMatchesOneShotAcrossChunkBoundariesAndArrivalShapes() throws {
  // The stream's correctness boundary is not a byte count alone: a full
  // 1024-byte chunk may be sealed only after another byte arrives, while the
  // exact final chunk carries ROOT treatment. Compare the public stream with
  // the independently vector-checked one-shot archive digest across those
  // edges and across arrival shapes that split inside blocks, on blocks and
  // on chunks.
  let lengths = [0, 1, 63, 64, 65, 1023, 1024, 1025, 2047, 2048, 2049, 4096, 10240]
  let strides = [1, 7, 64, 1024, 4097]
  for length in lengths {
    let input = (0..<length).map { UInt8(($0 * 37 + length) & 0xff) }
    var oneShotScratch = BootSetBlake3Scratch()
    let reference = try #require(
      bootSetBlake3(
        KernelInventoryBytes(data: input), offset: 0, length: UInt64(length),
        scratch: &oneShotScratch))
    let referenceBytes = (0..<32).map { reference[$0] }
    for stride in strides {
      var stream = BootSetBlake3Stream()
      var position = 0
      var accepted = true
      while position < input.count {
        let end = min(position + stride, input.count)
        input.withUnsafeBytes { whole in
          let piece = UnsafeRawBufferPointer(rebasing: whole[position..<end])
          if !stream.append(piece) { accepted = false }
        }
        position = end
      }
      #expect(accepted)
      guard let digest = stream.finish() else {
        Issue.record("boot-set BLAKE3 stream did not finish")
        continue
      }
      #expect((0..<32).map { digest[$0] } == referenceBytes)
      switch stream.finish() {
      case .none: break
      case .some: Issue.record("boot-set BLAKE3 stream finished twice")
      }
    }
  }
}



private final class CountingInventoryBytes: ByteSource {
  var data: [UInt8]
  var reads: [Int]

  init(data: [UInt8]) {
    self.data = data
    reads = Array(repeating: 0, count: data.count)
  }

  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 {
    reads[Int(offset)] += 1
    return data[Int(offset)]
  }
}

@available(macOS 26, *)
@Test func kernelBootSetInventoryReadsEachProcessPayloadOnceForValidationAndContinuity() throws {
  let bytes = kernelBootInventoryTestArchive(extraMembers: kernelInventoryDriverMembers)
  let archive = CountingInventoryBytes(data: bytes)
  var scratch = BootSetBlake3Scratch()
  let outcome = withKernelBootInventoryDriver { drivers in
    admitKernelBootSetInventory(archive: archive, driverNames: drivers, digestScratch: &scratch)
  }
  let inventory = try outcome.get()
  for member in [inventory.initProcess, inventory.deviceKitManager, inventory.bootDriver(0)!] {
    for offset in Int(member.offset)..<Int(member.offset + member.size) {
      #expect(archive.reads[offset] == 1)
    }
  }
}

@available(macOS 26, *)
@Test func byteSourceSHA256LargeInputBenchmarkMatchesContiguousMeasurement() throws {
  // A 256 KiB extent crosses every SHA-256 padding and schedule boundary many
  // times. Four byte-source passes are compared with the contiguous form;
  // equality is the behavioural proof and the printed duration is scale
  // evidence rather than a wall-clock gate.
  let input = (0..<262144).map { UInt8(($0 * 29 + ($0 >> 8)) & 0xff) }
  let reference = try #require(input.withUnsafeBytes { bootMeasurementSHA256($0) })
  let clock = ContinuousClock()
  var matched = 0
  let elapsed = clock.measure {
    for _ in 0..<4 {
      if let digest = bootSetByteSourceSHA256(
        KernelInventoryBytes(data: input), offset: 0, length: UInt64(input.count)),
        (0..<32).allSatisfy({ digest[$0] == reference[$0] })
      { matched += 1 }
    }
  }
  #expect(matched == 4)
  print("256 KiB byte-source SHA-256 measurement evidence, 4 passes: \(elapsed)")
}


@available(macOS 26, *)
@Test func bootSetBlake3AndMeasurementSHA256LargeInputBenchmarkMatchesSeparateDigests() throws {
  // One 128 KiB member crosses 128 BLAKE3 chunks and every SHA-256 padding
  // shape boundary repeatedly. The behavioural assertion is equality with
  // the independently validated digests; the printed duration is scale
  // evidence for the single-pass validation/continuity operation.
  let input = (0..<131072).map { UInt8(($0 * 29 + ($0 >> 8)) & 0xff) }
  let source = KernelInventoryBytes(data: input)
  var referenceScratch = BootSetBlake3Scratch()
  let referenceBlake = try #require(
    bootSetBlake3(source, offset: 0, length: UInt64(input.count), scratch: &referenceScratch))
  let referenceSHA = try #require(input.withUnsafeBytes { bootMeasurementSHA256($0) })
  var scratch = BootSetBlake3Scratch()
  let clock = ContinuousClock()
  var matched = 0
  let elapsed = clock.measure {
    for _ in 0..<4 {
      if let digests = bootSetBlake3AndMeasurementSHA256(
        source, offset: 0, length: UInt64(input.count), scratch: &scratch),
        (0..<32).allSatisfy({ digests.blake3[$0] == referenceBlake[$0] }),
        (0..<32).allSatisfy({ digests.sha256[$0] == referenceSHA[$0] })
      { matched += 1 }
    }
  }
  #expect(matched == 4)
  print("128 KiB single-pass BLAKE3 validation plus SHA-256 continuity, 4 passes: \(elapsed)")
}

@Test func bootSetBlake3StreamLargeInputBenchmarkMatchesOneShot() throws {
  // A 128 KiB input crosses 128 chunk boundaries. Byte-at-a-time arrival is
  // the least favourable shape the fixed-storage stream accepts; equality
  // with the one-shot digest is the behavioural assertion and the printed
  // duration is the scale measurement rather than a wall-clock gate.
  let input = (0..<131072).map { UInt8(($0 * 29 + ($0 >> 8)) & 0xff) }
  var scratch = BootSetBlake3Scratch()
  let reference = try #require(
    bootSetBlake3(
      KernelInventoryBytes(data: input), offset: 0, length: UInt64(input.count),
      scratch: &scratch))
  let clock = ContinuousClock()
  var matched = 0
  let elapsed = clock.measure {
    for _ in 0..<4 {
      var stream = BootSetBlake3Stream()
      var accepted = true
      input.withUnsafeBytes { whole in
        for position in 0..<input.count {
          if !stream.append(UnsafeRawBufferPointer(rebasing: whole[position..<(position + 1)])) {
            accepted = false
          }
        }
      }
      if accepted, let digest = stream.finish(),
        (0..<32).allSatisfy({ digest[$0] == reference[$0] })
      { matched += 1 }
    }
  }
  #expect(matched == 4)
  print("128 KiB byte-at-a-time boot-set BLAKE3 stream, 4 passes: \(elapsed)")
}
