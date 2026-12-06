import Synchronization
import TarwinObject
import TarwinProbe
import TarwinProbeKernel
import TarwinSync

// The protection and pinning state machine behind `ProbeVerifiedBacking`
// (Tarwin §27.2 to §27.4). The architecture or memory manager supplies the
// primitive operations; this store supplies the rules they must not be left
// to improvise: page spans may be sealed once, overlapping executable spans
// are refused, a vector or text range is writable again only after the exact
// sealed range is unsealed, map pins are named by fresh nonzero tokens, and a
// token can release only the live pin it was issued for. Storage is fixed at
// boot and every table operation is O(its fixed capacity), never O(history).

/// One range-table slot. Storage handed to `ProbeVerifiedBackingStore` is
/// owned by that store for the store's life; callers allocate it but do not
/// read or write the slots themselves. The integer states are implementation
/// details exposed only so fixed kernel storage can be typed.
public struct ProbeVerifiedRangeSlot {
  public var state: UInt8 = 0
  public var base: UInt64 = 0
  public var bytes: UInt64 = 0
  public var spanEnd: UInt64 = 0

  public init() {}
}

/// One map-pin-table slot, under the same ownership rule as range slots.
public struct ProbeVerifiedPinSlot {
  public var state: UInt8 = 0
  public var token: UInt64 = 0
  public var object: UInt64 = 0
  public var bytes: UInt64 = 0
  public var memoryBase: UInt64 = 0
  public var memoryBytes: UInt64 = 0

  public init() {}
}

/// Platform primitives used by `ProbeVerifiedBackingStore`. They are small
// composition operations only: the text operation makes exactly the pages
// containing `text` executable-and-not-writable (rounding outward as page
// tables require), its reverse is requested only after probe drainage, the
// vector operations do the same for one read-only-and-not-executable helper
// page, and the memory pin keeps the object's bytes stable until the matching
// unpin. A port must not call back into the backing store.
public protocol ProbeVerifiedBackingPorts {
  /// Make the just-written instruction bytes of `text` visible to instruction
  /// fetch on every CPU that can enter the probe. On x64 this is the
  /// architecture's coherent no-op; on AArch64 it is the required data-cache
  /// clean and instruction-cache invalidate sequence with its barriers, and
  /// on rv64 the required local/remote `fence.i` composition. False means the
  /// port cannot prove fetch coherence and the text must remain unsealed.
  func synchronizeVerifiedProbeInstructions(_ text: UnsafeMutableRawBufferPointer) -> Bool
  func makeVerifiedProbeTextExecutable(_ text: UnsafeMutableRawBufferPointer) -> Bool
  func makeVerifiedProbeTextWritable(_ text: UnsafeMutableRawBufferPointer)
  func makeVerifiedProbeVectorReadOnly(_ page: UnsafeMutableRawBufferPointer) -> Bool
  func makeVerifiedProbeVectorWritable(_ page: UnsafeMutableRawBufferPointer)
  func pinVerifiedProbeMemory(
    object: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> UnsafeMutableRawBufferPointer?
  /// `object` is the object-header address recorded when the pin was made.
  /// It is audit/lookup information only and must not be dereferenced: the
  /// memory pin, not the object header, is what kept the pages usable.
  func unpinVerifiedProbeMemory(
    object: UInt64, bytes: UInt64, memory: UnsafeMutableRawBufferPointer
  )
  func verifiedProbeMapEntropy() -> (UInt64, UInt64)
  /// Current kernel stack-protector guard and nonreturning failure entry.
  func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64)
  /// Whether every CPU below `cpus` has reserved its exact kernel-mode
  /// retired-instruction counter for probe metering. Once true for a CPU the
  /// reservation is boot-persistent; false refuses attachment rather than
  /// letting a zero-reading meter satisfy the run-time bound vacuously.
  func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool
}

private enum ProbeVerifiedRangeState {
  static let free: UInt8 = 0
  static let textSealing: UInt8 = 1
  static let textSealed: UInt8 = 2
  static let textUnsealing: UInt8 = 3
  static let vectorSealing: UInt8 = 4
  static let vectorSealed: UInt8 = 5
  static let vectorUnsealing: UInt8 = 6
}

private enum ProbeVerifiedPinState {
  static let free: UInt8 = 0
  static let reserving: UInt8 = 1
  static let active: UInt8 = 2
  static let releasing: UInt8 = 3
}

@inline(__always)
private func probeVerifiedPageSpanEnd(base: UInt64, bytes: UInt64) -> UInt64? {
  guard bytes != 0, base % ProbeHelperVectorPageAlignment == 0,
    bytes <= UInt64.max - base
  else { return nil }
  let end = base + bytes
  let remainder = end % ProbeHelperVectorPageAlignment
  if remainder == 0 { return end }
  let padding = ProbeHelperVectorPageAlignment - remainder
  guard end <= UInt64.max - padding else { return nil }
  return end + padding
}

private let ProbeHelperVectorPageAlignment = UInt64(0x1000)

/// A fixed-capacity `ProbeVerifiedBacking` implementation over platform
/// primitives. The store reserves a table slot before calling a primitive and
/// releases the reservation only after the primitive finishes, so overlapping
// operations race as table-state failures rather than as contradictory page
// protections. Primitive calls are deliberately outside the spinlock: page or
// pinning implementations may block in a kernel composition.
@safe
public struct ProbeVerifiedBackingStore<Ports: ProbeVerifiedBackingPorts>:
  ProbeVerifiedBacking, ~Copyable, @unchecked Sendable
{
  public let ports: Ports
  private let ranges: UnsafeMutablePointer<ProbeVerifiedRangeSlot>
  private let rangeCapacity: Int
  private let pins: UnsafeMutablePointer<ProbeVerifiedPinSlot>
  private let pinCapacity: Int
  private let gate = KernelSpinLock()
  private let nextToken = Atomic<UInt64>(0)
  private let activeRanges = Atomic<UInt64>(0)
  private let activePins = Atomic<UInt64>(0)
  private let failures = Atomic<UInt64>(0)

  /// `rangeStorage` and `pinStorage` are pinned disjoint storage for the
  /// kernel's life. They are initialized slot storage owned by the store for the store's life;
  /// callers must not read or write them while the store exists. Nil for empty
  /// storage.
  @_semantics("tarwin.context.any")
  public init?(
    ports: Ports,
    rangeStorage: UnsafeMutableBufferPointer<ProbeVerifiedRangeSlot>,
    pinStorage: UnsafeMutableBufferPointer<ProbeVerifiedPinSlot>
  ) {
    guard let rangeBase = rangeStorage.baseAddress,
      let pinBase = pinStorage.baseAddress,
      !rangeStorage.isEmpty, !pinStorage.isEmpty
    else { return nil }
    unsafe self.ranges = rangeBase
    self.rangeCapacity = rangeStorage.count
    unsafe self.pins = pinBase
    self.pinCapacity = pinStorage.count
    self.ports = ports
    var index = 0
    while index < rangeStorage.count {
      unsafe (rangeBase + index).pointee = ProbeVerifiedRangeSlot()
      index += 1
    }
    index = 0
    while index < pinStorage.count {
      unsafe (pinBase + index).pointee = ProbeVerifiedPinSlot()
      index += 1
    }
  }

  public var rangeCount: UInt64 { activeRanges.load(ordering: .relaxed) }
  public var pinCount: UInt64 { activePins.load(ordering: .relaxed) }
  /// Unknown-token unpins and unseals that named no exact live range. These
  /// are composition bugs; the count is diagnostic evidence, never a recovery
  /// path.
  public var failureCount: UInt64 { failures.load(ordering: .relaxed) }

  private func rangesOverlap(
    _ firstBase: UInt64, _ firstEnd: UInt64, _ secondBase: UInt64, _ secondEnd: UInt64
  ) -> Bool {
    firstBase < secondEnd && secondBase < firstEnd
  }

  private func reserveRange(
    _ buffer: UnsafeMutableRawBufferPointer, sealingState: UInt8
  ) -> Int? {
    guard let baseAddress = buffer.baseAddress else { return nil }
    let base = UInt64(UInt(bitPattern: baseAddress))
    let bytes = UInt64(buffer.count)
    guard let spanEnd = probeVerifiedPageSpanEnd(base: base, bytes: bytes) else { return nil }
    gate.lock()
    var free = -1
    var index = 0
    while index < rangeCapacity {
      let slot = unsafe ranges + index
      if unsafe slot.pointee.state == ProbeVerifiedRangeState.free {
        if free == -1 { free = index }
      } else if rangesOverlap(
        base, spanEnd, unsafe slot.pointee.base, unsafe slot.pointee.spanEnd)
      {
        gate.unlock()
        return nil
      }
      index += 1
    }
    guard free != -1 else {
      gate.unlock()
      return nil
    }
    let slot = unsafe ranges + free
    unsafe slot.pointee.state = sealingState
    unsafe slot.pointee.base = base
    unsafe slot.pointee.bytes = bytes
    unsafe slot.pointee.spanEnd = spanEnd
    gate.unlock()
    return free
  }

  private func finishRangeSeal(_ slotIndex: Int, sealedState: UInt8) {
    let slot = unsafe ranges + slotIndex
    gate.lock()
    unsafe slot.pointee.state = sealedState
    gate.unlock()
    activeRanges.wrappingAdd(1, ordering: .relaxed)
  }

  private func releaseRangeReservation(_ slotIndex: Int) {
    let slot = unsafe ranges + slotIndex
    gate.lock()
    unsafe slot.pointee.state = ProbeVerifiedRangeState.free
    unsafe slot.pointee.base = 0
    unsafe slot.pointee.bytes = 0
    unsafe slot.pointee.spanEnd = 0
    gate.unlock()
  }

  private func takeSealedRange(
    _ buffer: UnsafeMutableRawBufferPointer, sealedState: UInt8, unsealingState: UInt8
  ) -> Int? {
    guard let baseAddress = buffer.baseAddress else { return nil }
    let base = UInt64(UInt(bitPattern: baseAddress))
    let bytes = UInt64(buffer.count)
    gate.lock()
    var index = 0
    while index < rangeCapacity {
      let slot = unsafe ranges + index
      if unsafe slot.pointee.state == sealedState,
        unsafe slot.pointee.base == base,
        unsafe slot.pointee.bytes == bytes
      {
        unsafe slot.pointee.state = unsealingState
        gate.unlock()
        return index
      }
      index += 1
    }
    gate.unlock()
    failures.wrappingAdd(1, ordering: .relaxed)
    return nil
  }

  private func finishRangeUnseal(_ slotIndex: Int) {
    releaseRangeReservation(slotIndex)
    activeRanges.wrappingSubtract(1, ordering: .relaxed)
  }

  public func sealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool {
    guard let slot = unsafe reserveRange(
      unsafe text, sealingState: ProbeVerifiedRangeState.textSealing)
    else { return false }
    // Fetch coherence is part of the write-to-execute transition. The bytes
    // were copied and validated while writable; if the architecture cannot
    // prove every CPU will fetch those exact bytes, no permission change may
    // make them a candidate probe entry.
    guard unsafe ports.synchronizeVerifiedProbeInstructions(text),
      unsafe ports.makeVerifiedProbeTextExecutable(text)
    else {
      releaseRangeReservation(slot)
      return false
    }
    finishRangeSeal(slot, sealedState: ProbeVerifiedRangeState.textSealed)
    return true
  }

  public func unsealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) {
    guard let slot = unsafe takeSealedRange(
      unsafe text,
      sealedState: ProbeVerifiedRangeState.textSealed,
      unsealingState: ProbeVerifiedRangeState.textUnsealing)
    else { return }
    unsafe ports.makeVerifiedProbeTextWritable(text)
    finishRangeUnseal(slot)
  }

  public func sealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) -> Bool {
    guard UInt64(page.count) == UInt64(ProbeHelperVectorPageAlignment),
      let slot = unsafe reserveRange(
        unsafe page, sealingState: ProbeVerifiedRangeState.vectorSealing)
    else { return false }
    guard unsafe ports.makeVerifiedProbeVectorReadOnly(page) else {
      releaseRangeReservation(slot)
      return false
    }
    finishRangeSeal(slot, sealedState: ProbeVerifiedRangeState.vectorSealed)
    return true
  }

  public func unsealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) {
    guard let slot = unsafe takeSealedRange(
      unsafe page,
      sealedState: ProbeVerifiedRangeState.vectorSealed,
      unsealingState: ProbeVerifiedRangeState.vectorUnsealing)
    else { return }
    unsafe ports.makeVerifiedProbeVectorWritable(page)
    finishRangeUnseal(slot)
  }

  private func freshToken() -> UInt64 {
    while true {
      let token = nextToken.wrappingAdd(1, ordering: .relaxed).newValue
      if token != 0 { return token }
    }
  }

  public func pinVerifiedProbeMap(
    _ memory: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> ProbeMapMemory? {
    guard bytes != 0, bytes <= UInt64(Int.max) else { return nil }
    let object = UInt64(UInt(bitPattern: memory))
    guard object != 0 else { return nil }

    gate.lock()
    var free = -1
    var index = 0
    while index < pinCapacity {
      if unsafe (pins + index).pointee.state == ProbeVerifiedPinState.free {
        free = index
        break
      }
      index += 1
    }
    guard free != -1 else {
      gate.unlock()
      return nil
    }
    let slot = unsafe pins + free
    let token = freshToken()
    unsafe slot.pointee.state = ProbeVerifiedPinState.reserving
    unsafe slot.pointee.token = token
    unsafe slot.pointee.object = object
    unsafe slot.pointee.bytes = bytes
    unsafe slot.pointee.memoryBase = 0
    unsafe slot.pointee.memoryBytes = 0
    gate.unlock()

    guard let pinned = unsafe ports.pinVerifiedProbeMemory(object: memory, bytes: bytes),
      let pinnedBase = pinned.baseAddress,
      UInt64(pinned.count) >= bytes,
      UInt(bitPattern: pinnedBase) % 8 == 0,
      UInt64(pinned.count) <= UInt64(Int.max)
    else {
      releasePinReservation(free)
      return nil
    }
    let memoryBase = UInt64(UInt(bitPattern: pinnedBase))
    gate.lock()
    unsafe slot.pointee.memoryBase = memoryBase
    unsafe slot.pointee.memoryBytes = UInt64(pinned.count)
    unsafe slot.pointee.state = ProbeVerifiedPinState.active
    gate.unlock()
    activePins.wrappingAdd(1, ordering: .relaxed)
    return unsafe ProbeMapMemory(token: token, bytes: pinned)
  }

  private func releasePinReservation(_ slotIndex: Int) {
    let slot = unsafe pins + slotIndex
    gate.lock()
    unsafe slot.pointee.state = ProbeVerifiedPinState.free
    unsafe slot.pointee.token = 0
    unsafe slot.pointee.object = 0
    unsafe slot.pointee.bytes = 0
    unsafe slot.pointee.memoryBase = 0
    unsafe slot.pointee.memoryBytes = 0
    gate.unlock()
  }

  public func unpinVerifiedProbeMap(_ token: UInt64) {
    guard token != 0 else {
      failures.wrappingAdd(1, ordering: .relaxed)
      return
    }
    gate.lock()
    var found = -1
    var index = 0
    while index < pinCapacity {
      let slot = unsafe pins + index
      if unsafe slot.pointee.token == token,
        unsafe slot.pointee.state == ProbeVerifiedPinState.active
      {
        unsafe slot.pointee.state = ProbeVerifiedPinState.releasing
        found = index
        break
      }
      index += 1
    }
    gate.unlock()
    guard found != -1 else {
      failures.wrappingAdd(1, ordering: .relaxed)
      return
    }

    let slot = unsafe pins + found
    let object = unsafe slot.pointee.object
    let bytes = unsafe slot.pointee.bytes
    let memoryBase = unsafe slot.pointee.memoryBase
    let memoryBytes = unsafe slot.pointee.memoryBytes
    guard let baseWord = UInt(exactly: memoryBase), baseWord != 0,
      let count = Int(exactly: memoryBytes),
      let memoryStart = unsafe UnsafeMutableRawPointer(bitPattern: baseWord)
    else {
      // A pin that passed validation cannot reach this case. Keep the slot
      // occupied rather than pretending its platform pin was released.
      failures.wrappingAdd(1, ordering: .relaxed)
      return
    }
    unsafe ports.unpinVerifiedProbeMemory(
      object: object, bytes: bytes,
      memory: UnsafeMutableRawBufferPointer(start: memoryStart, count: count))
    releasePinReservation(found)
    activePins.wrappingSubtract(1, ordering: .relaxed)
  }

  public func verifiedProbeMapKey() -> (UInt64, UInt64) {
    ports.verifiedProbeMapEntropy()
  }

  public func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64) {
    ports.verifiedProbeStackProtection()
  }

  public func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool {
    ports.verifiedProbeInstructionMetersArmed(cpus: cpus)
  }
}
