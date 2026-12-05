import Foundation

// Host driver for check-tree.sh: builds the machine tree the stand-in
// would build for a synthetic machine — a MADT with four enabled
// processors and one disabled, a GIC distributor, redistributor region and
// ITS, and a memory map of one contiguous RAM block with holes — and writes
// the flattened tree to the file named by the first argument. Exits nonzero
// with a message when the evidence read or the build is wrong.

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

/// A MADT: 44-byte header, then GICC entries for MPIDRs 0...3 enabled and
/// 4 disabled, a GICD, a GICR region and an ITS.
func makeMADT(_ table: UnsafeMutableRawPointer) -> Int {
  for i in 0..<4096 { table.storeBytes(of: 0, toByteOffset: i, as: UInt8.self) }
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
  for mpidr in 0..<4 { gicc(UInt64(mpidr), enabled: true) }
  gicc(4, enabled: false)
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
    let madt = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 8)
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
          facts: facts)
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
  }
}
