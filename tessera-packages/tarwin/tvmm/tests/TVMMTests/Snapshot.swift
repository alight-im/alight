import Testing

@testable import TVMM

/// A model of a TRFS directory: files are maps of 4 KiB blocks, a clone
/// shares its source's blocks, and a write replaces only the blocks it
/// covers. It counts what a snapshot costs the volume.
private final class ModelVolume: TvmmSnapshotVolume {
  static let block = 4096
  final class Block { var bytes: [UInt8]; init(_ bytes: [UInt8]) { self.bytes = bytes } }
  struct File { var size: UInt64 = 0; var blocks: [UInt64: Block] = [:]; var durable = false }

  var files: [String: File] = [:]
  var bytesWritten: UInt64 = 0
  var blocksWritten = 0
  var clones = 0
  var bytesRead: UInt64 = 0
  /// Operations still allowed before every one is refused.
  var budget = Int.max
  var log: [String] = []

  private func spend(_ operation: String) -> Bool {
    guard budget > 0 else { return false }
    budget -= 1
    log.append(operation)
    return true
  }

  func create(_ name: String) -> Bool {
    guard spend("create"), files[name] == nil else { return false }
    files[name] = File()
    return true
  }
  func clone(_ source: String, as name: String) -> Bool {
    guard spend("clone"), let from = files[source], files[name] == nil else { return false }
    files[name] = File(size: from.size, blocks: from.blocks, durable: false)
    clones += 1
    return true
  }
  func resize(_ name: String, bytes: UInt64) -> Bool {
    guard spend("resize"), files[name] != nil, bytes % UInt64(Self.block) == 0 else { return false }
    files[name]!.size = bytes
    files[name]!.durable = false
    return true
  }
  func write(_ name: String, offset: UInt64, _ bytes: [UInt8]) -> Bool {
    guard spend("write"), var file = files[name] else { return false }
    files[name] = nil
    var position = 0
    while position < bytes.count {
      let at = offset + UInt64(position)
      let index = at / UInt64(Self.block)
      let inside = Int(at % UInt64(Self.block))
      let count = min(Self.block - inside, bytes.count - position)
      var content = file.blocks[index]?.bytes ?? [UInt8](repeating: 0, count: Self.block)
      content.replaceSubrange(inside..<(inside + count), with: bytes[position..<(position + count)])
      file.blocks[index] = Block(content)
      blocksWritten += 1
      position += count
    }
    file.size = max(file.size, offset + UInt64(bytes.count))
    file.durable = false
    bytesWritten += UInt64(bytes.count)
    files[name] = file
    return true
  }
  func read(_ name: String, offset: UInt64, count: Int) -> [UInt8]? {
    guard let file = files[name], count >= 0, offset <= file.size,
      UInt64(count) <= file.size - offset
    else { return nil }
    var bytes = [UInt8](repeating: 0, count: count)
    var position = 0
    while position < count {
      let at = offset + UInt64(position)
      let inside = Int(at % UInt64(Self.block))
      let take = min(Self.block - inside, count - position)
      if let block = file.blocks[at / UInt64(Self.block)] {
        bytes.replaceSubrange(position..<(position + take), with: block.bytes[inside..<(inside + take)])
      }
      position += take
    }
    bytesRead += UInt64(count)
    return bytes
  }
  func size(_ name: String) -> UInt64? { files[name]?.size }
  func synchronize(_ name: String) -> Bool {
    guard spend("synchronize"), files[name] != nil else { return false }
    files[name]!.durable = true
    return true
  }
  func rename(_ from: String, to: String) -> Bool {
    guard spend("rename"), let file = files[from], files[to] == nil, file.durable else {
      return false
    }
    files[from] = nil
    files[to] = file
    return true
  }
  func remove(_ name: String) -> Bool {
    files[name] = nil
    return true
  }

  /// Blocks of `name` that no other file holds.
  func ownBlocks(_ name: String) -> Int {
    guard let file = files[name] else { return 0 }
    return file.blocks.reduce(0) { count, entry in
      let shared = files.contains { $0.key != name && $0.value.blocks[entry.key] === entry.value }
      return count + (shared ? 0 : 1)
    }
  }
}

/// A stopped machine: RAM, and one opaque record per CPU and device.
private final class ModelMachine {
  let shape: TvmmSnapshotShape
  var memory: [UInt8]
  var cpus: [[UInt8]]
  var devices: [Int: [UInt8]] = [:]
  var dirty: [UInt64]
  var memoryReads = 0
  /// What each of the machine's disks holds, and where its snapshots go.
  var disks: [Int: [UInt8]] = [:]
  /// The directly addressed persistent memory, present when the machine's
  /// devices include tvmm's fixed virtio-pmem slot.
  var persistentMemory: [UInt8]?
  var volume: ModelVolume?
  /// A disk that refuses to be read for a snapshot.
  var unreadableDisk: Int?

  init(pages: Int, cpus: Int, devices mask: UInt64, disks diskMask: UInt64 = 0, seed: UInt8 = 1) {
    shape = TvmmSnapshotShape(
      memoryBytes: UInt64(pages) << 12, pageShift: 12, cpuCount: cpus, requiredDevices: mask,
      disks: diskMask)!
    for index in 0..<64 where diskMask >> UInt64(index) & 1 == 1 {
      disks[index] = [UInt8](repeating: seed &+ UInt8(index), count: 3 * 4096)
    }
    memory = [UInt8](repeating: 0, count: pages << 12)
    persistentMemory = mask & (UInt64(1) << UInt64(VirtioPmem.fixedPCISlot)) == 0
      ? nil : [UInt8](repeating: seed &+ 91, count: 2 * 4096)
    self.cpus = (0..<cpus).map { [UInt8](repeating: seed &+ UInt8(truncatingIfNeeded: $0), count: 64 + $0) }
    var bits = mask
    while bits != 0 {
      let bit = bits.trailingZeroBitCount
      bits &= bits - 1
      devices[bit] = [UInt8](repeating: seed &+ UInt8(bit), count: 16 + bit)
    }
    dirty = [UInt64](repeating: 0, count: (pages + 63) / 64)
  }

  func touch(page: Int, _ value: UInt8) {
    memory.withUnsafeMutableBytes {
      UnsafeMutableRawBufferPointer(rebasing: $0[(page << 12)..<((page + 1) << 12)])
        .initializeMemory(as: UInt8.self, repeating: value | 1)
    }
    memory[page << 12] = UInt8(truncatingIfNeeded: page) | 2
    dirty[page / 64] |= UInt64(1) << UInt64(page % 64)
  }

  var source: TvmmSnapshotSource {
    TvmmSnapshotSource(
      readMemory: { [self] first, count in
        memoryReads += count
        return Array(memory[(Int(first) << 12)..<((Int(first) + count) << 12)])
      },
      cpuState: { [self] in cpus[$0] }, deviceState: { [self] in devices[$0] },
      captureDisk: { [self] index, name in
        guard index != unreadableDisk, let volume, let bytes = disks[index] else { return false }
        return volume.create(name) && volume.write(name, offset: 0, bytes)
      },
      capturePersistentMemory: { [self] name in
        guard let volume, let bytes = persistentMemory else { return false }
        return volume.create(name) && volume.write(name, offset: 0, bytes)
      })
  }

  var target: TvmmSnapshotTarget {
    TvmmSnapshotTarget(
      writeMemory: { [self] first, bytes in
        memory.replaceSubrange((Int(first) << 12)..<(Int(first) << 12 + bytes.count), with: bytes)
        return true
      },
      applyCpu: { [self] index, state in cpus[index] = state; return true },
      applyDevice: { [self] index, state in devices[index] = state; return true },
      applyDisk: { [self] index, name in
        guard let volume, let size = volume.size(name),
          let bytes = volume.read(name, offset: 0, count: Int(size))
        else { return false }
        disks[index] = bytes
        return true
      },
      applyPersistentMemory: { [self] name in
        guard let volume, let size = volume.size(name),
          let bytes = volume.read(name, offset: 0, count: Int(size)),
          persistentMemory?.count == bytes.count
        else { return false }
        persistentMemory = bytes
        return true
      })
  }

  func stoppedCheckpoint(_ identifier: UInt64) -> Checkpoint {
    var checkpoint = Checkpoint(
      epoch: identifier, requiredDevices: shape.requiredDevices,
      requiredCpus: UInt64(shape.cpuCount))
    let started = checkpoint.start(identifier)
    let stopped = checkpoint.stopped(true, true, true)
    #expect(started && stopped)
    return checkpoint
  }

  func capture(
    _ store: TvmmSnapshotStore, _ identifier: UInt64, parent: UInt64 = 0,
    cancellation: () -> Bool = { false }
  ) -> Result<TvmmSnapshotManifest, TvmmSnapshotError> {
    var checkpoint = stoppedCheckpoint(identifier)
    let result = store.capture(
      identifier: identifier, shape: shape, parent: parent, dirty: parent == 0 ? nil : dirty,
      checkpoint: &checkpoint, source: source, cancellation: cancellation)
    if case .success = result {
      #expect(checkpoint.phase == .captured)
      dirty = [UInt64](repeating: 0, count: dirty.count)
    } else {
      #expect(checkpoint.phase == .stopped)
    }
    return result
  }

  func blank() -> ModelMachine {
    let other = ModelMachine(
      pages: memory.count >> 12, cpus: cpus.count, devices: shape.requiredDevices,
      disks: shape.disks, seed: 200)
    other.volume = volume
    return other
  }

  func same(_ other: ModelMachine) -> Bool {
    memory == other.memory && cpus == other.cpus && devices == other.devices
      && disks == other.disks && persistentMemory == other.persistentMemory
  }
}

private func succeeded<T>(_ result: Result<T, TvmmSnapshotError>) -> Bool {
  if case .success = result { return true }
  return false
}

private func failure<T>(_ result: Result<T, TvmmSnapshotError>) -> TvmmSnapshotError? {
  if case .failure(let error) = result { return error }
  return nil
}


@Test func snapshotCancellationBeforeCommitPublishesNothingAndCaptureCanBeRetried() {
  let volume = ModelVolume()
  let store = TvmmSnapshotStore(volume: volume)
  let machine = ModelMachine(pages: 80, cpus: 2, devices: 0b101, disks: 0b1)
  machine.volume = volume
  machine.touch(page: 0, 10)
  machine.touch(page: 79, 20)

  let cancelled = machine.capture(store, 9) { machine.memoryReads != 0 }
  let noFiles = volume.files.isEmpty
  let retried = machine.capture(store, 9)
  #expect(failure(cancelled) == .cancelled && noFiles && succeeded(retried))
}

@Test func snapshotCancellationAtTheCommitBoundaryPreventsPublication() {
  let volume = ModelVolume()
  let store = TvmmSnapshotStore(volume: volume)
  let machine = ModelMachine(pages: 8, cpus: 1, devices: 0)
  machine.volume = volume
  machine.touch(page: 3, 30)

  let result = machine.capture(store, 4) {
    volume.files.keys.contains { $0.hasSuffix(".pending") }
  }
  #expect(failure(result) == .cancelled && volume.files.isEmpty)
}

@Test func snapshotRestoresTheWholeMachineIntoAFreshOne() {
  let volume = ModelVolume()
  let store = TvmmSnapshotStore(volume: volume)
  let machine = ModelMachine(pages: 600, cpus: 3, devices: 0b1010_0001)
  for page in [0, 1, 2, 77, 300, 599] { machine.touch(page: page, UInt8(page & 0xff)) }

  #expect(succeeded(machine.capture(store, 7)))
  let restored = machine.blank()
  #expect(!restored.same(machine))
  #expect(succeeded(store.restore(identifier: 7, shape: restored.shape, target: restored.target)))
  #expect(restored.same(machine))
  // Untouched guest pages cost the volume nothing.
  #expect(volume.files[TvmmSnapshotStore.memoryName(7)]!.blocks.count == 6)
}

/// A machine's disks are part of its snapshot (VM-047): each snapshot holds
/// what they held when it was taken, whatever they came to hold after, and
/// a deleted snapshot leaves nothing of them behind.
@Test func snapshotHoldsTheMachinesDisksAsTheyWereWhenItWasTaken() {
  let volume = ModelVolume()
  let store = TvmmSnapshotStore(volume: volume)
  let machine = ModelMachine(pages: 64, cpus: 2, devices: 0b110, disks: 0b1001)
  machine.volume = volume
  machine.touch(page: 3, 9)
  #expect(succeeded(machine.capture(store, 1)))
  let first = machine.disks

  machine.disks[0]![5000] = 0xee
  machine.disks[3] = [UInt8](repeating: 0x42, count: 2 * 4096)
  machine.touch(page: 40, 7)
  #expect(succeeded(machine.capture(store, 2, parent: 1)))

  let earlier = machine.blank()
  #expect(succeeded(store.restore(identifier: 1, shape: earlier.shape, target: earlier.target)))
  #expect(earlier.disks == first)
  let later = machine.blank()
  #expect(succeeded(store.restore(identifier: 2, shape: later.shape, target: later.target)))
  #expect(later.same(machine))

  // A machine with other disks is not the machine the snapshot is of.
  let other = ModelMachine(pages: 64, cpus: 2, devices: 0b110, disks: 0b1)
  other.volume = volume
  let before = other.disks
  #expect(
    failure(store.restore(identifier: 1, shape: other.shape, target: other.target)) == .mismatch)
  #expect(other.disks == before)

  #expect(succeeded(store.remove(1)))
  let again = machine.blank()
  #expect(succeeded(store.restore(identifier: 2, shape: again.shape, target: again.target)))
  #expect(again.same(machine))
  #expect(succeeded(store.remove(2)))
  #expect(volume.files.isEmpty)
}

/// Persistent memory is machine memory outside the RAM image (VM-069):
/// every committed snapshot carries the bytes it had at that instant, a
/// restore puts them back, and losing or refusing the memory leaves no
/// snapshot at all.
@Test func snapshotHoldsPersistentMemoryAsItWasWhenItWasTaken() {
  let volume = ModelVolume()
  let store = TvmmSnapshotStore(volume: volume)
  let pmemBit = UInt64(1) << UInt64(VirtioPmem.fixedPCISlot)
  let machine = ModelMachine(pages: 32, cpus: 1, devices: pmemBit)
  machine.volume = volume

  machine.persistentMemory = nil
  #expect(failure(machine.capture(store, 3)) == .machine)
  #expect(volume.files.isEmpty)

  machine.persistentMemory = [UInt8](repeating: 0x36, count: 2 * 4096)
  machine.persistentMemory?[17] = 0xa5
  #expect(succeeded(machine.capture(store, 3)))
  let first = machine.persistentMemory
  #expect(volume.size(TvmmSnapshotStore.persistentMemoryName(3)) == UInt64(2 * 4096))

  machine.persistentMemory = [UInt8](repeating: 0x71, count: 2 * 4096)
  #expect(succeeded(machine.capture(store, 4, parent: 3)))
  let earlier = machine.blank()
  #expect(succeeded(store.restore(identifier: 3, shape: earlier.shape, target: earlier.target)))
  #expect(earlier.persistentMemory == first)
  let later = machine.blank()
  #expect(succeeded(store.restore(identifier: 4, shape: later.shape, target: later.target)))
  #expect(later.same(machine))

  volume.files[TvmmSnapshotStore.persistentMemoryName(3)] = nil
  let target = machine.blank()
  let untouched = machine.blank()
  #expect(failure(store.restore(identifier: 3, shape: target.shape, target: target.target)) == .corrupt)
  #expect(target.same(untouched))

  #expect(succeeded(store.remove(4)))
  #expect(succeeded(store.remove(3)))
  #expect(volume.files.isEmpty)
}

/// There is no snapshot of part of a machine: a disk that cannot be read
/// leaves no snapshot and no files, and a snapshot that lost a disk's file
/// restores into nothing.
@Test func snapshotWithoutEveryDiskIsNoSnapshot() {
  let volume = ModelVolume()
  let store = TvmmSnapshotStore(volume: volume)
  let machine = ModelMachine(pages: 16, cpus: 1, devices: 0b10, disks: 0b110)
  machine.volume = volume
  machine.unreadableDisk = 2
  #expect(failure(machine.capture(store, 4)) == .machine)
  #expect(volume.files.isEmpty)
  #expect(failure(store.manifest(4)) == .missing)

  machine.unreadableDisk = nil
  #expect(succeeded(machine.capture(store, 4)))
  let lost = volume.files.keys.filter { name in
    name != TvmmSnapshotStore.memoryName(4) && name != TvmmSnapshotStore.stateName(4)
      && name != TvmmSnapshotStore.manifestName(4)
  }
  #expect(lost.count == 2)
  volume.files[lost[0]] = nil
  let target = machine.blank()
  let untouched = machine.blank()
  #expect(failure(store.restore(identifier: 4, shape: target.shape, target: target.target)) == .corrupt)
  #expect(target.same(untouched))
}

@Test func incrementalSnapshotSharesItsParentAndEitherCanBeDeleted() {
  let volume = ModelVolume()
  let store = TvmmSnapshotStore(volume: volume)
  let machine = ModelMachine(pages: 512, cpus: 2, devices: 0b11)
  for page in 0..<256 { machine.touch(page: page, 1) }
  #expect(succeeded(machine.capture(store, 1)))
  let first = machine.blank()
  _ = first.target.writeMemory(0, machine.memory)
  first.cpus = machine.cpus
  first.devices = machine.devices

  for page in [3, 4, 400] { machine.touch(page: page, 9) }
  machine.cpus[1] = [1, 2, 3]
  machine.devices[0] = [9, 9]
  #expect(succeeded(machine.capture(store, 2, parent: 1)))
  #expect(volume.ownBlocks(TvmmSnapshotStore.memoryName(2)) == 3)
  let second = machine.blank()
  _ = second.target.writeMemory(0, machine.memory)
  second.cpus = machine.cpus
  second.devices = machine.devices

  machine.touch(page: 5, 20)
  #expect(succeeded(machine.capture(store, 3, parent: 2)))

  // Each snapshot is the machine as it was then.
  for (identifier, expected) in [(UInt64(1), first), (2, second), (3, machine)] {
    let restored = machine.blank()
    #expect(succeeded(store.restore(identifier: identifier, shape: restored.shape, target: restored.target)))
    #expect(restored.same(expected))
  }

  // Deleting the middle of the chain, then its root, loses nothing else.
  #expect(succeeded(store.remove(2)))
  #expect(failure(store.restore(identifier: 2, shape: machine.shape, target: machine.blank().target)) == .missing)
  #expect(succeeded(store.remove(1)))
  let last = machine.blank()
  #expect(succeeded(store.restore(identifier: 3, shape: last.shape, target: last.target)))
  #expect(last.same(machine))
  #expect(failure(store.remove(1)) == .missing)
  #expect(volume.files.count == 3)
}

@Test func captureRefusesWhatIsNotAStoppedWholeMachine() {
  let volume = ModelVolume()
  let store = TvmmSnapshotStore(volume: volume)
  let machine = ModelMachine(pages: 64, cpus: 2, devices: 0b101)
  machine.touch(page: 1, 1)

  // Still running, or a checkpoint for another snapshot.
  var running = Checkpoint(epoch: 1, requiredDevices: 0b101, requiredCpus: 2)
  let started = running.start(1)
  #expect(started)
  #expect(failure(store.capture(identifier: 1, shape: machine.shape, checkpoint: &running, source: machine.source)) == .machine)
  var other = machine.stoppedCheckpoint(2)
  #expect(failure(store.capture(identifier: 1, shape: machine.shape, checkpoint: &other, source: machine.source)) == .machine)

  // Malformed requests.
  var stopped = machine.stoppedCheckpoint(1)
  #expect(failure(store.capture(identifier: 1, shape: machine.shape, parent: 5, checkpoint: &stopped, source: machine.source)) == .invalid)
  #expect(failure(store.capture(identifier: 1, shape: machine.shape, dirty: machine.dirty, checkpoint: &stopped, source: machine.source)) == .invalid)
  #expect(failure(machine.capture(store, 1, parent: 5)) == .missing)

  // A device that gives no state, a CPU that gives none, memory that reads short.
  let saved = machine.devices[2]
  machine.devices[2] = nil
  #expect(failure(machine.capture(store, 1)) == .machine)
  machine.devices[2] = saved
  var source = machine.source
  source.cpuState = { $0 == 1 ? nil : [1] }
  #expect(failure(store.capture(identifier: 1, shape: machine.shape, checkpoint: &stopped, source: source)) == .machine)
  source = machine.source
  source.readMemory = { _, _ in [1, 2, 3] }
  #expect(failure(store.capture(identifier: 1, shape: machine.shape, checkpoint: &stopped, source: source)) == .machine)
  #expect(stopped.phase == .stopped)
  #expect(volume.files.isEmpty)

  #expect(succeeded(machine.capture(store, 1)))
  #expect(failure(machine.capture(store, 1)) == .exists)
  // A parent of another memory size cannot be the base of an increment.
  let bigger = ModelMachine(pages: 128, cpus: 2, devices: 0b101)
  #expect(failure(bigger.capture(store, 2, parent: 1)) == .mismatch)
  #expect(volume.files.count == 3)

  #expect(TvmmSnapshotShape(memoryBytes: 4097, pageShift: 12, cpuCount: 1, requiredDevices: 0) == nil)
  #expect(TvmmSnapshotShape(memoryBytes: 0, pageShift: 12, cpuCount: 1, requiredDevices: 0) == nil)
  #expect(TvmmSnapshotShape(memoryBytes: 4096, pageShift: 12, cpuCount: 0, requiredDevices: 0) == nil)
}

@Test func snapshotExistsOnlyOnceItsManifestIsRenamedIntoPlace() {
  // Find how many volume operations a capture takes, then stop the volume
  // after every shorter prefix: none of them may leave a snapshot or a file.
  let probe = ModelVolume()
  let machine = ModelMachine(pages: 96, cpus: 2, devices: 0b1)
  for page in [0, 9, 50] { machine.touch(page: page, 4) }
  #expect(succeeded(machine.capture(TvmmSnapshotStore(volume: probe), 1)))
  let operations = probe.log
  #expect(operations.last == "rename")
  // Both data files are durable before the manifest is written.
  let manifestWrite = operations.lastIndex(of: "write")!
  #expect(operations[..<manifestWrite].filter { $0 == "synchronize" }.count == 2)

  for allowed in 0..<operations.count {
    let volume = ModelVolume()
    volume.budget = allowed
    let store = TvmmSnapshotStore(volume: volume)
    #expect(failure(machine.capture(store, 1)) == .volume)
    #expect(volume.files.isEmpty)
    volume.budget = .max
    #expect(failure(store.manifest(1)) == .missing)
    #expect(succeeded(machine.capture(store, 1)))
  }

  // The same for an increment: the parent survives every interruption.
  let volume = ModelVolume()
  let store = TvmmSnapshotStore(volume: volume)
  #expect(succeeded(machine.capture(store, 1)))
  let parent = volume.files
  machine.touch(page: 10, 77)
  let dirty = machine.dirty
  let before = volume.log.count
  #expect(succeeded(machine.capture(store, 2, parent: 1)))
  let steps = volume.log.count - before
  #expect(succeeded(store.remove(2)))
  for allowed in 0..<steps {
    machine.dirty = dirty
    volume.budget = allowed
    #expect(failure(machine.capture(store, 2, parent: 1)) == .volume)
    volume.budget = .max
    #expect(volume.files.keys.sorted() == parent.keys.sorted())
    let restored = machine.blank()
    #expect(succeeded(store.restore(identifier: 1, shape: restored.shape, target: restored.target)))
  }
}

@Test func restoreTouchesNoMachineWhenTheSnapshotIsDamaged() {
  let machine = ModelMachine(pages: 32, cpus: 2, devices: 0b11)
  machine.touch(page: 3, 8)

  func damaged(_ change: (ModelVolume) -> Void) -> TvmmSnapshotError? {
    let volume = ModelVolume()
    let store = TvmmSnapshotStore(volume: volume)
    #expect(succeeded(machine.capture(store, 4)))
    change(volume)
    let fresh = machine.blank()
    var touched = false
    var target = fresh.target
    target.writeMemory = { _, _ in touched = true; return true }
    target.applyCpu = { _, _ in touched = true; return true }
    target.applyDevice = { _, _ in touched = true; return true }
    let result = store.restore(identifier: 4, shape: fresh.shape, target: target)
    let refused = failure(result)
    #expect(touched == (refused == nil))
    return refused
  }

  let state = TvmmSnapshotStore.stateName(4)
  let manifest = TvmmSnapshotStore.manifestName(4)
  let memory = TvmmSnapshotStore.memoryName(4)
  func flip(_ volume: ModelVolume, _ name: String, _ offset: UInt64) {
    let byte = volume.read(name, offset: offset, count: 1)![0]
    _ = volume.write(name, offset: offset, [byte ^ 0x40])
  }
  let stateSize = { (volume: ModelVolume) in volume.size(state)! }

  func check(_ expected: TvmmSnapshotError?, _ change: (ModelVolume) -> Void) {
    let found = damaged(change)
    #expect(found == expected)
  }
  check(nil) { _ in }
  check(.corrupt) { flip($0, manifest, 9) }
  check(.corrupt) { flip($0, manifest, $0.size(manifest)! - 1) }
  check(.corrupt) { _ = $0.write(manifest, offset: $0.size(manifest)!, [0]) }
  // Damage anywhere along the state stream is found.
  for offset in stride(from: UInt64(0), to: 300, by: 7) {
    check(.corrupt) { if offset < stateSize($0) { flip($0, state, offset) } else { flip($0, state, 0) } }
  }
  check(.corrupt) { _ = $0.write(state, offset: stateSize($0), [0]) }
  check(.corrupt) { $0.files[state]!.size -= 1 }
  check(.corrupt) { $0.files[state] = nil }
  check(.corrupt) { $0.files[memory] = nil }
  check(.corrupt) { $0.files[memory]!.size -= 4096 }
  // A manifest moved under another identifier is not that snapshot.
  check(.missing) {
    $0.files[TvmmSnapshotStore.manifestName(5)] = $0.files[manifest]
    $0.files[manifest] = nil
  }

  // Another machine shape is refused, and a machine that refuses a record
  // stops the restore there.
  let volume = ModelVolume()
  let store = TvmmSnapshotStore(volume: volume)
  #expect(succeeded(machine.capture(store, 4)))
  let wider = ModelMachine(pages: 32, cpus: 3, devices: 0b11)
  #expect(failure(store.restore(identifier: 4, shape: wider.shape, target: wider.target)) == .mismatch)
  let fresh = machine.blank()
  var target = fresh.target
  var applied = 0
  target.applyCpu = { index, _ in applied += 1; return index == 0 }
  target.applyDevice = { _, _ in applied += 1; return true }
  #expect(failure(store.restore(identifier: 4, shape: fresh.shape, target: target)) == .machine)
  #expect(applied == 2)
}

@Test func incrementalSnapshotCostFollowsDirtyPagesNotMemoryOrHistory() {
  // The same 32 dirty pages, on machines of growing memory and after
  // growing chains of earlier snapshots: what the volume and the machine
  // are asked for must not grow with either.
  func cost(pages: Int, history: Int) -> (written: UInt64, read: Int, blocks: Int) {
    let volume = ModelVolume()
    let store = TvmmSnapshotStore(volume: volume)
    let machine = ModelMachine(pages: pages, cpus: 2, devices: 0b1)
    for page in stride(from: 0, to: pages, by: 2) { machine.touch(page: page, 3) }
    #expect(succeeded(machine.capture(store, 1)))
    for round in 0..<history {
      machine.touch(page: round % pages, UInt8(truncatingIfNeeded: round))
      #expect(succeeded(machine.capture(store, UInt64(round + 2), parent: UInt64(round + 1))))
    }
    for index in 0..<32 { machine.touch(page: (index * 37) % pages, 0xa0) }
    let written = volume.bytesWritten
    let reads = machine.memoryReads
    let identifier = UInt64(history + 2)
    #expect(succeeded(machine.capture(store, identifier, parent: identifier - 1)))
    return (
      volume.bytesWritten - written, machine.memoryReads - reads,
      volume.ownBlocks(TvmmSnapshotStore.memoryName(identifier))
    )
  }

  let small = cost(pages: 1024, history: 0)
  #expect(small.read == 32)
  #expect(small.blocks == 32)
  for (pages, history) in [(16_384, 0), (131_072, 0), (1024, 64), (4096, 200)] {
    let other = cost(pages: pages, history: history)
    #expect(other.written == small.written)
    #expect(other.read == small.read)
    #expect(other.blocks == small.blocks)
  }
}

#if os(Linux) && arch(x86_64)
  import Foundation
  import TVMMLinux

  @Test func snapshotSurvivesInAHostDirectoryAndReopening() throws {
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("tvmm-snapshot-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: path) }

    let machine = ModelMachine(pages: 300, cpus: 2, devices: 0b110)
    for page in [0, 5, 150, 299] { machine.touch(page: page, 6) }
    do {
      let volume = try #require(LinuxSnapshotDirectory(path: path.path))
      #expect(succeeded(machine.capture(TvmmSnapshotStore(volume: volume), 1)))
      #expect(failure(machine.capture(TvmmSnapshotStore(volume: volume), 1)) == .exists)
    }
    // A second opening of the directory sees the committed snapshot, and
    // nothing but its three files.
    let volume = try #require(LinuxSnapshotDirectory(path: path.path))
    let store = TvmmSnapshotStore(volume: volume)
    #expect(try FileManager.default.contentsOfDirectory(atPath: path.path).count == 3)
    let restored = machine.blank()
    #expect(succeeded(store.restore(identifier: 1, shape: restored.shape, target: restored.target)))
    #expect(restored.same(machine))

    // An increment either shares its parent through the file system's
    // clone, or is refused whole where the file system has none.
    let first = machine.blank()
    _ = first.target.writeMemory(0, machine.memory)
    machine.touch(page: 7, 30)
    let dirty = machine.dirty
    switch machine.capture(store, 2, parent: 1) {
    case .success:
      let second = machine.blank()
      #expect(succeeded(store.restore(identifier: 2, shape: second.shape, target: second.target)))
      #expect(second.same(machine))
      #expect(succeeded(store.remove(1)))
      let again = machine.blank()
      #expect(succeeded(store.restore(identifier: 2, shape: again.shape, target: again.target)))
      #expect(again.same(machine))
    case .failure(let error):
      #expect(error == .volume)
      #expect(machine.dirty == dirty)
      #expect(try FileManager.default.contentsOfDirectory(atPath: path.path).count == 3)
      let parent = machine.blank()
      #expect(succeeded(store.restore(identifier: 1, shape: parent.shape, target: parent.target)))
      #expect(parent.memory == first.memory)
    }
    #expect(volume.create("../escape") == false)
  }
#endif
