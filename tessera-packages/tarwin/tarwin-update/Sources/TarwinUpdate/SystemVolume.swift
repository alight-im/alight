import TarwinBoot

// The slots' TRFS system volumes as the update path writes them (Tarwin
// §29.1, TRFS 1 "Publication"). Each slot has its own volume. Installing a
// train appends the delta's sectors after the published snapshot, makes them
// durable, and only then publishes them by writing the other anchor. Until
// that anchor is durable the volume still mounts its old snapshot, so an
// interruption anywhere costs nothing but a retry (decision UP-018).

/// 4096-byte sectors of one partition, above the trusted storage transform.
/// The requirements are those of TRFS's own media boundary, so a type that
/// serves a TRFS volume serves this unchanged. A completed `flush` means
/// every earlier write is on stable storage.
public protocol SectorMedia {
  var blocks: UInt64 { get }
  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool
  func flush() -> Bool
}

/// What a TRFS volume's selected anchor publishes.
public struct SystemVolumeState: Equatable, Sendable {
  public var generation: UInt64
  /// First unused sector.
  public var tail: UInt64
  /// Sector of the head record; zero for an empty volume.
  public var head: UInt64
  /// Hash of the head record; zero for an empty volume.
  public var root: Digest256
}

private func sectorIsZero(_ page: UnsafeRawBufferPointer, _ from: Int, _ to: Int) -> Bool {
  var any: UInt8 = 0
  for i in from..<to { any |= page[i] }
  return any == 0
}

/// Select a volume's published snapshot by TRFS's mount rule: read both
/// anchors, ignore blank and torn ones, refuse a volume with an I/O failure,
/// a well-hashed but malformed anchor or a high-water mark that moved
/// backward, and take the highest generation. `scratch` is 4096 bytes.
public func systemVolumeState<M: SectorMedia>(
  _ media: borrowing M, scratch: UnsafeMutableRawBufferPointer
) -> SystemVolumeState? {
  guard scratch.count == systemSectorBytes, media.blocks >= 4 else { return nil }
  let page = UnsafeRawBufferPointer(scratch)
  var selected: SystemVolumeState?
  for slot in UInt64(0)...1 {
    guard media.read(slot, into: scratch) else { return nil }
    if sectorIsZero(page, 0, systemSectorBytes) { continue }
    guard
      SHA256.hash(UnsafeRawBufferPointer(rebasing: page[0..<4064])) == Digest256(page, at: 4064)
    else { continue }
    let found = SystemVolumeState(
      generation: littleWord(page, at: 8, count: 8), tail: littleWord(page, at: 16, count: 8),
      head: littleWord(page, at: 32, count: 8), root: Digest256(page, at: 40))
    let empty = found.head == 0 && found.root.isZero
    guard littleWord(page, at: 0, count: 8) == 0x0001_0000_5346_5254,
      littleWord(page, at: 24, count: 8) == media.blocks, sectorIsZero(page, 72, 4064),
      found.generation != 0, found.generation & 1 == slot, found.tail >= 2,
      found.tail <= media.blocks,
      empty || (found.head >= 2 && found.head < found.tail && !found.root.isZero)
    else { return nil }
    if let other = selected {
      let higher = found.generation > other.generation ? found : other
      let lower = found.generation > other.generation ? other : found
      guard higher.tail >= lower.tail else { return nil }
      selected = higher
    } else {
      selected = found
    }
  }
  guard let state = selected else { return nil }
  if state.head != 0 {
    // The head is authenticated before anything is built on it.
    guard media.read(state.head, into: scratch), SHA256.hash(page) == state.root else {
      return nil
    }
  }
  return state
}

/// The two slots' system volumes. The caller serializes access and owns the
/// 4096-byte scratch page for as long as this value lives.
public struct TrfsSlotVolumes<M: SectorMedia>: SystemSnapshotStore {
  let a: M
  let b: M
  let scratch: UnsafeMutableRawBufferPointer
  var slot: BootSlot = .a
  var extent: SystemDeltaExtent?
  var generation: UInt64 = 0
  var sealed = false

  public init?(a: M, b: M, scratch: UnsafeMutableRawBufferPointer) {
    guard scratch.count == systemSectorBytes, scratch.baseAddress != nil else { return nil }
    self.a = a
    self.b = b
    self.scratch = scratch
  }

  /// The published snapshot of `slot`'s volume; nil when it has none that
  /// TRFS would mount.
  public func state(of slot: BootSlot) -> SystemVolumeState? {
    systemVolumeState(slot == .a ? a : b, scratch: scratch)
  }

  public mutating func publishedRoot(of slot: BootSlot) -> Digest256? { state(of: slot)?.root }

  public mutating func begin(slot: BootSlot, extent: SystemDeltaExtent) -> SystemSnapshotStart {
    self.extent = nil
    sealed = false
    let media = slot == .a ? a : b
    guard extent.valid, let state = systemVolumeState(media, scratch: scratch) else {
      return .unavailable
    }
    if state.root == extent.targetRoot && state.head == extent.targetHead
      && state.tail == extent.targetTail
    {
      // An earlier attempt may have written this anchor without learning
      // that it is durable; nothing is built on it until it is.
      return media.flush() ? .present : .unavailable
    }
    // The same sectors must land at the same indices as where they were
    // built, or the records' references would not resolve.
    guard state.root == extent.baseRoot, state.tail == extent.baseTail,
      extent.targetTail <= media.blocks, state.generation < .max
    else { return .unavailable }
    self.slot = slot
    self.extent = extent
    generation = state.generation
    return .append
  }

  public mutating func write(sector: UInt64, _ bytes: UnsafeRawBufferPointer) -> Bool {
    guard let extent, !sealed, sector >= extent.baseTail, sector < extent.targetTail,
      bytes.count == systemSectorBytes
    else { return false }
    return (slot == .a ? a : b).write(sector, from: bytes)
  }

  public mutating func seal() -> Digest256? {
    guard let extent, !sealed else { return nil }
    let media = slot == .a ? a : b
    guard media.flush(), media.read(extent.targetHead, into: scratch) else { return nil }
    sealed = true
    return SHA256.hash(UnsafeRawBufferPointer(scratch))
  }

  public mutating func publish() -> Bool {
    guard let extent, sealed else { return false }
    let media = slot == .a ? a : b
    let next = generation + 1
    for i in 0..<systemSectorBytes { scratch[i] = 0 }
    putLittle(scratch, at: 0, count: 8, value: 0x0001_0000_5346_5254)
    putLittle(scratch, at: 8, count: 8, value: next)
    putLittle(scratch, at: 16, count: 8, value: extent.targetTail)
    putLittle(scratch, at: 24, count: 8, value: media.blocks)
    putLittle(scratch, at: 32, count: 8, value: extent.targetHead)
    extent.targetRoot.write(into: scratch, at: 40)
    SHA256.hash(UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(scratch)[0..<4064]))
      .write(into: scratch, at: 4064)
    self.extent = nil
    sealed = false
    guard media.write(next & 1, from: UnsafeRawBufferPointer(scratch)), media.flush() else {
      return false
    }
    // What a mount will select is what was meant, read back from the media.
    guard let state = systemVolumeState(media, scratch: scratch) else { return false }
    return state.generation == next && state.root == extent.targetRoot
      && state.head == extent.targetHead && state.tail == extent.targetTail
  }

  public mutating func discard() {
    extent = nil
    sealed = false
  }
}

extension TrfsSlotVolumes: SystemVolumeFormatter {
  /// Make `slot`'s volume a formatted, empty TRFS volume, whatever it held.
  ///
  /// Anchor sector 0 is blanked and flushed, then sector 1 receives the
  /// anchor of an empty volume at generation 1 and is flushed. Between the
  /// two the volume shows what sector 1 alone held or nothing mountable,
  /// never a mixture, and repeating the call from any cut point ends in the
  /// same volume. Sectors after the anchors are left as they are: nothing
  /// names them, and an installation overwrites the ones it publishes.
  public mutating func format(slot: BootSlot) -> Bool {
    extent = nil
    sealed = false
    let media = slot == .a ? a : b
    guard media.blocks >= 4 else { return false }
    for i in 0..<systemSectorBytes { scratch[i] = 0 }
    guard media.write(0, from: UnsafeRawBufferPointer(scratch)), media.flush() else {
      return false
    }
    putLittle(scratch, at: 0, count: 8, value: 0x0001_0000_5346_5254)
    putLittle(scratch, at: 8, count: 8, value: 1)
    putLittle(scratch, at: 16, count: 8, value: 2)
    putLittle(scratch, at: 24, count: 8, value: media.blocks)
    SHA256.hash(UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(scratch)[0..<4064]))
      .write(into: scratch, at: 4064)
    guard media.write(1, from: UnsafeRawBufferPointer(scratch)), media.flush(),
      let state = systemVolumeState(media, scratch: scratch)
    else { return false }
    return state.generation == 1 && state.tail == 2 && state.head == 0 && state.root.isZero
  }
}

extension TrfsSlotVolumes: SystemVolumeInspector {
  public mutating func holds(slot: BootSlot, sector: UInt64, _ bytes: UnsafeRawBufferPointer)
    -> Bool
  {
    let media = slot == .a ? a : b
    guard bytes.count == systemSectorBytes, sector < media.blocks, media.read(sector, into: scratch)
    else { return false }
    var difference: UInt64 = 0
    var at = 0
    while at < systemSectorBytes {
      difference |=
        scratch.loadUnaligned(fromByteOffset: at, as: UInt64.self)
        ^ bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self)
      at += 8
    }
    return difference == 0
  }
}

/// The delta that takes a volume holding `base`'s snapshot to `target`'s.
/// Nil unless both volumes are mountable and `target` extends `base`.
public func systemDeltaExtent<B: SectorMedia, T: SectorMedia>(
  base: borrowing B, target: borrowing T, scratch: UnsafeMutableRawBufferPointer
) -> SystemDeltaExtent? {
  guard let from = systemVolumeState(base, scratch: scratch),
    let to = systemVolumeState(target, scratch: scratch)
  else { return nil }
  let extent = SystemDeltaExtent(
    baseRoot: from.root, baseTail: from.tail, targetRoot: to.root, targetHead: to.head,
    targetTail: to.tail)
  return extent.valid ? extent : nil
}

/// The release pipeline's packer: write the delta from `base`'s snapshot to
/// `target`'s into `output`, which is exactly `extent.byteCount` bytes.
///
/// `target` must be `base` with sectors appended: every sector the base
/// holds is compared, because a delta applied over different sectors would
/// publish a root whose records point at the wrong data. `scratch` is two
/// sectors.
public func packSystemDelta<B: SectorMedia, T: SectorMedia>(
  base: borrowing B, target: borrowing T, scratch: UnsafeMutableRawBufferPointer,
  output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard scratch.count == 2 * systemSectorBytes else { return false }
  let first = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<systemSectorBytes])
  let second = UnsafeMutableRawBufferPointer(rebasing: scratch[systemSectorBytes...])
  guard let extent = systemDeltaExtent(base: base, target: target, scratch: first),
    var writer = SystemDeltaWriter(output: output, extent: extent)
  else { return false }
  var sector: UInt64 = 2
  while sector < extent.baseTail {
    guard base.read(sector, into: first), target.read(sector, into: second) else { return false }
    var difference: UInt8 = 0
    for i in 0..<systemSectorBytes { difference |= first[i] ^ second[i] }
    guard difference == 0 else { return false }
    sector += 1
  }
  while let slot = writer.nextSector() {
    guard target.read(writer.next - 1, into: slot) else { return false }
  }
  return writer.finish()
}
