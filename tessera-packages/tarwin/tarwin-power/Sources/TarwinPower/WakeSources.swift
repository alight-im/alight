public enum WakeSourceKind: Equatable {
  case interrupt
  case timer
  case networkPattern
}

/// A fixed-size network wake match. The power service copies the untrusted
/// wire bytes into this inline object at registration; matching an interrupt
/// or packet never follows heap references or allocates. At most 128 bytes
/// are significant, enough for the Ethernet/IPv4/IPv6/transport prefix a
/// wake filter may inspect without making IRQ work proportional to a packet.
public struct WakePattern: Equatable {
  public static let maximumBytes = 128
  public let offset: Int
  public let byteCount: Int
  private var data: InlineArray<128, UInt8>
  private var mask: InlineArray<128, UInt8>

  private static func valid(offset: Int, count: Int, maskCount: Int) -> Bool {
    offset >= 0 && count > 0 && count <= maximumBytes && count == maskCount
  }

  public init?(
    offset: Int, data bytes: UnsafeBufferPointer<UInt8>, mask bits: UnsafeBufferPointer<UInt8>
  ) {
    guard Self.valid(offset: offset, count: bytes.count, maskCount: bits.count) else { return nil }
    var significant = false
    for i in 0..<bytes.count where bits[i] != 0 { significant = true }
    guard significant else { return nil }
    self.offset = offset
    byteCount = bytes.count
    data = InlineArray<128, UInt8>(repeating: 0)
    mask = InlineArray<128, UInt8>(repeating: 0)
    for i in 0..<bytes.count {
      data[i] = bytes[i]
      mask[i] = bits[i]
    }
  }

  public init?(offset: Int, data bytes: [UInt8], mask bits: [UInt8]) {
    guard Self.valid(offset: offset, count: bytes.count, maskCount: bits.count) else { return nil }
    var significant = false
    for i in 0..<bytes.count where bits[i] != 0 { significant = true }
    guard significant else { return nil }
    self.offset = offset
    byteCount = bytes.count
    data = InlineArray<128, UInt8>(repeating: 0)
    mask = InlineArray<128, UInt8>(repeating: 0)
    for i in 0..<bytes.count {
      data[i] = bytes[i]
      mask[i] = bits[i]
    }
  }

  /// The same fixed copy from readers, for a wire record already staged in
  /// kernel scratch. `count` is the whole compared extent and must be in
  /// `1...maximumBytes`; the readers are asked exactly those indices.
  public init?(
    offset: Int, count: Int, dataByte: (Int) -> UInt8, maskByte: (Int) -> UInt8
  ) {
    guard Self.valid(offset: offset, count: count, maskCount: count) else { return nil }
    var significant = false
    for i in 0..<count where maskByte(i) != 0 { significant = true }
    guard significant else { return nil }
    self.offset = offset
    byteCount = count
    data = InlineArray<128, UInt8>(repeating: 0)
    mask = InlineArray<128, UInt8>(repeating: 0)
    for i in 0..<count {
      data[i] = dataByte(i)
      mask[i] = maskByte(i)
    }
  }

  public static func == (_ lhs: WakePattern, _ rhs: WakePattern) -> Bool {
    guard lhs.offset == rhs.offset, lhs.byteCount == rhs.byteCount else { return false }
    for i in 0..<lhs.byteCount {
      if lhs.data[i] != rhs.data[i] || lhs.mask[i] != rhs.mask[i] { return false }
    }
    return true
  }

  /// Match exactly the significant bytes. Bytes outside the mask do not
  /// matter, but the packet must contain the whole masked extent: a truncated
  /// packet is never a wake match.
  public func matches(_ packet: UnsafeBufferPointer<UInt8>) -> Bool {
    guard offset <= packet.count, byteCount <= packet.count - offset else { return false }
    for i in 0..<byteCount {
      if ((packet[offset + i] ^ data[i]) & mask[i]) != 0 { return false }
    }
    return true
  }

  public func matches(_ packet: [UInt8]) -> Bool {
    packet.withUnsafeBufferPointer { matches($0) }
  }

  /// The same match over a packet that is not one run of bytes (a frame in a
  /// ring, a chain of buffers): `byteAt` reads one byte of a packet of
  /// `count` bytes, and is asked only for bytes the mask makes significant.
  public func matches(count: Int, byteAt: (Int) -> UInt8) -> Bool {
    guard count >= 0, offset <= count, byteCount <= count - offset else { return false }
    for i in 0..<byteCount where mask[i] != 0 {
      if ((byteAt(offset + i) ^ data[i]) & mask[i]) != 0 { return false }
    }
    return true
  }

  /// One significant byte of the pattern, or nil outside it. The service's
  /// wire export copies through these readers; matching itself never does.
  public func dataByte(at index: Int) -> UInt8? {
    index >= 0 && index < byteCount ? data[index] : nil
  }

  /// The mask byte of `dataByte(at:)`.
  public func maskByte(at index: Int) -> UInt8? {
    index >= 0 && index < byteCount ? mask[index] : nil
  }
}

public struct WakeSource: Equatable {
  public let id: UInt64
  public let owner: UInt64
  public let device: UInt64
  public let kind: WakeSourceKind
  public let pattern: WakePattern?
  public internal(set) var enabled: Bool
  /// The power service's wake-event selection (DeviceKit.md section 16.4),
  /// independent of the owner's `enabled`: a source is armed only when both
  /// hold, so neither side can turn on what the other turned off.
  public internal(set) var selected: Bool = true
  /// Whether a sleep arms this source.
  public var arms: Bool { enabled && selected }

  public init(
    id: UInt64, owner: UInt64, device: UInt64, kind: WakeSourceKind,
    pattern: WakePattern?, enabled: Bool
  ) {
    self.id = id
    self.owner = owner
    self.device = device
    self.kind = kind
    self.pattern = pattern
    self.enabled = enabled
  }
}

public struct WakeEvent: Equatable {
  public let source: UInt64
  public let owner: UInt64
  public let device: UInt64
  public let cause: WakeCause

  public init(source: UInt64, owner: UInt64, device: UInt64, cause: WakeCause) {
    self.source = source
    self.owner = owner
    self.device = device
    self.cause = cause
  }
}

/// How one wake-source change ended. `armed` is transient: the registration
/// is part of a suspend whose platform disarm has not drained.
public enum WakeSourceChange: Equatable, Sendable {
  case done
  case notFound
  case armed
}

public struct WakeSourceSlot {
  fileprivate var generation: UInt64 = 0
  fileprivate var nextFree: Int = 0
  fileprivate var source: WakeSource?
  /// Intrusive live-registration list used by arming and audit so those
  /// operations do not inspect empty fixed slots.
  fileprivate var activePrevious: Int = -1, activeNext: Int = -1
  /// Intrusive armed-for-sleep list. Resume and rollback follow only the
  /// registrations whose platform operations still have to be undone, never
  /// unrelated live registrations that were disabled or deselected.
  fileprivate var armedPrevious: Int = -1, armedNext: Int = -1
  /// Intrusive owner hash chain used by process teardown. The chain contains
  /// only live registrations; unrelated empty slots are never visited.
  fileprivate var ownerPrevious: Int = -1, ownerNext: Int = -1
  /// Intrusive device hash chain of network patterns, so a received packet
  /// is matched against its own device's patterns and no others.
  fileprivate var devicePrevious: Int = -1, deviceNext: Int = -1
  /// The suspend token for which platform wake hardware is armed, or zero
  /// while disarmed. A process teardown during that suspend interval is
  /// deferred until the platform disarm succeeds; retiring the registration
  /// earlier would make its own pending wake impossible to validate.
  fileprivate var armedToken: UInt64 = 0
  fileprivate var dropAfterDisarm = false
  public init() {}
}

/// Serialized wake-source registry over caller-pinned fixed storage. Source
/// IDs carry a slot generation, so activation, enable/disable and owner
/// unregister are direct-index operations in interrupt context. Process
/// teardown, suspend arming and audit follow an intrusive live-registration
/// list rather than empty capacity, while resume disarm and rollback follow
/// an intrusive armed list rather than live registrations that never armed.
/// Registration copies patterns inline and no operation allocates.
public struct WakeSourceRegistry: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<WakeSourceSlot>
  private let ownerBuckets: UnsafeMutableBufferPointer<Int>
  private let deviceBuckets: UnsafeMutableBufferPointer<Int>
  private let stride: UInt64
  private var freeHead: Int = -1
  private var activeHead: Int = -1, activeTail: Int = -1
  private var armedHead: Int = -1, armedTail: Int = -1
  public private(set) var count: Int = 0
  public var limit: Int { slots.count }

  /// `ownerBuckets` is caller-pinned fixed storage initialized to -1. Its
  /// count must be a power of two; sizing it with the table keeps owner
  /// teardown proportional to that owner's collision chain, not every live
  /// wake registration in the machine. `deviceBuckets` is the same kind of
  /// storage for the network patterns of each device: a received packet is
  /// matched against the patterns in its device's chain.
  public init?(
    slots: UnsafeMutableBufferPointer<WakeSourceSlot>,
    ownerBuckets: UnsafeMutableBufferPointer<Int>,
    deviceBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard ownerBuckets.count > 0, ownerBuckets.count & (ownerBuckets.count - 1) == 0,
      deviceBuckets.count > 0, deviceBuckets.count & (deviceBuckets.count - 1) == 0,
      ownerBuckets.baseAddress != deviceBuckets.baseAddress
    else { return nil }
    for i in 0..<ownerBuckets.count where ownerBuckets[i] != -1 { return nil }
    for i in 0..<deviceBuckets.count where deviceBuckets[i] != -1 { return nil }
    for i in 0..<slots.count {
      guard slots[i].generation == 0, slots[i].nextFree == 0, slots[i].source == nil,
        slots[i].activePrevious == -1, slots[i].activeNext == -1,
        slots[i].armedPrevious == -1, slots[i].armedNext == -1,
        slots[i].ownerPrevious == -1, slots[i].ownerNext == -1,
        slots[i].devicePrevious == -1, slots[i].deviceNext == -1,
        slots[i].armedToken == 0, !slots[i].dropAfterDisarm
      else { return nil }
    }
    for i in 0..<slots.count {
      slots[i].generation = 1
      slots[i].nextFree = i + 1 < slots.count ? i + 1 : -1
    }
    if slots.count > 0 { freeHead = 0 }
    self.slots = slots
    self.ownerBuckets = ownerBuckets
    self.deviceBuckets = deviceBuckets
    stride = UInt64(slots.count)
  }

  private func makeID(slot: Int, generation: UInt64) -> UInt64? {
    let (base, overflow) = (generation - 1).multipliedReportingOverflow(by: stride)
    if overflow { return nil }
    let (id, addingOverflow) = base.addingReportingOverflow(UInt64(slot) + 1)
    return addingOverflow || id == 0 ? nil : id
  }

  private func decode(_ id: UInt64) -> (slot: Int, generation: UInt64)? {
    guard id != 0, stride != 0 else { return nil }
    let value = id - 1
    return (Int(value % stride), value / stride + 1)
  }

  private func liveSlot(_ id: UInt64) -> Int? {
    guard let decoded = decode(id), slots[decoded.slot].generation == decoded.generation,
      slots[decoded.slot].source?.id == id
    else { return nil }
    return decoded.slot
  }

  private mutating func linkActive(_ slot: Int) {
    slots[slot].activePrevious = activeTail
    slots[slot].activeNext = -1
    if activeTail >= 0 {
      slots[activeTail].activeNext = slot
    } else {
      activeHead = slot
    }
    activeTail = slot
  }

  private mutating func unlinkActive(_ slot: Int) {
    let previous = slots[slot].activePrevious
    let next = slots[slot].activeNext
    if previous >= 0 {
      slots[previous].activeNext = next
    } else {
      activeHead = next
    }
    if next >= 0 {
      slots[next].activePrevious = previous
    } else {
      activeTail = previous
    }
    slots[slot].activePrevious = -1
    slots[slot].activeNext = -1
  }

  private mutating func linkArmed(_ slot: Int) {
    slots[slot].armedPrevious = armedTail
    slots[slot].armedNext = -1
    if armedTail >= 0 {
      slots[armedTail].armedNext = slot
    } else {
      armedHead = slot
    }
    armedTail = slot
  }

  private mutating func unlinkArmed(_ slot: Int) {
    let previous = slots[slot].armedPrevious
    let next = slots[slot].armedNext
    if previous >= 0 {
      slots[previous].armedNext = next
    } else {
      armedHead = next
    }
    if next >= 0 {
      slots[next].armedPrevious = previous
    } else {
      armedTail = previous
    }
    slots[slot].armedPrevious = -1
    slots[slot].armedNext = -1
  }

  private func ownerBucket(_ owner: UInt64) -> Int {
    Int(owner & UInt64(ownerBuckets.count - 1))
  }

  private mutating func linkOwner(_ slot: Int, owner: UInt64) {
    let bucket = ownerBucket(owner)
    slots[slot].ownerPrevious = -1
    slots[slot].ownerNext = ownerBuckets[bucket]
    if ownerBuckets[bucket] >= 0 { slots[ownerBuckets[bucket]].ownerPrevious = slot }
    ownerBuckets[bucket] = slot
  }

  private mutating func unlinkOwner(_ slot: Int, owner: UInt64) {
    let bucket = ownerBucket(owner)
    let previous = slots[slot].ownerPrevious
    let next = slots[slot].ownerNext
    if previous >= 0 {
      slots[previous].ownerNext = next
    } else {
      ownerBuckets[bucket] = next
    }
    if next >= 0 { slots[next].ownerPrevious = previous }
    slots[slot].ownerPrevious = -1
    slots[slot].ownerNext = -1
  }

  /// Device identifiers are often consecutive or aligned addresses, so the
  /// bucket comes from the high bits of a multiplicative hash.
  private func deviceBucket(_ device: UInt64) -> Int {
    let mixed = device &* 0x9e37_79b9_7f4a_7c15
    return Int((mixed >> 32) & UInt64(deviceBuckets.count - 1))
  }

  private mutating func linkDevice(_ slot: Int, device: UInt64) {
    let bucket = deviceBucket(device)
    slots[slot].devicePrevious = -1
    slots[slot].deviceNext = deviceBuckets[bucket]
    if deviceBuckets[bucket] >= 0 { slots[deviceBuckets[bucket]].devicePrevious = slot }
    deviceBuckets[bucket] = slot
  }

  private mutating func unlinkDevice(_ slot: Int, device: UInt64) {
    let previous = slots[slot].devicePrevious
    let next = slots[slot].deviceNext
    if previous >= 0 {
      slots[previous].deviceNext = next
    } else {
      deviceBuckets[deviceBucket(device)] = next
    }
    if next >= 0 { slots[next].devicePrevious = previous }
    slots[slot].devicePrevious = -1
    slots[slot].deviceNext = -1
  }

  private mutating func retireSlot(_ slot: Int) {
    unlinkActive(slot)
    unlinkOwner(slot, owner: slots[slot].source!.owner)
    if slots[slot].source!.kind == .networkPattern {
      unlinkDevice(slot, device: slots[slot].source!.device)
    }
    slots[slot].source = nil
    slots[slot].armedToken = 0
    slots[slot].dropAfterDisarm = false
    if slots[slot].generation == UInt64.max {
      // A generation that cannot advance is retired permanently rather than
      // ever allowing an old interrupt or packet filter ID to alias.
      slots[slot].generation = 0
      slots[slot].nextFree = -1
    } else {
      slots[slot].generation += 1
      slots[slot].nextFree = freeHead
      freeHead = slot
    }
    count -= 1
  }

  /// Register a source after the power service has resolved the owning
  /// process and, for device-originated sources, DeviceKit's wake-capable
  /// device. Interrupts and network patterns must name that device. A timer
  /// may instead use device zero: timer objects are wake sources in their own
  /// right and Tarwin does not invent a device for them. Network patterns are
  /// valid only as constructed fixed patterns; every other kind carries no
  /// pattern.
  public mutating func register(
    owner: UInt64, device: UInt64, kind: WakeSourceKind, pattern: WakePattern?
  ) -> UInt64 {
    guard owner != 0, freeHead >= 0 else { return 0 }
    if kind != .timer, device == 0 { return 0 }
    if kind == .networkPattern {
      guard pattern != nil else { return 0 }
    } else if pattern != nil {
      return 0
    }
    while freeHead >= 0 {
      let slot = freeHead
      let generation = slots[slot].generation
      guard generation != 0, let id = makeID(slot: slot, generation: generation) else {
        slots[slot].generation = 0
        freeHead = slots[slot].nextFree
        slots[slot].nextFree = -1
        continue
      }
      freeHead = slots[slot].nextFree
      slots[slot].nextFree = -1
      slots[slot].source = WakeSource(
        id: id, owner: owner, device: device, kind: kind, pattern: pattern, enabled: true)
      linkActive(slot)
      linkOwner(slot, owner: owner)
      if kind == .networkPattern { linkDevice(slot, device: device) }
      count += 1
      return id
    }
    return 0
  }

  /// Unregister a source while the machine is running. An armed source cannot
  /// disappear immediately: its platform hardware may still be the wake that
  /// resumes the machine, and the registration is needed to validate that
  /// event. The caller therefore receives false and retries after resume;
  /// mandatory process teardown uses the deferred path in `dropProcess`.
  public mutating func unregister(owner: UInt64, id: UInt64) -> Bool {
    unregisterChange(owner: owner, id: id) == .done
  }

  /// `unregister` with the reason a refusal happened.
  public mutating func unregisterChange(owner: UInt64, id: UInt64) -> WakeSourceChange {
    guard let slot = liveSlot(id), slots[slot].source?.owner == owner else { return .notFound }
    guard slots[slot].armedToken == 0 else { return .armed }
    retireSlot(slot)
    return .done
  }

  /// Enable or disable future arming. A currently armed registration is part
  /// of the suspend contract and cannot be reconfigured until the platform is
  /// disarmed during resume; the serialized power service defers that change.
  public mutating func setEnabled(owner: UInt64, id: UInt64, enabled: Bool) -> Bool {
    setEnabledChange(owner: owner, id: id, enabled: enabled) == .done
  }

  /// `setEnabled` with the reason a refusal happened.
  public mutating func setEnabledChange(owner: UInt64, id: UInt64, enabled: Bool)
    -> WakeSourceChange
  {
    guard let slot = liveSlot(id), var source = slots[slot].source, source.owner == owner
    else { return .notFound }
    guard slots[slot].armedToken == 0 else { return .armed }
    source.enabled = enabled
    slots[slot].source = source
    return .done
  }

  /// Select or deselect a source for future sleeps on behalf of the power
  /// service. Like `setEnabled`, it is refused while the source is armed.
  public mutating func setSelected(id: UInt64, selected: Bool) -> Bool {
    setSelectedChange(id: id, selected: selected) == .done
  }

  /// `setSelected` with the reason a refusal happened.
  public mutating func setSelectedChange(id: UInt64, selected: Bool) -> WakeSourceChange {
    guard let slot = liveSlot(id), var source = slots[slot].source else { return .notFound }
    guard slots[slot].armedToken == 0 else { return .armed }
    source.selected = selected
    slots[slot].source = source
    return .done
  }

  public func source(id: UInt64) -> WakeSource? {
    guard let slot = liveSlot(id) else { return nil }
    return slots[slot].source
  }

  /// Whether a live registration is armed for a suspend token. The caller
  /// uses this only inside the registry's serialization; the answer can
  /// change with the platform's disarm pass.
  public func isArmed(id: UInt64) -> Bool {
    guard let slot = liveSlot(id) else { return false }
    return slots[slot].armedToken != 0
  }

  /// Visit every live registration exactly once. Suspend arming and audit
  /// inherently have output proportional to live registrations, so the
  /// intrusive active list never makes them scan empty fixed capacity;
  /// interrupt activation remains the direct-index path above.
  public func forEachSource(_ yield: (WakeSource) -> Void) {
    var slot = activeHead
    while slot >= 0 {
      if let source = slots[slot].source { yield(source) }
      slot = slots[slot].activeNext
    }
  }

  /// One page of live registrations, oldest first. The answer is the cursor
  /// of the next page (zero when the list ended with this one), or nil when
  /// `cursor` names a registration that no longer exists, so its place in
  /// the list is gone and the reader starts again. A page follows the links
  /// of what it yields and of nothing else: its cost is its own length
  /// whatever the table holds.
  public func sources(after cursor: UInt64, limit: Int, _ yield: (WakeSource) -> Void) -> UInt64? {
    var slot = activeHead
    if cursor != 0 {
      guard let at = liveSlot(cursor) else { return nil }
      slot = slots[at].activeNext
    }
    var last = cursor
    var yielded = 0
    while slot >= 0, yielded < limit {
      guard let source = slots[slot].source else { break }
      yield(source)
      last = source.id
      yielded += 1
      slot = slots[slot].activeNext
    }
    return slot >= 0 ? last : 0
  }

  /// Process teardown rescinds every registration owned by that process. It
  /// follows the owner's intrusive bucket chain, so cost is proportional to
  /// that owner's registrations plus colliding live registrations rather than
  /// every wake source in the machine. It is intentionally not the interrupt
  /// hot path; direct activation by an old ID fails as soon as each slot
  /// generation advances. A registration already armed for the current suspend
  /// cycle is the exception: it remains valid until platform disarm so its own
  /// wake cannot be dropped while the machine depends on it, then retires.
  public mutating func dropProcess(_ owner: UInt64) {
    var slot = ownerBuckets[ownerBucket(owner)]
    while slot >= 0 {
      let next = slots[slot].ownerNext
      if slots[slot].source?.owner == owner {
        if slots[slot].armedToken == 0 {
          retireSlot(slot)
        } else {
          slots[slot].dropAfterDisarm = true
        }
      }
      slot = next
    }
  }

  /// Arm every enabled live registration for one admitted suspend token.
  /// `scratch` is caller-pinned storage with at least `count` words and is
  /// used only to roll back the armed prefix in reverse order if a platform
  /// operation refuses. The first refusal ends the walk immediately: unrelated
  /// later registrations are neither probed nor disarmed. A false return from
  /// `arm` must mean that source was left unarmed; rollback disarm is
  /// infallible because no system sleep effect has happened yet. The registry
  /// must not be mutated from either callback.
  /// Armed state is explicit so resume disarms exactly the sources that were
  /// armed even if a registration is already pending process teardown.
  public mutating func armForSleep(
    token: UInt64, scratch: UnsafeMutableBufferPointer<UInt64>,
    arm: (WakeSource, UInt64) -> Bool, disarm: (WakeSource, UInt64) -> Void
  ) -> Bool {
    guard token != 0, scratch.count >= count else { return false }
    var armed = 0
    var failed = false
    var slot = activeHead
    while slot >= 0 && !failed {
      let current = slot
      slot = slots[current].activeNext
      guard let source = slots[current].source else { continue }
      // A still-armed source means the previous suspend recovery has not
      // drained. Treat it as an arming failure rather than silently entering
      // another cycle with an untracked wake source.
      guard slots[current].armedToken == 0 else {
        failed = true
        continue
      }
      guard source.arms else { continue }
      if arm(source, token) {
        slots[current].armedToken = token
        linkArmed(current)
        scratch[armed] = source.id
        armed += 1
      } else {
        failed = true
      }
    }
    guard !failed else {
      while armed > 0 {
        armed -= 1
        guard let rollback = liveSlot(scratch[armed]), slots[rollback].armedToken == token,
          let source = slots[rollback].source
        else { continue }
        disarm(source, token)
        slots[rollback].armedToken = 0
        unlinkArmed(rollback)
      }
      return false
    }
    return true
  }

  /// Disarm exactly the registrations still marked for this suspend token.
  /// A false platform result leaves that registration marked and linked so
  /// the serialized recovery path retries it rather than losing track of
  /// armed hardware; a successful disarm also completes any process teardown
  /// deferred while the machine was suspended. The intrusive armed list keeps
  /// resume proportional to the platform operations still owed rather than to
  /// unrelated live registrations that were never armed. Registration order
  /// is not a power dependency and the operations are independent, so no
  /// scratch storage is needed here.
  public mutating func disarmForSleep(
    token: UInt64, disarm: (WakeSource, UInt64) -> Bool
  ) -> Bool {
    var complete = true
    var slot = armedHead
    while slot >= 0 {
      let current = slot
      let next = slots[current].armedNext
      if slots[current].armedToken == token, let source = slots[current].source {
        if disarm(source, token) {
          unlinkArmed(current)
          slots[current].armedToken = 0
          if slots[current].dropAfterDisarm {
            retireSlot(current)
          }
        } else {
          complete = false
        }
      }
      slot = next
    }
    return complete
  }

  /// Validate an interrupt, timer or exact packet bytes against a still live,
  /// enabled registration. This is allocation-free and suitable for the IRQ
  /// side; only the trusted controller for the source may use the returned
  /// event to signal the suspend gate.
  public func activate(id: UInt64, rawPacket: UnsafeBufferPointer<UInt8>? = nil) -> WakeEvent? {
    guard let slot = liveSlot(id), let source = slots[slot].source, source.arms
    else { return nil }
    switch source.kind {
    case .interrupt:
      guard rawPacket == nil else { return nil }
      return WakeEvent(source: id, owner: source.owner, device: source.device, cause: .interrupt)
    case .timer:
      guard rawPacket == nil else { return nil }
      return WakeEvent(source: id, owner: source.owner, device: source.device, cause: .timer)
    case .networkPattern:
      guard let rawPacket, let pattern = source.pattern, pattern.matches(rawPacket)
      else { return nil }
      return WakeEvent(
        source: id, owner: source.owner, device: source.device, cause: .networkPattern)
    }
  }

  public func activate(id: UInt64, packet: [UInt8]) -> WakeEvent? {
    packet.withUnsafeBufferPointer { activate(id: id, rawPacket: $0) }
  }

  /// The wake a packet received by `device` is, while the machine sleeps
  /// under `token`: the most recently registered network pattern of that
  /// device that is armed for this sleep and matches the packet, or nil. It
  /// reads the device's chain only, whatever else is registered, and never
  /// allocates. `byteAt` reads one byte of the packet's `count`.
  public func matchPacket(
    device: UInt64, token: UInt64, count: Int, byteAt: (Int) -> UInt8
  ) -> WakeEvent? {
    guard device != 0, token != 0 else { return nil }
    var slot = deviceBuckets[deviceBucket(device)]
    while slot >= 0 {
      if slots[slot].armedToken == token, let source = slots[slot].source,
        source.device == device, let pattern = source.pattern,
        pattern.matches(count: count, byteAt: byteAt)
      {
        return WakeEvent(
          source: source.id, owner: source.owner, device: device, cause: .networkPattern)
      }
      slot = slots[slot].deviceNext
    }
    return nil
  }

  public func matchPacket(
    device: UInt64, token: UInt64, rawPacket: UnsafeBufferPointer<UInt8>
  ) -> WakeEvent? {
    matchPacket(device: device, token: token, count: rawPacket.count) { rawPacket[$0] }
  }

  /// How many network patterns `device` has armed for the sleep `token`:
  /// what its receive path has to match against while the machine sleeps.
  public func armedPatternCount(device: UInt64, token: UInt64) -> Int {
    guard device != 0, token != 0 else { return 0 }
    var found = 0
    var slot = deviceBuckets[deviceBucket(device)]
    while slot >= 0 {
      if slots[slot].armedToken == token, slots[slot].source?.device == device { found += 1 }
      slot = slots[slot].deviceNext
    }
    return found
  }
}
