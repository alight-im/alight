import Testing

@testable import TarwinProbe

@Test func arrayMapClearsFixedStorageAndCopiesOnlyWholeInBoundsElements() {
  var backing = [UInt8](repeating: 0xa5, count: 32)
  backing.withUnsafeMutableBytes { mem in
    let shape = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
    guard var map = ProbeElementMap(shape: shape, cpus: 1, byteQuota: 32, slots: mem) else {
      Issue.record("init")
      return
    }
    #expect(mem.allSatisfy { $0 == 0 })

    var reads = 0
    let stored = map.store(
      hook: .audit, cpu: 0, index: 3, elementOffset: 4, width: 4,
      read: {
        reads += 1
        return UInt8(0x40 + $0)
      })
    #expect(stored)
    #expect(reads == 4)
    #expect(mem[28] == 0x40 && mem[31] == 0x43 && mem[27] == 0)

    var output = [UInt8](repeating: 0, count: 4)
    let loaded = map.load(
      hook: .entry, cpu: 0, index: 3, elementOffset: 4, width: 4,
      write: { output[Int($0)] = $1 })
    #expect(loaded)
    #expect(output == [0x40, 0x41, 0x42, 0x43])

    var callbacks = 0
    for (cpu, index, offset, width): (UInt64, UInt64, UInt64, UInt64) in [
      (1, 3, 4, 4), (0, 4, 4, 4), (0, 3, 5, 4), (0, 3, 8, 1), (0, 3, 4, 0),
    ] {
      let badStore = map.store(
        hook: .audit, cpu: cpu, index: index, elementOffset: offset, width: width,
        read: { _ in
          callbacks += 1
          return 0xff
        })
      let badLoad = map.load(
        hook: .audit, cpu: cpu, index: index, elementOffset: offset, width: width,
        write: { _, _ in callbacks += 1 })
      #expect(!badStore && !badLoad)
    }
    let packetStore = map.store(
      hook: .packet, cpu: 0, index: 3, elementOffset: 4, width: 4,
      read: { _ in
        callbacks += 1
        return 0xff
      })
    #expect(!packetStore)
    #expect(callbacks == 0 && mem[28] == 0x40)
  }
}

@Test func perCpuArrayStorageIsExactAndCannotAliasAnotherCpu() {
  var backing = [UInt8](repeating: 0x5a, count: 64)
  backing.withUnsafeMutableBytes { mem in
    let shape = ProbeMapShape(kind: .perCpu, capacity: 4, elementSize: 8)
    guard var map = ProbeElementMap(shape: shape, cpus: 2, byteQuota: 64, slots: mem) else {
      Issue.record("init")
      return
    }
    #expect(mem.allSatisfy { $0 == 0 })
    let stored = map.store(
      hook: .scheduler, cpu: 1, index: 3, elementOffset: 2, width: 2, read: { _ in 7 })
    #expect(stored)
    #expect(mem[58] == 7 && mem[59] == 7)
    #expect(mem[26] == 0 && mem[27] == 0)
    var bytes: [UInt8] = []
    let loaded = map.load(
      hook: .sysEnter, cpu: 1, index: 3, elementOffset: 2, width: 2,
      write: { _, byte in bytes.append(byte) })
    #expect(loaded)
    #expect(bytes == [7, 7])
    let aliased = map.store(
      hook: .scheduler, cpu: 2, index: 0, elementOffset: 0, width: 1, read: { _ in 9 })
    #expect(!aliased)
    #expect(mem[0] == 0)
  }
}

@Test func elementMapRejectsWrongStorageOrShapeBeforeClearing() {
  var backing = [UInt8](repeating: 42, count: 16)
  backing.withUnsafeMutableBytes { mem in
    for (shape, cpus, bytes): (ProbeMapShape, UInt64, Int) in [
      (ProbeMapShape(kind: .ring, capacity: 64, elementSize: 1), 1, 16),
      (ProbeMapShape(kind: .hashTable, capacity: 2, elementSize: 8), 1, 16),
      (ProbeMapShape(kind: .arrayMap, capacity: 3, elementSize: 8), 1, 16),
      (ProbeMapShape(kind: .arrayMap, capacity: 2, elementSize: 8), 0, 16),
      (ProbeMapShape(kind: .perCpu, capacity: 1, elementSize: 8), 3, 16),
    ] {
      if ProbeElementMap(
        shape: shape, cpus: cpus, byteQuota: 16,
        slots: bytes == 16 ? mem : UnsafeMutableRawBufferPointer(start: mem.baseAddress, count: bytes))
        != nil
      {
        Issue.record("invalid map accepted")
      }
    }
    #expect(mem.allSatisfy { $0 == 42 })
  }
}
