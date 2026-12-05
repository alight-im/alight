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

@Test func firmwareMapRetypesPinnedExtentsAcrossAdjacentLoaderDescriptors() {
  let p: UInt64 = 4096
  let executeNever = UInt64(0x4000)
  let efi = [
    record(1 * p, 3 * p, type: 2),
    record(4 * p, 2 * p, type: 2, attrs: 8 | executeNever),
    record(6 * p, 2 * p, type: 7),
    record(8 * p, 2 * p, type: 2),
    record(10 * p, 3 * p, type: 2, attrs: 8 | executeNever),
    record(13 * p, 3 * p, type: 2),
  ]
  let archive = LoaderExtent(base: 3 * p, length: 3 * p, kind: 7)
  let handoff = LoaderExtent(base: 10 * p, length: 4 * p, kind: 8)
  let kernel = LoaderExtent(base: 15 * p, length: p, kind: 1)
  var bytes = [UInt8](repeating: 0xaa, count: 9 * 32 + 2)
  let written = efi.withUnsafeBufferPointer { regions in
    bytes.withUnsafeMutableBytes {
      writeHandoffMap(
        regions, archive: archive, handoff: handoff, kernel: kernel,
        into: .init(rebasing: $0[1..<(1 + 9 * 32)]))
    }
  }
  #expect(written == 9)
  #expect(bytes[0] == 0xaa && bytes[9 * 32 + 1] == 0xaa)
  let expected: [(UInt64, UInt64, UInt8, UInt32)] = [
    (1, 2, 1, 8), (3, 1, 7, 8), (4, 2, 7, 8 | 0x4000),
    (6, 2, 0, 8), (8, 2, 1, 8), (10, 3, 8, 8 | 0x4000),
    (13, 1, 8, 8), (14, 1, 1, 8), (15, 1, 1, 8),
  ]
  bytes.withUnsafeBytes { data in
    for (index, entry) in expected.enumerated() {
      let at = 1 + index * 32
      #expect(data.loadUnaligned(fromByteOffset: at, as: UInt64.self) == entry.0 * p)
      #expect(data.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self) == entry.1 * p)
      #expect(data[at + 16] == entry.2)
      #expect(data.loadUnaligned(fromByteOffset: at + 20, as: UInt32.self) == entry.3)
    }
  }

  // Piecewise ownership is not licence to cross a hole or memory firmware no
  // longer owes this loader. Either shape is refused before a byte is written.
  let validBytes = bytes
  var withHole = efi
  withHole[1] = record(5 * p, p, type: 2, attrs: 8 | executeNever)
  var notLoader = efi
  notLoader[1] = record(4 * p, 2 * p, type: 7, attrs: 8 | executeNever)
  for regions in [withHole, notLoader] {
    let result = regions.withUnsafeBufferPointer { input in
      bytes.withUnsafeMutableBytes {
        writeHandoffMap(input, archive: archive, handoff: handoff, kernel: kernel, into: $0)
      }
    }
    #expect(result == nil && bytes == validBytes)
  }
}

@Test func completeHandoffAdmitsPiecewiseEventLogCoverage() {
  let handoffMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
  let archiveMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  let kernelMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  let logMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
  defer {
    handoffMemory.deallocate()
    archiveMemory.deallocate()
    kernelMemory.deallocate()
    logMemory.deallocate()
  }
  handoffMemory.initializeMemory(as: UInt8.self, repeating: 0xa5)
  let handoffBase = UInt64(UInt(bitPattern: handoffMemory.baseAddress!))
  let archiveBase = UInt64(UInt(bitPattern: archiveMemory.baseAddress!))
  let kernelBase = UInt64(UInt(bitPattern: kernelMemory.baseAddress!))
  let logBase = UInt64(UInt(bitPattern: logMemory.baseAddress!))
  let p = UInt64(4096)
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.rsdp = p
  info.kernelVirtual = 0xffff_8000_0000_0000
  info.kernelPhysical = kernelBase
  info.logAddress = logBase
  info.logSize = 2 * p

  func regions(logSecondType: UInt32, logSecondBase: UInt64) -> [FirmwareRegion] {
    [
      record(p, p, type: 0),
      record(handoffBase, 2 * p, type: 2),
      record(archiveBase, p, type: 2),
      record(kernelBase, p, type: 2),
      record(logBase, p, type: 4),
      record(logSecondBase, p, type: logSecondType),
    ].sorted { $0.base < $1.base }
  }
  func write(_ regions: [FirmwareRegion]) -> WrittenHandoff? {
    regions.withUnsafeBufferPointer { input in
      writeCompleteHandoff(
        info,
        regions: input,
        handoffMemory: handoffMemory,
        handoffPhysicalBase: handoffBase,
        archive: LoaderExtent(base: archiveBase, length: p, kind: 7),
        archiveBytes: 1,
        kernel: LoaderExtent(base: kernelBase, length: p, kind: 1))
    }
  }

  let split = write(regions(logSecondType: 4, logSecondBase: logBase + p))
  #expect(split != nil)
  #expect(split?.info.logAddress == logBase && split?.info.logSize == 2 * p)

  let before = Array(UnsafeRawBufferPointer(handoffMemory))
  for variant in [
    regions(logSecondType: 4, logSecondBase: logBase + 2 * p),
    regions(logSecondType: 7, logSecondBase: logBase + p),
  ] {
    #expect(write(variant) == nil)
    #expect(Array(UnsafeRawBufferPointer(handoffMemory)) == before)
  }
}

@Test func completeHandoffKeepsNamedPhysicalObjectsDisjointAndBacked() {
  let handoffMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
  let archiveMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  let kernelMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer {
    handoffMemory.deallocate()
    archiveMemory.deallocate()
    kernelMemory.deallocate()
  }
  let handoffBase = UInt64(UInt(bitPattern: handoffMemory.baseAddress!))
  let archiveBase = UInt64(UInt(bitPattern: archiveMemory.baseAddress!))
  let kernelBase = UInt64(UInt(bitPattern: kernelMemory.baseAddress!))
  let p = UInt64(4096)
  let logBase = 4 * p + 16

  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  // The RSDP prefix deliberately crosses from the first backing descriptor
  // into the adjacent second one. The device-tree prefix begins after it in
  // the same backing extent, with no byte shared.
  info.rsdp = 2 * p - 32
  info.deviceTree = 2 * p + 8
  info.uefiTable = 3 * p + 8
  info.framebuffer = 6 * p
  info.width = 2
  info.height = 2
  info.stride = 2
  info.format = 0
  info.kernelVirtual = 0xffff_8000_0000_0000
  info.kernelPhysical = kernelBase
  info.logAddress = logBase
  info.logSize = 2 * p - 32

  func regions(framebufferUsable: Bool = false) -> [FirmwareRegion] {
    var input = [
      record(p, p, type: 0),
      record(2 * p, p, type: 9),
      record(3 * p, p, type: 6),
      record(4 * p, p, type: 4),
      record(5 * p, p, type: 4),
      record(handoffBase, 2 * p, type: 2),
      record(archiveBase, p, type: 2),
      record(kernelBase, p, type: 2),
    ]
    if framebufferUsable { input.append(record(6 * p, p, type: 7)) }
    return input.sorted { $0.base < $1.base }
  }
  func write(_ input: [FirmwareRegion], _ bootInfo: BootInfo) -> WrittenHandoff? {
    input.withUnsafeBufferPointer { regions in
      writeCompleteHandoff(
        bootInfo,
        regions: regions,
        handoffMemory: handoffMemory,
        handoffPhysicalBase: handoffBase,
        archive: LoaderExtent(base: archiveBase, length: p, kind: 7),
        archiveBytes: 1,
        kernel: LoaderExtent(base: kernelBase, length: p, kind: 1))
    }
  }
  func refused(_ input: [FirmwareRegion], _ bootInfo: BootInfo) -> Bool {
    for index in handoffMemory.indices { handoffMemory[index] = 0xa5 }
    let before = Array(UnsafeRawBufferPointer(handoffMemory))
    let result = write(input, bootInfo)
    return result == nil && Array(UnsafeRawBufferPointer(handoffMemory)) == before
  }

  for index in handoffMemory.indices { handoffMemory[index] = 0xa5 }
  #expect(write(regions(), info) != nil)

  var unaligned = info
  unaligned.rsdp += 1
  #expect(refused(regions(), unaligned))

  var usableBacking = regions()
  for index in usableBacking.indices where usableBacking[index].base == 2 * p {
    usableBacking[index] = record(2 * p, p, type: 7)
  }
  #expect(refused(usableBacking, info))

  var overlappingTable = info
  overlappingTable.uefiTable = handoffBase + 8
  #expect(refused(regions(), overlappingTable))

  var overlappingFramebuffer = info
  overlappingFramebuffer.framebuffer = logBase
  #expect(refused(regions(), overlappingFramebuffer))
  #expect(refused(regions(framebufferUsable: true), info))

  var absentFramebuffer = info
  absentFramebuffer.framebuffer = 0
  #expect(refused(regions(), absentFramebuffer))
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

@Test func completeHandoffPublishesThePanicRecordRegionExactly() {
  let p = UInt64(4096)
  let handoffMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
  let archiveMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  let kernelMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  let panicMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer {
    handoffMemory.deallocate()
    archiveMemory.deallocate()
    kernelMemory.deallocate()
    panicMemory.deallocate()
  }
  let handoffBase = UInt64(UInt(bitPattern: handoffMemory.baseAddress!))
  let archiveBase = UInt64(UInt(bitPattern: archiveMemory.baseAddress!))
  let kernelBase = UInt64(UInt(bitPattern: kernelMemory.baseAddress!))
  let panicBase = UInt64(UInt(bitPattern: panicMemory.baseAddress!))

  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.rsdp = p
  info.kernelVirtual = 0xffff_8000_0000_0000
  info.kernelPhysical = kernelBase

  func regions(panicType: UInt32 = 2, panicAt: UInt64 = panicBase) -> [FirmwareRegion] {
    [
      record(p, p, type: 0),
      record(handoffBase, 2 * p, type: 2),
      record(archiveBase, p, type: 2),
      record(kernelBase, p, type: 2),
      record(panicAt, p, type: panicType),
    ].sorted { $0.base < $1.base }
  }
  func write(_ input: [FirmwareRegion], _ bootInfo: BootInfo, panic: UInt64?) -> WrittenHandoff? {
    input.withUnsafeBufferPointer { regions in
      writeCompleteHandoff(
        bootInfo,
        regions: regions,
        handoffMemory: handoffMemory,
        handoffPhysicalBase: handoffBase,
        archive: LoaderExtent(base: archiveBase, length: p, kind: 7),
        archiveBytes: 1,
        kernel: LoaderExtent(base: kernelBase, length: p, kind: 1),
        panicRecord: panic.map { LoaderExtent(base: $0, length: p, kind: 9) })
    }
  }
  func refused(_ input: [FirmwareRegion], _ bootInfo: BootInfo, panic: UInt64?) -> Bool {
    for index in handoffMemory.indices { handoffMemory[index] = 0xa5 }
    let before = Array(UnsafeRawBufferPointer(handoffMemory))
    return write(input, bootInfo, panic: panic) == nil
      && Array(UnsafeRawBufferPointer(handoffMemory)) == before
  }

  // No committed previous record: offset 208 is zero, yet the region is
  // still published with the map's panic-record type so the entered kernel
  // has somewhere to write one.
  for index in handoffMemory.indices { handoffMemory[index] = 0xa5 }
  guard let written = write(regions(), info, panic: panicBase) else {
    Issue.record("a handoff with a panic record region did not publish")
    return
  }
  #expect(written.info.panicRecord == 0)
  let mapBytes = UnsafeRawBufferPointer(
    start: handoffMemory.baseAddress!.advanced(by: 4096), count: written.mapCount * 32)
  var typed = false
  var pinsUsable = false
  for index in 0..<written.mapCount {
    let at = index * 32
    let base = mapBytes.loadUnaligned(fromByteOffset: at, as: UInt64.self)
    let length = mapBytes.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self)
    if base == panicBase, length == p {
      #expect(mapBytes[at + 16] == 9)
      typed = true
    }
    if base <= panicBase, panicBase + p <= base + length, mapBytes[at + 16] == 0 {
      pinsUsable = true
    }
  }
  #expect(typed && !pinsUsable)

  // A committed previous record is exactly offset 208's region base.
  var committed = info
  committed.panicRecord = panicBase
  #expect(write(regions(), committed, panic: panicBase)?.info.panicRecord == panicBase)

  // Offset 208 may never name memory outside the published region, nor the
  // region when no region is published at all. Either refusal is atomic.
  var foreign = info
  foreign.panicRecord = panicBase + p
  #expect(refused(regions(), foreign, panic: panicBase))
  #expect(refused(regions(), committed, panic: nil))

  // The region is an independent physical object: overlap with the kernel
  // reservation, or backing outside the loader's own pages, is impossible
  // ownership evidence and refuses before a byte is written.
  #expect(refused(regions(panicAt: kernelBase), info, panic: kernelBase))
  #expect(refused(regions(panicType: 7), info, panic: panicBase))
}
