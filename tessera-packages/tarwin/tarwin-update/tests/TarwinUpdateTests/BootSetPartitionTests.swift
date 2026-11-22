import TarwinBoot
import Testing

@testable import TarwinUpdate

/// Scratch memory for one test.
private final class Scratch {
  let memory: UnsafeMutableRawBufferPointer
  init(sectors: Int) { memory = .allocate(byteCount: sectors * 4096, alignment: 8) }
  deinit { memory.deallocate() }
}

private func pattern(_ count: Int, seed: UInt8) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed) &+ ($0 >> 8)) }
}

private func stored(_ store: inout SlotBootSetPartitions<RamDisk>, _ slot: BootSlot) -> [UInt8]? {
  var copy: [UInt8]?
  _ = store.read(slot: slot) {
    copy = Array($0)
    return true
  }
  return copy
}

/// Media that flips a bit in the first byte of every data sector it stores.
private final class DamagingDisk: SectorMedia {
  let disk: RamDisk
  var blocks: UInt64 { disk.blocks }
  init(blocks: Int) { disk = RamDisk(blocks: blocks) }
  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    disk.read(block, into: into)
  }
  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    guard disk.write(block, from: from) else { return false }
    if block > 0 { disk.live[Int(block) * 4096] ^= 1 }
    return true
  }
  func flush() -> Bool { disk.flush() }
}

@Suite struct BootSetPartitionTests {
  @Test func aWrittenBootSetReadsBackExactlyAndLeavesTheOtherSlotAlone() {
    let scratch = Scratch(sectors: 16)
    let a = RamDisk(blocks: 16)
    let b = RamDisk(blocks: 16)
    var store = SlotBootSetPartitions(a: a, b: b, scratch: scratch.memory)!
    #expect(stored(&store, .a) == nil)
    #expect(store.size(of: .b) == nil)

    // Whole sectors, a partial last sector, and less than one sector.
    for count in [8192, 9000, 17] {
      let bootSet = pattern(count, seed: UInt8(count & 0xff))
      #expect(bootSet.withUnsafeBytes { store.write($0, slot: .b) })
      #expect(stored(&store, .b) == bootSet)
      #expect(store.size(of: .b) == UInt64(count))
    }
    #expect(stored(&store, .a) == nil)
    #expect(a.live.allSatisfy { $0 == 0 })
  }

  @Test func aBootSetThatDoesNotFitIsRefusedAndTheStoredOneKept() {
    let scratch = Scratch(sectors: 8)
    var store = SlotBootSetPartitions(
      a: RamDisk(blocks: 4), b: RamDisk(blocks: 4), scratch: scratch.memory)!
    let fits = pattern(Int(bootSetPartitionCapacity(blocks: 4)), seed: 1)
    #expect(fits.withUnsafeBytes { store.write($0, slot: .a) })
    let tooLarge = pattern(fits.count + 1, seed: 2)
    #expect(!tooLarge.withUnsafeBytes { store.write($0, slot: .a) })
    #expect(![UInt8]().withUnsafeBytes { store.write($0, slot: .a) })
    #expect(stored(&store, .a) == fits)
  }

  @Test func aPowerCutAtEveryStepLeavesTheNewBootSetOrNone() {
    let old = pattern(10_000, seed: 3)
    let new = pattern(12_000, seed: 4)
    var sawNone = false
    var sawNew = false
    var cut = 0
    while true {
      let scratch = Scratch(sectors: 8)
      let disk = RamDisk(blocks: 8)
      var store = SlotBootSetPartitions(a: disk, b: RamDisk(blocks: 8), scratch: scratch.memory)!
      #expect(old.withUnsafeBytes { store.write($0, slot: .a) })
      disk.operationsBeforeCut = cut
      let finished = new.withUnsafeBytes { store.write($0, slot: .a) }
      for (cacheSurvived, tear) in [(false, false), (false, true), (true, false), (true, true)] {
        let after = disk.afterPowerCut(cacheSurvived: cacheSurvived, tear: tear)
        var reopened = SlotBootSetPartitions(
          a: after, b: RamDisk(blocks: 8), scratch: scratch.memory)!
        let found = stored(&reopened, .a)
        // A write that reported success is durable.
        if finished { #expect(found == new) }
        // Never a mix of the two.
        #expect(found == nil || found == new || (found == old && !finished))
        // Once the removal is accepted (one write) it is gone from the
        // cache; once flushed (two operations) it is gone for good.
        if cut >= 2 || (cacheSurvived && cut >= 1) { #expect(found != old) }
        if found == nil { sawNone = true }
        if found == new { sawNew = true }
      }
      if finished { break }
      cut += 1
    }
    #expect(sawNone && sawNew)
  }

  @Test func damageOnTheMediaIsNeverHandedBack() {
    let bootSet = pattern(9000, seed: 5)
    // Header sector, first data sector, last data sector.
    for sector in [0, 1, 3] {
      let scratch = Scratch(sectors: 8)
      let disk = RamDisk(blocks: 8)
      var store = SlotBootSetPartitions(a: disk, b: RamDisk(blocks: 8), scratch: scratch.memory)!
      #expect(bootSet.withUnsafeBytes { store.write($0, slot: .a) })
      disk.live[sector * 4096 + 20] ^= 1
      #expect(stored(&store, .a) == nil)
    }
    // A boot set larger than the reader's memory is not read partially.
    let small = Scratch(sectors: 2)
    let disk = RamDisk(blocks: 8)
    let wide = Scratch(sectors: 8)
    var writer = SlotBootSetPartitions(a: disk, b: RamDisk(blocks: 8), scratch: wide.memory)!
    #expect(bootSet.withUnsafeBytes { writer.write($0, slot: .a) })
    var reader = SlotBootSetPartitions(a: disk, b: RamDisk(blocks: 8), scratch: small.memory)!
    #expect(stored(&reader, .a) == nil)
  }

  @Test func aTrainInstallsThroughThePartitions() {
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    let scratch = Scratch(sectors: 64)
    let partitionA = RamDisk(blocks: 64)
    let partitionB = RamDisk(blocks: 64)
    var bootSets = SlotBootSetPartitions(a: partitionA, b: partitionB, scratch: scratch.memory)!
    var snapshots = world.volumes
    let result = fixture.manifest.withUnsafeBytes { manifest in
      fixture.signature.withUnsafeBytes { signature in
        fixture.bootSet.withUnsafeBytes { bootSet in
          fixture.delta.withUnsafeBytes { delta in
            installTrain(
              manifest: manifest, signature: signature, bootSet: bootSet, delta: delta,
              running: fixture.running, authority: world.authority, drivers: world.drivers,
              snapshots: &snapshots, bootSets: &bootSets, slots: &world.slots)
          }
        }
      }
    }
    guard case .installed(let slot, _) = result else {
      Issue.record("not installed: \(result)")
      return
    }
    #expect(stored(&bootSets, slot) == fixture.bootSet)

    // Media that damages what it stores: the install is refused, not armed.
    let second = InstallWorld(fixture)
    let bad = DamagingDisk(blocks: 64)
    var damaged = SlotBootSetPartitions(a: bad, b: bad, scratch: scratch.memory)!
    var volumes = second.volumes
    let before = second.slots.configuration
    let refused = fixture.manifest.withUnsafeBytes { manifest in
      fixture.signature.withUnsafeBytes { signature in
        fixture.bootSet.withUnsafeBytes { bootSet in
          fixture.delta.withUnsafeBytes { delta in
            installTrain(
              manifest: manifest, signature: signature, bootSet: bootSet, delta: delta,
              running: fixture.running, authority: second.authority, drivers: second.drivers,
              snapshots: &volumes, bootSets: &damaged, slots: &second.slots)
          }
        }
      }
    }
    if case .installed = refused { Issue.record("damaged boot set was installed") }
    #expect(second.slots.configuration == before)
  }
}
