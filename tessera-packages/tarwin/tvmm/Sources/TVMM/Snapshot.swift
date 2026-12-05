// Snapshots of complete machine state on TRFS (Tarwin §24.4, decision
// VM-044). A snapshot is three files in the machine's snapshot directory:
// the guest memory image (file offset = offset into guest RAM), the stopped
// CPU and device state as a canonical state-frame stream, and a manifest
// written last, whose atomic rename is the commit. A machine with disks the
// guest can write has one more file for each: the disk's content at the
// same stopped instant (VM-047). A machine with virtio-pmem has one more
// file for that memory, which is machine memory rather than a disk (VM-069).
// An incremental snapshot
// starts as a TRFS clone of its parent's memory image and rewrites only the
// pages dirtied since; the clone shares every other extent, so no snapshot
// depends on another one continuing to exist.

/// The snapshot directory of one machine: the file operations tvmm needs
/// from TRFS. False or nil is a definite refusal with nothing changed,
/// except `write`, after which the file's content is undefined until the
/// snapshot is abandoned.
public protocol TvmmSnapshotVolume: AnyObject {
  /// A new empty file. Refused when the name exists.
  func create(_ name: String) -> Bool
  /// A TRFS clone of `source` under the new name `name`.
  func clone(_ source: String, as name: String) -> Bool
  /// Set the file's size; bytes never written read as zero.
  func resize(_ name: String, bytes: UInt64) -> Bool
  func write(_ name: String, offset: UInt64, _ bytes: [UInt8]) -> Bool
  /// Exactly `count` bytes, or nil when the range is not wholly in the file.
  func read(_ name: String, offset: UInt64, count: Int) -> [UInt8]?
  func size(_ name: String) -> UInt64?
  /// The file's content and size are durable on return.
  func synchronize(_ name: String) -> Bool
  /// Atomic and durable: `to` did not exist, and afterwards holds what
  /// `from` held, or the rename did not happen.
  func rename(_ from: String, to: String) -> Bool
  /// Removing a name that does not exist succeeds.
  func remove(_ name: String) -> Bool
}

public enum TvmmSnapshotError: Error, Equatable, Sendable {
  /// The request itself cannot describe a snapshot.
  case invalid
  /// A snapshot with this identifier is already committed.
  case exists
  /// No committed snapshot has this identifier.
  case missing
  /// The parent, or the machine being restored into, has another shape.
  case mismatch
  /// The machine is not stopped for a capture, or did not give its state.
  case machine
  /// The volume refused an operation.
  case volume
  /// A committed snapshot's bytes are not what was committed.
  case corrupt
  /// Cancellation was observed before the snapshot committed. Nothing of it
  /// was published, and the machine's checkpoint remains in its stopped phase.
  case cancelled
}

/// What a snapshot is a snapshot of.
public struct TvmmSnapshotShape: Equatable, Sendable {
  public let memoryBytes: UInt64
  public let pageShift: UInt8
  public let cpuCount: Int
  public let requiredDevices: UInt64
  /// The disks captured with the machine, one bit per disk index.
  public let disks: UInt64
  /// The processor features the machine was created with (the create
  /// word, §23.3): a guest carries on only on processors that still have
  /// what it found when it booted.
  public let cpuFeatures: UInt64

  public init?(
    memoryBytes: UInt64, pageShift: UInt8, cpuCount: Int, requiredDevices: UInt64,
    disks: UInt64 = 0, cpuFeatures: UInt64 = 0
  ) {
    self.cpuFeatures = cpuFeatures
    guard pageShift >= 12, pageShift <= 16, memoryBytes != 0,
      memoryBytes & (UInt64(1) << pageShift - 1) == 0, cpuCount > 0, cpuCount <= 512
    else { return nil }
    self.memoryBytes = memoryBytes
    self.pageShift = pageShift
    self.cpuCount = cpuCount
    self.requiredDevices = requiredDevices
    self.disks = disks
  }

  var pageBytes: Int { 1 << Int(pageShift) }
  public var pageCount: UInt64 { memoryBytes >> UInt64(pageShift) }
}

public struct TvmmSnapshotManifest: Equatable, Sendable {
  public let identifier: UInt64
  /// The snapshot this one was taken incrementally from, 0 for a full one.
  /// A record of origin only: the clone needs nothing from its parent.
  public let parent: UInt64
  public let shape: TvmmSnapshotShape
  public let stateBytes: UInt64
  public let stateDigest: [UInt8]

  static let byteCount = 128

  func encoded() -> [UInt8] {
    var bytes: [UInt8] = [0x54, 0x56, 0x53, 0x4e, 3, shape.pageShift]
    func put(_ value: UInt64, _ width: Int) {
      for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(8 * index))) }
    }
    put(UInt64(shape.cpuCount), 2)
    put(identifier, 8)
    put(parent, 8)
    put(shape.memoryBytes, 8)
    put(shape.requiredDevices, 8)
    put(stateBytes, 8)
    put(shape.disks, 8)
    put(shape.cpuFeatures, 8)
    bytes += stateDigest
    bytes += TPM2SHA256.hash(bytes)
    return bytes
  }

  static func decode(_ bytes: [UInt8]) -> TvmmSnapshotManifest? {
    guard bytes.count == byteCount, Array(bytes[0..<5]) == [0x54, 0x56, 0x53, 0x4e, 3],
      TPM2SHA256.hash(Array(bytes[0..<96])) == Array(bytes[96..<128])
    else { return nil }
    func word(_ offset: Int, _ width: Int) -> UInt64 {
      var value: UInt64 = 0
      for index in 0..<width { value |= UInt64(bytes[offset + index]) << UInt64(8 * index) }
      return value
    }
    guard
      let shape = TvmmSnapshotShape(
        memoryBytes: word(24, 8), pageShift: bytes[5], cpuCount: Int(word(6, 2)),
        requiredDevices: word(32, 8), disks: word(48, 8), cpuFeatures: word(56, 8)),
      word(8, 8) != 0, word(16, 8) != word(8, 8)
    else { return nil }
    return TvmmSnapshotManifest(
      identifier: word(8, 8), parent: word(16, 8), shape: shape, stateBytes: word(40, 8),
      stateDigest: Array(bytes[64..<96]))
  }
}

/// The source of one capture: a machine with every vCPU stopped, DMA
/// drained and inputs frozen.
public struct TvmmSnapshotSource {
  /// The bytes of `pageCount` guest pages from page `firstPage` of RAM.
  public var readMemory: (_ firstPage: UInt64, _ pageCount: Int) -> [UInt8]?
  public var cpuState: (Int) -> [UInt8]?
  public var deviceState: (Int) -> [UInt8]?
  /// Put what disk `index` holds into the volume as the new file `name`.
  public var captureDisk: (_ index: Int, _ name: String) -> Bool
  /// Put the persistent memory's bytes into the volume as the new file
  /// `name`. Called only for a machine whose shape has the pmem device.
  public var capturePersistentMemory: (_ name: String) -> Bool

  public init(
    readMemory: @escaping (UInt64, Int) -> [UInt8]?, cpuState: @escaping (Int) -> [UInt8]?,
    deviceState: @escaping (Int) -> [UInt8]?,
    captureDisk: @escaping (Int, String) -> Bool = { _, _ in false },
    capturePersistentMemory: @escaping (String) -> Bool = { _ in false }
  ) {
    self.readMemory = readMemory
    self.cpuState = cpuState
    self.deviceState = deviceState
    self.captureDisk = captureDisk
    self.capturePersistentMemory = capturePersistentMemory
  }
}

/// The machine a snapshot is restored into: created with the snapshot's
/// shape and never run.
public struct TvmmSnapshotTarget {
  public var writeMemory: (_ firstPage: UInt64, _ bytes: [UInt8]) -> Bool
  public var applyCpu: (_ index: Int, _ state: [UInt8]) -> Bool
  public var applyDevice: (_ index: Int, _ state: [UInt8]) -> Bool
  /// Make disk `index` hold what the volume's file `name` holds.
  public var applyDisk: (_ index: Int, _ name: String) -> Bool
  /// Make the persistent memory hold what the volume's file `name` holds.
  /// Called only for a machine whose shape has the pmem device.
  public var applyPersistentMemory: (_ name: String) -> Bool

  public init(
    writeMemory: @escaping (UInt64, [UInt8]) -> Bool,
    applyCpu: @escaping (Int, [UInt8]) -> Bool, applyDevice: @escaping (Int, [UInt8]) -> Bool,
    applyDisk: @escaping (Int, String) -> Bool = { _, _ in false },
    applyPersistentMemory: @escaping (String) -> Bool = { _ in false }
  ) {
    self.writeMemory = writeMemory
    self.applyCpu = applyCpu
    self.applyDevice = applyDevice
    self.applyDisk = applyDisk
    self.applyPersistentMemory = applyPersistentMemory
  }
}

public struct TvmmSnapshotStore {
  private let volume: any TvmmSnapshotVolume

  public init(volume: any TvmmSnapshotVolume) { self.volume = volume }

  private static func stem(_ identifier: UInt64) -> String {
    let digits = Array("0123456789abcdef")
    var name = ""
    for nibble in (0..<16).reversed() { name.append(digits[Int(identifier >> UInt64(4 * nibble) & 15)]) }
    return name
  }
  static func memoryName(_ identifier: UInt64) -> String { stem(identifier) + ".memory" }
  static func stateName(_ identifier: UInt64) -> String { stem(identifier) + ".state" }
  static func manifestName(_ identifier: UInt64) -> String { stem(identifier) + ".manifest" }
  private static func pendingName(_ identifier: UInt64) -> String { stem(identifier) + ".pending" }
  static func diskName(_ identifier: UInt64, _ index: Int) -> String {
    stem(identifier) + ".disk" + String(index)
  }
  static func persistentMemoryName(_ identifier: UInt64) -> String {
    stem(identifier) + ".pmem"
  }
  /// The fixed PCI slot of the virtio-pmem flush device in tvmm's machine
  /// shape (VM-068). Its presence in `requiredDevices` is what makes the
  /// memory file part of the snapshot format.
  private static let persistentMemoryBit = UInt64(1) << UInt64(VirtioPmem.fixedPCISlot)
  /// The set bits of a disk mask, lowest first.
  private static func each(_ disks: UInt64, _ body: (Int) -> Bool) -> Bool {
    var bits = disks
    while bits != 0 {
      guard body(bits.trailingZeroBitCount) else { return false }
      bits &= bits - 1
    }
    return true
  }

  /// Whether one page of a chunk is all zero, a word at a time: page sizes
  /// are multiples of eight bytes.
  private static func zero(_ bytes: [UInt8], page: Int, shift: Int) -> Bool {
    bytes.withUnsafeBytes { raw in
      var offset = page << shift
      let end = offset + 1 << shift
      while offset < end {
        if raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self) != 0 { return false }
        offset += 8
      }
      return true
    }
  }

  /// The manifest of a committed snapshot.
  public func manifest(_ identifier: UInt64) -> Result<TvmmSnapshotManifest, TvmmSnapshotError> {
    guard identifier != 0, volume.size(Self.manifestName(identifier)) != nil else {
      return .failure(.missing)
    }
    guard
      let bytes = volume.read(
        Self.manifestName(identifier), offset: 0, count: TvmmSnapshotManifest.byteCount),
      volume.size(Self.manifestName(identifier)) == UInt64(TvmmSnapshotManifest.byteCount),
      let manifest = TvmmSnapshotManifest.decode(bytes), manifest.identifier == identifier
    else { return .failure(.corrupt) }
    return .success(manifest)
  }

  private func abandon(_ identifier: UInt64, disks: UInt64) {
    _ = volume.remove(Self.pendingName(identifier))
    _ = Self.each(disks) { volume.remove(Self.diskName(identifier, $0)) }
    _ = volume.remove(Self.persistentMemoryName(identifier))
    _ = volume.remove(Self.stateName(identifier))
    _ = volume.remove(Self.memoryName(identifier))
  }

  /// Capture the stopped machine as snapshot `identifier`. `checkpoint` is
  /// the machine's transfer in its stopped phase, for this identifier as
  /// epoch; it is captured when this returns success and untouched in
  /// phase otherwise. With `parent`, `dirty` is the machine's dirty bitmap
  /// since that snapshot was captured (one bit per page of RAM) and only
  /// those pages are written; without one, `dirty` is nil and all of RAM
  /// is written. A failure leaves no snapshot and no files.
  ///
  /// `cancellation` is consulted before the first file mutation and then at
  /// bounded memory, state and file boundaries. When it answers true before
  /// the manifest's atomic rename the capture fails as `.cancelled`, every
  /// staged file is removed and the checkpoint remains stopped; after the
  /// rename the snapshot has committed and cancellation is too late. The
  /// closure is called synchronously, so a cancel request from another
  /// thread needs the caller's own thread-safe token.
  public func capture(
    identifier: UInt64, shape: TvmmSnapshotShape, parent: UInt64 = 0, dirty: [UInt64]? = nil,
    checkpoint: inout Checkpoint, source: TvmmSnapshotSource,
    cancellation: () -> Bool = { false }
  ) -> Result<TvmmSnapshotManifest, TvmmSnapshotError> {
    guard identifier != 0, identifier != parent, (parent == 0) == (dirty == nil) else {
      return .failure(.invalid)
    }
    guard checkpoint.phase == .stopped, checkpoint.epoch == identifier,
      checkpoint.requiredCpus == UInt64(shape.cpuCount),
      checkpoint.requiredDevices == shape.requiredDevices, checkpoint.nextCpu == 0,
      checkpoint.savedDevices == 0
    else { return .failure(.machine) }
    guard volume.size(Self.manifestName(identifier)) == nil else { return .failure(.exists) }

    var runs: MigrationDirtyRunIterator?
    if let dirty {
      switch manifest(parent) {
      case .failure(let error): return .failure(error)
      case .success(let found):
        guard found.shape.memoryBytes == shape.memoryBytes, found.shape.pageShift == shape.pageShift
        else { return .failure(.mismatch) }
      }
      guard
        let iterator = MigrationDirtyRunIterator(
          words: dirty, firstPage: 0, pageCount: shape.pageCount, pageShift: shape.pageShift)
      else { return .failure(.invalid) }
      runs = iterator
    }

    // Validation is synchronous, but cancellation precedes the first file
    // mutation: an already-cancelled capture neither publishes nor removes.
    guard !cancellation() else { return .failure(.cancelled) }
    // Whatever an earlier attempt at this identifier left is not a snapshot,
    // whichever disks that attempt was of.
    abandon(identifier, disks: .max)
    var staged = checkpoint
    let result = write(
      identifier: identifier, shape: shape, parent: parent, runs: &runs, checkpoint: &staged,
      source: source, cancellation: cancellation)
    switch result {
    case .success: checkpoint = staged
    case .failure: abandon(identifier, disks: shape.disks)
    }
    return result
  }

  private func write(
    identifier: UInt64, shape: TvmmSnapshotShape, parent: UInt64,
    runs: inout MigrationDirtyRunIterator?, checkpoint: inout Checkpoint,
    source: TvmmSnapshotSource, cancellation: () -> Bool
  ) -> Result<TvmmSnapshotManifest, TvmmSnapshotError> {
    // Every required device must have a stopped-state record at all,
    // before one byte of the machine is written: the machine is stopped
    // for the whole capture, so a device that has none now (a session or
    // operation of it is live state no record carries) would still have
    // none at emission, and finding out here keeps a refused capture
    // from writing and abandoning the memory image first. The records
    // are read again at emission; stopped, they are the same.
    for slot in 0..<64 where shape.requiredDevices & UInt64(1) << UInt64(slot) != 0 {
      guard source.deviceState(slot) != nil else { return .failure(.machine) }
    }
    let memory = Self.memoryName(identifier)
    let page = UInt64(shape.pageShift)
    if runs != nil {
      guard volume.clone(Self.memoryName(parent), as: memory) else { return .failure(.volume) }
      while let run = runs?.nextRun() {
        guard !cancellation() else { return .failure(.cancelled) }
        guard let bytes = source.readMemory(run.firstPage, Int(run.pageCount)),
          bytes.count == Int(run.pageCount) << Int(page)
        else { return .failure(.machine) }
        guard !cancellation() else { return .failure(.cancelled) }
        guard volume.write(memory, offset: run.firstPage << page, bytes) else {
          return .failure(.volume)
        }
      }
    } else {
      guard volume.create(memory), volume.resize(memory, bytes: shape.memoryBytes) else {
        return .failure(.volume)
      }
      // Pages that are zero stay holes of the image.
      let chunkPages = max(1, Int(MigrationWireLimit.bytes) >> Int(page))
      var first: UInt64 = 0
      while first < shape.pageCount {
        guard !cancellation() else { return .failure(.cancelled) }
        let count = Int(min(UInt64(chunkPages), shape.pageCount - first))
        guard let bytes = source.readMemory(first, count), bytes.count == count << Int(page)
        else { return .failure(.machine) }
        var index = 0
        while index < count {
          var end = index
          while end < count, !Self.zero(bytes, page: end, shift: Int(page)) { end += 1 }
          if end > index {
            guard !cancellation() else { return .failure(.cancelled) }
            guard
              volume.write(
                memory, offset: (first + UInt64(index)) << page,
                Array(bytes[(index << Int(page))..<(end << Int(page))]))
            else { return .failure(.volume) }
          }
          index = end + 1
        }
        first += UInt64(count)
      }
    }
    guard !cancellation() else { return .failure(.cancelled) }
    guard volume.synchronize(memory) else { return .failure(.volume) }

    guard !cancellation() else { return .failure(.cancelled) }
    let state = Self.stateName(identifier)
    guard volume.create(state) else { return .failure(.volume) }
    var digest = TPM2SHA256()
    var offset: UInt64 = 0
    var volumeFailed = false
    var cancelHit = false
    var staged = checkpoint
    let emitted = emitMigrationStateFrames(
      epoch: identifier, firstSequence: 0, cpuCount: shape.cpuCount,
      requiredDevices: shape.requiredDevices, cpuState: source.cpuState,
      deviceState: source.deviceState
    ) { frame, bytes in
      guard !cancellation() else {
        cancelHit = true
        return false
      }
      switch frame.content {
      case .cpu(let index, _): guard staged.cpuSaved(UInt64(index)) else { return false }
      case .device(let index, _):
        guard staged.devicesSaved(UInt64(1) << UInt64(index)) else { return false }
      case .finish: break
      }
      guard volume.write(state, offset: offset, bytes) else {
        volumeFailed = true
        return false
      }
      digest.add(bytes)
      offset += UInt64(bytes.count)
      return true
    }
    guard emitted else {
      return .failure(cancelHit ? .cancelled : (volumeFailed ? .volume : .machine))
    }
    guard !cancellation() else { return .failure(.cancelled) }
    guard volume.synchronize(state) else { return .failure(.volume) }

    // The disks, as they are at the instant the memory and state are of.
    var diskFailure: TvmmSnapshotError?
    let disksTaken = Self.each(shape.disks) { index in
      guard !cancellation() else {
        diskFailure = .cancelled
        return false
      }
      let name = Self.diskName(identifier, index)
      guard source.captureDisk(index, name) else {
        diskFailure = .machine
        return false
      }
      guard !cancellation() else {
        diskFailure = .cancelled
        return false
      }
      guard volume.size(name) != nil, volume.synchronize(name) else {
        diskFailure = .volume
        return false
      }
      return true
    }
    guard disksTaken else { return .failure(diskFailure ?? .volume) }

    // Persistent memory is memory, not a disk, but it is outside the RAM
    // image and has the same stopped-instant capture boundary (VM-069).
    if shape.requiredDevices & Self.persistentMemoryBit != 0 {
      guard !cancellation() else { return .failure(.cancelled) }
      let name = Self.persistentMemoryName(identifier)
      guard source.capturePersistentMemory(name) else { return .failure(.machine) }
      guard !cancellation() else { return .failure(.cancelled) }
      guard volume.size(name) != nil, volume.synchronize(name) else { return .failure(.volume) }
    }

    guard !cancellation() else { return .failure(.cancelled) }
    let manifest = TvmmSnapshotManifest(
      identifier: identifier, parent: parent, shape: shape, stateBytes: offset,
      stateDigest: digest.finish())
    let pending = Self.pendingName(identifier)
    guard volume.create(pending), volume.write(pending, offset: 0, manifest.encoded()),
      volume.synchronize(pending)
    else { return .failure(.volume) }
    // This is the last cancellation point: the rename is the commit. A cancel
    // request that arrives after it has a committed snapshot as its answer.
    guard !cancellation() else { return .failure(.cancelled) }
    // The memory image holds the final dirty pages, the state stream every
    // CPU, controller and timer, and both are durable: sealing may only
    // refuse a machine that did not give all of its state.
    var sealed = staged
    guard sealed.seal(true, true, true) else { return .failure(.machine) }
    guard volume.rename(pending, to: Self.manifestName(identifier)) else {
      return .failure(.volume)
    }
    checkpoint = sealed
    return .success(manifest)
  }

  /// Walk the state stream of a committed snapshot, checked against its
  /// manifest. Nothing reaches `apply` from a stream that is not whole.
  private func state(
    _ manifest: TvmmSnapshotManifest, apply: ((MigrationStateFrameContent) -> Bool)?
  ) -> TvmmSnapshotError? {
    let name = Self.stateName(manifest.identifier)
    guard volume.size(name) == manifest.stateBytes else { return .corrupt }
    guard
      var receiver = MigrationStateReceiver(
        epoch: manifest.identifier, cpuCount: manifest.shape.cpuCount,
        requiredDevices: manifest.shape.requiredDevices)
    else { return .corrupt }
    var digest = TPM2SHA256()
    var offset: UInt64 = 0
    let window = 36 + Int(MigrationStateWireLimit.payloadBytes)
    var refused = false
    while offset < manifest.stateBytes {
      let count = Int(min(UInt64(window), manifest.stateBytes - offset))
      guard let bytes = volume.read(name, offset: offset, count: count),
        case .success(let decoded) = decodeMigrationStateFrame(bytes)
      else { return .corrupt }
      let accepted = receiver.accept(decoded.frame) { content in
        guard let apply else { return true }
        if !apply(content) { refused = true }
        return !refused
      }
      if refused { return .machine }
      guard accepted else { return .corrupt }
      digest.add(Array(bytes[0..<decoded.consumed]))
      offset += UInt64(decoded.consumed)
    }
    guard receiver.finished, digest.finish() == manifest.stateDigest else { return .corrupt }
    return nil
  }

  /// Restore snapshot `identifier` into a machine of shape `shape` that
  /// has not run. The snapshot is verified whole before the machine is
  /// touched; a failure after that leaves a machine that must be discarded.
  public func restore(
    identifier: UInt64, shape: TvmmSnapshotShape, target: TvmmSnapshotTarget
  ) -> Result<TvmmSnapshotManifest, TvmmSnapshotError> {
    let found: TvmmSnapshotManifest
    switch manifest(identifier) {
    case .failure(let error): return .failure(error)
    case .success(let manifest): found = manifest
    }
    guard found.shape == shape else { return .failure(.mismatch) }
    let memory = Self.memoryName(identifier)
    guard volume.size(memory) == shape.memoryBytes else { return .failure(.corrupt) }
    guard Self.each(found.shape.disks, { volume.size(Self.diskName(identifier, $0)) != nil })
    else { return .failure(.corrupt) }
    let hasPersistentMemory = found.shape.requiredDevices & Self.persistentMemoryBit != 0
    if hasPersistentMemory {
      guard volume.size(Self.persistentMemoryName(identifier)) != nil else { return .failure(.corrupt) }
    }
    if let error = state(found, apply: nil) { return .failure(error) }

    let chunk = UInt64(max(shape.pageBytes, Int(MigrationWireLimit.bytes)))
    var offset: UInt64 = 0
    while offset < shape.memoryBytes {
      let count = Int(min(chunk, shape.memoryBytes - offset))
      guard let bytes = volume.read(memory, offset: offset, count: count) else {
        return .failure(.volume)
      }
      guard target.writeMemory(offset >> UInt64(shape.pageShift), bytes) else {
        return .failure(.machine)
      }
      offset += UInt64(count)
    }
    // The memory is in place before any restored device state can make
    // its flush queue live again.
    if hasPersistentMemory {
      guard target.applyPersistentMemory(Self.persistentMemoryName(identifier)) else {
        return .failure(.machine)
      }
    }
    let error = state(found) { content in
      switch content {
      case .cpu(let index, let payload): return target.applyCpu(Int(index), payload)
      case .device(let index, let payload): return target.applyDevice(Int(index), payload)
      case .finish: return true
      }
    }
    if let error { return .failure(error) }
    guard Self.each(found.shape.disks, { target.applyDisk($0, Self.diskName(identifier, $0)) })
    else { return .failure(.machine) }
    return .success(found)
  }

  /// Delete a snapshot. The manifest goes first, so a deletion that stops
  /// part way leaves no snapshot rather than a damaged one. Snapshots
  /// taken from this one keep every byte: their images are clones.
  public func remove(_ identifier: UInt64) -> Result<Void, TvmmSnapshotError> {
    guard identifier != 0, volume.size(Self.manifestName(identifier)) != nil else {
      return .failure(.missing)
    }
    // What the manifest names is what is removed; under one that cannot be
    // read, every disk file there could be.
    var disks = UInt64.max
    if case .success(let found) = manifest(identifier) { disks = found.shape.disks }
    guard volume.remove(Self.manifestName(identifier)) else { return .failure(.volume) }
    abandon(identifier, disks: disks)
    return .success(())
  }
}
