import Foundation

// Host driver for check-tree.sh: builds the machine tree the stand-in
// would build for a synthetic machine — a MADT with four enabled
// processors and one disabled, a GIC distributor, redistributor region and
// ITS, an IORT with one SMMUv3 and a memory map of one contiguous RAM block
// with holes — and writes the flattened tree to the file named by the first
// argument. Exits nonzero with a message when the evidence read or the build
// is wrong.

func write32(_ at: UnsafeMutableRawPointer, _ value: UInt32) {
  at.storeBytes(of: value, as: UInt32.self)
  at.storeBytes(of: UInt8(truncatingIfNeeded: value >> 8), toByteOffset: 1, as: UInt8.self)
  at.storeBytes(of: UInt8(truncatingIfNeeded: value >> 16), toByteOffset: 2, as: UInt8.self)
  at.storeBytes(of: UInt8(truncatingIfNeeded: value >> 24), toByteOffset: 3, as: UInt8.self)
}

func write64le(_ at: UnsafeMutableRawPointer, _ value: UInt64) {
  write32(at, UInt32(truncatingIfNeeded: value))
  write32(at.advanced(by: 4), UInt32(truncatingIfNeeded: value >> 32))
}

func write32le(_ at: UnsafeMutableRawPointer, _ value: UInt32) {
  write32(at, value)
}

/// A MADT: 44-byte header, then GICC entries for MPIDRs 0..<`processors`
/// enabled and the next one disabled, a GICD, a GICR region and an ITS.
func makeMADT(_ table: UnsafeMutableRawPointer, processors: Int = 4, bytes: Int = 8192) -> Int {
  for i in 0..<bytes { table.storeBytes(of: 0, toByteOffset: i, as: UInt8.self) }
  table.storeBytes(of: 0x41, as: UInt8.self)  // "APIC"
  table.storeBytes(of: 0x50, toByteOffset: 1, as: UInt8.self)
  table.storeBytes(of: 0x49, toByteOffset: 2, as: UInt8.self)
  table.storeBytes(of: 0x43, toByteOffset: 3, as: UInt8.self)
  var cursor = 44
  func gicc(_ mpidr: UInt64, enabled: Bool) {
    table.storeBytes(of: 11, toByteOffset: cursor, as: UInt8.self)
    table.storeBytes(of: 80, toByteOffset: cursor + 1, as: UInt8.self)
    write32le(table.advanced(by: cursor + 12), enabled ? 1 : 0)
    write64le(table.advanced(by: cursor + 68), mpidr)
    cursor += 80
  }
  for mpidr in 0..<processors { gicc(UInt64(mpidr), enabled: true) }
  gicc(UInt64(processors), enabled: false)
  // GICD type 12, length 24, base at 8.
  table.storeBytes(of: 12, toByteOffset: cursor, as: UInt8.self)
  table.storeBytes(of: 24, toByteOffset: cursor + 1, as: UInt8.self)
  write64le(table.advanced(by: cursor + 8), 0x800_0000)
  table.storeBytes(of: 3, toByteOffset: cursor + 20, as: UInt8.self)  // GICv3
  cursor += 24
  // GICR type 14, length 16, base at 4, length at 12.
  table.storeBytes(of: 14, toByteOffset: cursor, as: UInt8.self)
  table.storeBytes(of: 16, toByteOffset: cursor + 1, as: UInt8.self)
  write64le(table.advanced(by: cursor + 4), 0x80a_0000)
  write32le(table.advanced(by: cursor + 12), 0xf6_0000)
  cursor += 16
  // ITS type 15, length 20, base at 8.
  table.storeBytes(of: 15, toByteOffset: cursor, as: UInt8.self)
  table.storeBytes(of: 20, toByteOffset: cursor + 1, as: UInt8.self)
  write64le(table.advanced(by: cursor + 8), 0x808_0000)
  cursor += 20
  write32le(table.advanced(by: 4), UInt32(cursor))
  return cursor
}

/// An IORT with one fixed-format SMMUv3 node: base 0x9050000 and QEMU
/// virt's contiguous event, PRI, command-sync and error GSIVs. The IORT's
/// field order has GERR before sync; the tree's order does not.
func makeIORT(_ table: UnsafeMutableRawPointer) -> Int {
  for i in 0..<256 { table.storeBytes(of: 0, toByteOffset: i, as: UInt8.self) }
  table.storeBytes(of: 0x49, as: UInt8.self)  // "IORT"
  table.storeBytes(of: 0x4f, toByteOffset: 1, as: UInt8.self)
  table.storeBytes(of: 0x52, toByteOffset: 2, as: UInt8.self)
  table.storeBytes(of: 0x54, toByteOffset: 3, as: UInt8.self)
  let length = 48 + 68
  write32le(table.advanced(by: 4), UInt32(length))
  write32le(table.advanced(by: 36), 1)
  write32le(table.advanced(by: 40), 48)
  let node = 48
  table.storeBytes(of: 4, toByteOffset: node, as: UInt8.self)
  table.storeBytes(of: 68, toByteOffset: node + 1, as: UInt8.self)
  write64le(table.advanced(by: node + 16), 0x0905_0000)
  write32le(table.advanced(by: node + 44), 74)  // event
  write32le(table.advanced(by: node + 48), 75)  // PRI
  write32le(table.advanced(by: node + 52), 77)  // GERR
  write32le(table.advanced(by: node + 56), 76)  // command-sync
  return length
}

/// A memory map: reserved memory below the RAM base, conventional memory
/// covering the base in two pieces with a loader-data hole, stride 48.
func makeMemoryMap(_ map: UnsafeMutableRawPointer) -> Int {
  for i in 0..<2048 { map.storeBytes(of: 0, toByteOffset: i, as: UInt8.self) }
  var cursor = 0
  func descriptor(_ type: UInt32, _ start: UInt64, _ pages: UInt64) {
    write32le(map.advanced(by: cursor), type)
    write64le(map.advanced(by: cursor + 8), start)
    write64le(map.advanced(by: cursor + 24), pages)
    cursor += 48
  }
  descriptor(0, 0x0, 0x100)  // reserved firmware memory below RAM
  descriptor(7, 0x4000_0000, 0x8000)  // conventional: 128 MiB at the base
  descriptor(4, 0x4800_0000, 0x100)  // loader data hole of 1 MiB
  descriptor(7, 0x4810_0000, 0x37f00)  // conventional to 1 GiB total
  return cursor
}

@main
struct CheckTreeMain {
  static func main() {
    guard CommandLine.arguments.count == 2 else {
      FileHandle.standardError.write(Data("usage: check-tree-main <output>\n".utf8))
      Foundation.exit(2)
    }
    let madt = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 8)
    let madtBytes = makeMADT(madt)
    var mpidrs = InlineArray<16, UInt64>(repeating: 0)
    let facts = withUnsafeMutablePointer(to: &mpidrs) { buffer in
      buffer.withMemoryRebound(to: UInt64.self, capacity: 16) {
        readMADT(UnsafeRawPointer(madt), bytes: madtBytes, processors: $0, capacity: 16)
      }
    }
    guard facts.processorCount == 4 else {
      FileHandle.standardError.write(Data("readMADT: \(facts.processorCount) processors, want 4\n".utf8))
      Foundation.exit(1)
    }
    guard facts.distributor == 0x800_0000, facts.redistributorBase == 0x80a_0000,
      facts.redistributorBytes == 0xf6_0000, facts.translationService == 0x808_0000
    else {
      FileHandle.standardError.write(Data("readMADT: wrong GIC facts\n".utf8))
      Foundation.exit(1)
    }

    let map = UnsafeMutableRawPointer.allocate(byteCount: 2048, alignment: 8)
    let mapBytes = makeMemoryMap(map)
    let memory = machineMemoryBytes(UnsafeRawPointer(map), mapBytes: mapBytes, stride: 48)
    // The highest conventional end is 0x48010000 + 0x2f000 pages = 1 GiB
    // past the base: 0x40000000 + 0x40000000.
    guard memory == 0x4000_0000 else {
      FileHandle.standardError.write(
        Data("machineMemoryBytes: \(String(memory, radix: 16)), want 40000000\n".utf8))
      Foundation.exit(1)
    }

    let iort = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 8)
    let iortBytes = makeIORT(iort)
    guard let smmu = readIORTSmmuv3(UnsafeRawPointer(iort), bytes: iortBytes),
      smmu.base == 0x0905_0000, smmu.event == 74, smmu.pri == 75,
      smmu.sync == 76, smmu.gerr == 77
    else {
      FileHandle.standardError.write(Data("readIORTSmmuv3: wrong SMMU facts\n".utf8))
      Foundation.exit(1)
    }
    // The reader validates the whole node array rather than stopping at the
    // first SMMU: no nodes, truncation and a second SMMU all refuse the
    // evidence instead of publishing a translation map it does not prove.
    write32le(iort.advanced(by: 36), 0)
    guard readIORTSmmuv3(UnsafeRawPointer(iort), bytes: iortBytes) == nil else {
      FileHandle.standardError.write(Data("readIORTSmmuv3 accepted no nodes\n".utf8))
      Foundation.exit(1)
    }
    write32le(iort.advanced(by: 36), 1)
    guard readIORTSmmuv3(UnsafeRawPointer(iort), bytes: iortBytes - 1) == nil else {
      FileHandle.standardError.write(Data("readIORTSmmuv3 accepted truncation\n".utf8))
      Foundation.exit(1)
    }
    for index in 0..<68 {
      let byte = iort.load(fromByteOffset: 48 + index, as: UInt8.self)
      iort.storeBytes(of: byte, toByteOffset: 48 + 68 + index, as: UInt8.self)
    }
    write32le(iort.advanced(by: 4), UInt32(48 + 68 + 68))
    write32le(iort.advanced(by: 36), 2)
    guard readIORTSmmuv3(UnsafeRawPointer(iort), bytes: 48 + 68 + 68) == nil else {
      FileHandle.standardError.write(Data("readIORTSmmuv3 accepted two SMMUs\n".utf8))
      Foundation.exit(1)
    }
    write32le(iort.advanced(by: 4), UInt32(iortBytes))
    write32le(iort.advanced(by: 36), 1)

    let output = UnsafeMutableRawPointer.allocate(byteCount: 16384, alignment: 8)
    for i in 0..<16384 { output.storeBytes(of: 0, toByteOffset: i, as: UInt8.self) }
    let strings = UnsafeMutableRawPointer.allocate(byteCount: 2048, alignment: 8)
    let length = withUnsafePointer(to: mpidrs) { buffer in
      buffer.withMemoryRebound(to: UInt64.self, capacity: 16) {
        buildMachineTree(
          output: output, capacity: 16384,
          strings: strings, stringsCapacity: 2048,
          memoryBase: 0x4000_0000, memoryBytes: memory,
          processors: UnsafePointer($0), processorCount: facts.processorCount,
          facts: facts, smmu: smmu)
      }
    }
    guard length != 0 else {
      FileHandle.standardError.write(Data("buildMachineTree failed\n".utf8))
      Foundation.exit(1)
    }
    let data = Data(bytes: output, count: length)
    do {
      try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    } catch {
      FileHandle.standardError.write(Data("write failed\n".utf8))
      Foundation.exit(1)
    }

    // The widest machine the stand-in admits: 64 processors. Its MADT is
    // larger than one page and its tree still has to fit the eight pages the
    // application reserves for it; a writer overflow is a zero length here.
    let wideMADT = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 8)
    let wideMADTBytes = makeMADT(wideMADT, processors: 64)
    var wideMPIDRs = InlineArray<64, UInt64>(repeating: 0)
    let wideFacts = withUnsafeMutablePointer(to: &wideMPIDRs) { buffer in
      buffer.withMemoryRebound(to: UInt64.self, capacity: 64) {
        readMADT(UnsafeRawPointer(wideMADT), bytes: wideMADTBytes, processors: $0, capacity: 64)
      }
    }
    guard wideFacts.processorCount == 64 else {
      FileHandle.standardError.write(Data("readMADT: \(wideFacts.processorCount) wide processors, want 64\n".utf8))
      Foundation.exit(1)
    }
    let wideOutput = UnsafeMutableRawPointer.allocate(byteCount: 32768, alignment: 8)
    for i in 0..<32768 { wideOutput.storeBytes(of: 0, toByteOffset: i, as: UInt8.self) }
    let wideLength = withUnsafePointer(to: &wideMPIDRs) { buffer in
      buffer.withMemoryRebound(to: UInt64.self, capacity: 64) {
        buildMachineTree(
          output: wideOutput, capacity: 32768,
          strings: strings, stringsCapacity: 2048,
          memoryBase: 0x4000_0000, memoryBytes: memory,
          processors: UnsafePointer($0), processorCount: wideFacts.processorCount,
          facts: wideFacts, smmu: smmu)
      }
    }
    guard wideLength != 0 else {
      FileHandle.standardError.write(Data("buildMachineTree failed for 64 processors\n".utf8))
      Foundation.exit(1)
    }
  }
}
