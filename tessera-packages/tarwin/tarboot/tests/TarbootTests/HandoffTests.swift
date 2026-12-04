import TarwinBoot
import Testing

@testable import Tarboot

private func currentReadHandoff(
  block: UnsafeRawBufferPointer, at blockAddress: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64
) -> BootInfo? {
  [TarwinTrainVersion.current].withUnsafeBufferPointer {
    TarwinBoot.readHandoff(
      block: block, at: blockAddress, map: map, at: mapAddress,
      currentTrain: .current, trainHistory: $0)
  }
}

private func currentReadFixedDebugQEMUHandoff(
  block: UnsafeRawBufferPointer, at blockAddress: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64
) -> (boot: BootInfo, generation: DebugQEMUFixedGeneration)? {
  [TarwinTrainVersion.current].withUnsafeBufferPointer {
    TarwinBoot.readFixedDebugQEMUHandoff(
      block: block, at: blockAddress, map: map, at: mapAddress,
      currentTrain: .current, trainHistory: $0)
  }
}

private func record(_ base: UInt64, _ length: UInt64, type: UInt32, attrs: UInt64 = 8)
  -> FirmwareRegion
{
  FirmwareRegion(base: base, length: length, type: type, attributes: attrs)
}

@Test func firmwareMapSplitsOnlyOwnedPagesAndPreservesFirmware() {
  let p: UInt64 = 4096
  let efi = [
    record(p, 7 * p, type: 2), record(10 * p, p, type: 4), record(11 * p, p, type: 7),
    record(12 * p, p, type: 7, attrs: 0x1008), record(13 * p, p, type: 7, attrs: (1 << 62) | 8),
  ]
  let archive = LoaderExtent(base: 6 * p, length: p, kind: 7)
  let handoff = LoaderExtent(base: 2 * p, length: 2 * p, kind: 8)
  let kernel = LoaderExtent(base: 4 * p, length: p, kind: 1)
  var bytes = [UInt8](repeating: 0xaa, count: 354)
  let n = efi.withUnsafeBufferPointer { regions in
    bytes.withUnsafeMutableBytes {
      writeHandoffMap(
        regions, archive: archive, handoff: handoff, kernel: kernel, into: .init(rebasing: $0[1..<321]))
    }
  }
  #expect(n == 10 && bytes[0] == 0xaa && bytes[321...].allSatisfy { $0 == 0xaa })
  let expected: [(UInt64, UInt64, UInt8)] = [
    (1, 1, 1), (2, 2, 8), (4, 1, 1), (5, 1, 1), (6, 1, 7), (7, 1, 1), (10, 1, 1),
    (11, 1, 0), (12, 1, 1), (13, 1, 1),
  ]
  bytes.withUnsafeBytes { data in
    for (i, entry) in expected.enumerated() {
      let b = 1 + i * 32
      #expect(data.loadUnaligned(fromByteOffset: b, as: UInt64.self) == entry.0 * p)
      #expect(data.loadUnaligned(fromByteOffset: b + 8, as: UInt64.self) == entry.1 * p)
      #expect(data[b + 16] == entry.2 && data[b + 24..<b + 32].allSatisfy { $0 == 0 })
    }
  }
  let validBytes = bytes
  for (base, length): (UInt64, UInt64) in [
    (2 * p, p), (8 * p, p), (11 * p, p), (7 * p, 2 * p), (6 * p + 1, p), (6 * p, 0),
  ] {
    let bad = LoaderExtent(base: base, length: length, kind: 7)
    let result = efi.withUnsafeBufferPointer { regions in
      bytes.withUnsafeMutableBytes {
        writeHandoffMap(regions, archive: bad, handoff: handoff, kernel: kernel, into: $0)
      }
    }
    #expect(result == nil && bytes == validBytes)
  }
  for (base, length): (UInt64, UInt64) in [
    (4 * p + 1, p), (3 * p, p), (5 * p, 2 * p), (8 * p, p), (4 * p, 0),
  ] {
    let badKernel = LoaderExtent(base: base, length: length, kind: 1)
    let result = efi.withUnsafeBufferPointer { regions in
      bytes.withUnsafeMutableBytes {
        writeHandoffMap(regions, archive: archive, handoff: handoff, kernel: badKernel, into: $0)
      }
    }
    #expect(result == nil && bytes == validBytes)
  }
  let short = efi.withUnsafeBufferPointer { regions in
    bytes.withUnsafeMutableBytes {
      writeHandoffMap(
        regions, archive: archive, handoff: handoff, kernel: kernel, into: .init(rebasing: $0[..<319]))
    }
  }
  #expect(short == nil && bytes == validBytes)
  var shared = efi
  let before = shared.map { ($0.base, $0.length, $0.type, $0.attributes) }
  shared.withUnsafeMutableBufferPointer { regions in
    let output = UnsafeMutableRawBufferPointer(regions)
    #expect(writeHandoffMap(
      UnsafeBufferPointer(regions), archive: archive, handoff: handoff, kernel: kernel,
      into: output) == nil)
  }
  for i in shared.indices {
    #expect(shared[i].base == before[i].0 && shared[i].length == before[i].1
      && shared[i].type == before[i].2 && shared[i].attributes == before[i].3)
  }
}

@Test func firmwareMapSplitsEveryPinnedExtentWithinItsCapacity() {
  let p: UInt64 = 4096
  let efi = [
    record(1 * p, 3 * p, type: 2), record(4 * p, 3 * p, type: 2),
    record(7 * p, 3 * p, type: 2), record(10 * p, 3 * p, type: 2),
  ]
  let archive = LoaderExtent(base: 2 * p, length: p, kind: 7)
  let handoff = LoaderExtent(base: 5 * p, length: p, kind: 8)
  let kernel = LoaderExtent(base: 8 * p, length: p, kind: 1)
  let panic = LoaderExtent(base: 11 * p, length: p, kind: 9)
  var bytes = [UInt8](repeating: 0xaa, count: 12 * 32 + 2)
  let written = efi.withUnsafeBufferPointer { regions in
    bytes.withUnsafeMutableBytes {
      writeHandoffMap(
        regions, archive: archive, handoff: handoff, kernel: kernel, panicRecord: panic,
        into: .init(rebasing: $0[1..<(1 + 12 * 32)]))
    }
  }
  #expect(written == 12)
  #expect(bytes[0] == 0xaa && bytes[12 * 32 + 1] == 0xaa)
  let expected: [(UInt64, UInt64, UInt8)] = [
    (1, 1, 1), (2, 1, 7), (3, 1, 1),
    (4, 1, 1), (5, 1, 8), (6, 1, 1),
    (7, 1, 1), (8, 1, 1), (9, 1, 1),
    (10, 1, 1), (11, 1, 9), (12, 1, 1),
  ]
  bytes.withUnsafeBytes { data in
    for (index, entry) in expected.enumerated() {
      let at = 1 + index * 32
      #expect(data.loadUnaligned(fromByteOffset: at, as: UInt64.self) == entry.0 * p)
      #expect(data.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self) == entry.1 * p)
      #expect(data[at + 16] == entry.2)
    }
  }

  // One descriptor short is a refusal before output, never a truncated map:
  // the worst case is two added descriptors for each of the four pins.
  let validBytes = bytes
  let short = efi.withUnsafeBufferPointer { regions in
    bytes.withUnsafeMutableBytes {
      writeHandoffMap(
        regions, archive: archive, handoff: handoff, kernel: kernel, panicRecord: panic,
        into: .init(rebasing: $0[..<(11 * 32)]))
    }
  }
  #expect(short == nil && bytes == validBytes)
}

@Test func handoffReaderChecksEveryDescriptorAndExternalOwner() {
  let p: UInt64 = 4096
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.rsdp = p
  info.bootSet = 8 * p
  info.bootSetSize = p - 1
  info.mapAddress = 4 * p
  info.mapCount = 3
  info.kernelVirtual = 0xffff_8000_0000_0000
  info.kernelPhysical = 9 * p
  let block = (0..<4096).map { bootInfoByte(info, offset: UInt64($0)) }
  let entries = [
    PhysicalRegion(base: 3 * p, length: 2 * p, kind: 8, attributes: 8),
    PhysicalRegion(base: 8 * p, length: p, kind: 7, attributes: 8),
    PhysicalRegion(base: 9 * p, length: p, kind: 1, attributes: 8),
  ]
  let map = entries.flatMap { entry in (0..<32).map { regionByte(entry, offset: UInt64($0)) } }
  let wrappingBlock = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 4096)
  let wrappingMap = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 64)
  map.withUnsafeBytes {
    #expect(currentReadHandoff(block: wrappingBlock, at: 3 * p, map: $0, at: 4 * p) == nil)
    #expect(currentReadFixedDebugQEMUHandoff(block: wrappingBlock, at: 3 * p, map: $0, at: 4 * p) == nil)
  }
  block.withUnsafeBytes {
    #expect(currentReadHandoff(block: $0, at: 3 * p, map: wrappingMap, at: 4 * p) == nil)
  }
  func accepts(_ b: [UInt8], _ m: [UInt8], blockAt: UInt64 = 12288, mapAt: UInt64 = 16384) -> Bool {
    b.withUnsafeBytes { raw in
      m.withUnsafeBytes {
        currentReadHandoff(block: raw, at: blockAt, map: $0, at: mapAt) != nil
      }
    }
  }
  #expect(accepts(block, map))
  var debug = block
  debug[177] = 2
  let fixed = DebugQEMUFixedGeneration(low: 0x0807060504030201, high: 0x100f0e0d0c0b0a09)!
  let invalidOutput = UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt.max - 3), count: 4096)
  #expect(!fixed.encode(in: invalidOutput))
  #expect(DebugQEMUFixedGeneration(low: 0, high: 0) == nil)
  #expect(debug.withUnsafeMutableBytes { fixed.encode(in: $0) })
  func claim(_ b: [UInt8], _ m: [UInt8]) -> DebugQEMUFixedGeneration? {
    b.withUnsafeBytes { raw in m.withUnsafeBytes {
      currentReadFixedDebugQEMUHandoff(block: raw, at: 3*p, map: $0, at: 4*p)?.generation
    } }
  }
  #expect(claim(debug, map) == fixed && !accepts(debug, map))
  #expect(Array(debug[216..<224]) == Array("DBGQGEN1".utf8))
  #expect(Array(debug[224..<240]) == Array(1...16))
  #expect(claim(block, map) == nil && claim(debug, Array(map.dropLast())) == nil)
  for i in [7,16,177,216,240,4095] {
    var wrong = debug
    wrong[i] ^= 1
    #expect(claim(wrong, map) == nil)
  }
  var zero = debug
  zero.replaceSubrange(224..<240, with: repeatElement(0, count: 16))
  #expect(claim(zero, map) == nil)
  var normal = block
  #expect(!normal.withUnsafeMutableBytes { fixed.encode(in: $0) } && normal == block)
  #expect(!accepts(Array(block.dropLast()), map))
  #expect(!accepts(block, Array(map.dropLast())))
  #expect(!accepts(block, map, blockAt: 4 * p))
  #expect(!accepts(block, map, mapAt: 6 * p))
  #expect(!accepts(block, map, blockAt: 2 * p))
  var withoutKernel = map
  withoutKernel[2 * 32 + 16] = 0
  #expect(!accepts(block, withoutKernel))
  for i in [16, 48, 63] {
    var bad = map
    bad[i] ^= 1
    #expect(!accepts(block, bad))
  }
  var oldTrain = block
  oldTrain[4] = 25
  #expect(!accepts(oldTrain, map))
  var futureTrain = block
  futureTrain[4] = 27
  #expect(!accepts(futureTrain, map))
  var bad = block
  bad[88 + 1] = 0xff
  #expect(!accepts(bad, map))
}
