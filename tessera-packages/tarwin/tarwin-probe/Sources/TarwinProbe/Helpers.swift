import Synchronization

// §27.2 rule 4: the helper functions a probe may call (decision PR-035), on
// the kernel side. A probe image is position independent and carries no
// relocation: each helper call in it goes through a stub that jumps to the
// address in one slot of the helper vector, a read-only page the kernel maps
// directly below the image's text (PR-039). The helpers act on the frame of
// the hit that is running on this CPU: the attachment's pinned maps, the CPU
// and the packet.

/// The helpers, in helper-vector slot order.
public enum ProbeHelper: UInt64, Sendable {
  case mapLoad = 0
  case mapStore = 1
  case hashLookup = 2
  case hashInsert = 3
  case hashErase = 4
  case ringEmit = 5
  case packetRead = 6
  /// The wide form of ring emission, carrying up to thirty-two words so one
  /// atomic record can be as large as the 256-byte ring maximum.
  case ringEmitWide = 7
}

// The list of helpers is an array, which the kernel image cannot hold; the
// kernel reaches a helper by its slot number, the linker by walking the list.
#if !hasFeature(Embedded)
extension ProbeHelper: CaseIterable {}
#endif

/// The helper vector: one page mapped read-only at the image's address zero,
/// so its last byte is directly below the text load at 0x1000. Slot `n` is
/// the 64-bit address of helper `n`'s kernel entry. Slot `guardSlot` holds
/// the kernel's stack-protector guard value itself — not its address — and
/// slot `failureSlot` the kernel's nonreturning stack-protector failure
/// entry. The compiler's frame checks load the guard through the first and,
/// on mismatch, reach the second through the linker's failure stub. The rest
/// of the page is zero.
public enum ProbeHelperVector {
  public static let pageBytes: UInt64 = 0x1000
  public static let slotBytes: UInt64 = 8
  public static let slots: UInt64 = 8
  public static let guardSlot: UInt64 = 8
  public static let failureSlot: UInt64 = 9

  /// Distance from the first byte of the text back to slot `helper`.
  public static func distanceBelowText(_ helper: ProbeHelper) -> UInt64 {
    distanceBelowText(slot: helper.rawValue)
  }

  /// Distance from the first byte of the text back to vector slot `slot`.
  public static func distanceBelowText(slot: UInt64) -> UInt64 {
    pageBytes - slot * slotBytes
  }

  /// Fill the vector page before it is mapped read-only. `entry` gives each
  /// helper's kernel entry address; zero helper and failure entries are
  /// refused, so a probe can never jump to address zero through a slot. The
  /// guard must have the kernel stack protector's shape: nonzero, with its
  /// lowest-addressed byte zero. It is copied once while the vector is still
  /// writable and then frozen with the helper entries.
  public static func fill(
    _ page: UnsafeMutableRawBufferPointer,
    stackGuard: UInt64,
    stackFailure: UInt64,
    entry: (ProbeHelper) -> UInt64
  ) -> Bool {
    guard UInt64(page.count) == pageBytes, stackGuard != 0, stackGuard & 0xff == 0,
      stackFailure != 0
    else { return false }
    var slot: UInt64 = 0
    while slot < slots {
      guard let helper = ProbeHelper(rawValue: slot), entry(helper) != 0 else { return false }
      slot += 1
    }
    for index in page.indices { page[index] = 0 }
    func put(_ slot: UInt64, _ value: UInt64) {
      var byte: UInt64 = 0
      while byte < slotBytes {
        page[Int(slot * slotBytes + byte)] = UInt8((value >> (byte * 8)) & 255)
        byte += 1
      }
    }
    slot = 0
    while slot < slots {
      guard let helper = ProbeHelper(rawValue: slot) else { return false }
      put(slot, entry(helper))
      slot += 1
    }
    put(guardSlot, stackGuard)
    put(failureSlot, stackFailure)
    return true
  }
}

/// Serializes helper calls on one map object. The word is zero when free and
/// the holder's CPU plus one otherwise, so a hit that interrupted a holder on
/// its own CPU is told apart from a holder on another CPU.
public struct ProbeMapLock: ~Copyable, Sendable {
  /// Attempts before a waiter gives up. A holder runs one bounded map
  /// operation, so a waiter that reaches this has found a stuck holder.
  public static let attempts: UInt64 = 1 << 16

  @usableFromInline let holder = Atomic<UInt64>(0)

  public init() {}

  /// True when the lock was taken. False when this CPU already holds it (the
  /// caller interrupted a helper on the same map) or the holder never left.
  @usableFromInline @inline(__always)
  borrowing func acquire(cpu: UInt64) -> Bool {
    var attempt: UInt64 = 0
    while attempt < Self.attempts {
      let (taken, seen) = holder.compareExchange(
        expected: 0, desired: cpu &+ 1, ordering: .acquiring)
      if taken { return true }
      if seen == cpu &+ 1 { return false }
      attempt += 1
    }
    return false
  }

  @usableFromInline @inline(__always)
  borrowing func release() { holder.store(0, ordering: .releasing) }
}

/// One pinned map object as a helper reaches it. The pointers name the map
/// object's own fixed storage, which the attachment's pin keeps alive.
public enum ProbeBoundMap {
  /// An array or per-CPU array.
  case elements(UnsafeMutablePointer<ProbeElementMap>)
  /// A hash table with the key of its keyed hash, chosen at creation.
  case hash(UnsafeMutablePointer<ProbeHashMap>, key: (UInt64, UInt64))
  /// A ring with its two shared cursors: the head the kernel publishes and
  /// the tail the consumer releases.
  case ring(
    UnsafeMutablePointer<ProbeRingMap>, head: UnsafePointer<Atomic<UInt64>>,
    tail: UnsafePointer<Atomic<UInt64>>)
}

public struct ProbeMapBinding {
  public let map: ProbeBoundMap
  public let lock: UnsafePointer<ProbeMapLock>

  public init(map: ProbeBoundMap, lock: UnsafePointer<ProbeMapLock>) {
    self.map = map
    self.lock = lock
  }
}

/// SipHash-1-3 of one word. The key is private to the map object, so a probe
/// (or whoever feeds it keys) cannot aim keys at one collision window.
@inlinable
public func probeKeyedHash(_ word: UInt64, key: (UInt64, UInt64)) -> UInt64 {
  var state = (
    key.0 ^ 0x736f_6d65_7073_6575, key.1 ^ 0x646f_7261_6e64_6f6d,
    key.0 ^ 0x6c79_6765_6e65_7261, key.1 ^ 0x7465_6462_7974_6573
  )
  state.3 ^= word
  probeKeyedHashRound(&state)
  state.0 ^= word
  let length: UInt64 = 8 << 56
  state.3 ^= length
  probeKeyedHashRound(&state)
  state.0 ^= length
  state.2 ^= 0xff
  probeKeyedHashRound(&state)
  probeKeyedHashRound(&state)
  probeKeyedHashRound(&state)
  return state.0 ^ state.1 ^ state.2 ^ state.3
}

/// One SipRound over the four state words.
@inlinable @inline(__always)
func probeKeyedHashRound(_ v: inout (UInt64, UInt64, UInt64, UInt64)) {
  @inline(__always) func rotate(_ value: UInt64, _ by: UInt64) -> UInt64 {
    (value << by) | (value >> (64 - by))
  }
  v.0 = v.0 &+ v.1
  v.1 = rotate(v.1, 13) ^ v.0
  v.0 = rotate(v.0, 32)
  v.2 = v.2 &+ v.3
  v.3 = rotate(v.3, 16) ^ v.2
  v.0 = v.0 &+ v.3
  v.3 = rotate(v.3, 21) ^ v.0
  v.2 = v.2 &+ v.1
  v.1 = rotate(v.1, 17) ^ v.2
  v.2 = rotate(v.2, 32)
}

/// The packet of one packet- or endpoint-filter hit, borrowed for the hit and
/// never kept. A site that holds the packet as contiguous bytes hands over
/// the bytes; a site whose owner gives only bounded reads (the network
/// worker's filter context) hands over the owner and its read function. A
/// read is `width` (1, 2, 4 or 8) bytes at `index`, big-endian, and misses
/// when the range is not inside the packet (section 27.2 rule 3: a probe
/// reaches memory only through bounds-checked helpers).
public struct ProbePacket {
  /// Read `width` bytes at `index` of the packet `owner` holds into the last
  /// argument; false when the range is not inside the packet.
  public typealias Reader =
    @convention(c) (UnsafeRawPointer, UInt64, UInt64, UnsafeMutablePointer<UInt64>) -> Bool

  @usableFromInline let bytes: UnsafeRawBufferPointer
  @usableFromInline let owner: UnsafeRawPointer?
  @usableFromInline let reader: Reader?

  /// No packet: every read misses.
  @inlinable
  public static var none: ProbePacket {
    ProbePacket(bytes: UnsafeRawBufferPointer(start: nil, count: 0))
  }

  @inlinable
  public init(bytes: UnsafeRawBufferPointer) {
    self.bytes = bytes
    owner = nil
    reader = nil
  }

  /// `owner` must stay valid, and its packet unchanged, until the hit ends.
  @inlinable
  public init(owner: UnsafeRawPointer, reader: Reader) {
    bytes = UnsafeRawBufferPointer(start: nil, count: 0)
    self.owner = owner
    self.reader = reader
  }

  @inlinable @inline(__always)
  public func read(at index: UInt64, width: UInt64) -> UInt64? {
    guard width == 1 || width == 2 || width == 4 || width == 8 else { return nil }
    if let owner, let reader {
      var value: UInt64 = 0
      return reader(owner, index, width, &value) ? value : nil
    }
    let bytes = bytes
    return probePacketRead(
      at: index, width: width, packetBytes: UInt64(bytes.count), read: { bytes[Int($0)] })
  }
}

/// What the helpers of one running hit act on. The dispatcher builds it on
/// its stack before entering the image and makes it this CPU's current frame
/// (`ProbeHelperFrames`); a helper that is asked for something the verifier
/// would never have accepted records a fault and does nothing else, and the
/// dispatcher turns a faulted frame into a failed hit (PR-034).
public struct ProbeHelperFrame: ~Copyable {
  public let hook: ProbeHook
  public let cpu: UInt64
  let maps: UnsafeBufferPointer<ProbeMapBinding>
  let packet: ProbePacket
  /// The frame this hit interrupted on the same CPU, restored when it ends.
  @usableFromInline var interrupted: UnsafeMutablePointer<ProbeHelperFrame>?
  /// What the entry trampoline saved for this hit, while the image runs.
  @usableFromInline var entryState: UnsafeMutablePointer<ProbeEntryState>?
  public private(set) var faults: UInt64 = 0

  /// `maps` are the attachment's pinned maps in manifest order. `packet` is
  /// the packet at a packet or endpoint filter and empty elsewhere.
  public init?(
    hook: ProbeHook, cpu: UInt64, maps: UnsafeBufferPointer<ProbeMapBinding>,
    packet: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0)
  ) {
    self.init(hook: hook, cpu: cpu, maps: maps, packet: ProbePacket(bytes: packet))
  }

  public init?(
    hook: ProbeHook, cpu: UInt64, maps: UnsafeBufferPointer<ProbeMapBinding>,
    packet: ProbePacket
  ) {
    guard maps.count <= 64 else { return nil }
    self.hook = hook
    self.cpu = cpu
    self.maps = maps
    self.packet = packet
  }

  public var faulted: Bool { faults != 0 }

  @usableFromInline
  mutating func fault() -> UInt64 {
    if faults < UInt64.max { faults += 1 }
    return 0
  }

  @inline(__always)
  func binding(_ map: UInt64) -> ProbeMapBinding? {
    map < UInt64(maps.count) ? maps[Int(map)] : nil
  }

  /// `width` bytes at `offset` of element `element`, little-endian.
  public mutating func mapLoad(_ map: UInt64, _ element: UInt64, _ offset: UInt64, _ width: UInt64)
    -> UInt64
  {
    guard width == 1 || width == 2 || width == 4 || width == 8,
      let binding = binding(map), case .elements(let elements) = binding.map
    else { return fault() }
    let shared = elements.pointee.shape.kind != .perCpu
    if shared && !binding.lock.pointee.acquire(cpu: cpu) { return fault() }
    var value: UInt64 = 0
    let loaded = elements.pointee.load(
      hook: hook, cpu: shared ? 0 : cpu, index: element, elementOffset: offset, width: width,
      write: { index, byte in value |= UInt64(byte) << (index * 8) })
    if shared { binding.lock.pointee.release() }
    return loaded ? value : fault()
  }

  public mutating func mapStore(
    _ map: UInt64, _ element: UInt64, _ offset: UInt64, _ width: UInt64, _ value: UInt64
  ) {
    guard width == 1 || width == 2 || width == 4 || width == 8,
      let binding = binding(map), case .elements(let elements) = binding.map
    else {
      _ = fault()
      return
    }
    let shared = elements.pointee.shape.kind != .perCpu
    if shared && !binding.lock.pointee.acquire(cpu: cpu) {
      _ = fault()
      return
    }
    let stored = elements.pointee.store(
      hook: hook, cpu: shared ? 0 : cpu, index: element, elementOffset: offset, width: width,
      read: { index in UInt8((value >> (index * 8)) & 255) })
    if shared { binding.lock.pointee.release() }
    if !stored { _ = fault() }
  }

  mutating func hashOperate(_ map: UInt64, _ key: UInt64, _ value: UInt64, _ operation: HashOp)
    -> HashReply?
  {
    let effect: ProbeEffect
    switch operation {
    case .lookup: effect = .mapRead
    case .insert, .erase: effect = .mapAccess
    }
    guard effectAllowed(hook, effect), let binding = binding(map),
      case .hash(let table, let hashKey) = binding.map,
      binding.lock.pointee.acquire(cpu: cpu)
    else {
      _ = fault()
      return nil
    }
    let reply = table.pointee.operate(
      hook: hook, key: key, value: value, hash: probeKeyedHash(key, key: hashKey),
      operation: operation)
    binding.lock.pointee.release()
    return reply
  }

  /// The value stored under `key`, or `missing`.
  public mutating func hashLookup(_ map: UInt64, _ key: UInt64, _ missing: UInt64) -> UInt64 {
    guard let reply = hashOperate(map, key, 0, .lookup) else { return 0 }
    return reply.status == .found ? reply.value : missing
  }

  /// One when `key` now maps to `value`, zero when the table had no room.
  public mutating func hashInsert(_ map: UInt64, _ key: UInt64, _ value: UInt64) -> UInt64 {
    guard let reply = hashOperate(map, key, value, .insert) else { return 0 }
    return reply.status == .found || reply.status == .inserted ? 1 : 0
  }

  /// One when `key` was present and is gone, zero when it was absent.
  public mutating func hashErase(_ map: UInt64, _ key: UInt64) -> UInt64 {
    guard let reply = hashOperate(map, key, 0, .erase) else { return 0 }
    return reply.status == .removed ? 1 : 0
  }

  /// One when a record of at most four words was written, zero when the
  /// ring was full and the record was dropped. This narrow helper is the
  /// low-overhead form for records of at most 32 bytes; wider records use
  /// `ringEmitWide`.
  public mutating func ringEmit(
    _ map: UInt64, _ words: UInt64, _ first: UInt64, _ second: UInt64, _ third: UInt64,
    _ fourth: UInt64
  ) -> UInt64 {
    guard words <= 4 else { return fault() }
    return ringEmitWide(
      map, words, first, second, third, fourth, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  }

  /// One when the ring accepted the complete fixed-size record, zero when it
  /// was full and dropped the record. `words` is the number of whole or
  /// partial little-endian words needed for the ring's byte-exact record
  /// size: one word covers bytes 0 through 7, two cover bytes 8 through 15
  /// and so on, with bytes beyond the record ignored. The runtime validates
  /// that relation before copying, copies only the record's exact byte count
  /// while the map lock is held, and publishes the head only after the copy
  /// is complete. A malformed size, wrong object or disallowed hook effect is
  /// one bounded helper fault; it never publishes a torn or partial record.
  ///
  /// This wide entry carries thirty-two word arguments so one atomic record
  /// can reach the ring format's 256-byte maximum. Every argument remains a
  /// machine word; probe code still never names memory outside its stack,
  /// constants and read-only context.
  public mutating func ringEmitWide(
    _ map: UInt64, _ words: UInt64, _ word0: UInt64, _ word1: UInt64, _ word2: UInt64, _ word3: UInt64, _ word4: UInt64, _ word5: UInt64, _ word6: UInt64, _ word7: UInt64, _ word8: UInt64, _ word9: UInt64, _ word10: UInt64, _ word11: UInt64, _ word12: UInt64, _ word13: UInt64, _ word14: UInt64, _ word15: UInt64, _ word16: UInt64, _ word17: UInt64, _ word18: UInt64, _ word19: UInt64, _ word20: UInt64, _ word21: UInt64, _ word22: UInt64, _ word23: UInt64, _ word24: UInt64, _ word25: UInt64, _ word26: UInt64, _ word27: UInt64, _ word28: UInt64, _ word29: UInt64, _ word30: UInt64, _ word31: UInt64
  ) -> UInt64 {
    func word(_ index: Int) -> UInt64 {
      switch index {
      case 0: return word0
      case 1: return word1
      case 2: return word2
      case 3: return word3
      case 4: return word4
      case 5: return word5
      case 6: return word6
      case 7: return word7
      case 8: return word8
      case 9: return word9
      case 10: return word10
      case 11: return word11
      case 12: return word12
      case 13: return word13
      case 14: return word14
      case 15: return word15
      case 16: return word16
      case 17: return word17
      case 18: return word18
      case 19: return word19
      case 20: return word20
      case 21: return word21
      case 22: return word22
      case 23: return word23
      case 24: return word24
      case 25: return word25
      case 26: return word26
      case 27: return word27
      case 28: return word28
      case 29: return word29
      case 30: return word30
      case 31: return word31
      default: return 0
      }
    }
    guard words >= 1, words <= 32, let binding = binding(map),
      case .ring(let ring, let head, let tail) = binding.map,
      effectAllowed(hook, .ringWrite), ring.pointee.recordBytes <= 256,
      UInt64((ring.pointee.recordBytes + 7) / 8) == words,
      binding.lock.pointee.acquire(cpu: cpu)
    else { return fault() }
    let emitted = ring.pointee.emit(
      hook: hook, bytes: ring.pointee.recordBytes, consumed: tail.pointee.load(ordering: .acquiring),
      read: { index in
        let word = word(index / 8)
        return UInt8((word >> (UInt64(index & 7) * 8)) & 255)
      },
      publish: { head.pointee.store($0, ordering: .releasing) })
    binding.lock.pointee.release()
    return emitted ? 1 : 0
  }

  /// `width` bytes of the packet at `index`, big-endian; zero when the
  /// packet is shorter.
  public mutating func packetRead(_ index: UInt64, _ width: UInt64) -> UInt64 {
    guard hook == .packet || hook == .endpoint,
      width == 1 || width == 2 || width == 4 || width == 8
    else { return fault() }
    return packet.read(at: index, width: width) ?? 0
  }
}

/// Each CPU's current helper frame, in fixed storage reserved at boot: one
/// pointer-sized slot per CPU. The dispatcher enters a frame before it calls
/// the image and leaves it afterwards; the helper entries read the slot of
/// the CPU they run on. A hit that interrupts another on the same CPU nests:
/// entering saves the interrupted frame and leaving restores it.
public struct ProbeHelperFrames: ~Copyable, @unchecked Sendable {
  @usableFromInline let slots: UnsafeMutablePointer<UnsafeMutablePointer<ProbeHelperFrame>?>
  public let cpus: UInt64

  public static func storageBytes(cpus: UInt64) -> UInt64? {
    guard cpus != 0, cpus <= 4096 else { return nil }
    return cpus * UInt64(MemoryLayout<UnsafeMutablePointer<ProbeHelperFrame>?>.stride)
  }

  public init?(storage: UnsafeMutableRawBufferPointer, cpus: UInt64) {
    guard let bytes = Self.storageBytes(cpus: cpus), let base = storage.baseAddress,
      UInt64(storage.count) >= bytes,
      UInt(bitPattern: base)
        % UInt(MemoryLayout<UnsafeMutablePointer<ProbeHelperFrame>?>.alignment) == 0
    else { return nil }
    slots = base.bindMemory(
      to: UnsafeMutablePointer<ProbeHelperFrame>?.self, capacity: Int(cpus))
    slots.initialize(repeating: nil, count: Int(cpus))
    self.cpus = cpus
  }

  /// The frame the helpers of the hit running on `cpu` act on.
  @inlinable @inline(__always)
  public func current(cpu: UInt64) -> UnsafeMutablePointer<ProbeHelperFrame>? {
    cpu < cpus ? slots[Int(cpu)] : nil
  }

  /// Run `body` (the call into the image) with `frame` as its CPU's current
  /// frame. Returns nil, without running `body`, for a CPU outside the table.
  @inlinable @inline(__always)
  public func with<R>(_ frame: inout ProbeHelperFrame, _ body: () -> R) -> R? {
    let cpu = frame.cpu
    guard cpu < cpus else { return nil }
    return withUnsafeMutablePointer(to: &frame) { pointer in
      pointer.pointee.interrupted = slots[Int(cpu)]
      slots[Int(cpu)] = pointer
      let result = body()
      slots[Int(cpu)] = pointer.pointee.interrupted
      pointer.pointee.interrupted = nil
      return result
    }
  }
}

extension ProbeHelperFrames {
  /// One hit: run `enter` (the call into the image) with `frame` current and
  /// give the word the hook point decodes. A helper fault, or a CPU without
  /// a slot, makes it the failed word whatever the image returned.
  @inlinable @inline(__always)
  public func run(_ frame: inout ProbeHelperFrame, enter: () -> UInt64) -> UInt64 {
    guard let word = with(&frame, enter), !frame.faulted else {
      return ProbeNativeVerdict.failed
    }
    return word
  }
}

extension ProbeNativeVerdict {
  /// The word the dispatcher reports for a hit whose image trapped or whose
  /// helpers faulted. It is no verdict, so the hit fails (PR-034, PR-038).
  public static let failed: UInt64 = 0xff
}

/// The text extents of the pinned probe images, for the architecture's trap
/// handler: a trap whose program counter lies inside one is a failed hit of
/// that probe, never a kernel fault (PR-038). Extents are kept sorted in
/// fixed storage, so the lookup is a binary search; they change only at
/// attach and detach, under the attach path's serialization.
public struct ProbeImageExtents: ~Copyable {
  @usableFromInline
  struct Extent {
    @usableFromInline var base: UInt64
    @usableFromInline var end: UInt64
    @usableFromInline var image: UInt64
  }

  @usableFromInline let extents: UnsafeMutablePointer<Extent>
  public let capacity: UInt64
  public private(set) var count: UInt64 = 0

  public static func storageBytes(capacity: UInt64) -> UInt64? {
    let stride = UInt64(MemoryLayout<Extent>.stride)
    guard capacity != 0, capacity <= UInt64(Int.max) / stride else { return nil }
    return capacity * stride
  }

  public init?(storage: UnsafeMutableRawBufferPointer) {
    let stride = MemoryLayout<Extent>.stride
    guard let base = storage.baseAddress, storage.count >= stride,
      UInt(bitPattern: base) % UInt(MemoryLayout<Extent>.alignment) == 0
    else { return nil }
    extents = base.bindMemory(to: Extent.self, capacity: storage.count / stride)
    capacity = UInt64(storage.count / stride)
  }

  /// Index of the first extent whose base is above `address`.
  @inlinable
  func upperBound(_ address: UInt64) -> UInt64 {
    var low: UInt64 = 0
    var high = count
    while low < high {
      let middle = low + (high - low) / 2
      if extents[Int(middle)].base <= address { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// Record the text of `image` at `[base, base + bytes)`. Refused when the
  /// table is full or the extent is empty, wraps or overlaps another.
  public mutating func insert(image: UInt64, base: UInt64, bytes: UInt64) -> Bool {
    guard image != 0, bytes != 0, bytes <= UInt64.max - base, count < capacity else {
      return false
    }
    let at = upperBound(base)
    if at > 0 && extents[Int(at - 1)].end > base { return false }
    if at < count && extents[Int(at)].base < base + bytes { return false }
    var index = count
    while index > at {
      extents[Int(index)] = extents[Int(index - 1)]
      index -= 1
    }
    extents[Int(at)] = Extent(base: base, end: base + bytes, image: image)
    count += 1
    return true
  }

  /// Forget `image`'s extent at `base`, after its last hit has drained.
  public mutating func remove(image: UInt64, base: UInt64) -> Bool {
    let after = upperBound(base)
    guard after > 0, extents[Int(after - 1)].base == base,
      extents[Int(after - 1)].image == image
    else { return false }
    var index = after
    while index < count {
      extents[Int(index - 1)] = extents[Int(index)]
      index += 1
    }
    count -= 1
    return true
  }

  /// The image whose text holds `programCounter`, or zero.
  @inlinable
  public func image(containing programCounter: UInt64) -> UInt64 {
    let after = upperBound(programCounter)
    guard after > 0, programCounter < extents[Int(after - 1)].end else { return 0 }
    return extents[Int(after - 1)].image
  }
}
