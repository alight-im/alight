import Testing

@testable import TVMM

// A shared-memory region in a BAR of its own, in the bridge's 64-bit
// window (§24.3 virtio-fs "with DAX windows", VM-060), and what a window
// shows after a change of its extents.

private final class Backend: VirtioPCIBackend {
  let ram = GuestAperture(base: 0, length: 1 << 16)
  var places: [UInt64?] = []
  var bytes: [UInt64: UInt8] = [:]
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool { true }
  func setBusMaster(_ enabled: Bool) -> Bool { true }
  func kick(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func readConfig(offset: Int, width: Int) -> UInt64? { 0 }
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }
  func inject(message: UInt64, data: UInt32) -> Bool { true }
  func setINTx(asserted: Bool) {}
  func sharedMemoryPlaced(region: Int, at address: UInt64?) { places.append(address) }
  func readSharedMemory(region: Int, offset: UInt64, width: Int) -> UInt64? {
    (0..<width).reduce(UInt64(0)) { $0 | UInt64(bytes[offset + UInt64($1)] ?? 0) << ($1 * 8) }
  }
  func writeSharedMemory(region: Int, offset: UInt64, width: Int, value: UInt64) -> Bool {
    for index in 0..<width {
      bytes[offset + UInt64(index)] = UInt8(truncatingIfNeeded: value >> (index * 8))
    }
    return true
  }
}

private struct Machine {
  let backend = Backend()
  let high = GuestAperture(base: 1 << 36, length: 1 << 30)
  let bridge: VirtioPCIBridge
  let function: VirtioPCIFunction
  let ecam: UInt64 = 3 << 15
  init(length: UInt64) throws {
    bridge = try #require(
      VirtioPCIBridge(aperture: .init(base: 0xc000_0000, length: 1 << 24), window: high))
    let region = try #require(VirtioSharedMemoryRegion(id: 0, length: length, window: true))
    function = try #require(
      VirtioPCIFunction(
        device: 26, classCode: 0xff0000, features: 1 << 32, queues: [8, 8], vectors: 3,
        configLength: 8, backend: backend, sharedMemory: [region]))
    try #require(bridge.install(function, slot: 3))
  }
  func cfg(_ o: Int, _ w: Int) -> UInt64 {
    bridge.configRead(offset: ecam + UInt64(o), width: w) ?? .max
  }
  func set(_ o: Int, _ w: Int, _ v: UInt64) -> Bool {
    bridge.configWrite(offset: ecam + UInt64(o), width: w, value: v)
  }
  /// The capability of shared-memory region `id`: its BAR, offset and length.
  func sharedCapability(_ id: UInt64) -> (bar: Int, offset: UInt64, length: UInt64)? {
    var at = Int(cfg(0x34, 1))
    while at != 0 {
      if cfg(at, 1) == 9, cfg(at + 3, 1) == 8, cfg(at + 5, 1) == id {
        return (
          Int(cfg(at + 4, 1)), cfg(at + 8, 4) | cfg(at + 16, 4) << 32,
          cfg(at + 12, 4) | cfg(at + 20, 4) << 32
        )
      }
      at = Int(cfg(at + 1, 1))
    }
    return nil
  }
  /// Size the 64-bit BAR at `register` as a guest does.
  func size(bar register: Int) -> (size: UInt64, kind: UInt64) {
    #expect(set(register, 4, 0xffff_ffff) && set(register + 4, 4, 0xffff_ffff))
    let mask = cfg(register, 4) | cfg(register + 4, 4) << 32
    return (~(mask & ~0xf) &+ 1, mask & 0xf)
  }
}

/// The region is alone in a 64-bit prefetchable BAR the guest sizes and
/// places like any other, apart from the BAR of the transport's registers;
/// the backend is told where the region is whenever that changes, and an
/// access in the BAR reaches the region.
@Test func sharedMemoryWindowHasItsOwnBarAndFollowsItsPlacement() throws {
  let machine = try Machine(length: 6 << 20)
  let capability = try #require(machine.sharedCapability(0))
  #expect(capability.bar == 2 && capability.length == 6 << 20)
  // A guest that takes the region as memory needs it on a 2 MiB boundary.
  #expect(capability.offset % (2 << 20) == 0)
  let bar = machine.size(bar: 0x10 + capability.bar * 4)
  #expect(bar.kind == 0xc)  // memory, 64-bit, prefetchable
  #expect(bar.size >= capability.offset + capability.length && bar.size & (bar.size - 1) == 0)
  // The transport's own structures are all in another BAR.
  var at = Int(machine.cfg(0x34, 1))
  while at != 0 {
    if machine.cfg(at, 1) == 9, machine.cfg(at + 3, 1) != 8 { #expect(machine.cfg(at + 4, 1) != 2) }
    at = Int(machine.cfg(at + 1, 1))
  }

  // Unplaced and not decoding: the region is nowhere.
  #expect(machine.backend.places.allSatisfy { $0 == nil })
  let place = machine.high.base + bar.size
  #expect(machine.set(0x18, 4, place & 0xffff_ffff) && machine.set(0x1c, 4, place >> 32))
  #expect(machine.backend.places.last.flatMap { $0 } == nil)
  #expect(machine.set(0x10, 4, 0xc000_0000) && machine.set(4, 2, 2))
  #expect(machine.backend.places.last == place + capability.offset)
  #expect(machine.cfg(0x18, 4) | machine.cfg(0x1c, 4) << 32 == place | 0xc)

  // An access in the window reaches the region at its offset.
  #expect(machine.bridge.write(address: place + capability.offset + 0x1008, width: 4, value: 0xa1b2_c3d4))
  #expect(machine.backend.bytes[0x1008] == 0xd4 && machine.backend.bytes[0x100b] == 0xa1)
  #expect(machine.bridge.read(address: place + capability.offset + 0x1008, width: 4) == 0xa1b2_c3d4)
  #expect(machine.bridge.decodes(address: place, byteCount: 8))
  // Beside the BAR nothing decodes: a hole, as anywhere on the bus.
  #expect(machine.bridge.readDecoding(address: machine.high.base, width: 4) == .hole)

  // Moved, the region is told its new place; without decoding, none.
  let moved = place + 2 * bar.size
  #expect(machine.set(0x18, 4, moved & 0xffff_ffff) && machine.set(0x1c, 4, moved >> 32))
  #expect(machine.backend.places.last == moved + capability.offset)
  #expect(machine.bridge.readDecoding(address: place + capability.offset, width: 4) == .hole)
  #expect(machine.set(4, 2, 0))
  #expect(machine.backend.places.last.flatMap { $0 } == nil)
  // Each change was told once.
  let told = machine.backend.places
  #expect(zip(told, told.dropFirst()).allSatisfy { $0 != $1 })
}

/// A function without a window region has no such BAR, and a bridge
/// without a 64-bit window decodes none.
@Test func functionsWithoutAWindowRegionHaveNoSecondBar() throws {
  let backend = Backend()
  let region = try #require(VirtioSharedMemoryRegion(id: 0, length: 8192))
  let function = try #require(
    VirtioPCIFunction(
      device: 26, classCode: 0xff0000, features: 1 << 32, queues: [8, 8], vectors: 3,
      configLength: 8, backend: backend, sharedMemory: [region]))
  #expect(function.configWrite(0x18, 4, 0xffff_ffff) && function.configRead(0x18, 4) == 0)
  #expect(VirtioPCIBridge(aperture: .init(base: 0xc000_0000, length: 1 << 24), window: .init(base: 1 << 31, length: 1 << 30)) == nil)
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: 0xc000_0000, length: 1 << 24)))
  #expect(!bridge.decodes(address: 1 << 36, byteCount: 4))
}

/// What a file is at each page of a window: (file, page of the file, writable).
private func translation(_ extents: [DaxExtent], pages: Int) -> [[UInt64]] {
  var result = [[UInt64]](repeating: [], count: pages)
  for extent in extents {
    for page in Int(extent.start >> 12)..<Int(extent.end >> 12) {
      result[page] = [
        extent.file, (extent.offset >> 12) + UInt64(page) - (extent.start >> 12),
        extent.writable ? 1 : 0,
      ]
    }
  }
  return result
}

private func randomExtents(pages: Int, using generator: inout SystemRandomNumberGenerator)
  -> [DaxExtent]
{
  var result: [DaxExtent] = []
  var page = 0
  while page < pages {
    let length = Int.random(in: 1...6, using: &generator)
    let end = min(pages, page + length)
    if Bool.random(using: &generator) {
      result.append(
        DaxExtent(
          start: UInt64(page) << 12, end: UInt64(end) << 12,
          file: UInt64.random(in: 1...3, using: &generator),
          offset: UInt64.random(in: 0...4, using: &generator) << 12,
          writable: Bool.random(using: &generator)))
    }
    page = end
  }
  return result
}

/// Applying the changes between two sets of extents to what the first
/// showed gives what the second shows, and no change touches a page both
/// show alike: a mapping the guest keeps is never disturbed.
@Test func windowChangesAreExactlyWhatDiffersBetweenTwoExtentSets() {
  var generator = SystemRandomNumberGenerator()
  let pages = 64
  for _ in 0..<500 {
    let old = randomExtents(pages: pages, using: &generator)
    let new = randomExtents(pages: pages, using: &generator)
    let before = translation(old, pages: pages)
    let after = translation(new, pages: pages)
    var shown = before
    var end: UInt64 = 0
    for change in DaxWindow.changes(from: old, to: new) {
      #expect(change.start >= end && change.start < change.end)
      end = change.end
      for page in Int(change.start >> 12)..<Int(change.end >> 12) {
        #expect(before[page] != after[page], "a page shown alike was touched")
        shown[page] =
          change.file.map {
            [$0, (change.offset >> 12) + UInt64(page) - (change.start >> 12), change.writable ? 1 : 0]
          } ?? []
      }
    }
    #expect(shown == after)
  }
  #expect(DaxWindow.changes(from: [], to: []).isEmpty)
}

/// Benchmark: replacing one range of a window that holds as many extents
/// as a device keeps costs the host that one range to show, and finding it
/// costs no more per extent than for a small window.
@Test func findingAWindowChangeScalesWithTheExtentsHeld() {
  func extents(_ count: Int) -> [DaxExtent] {
    (0..<count).map {
      DaxExtent(
        start: UInt64($0) << 21, end: UInt64($0 + 1) << 21, file: UInt64($0 % 7 + 1),
        offset: UInt64($0) << 21, writable: $0 % 2 == 0)
    }
  }
  func time(_ count: Int) -> Duration {
    let old = extents(count)
    var new = old
    let middle = count / 2
    new[middle] = DaxExtent(
      start: old[middle].start, end: old[middle].end, file: 9, offset: 0, writable: true)
    var best = Duration.seconds(1000)
    for _ in 0..<5 {
      let start = ContinuousClock.now
      for _ in 0..<(4096 / count * 20) {
        let changes = DaxWindow.changes(from: old, to: new)
        #expect(changes.count == 1 && changes[0].file == 9 && changes[0].start == old[middle].start)
      }
      best = min(best, ContinuousClock.now - start)
    }
    return best
  }
  let small = time(64)
  let full = time(4096)
  // The same number of extents were walked on both sides.
  #expect(full < small * 3 + .milliseconds(5), "\(full) for 4096 extents against \(small) for 64")
}
