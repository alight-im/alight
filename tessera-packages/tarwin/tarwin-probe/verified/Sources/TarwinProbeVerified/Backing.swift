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
// boot. Pin lookup and release are constant-time through token-indexed slots;
// executable ranges live in one intrusive AVL tree keyed by base address, so
// overlap admission and exact release grow only logarithmically with resident
// probes, never with attach/detach history.

/// One range-table slot. Storage handed to `ProbeVerifiedBackingStore` is
/// owned by that store for the store's life; callers allocate it but do not
/// read or write the slots themselves. The integer states are implementation
/// details exposed only so fixed kernel storage can be typed.
public struct ProbeVerifiedRangeSlot {
  public var state: UInt8 = 0
  public var base: UInt64 = 0
  public var bytes: UInt64 = 0
  public var spanEnd: UInt64 = 0
  /// One-based intrusive AVL links, zero for none. The backing store owns
  /// them while the range is live; they are implementation state exposed only
  /// so fixed kernel storage can be typed.
  public var parent: Int = 0
  public var left: Int = 0
  public var right: Int = 0
  public var height: Int = 0
  /// One-based next free slot in the store's intrusive free chain, zero at
  /// the end. The store owns the chain while a slot is free.
  public var nextFree: Int = 0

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
  /// The reservation generation used in the next token this slot mints.
  /// It is implementation state exposed only so fixed kernel storage can be
  /// typed; callers never read or write it.
  public var tokenEpoch: UInt64 = 0
  /// One-based next free slot in the store's intrusive free chain, zero at
  /// the end. The store owns the chain while a slot is free.
  public var nextFree: Int = 0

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
  /// Whether every CPU in the exact population `cpus` has reserved its
  /// kernel-mode retired-instruction counter for probe metering. Once true
  /// for the population the reservation is boot-persistent; a mismatched or
  /// partial population is false rather than a prefix approximation, and
  /// refuses attachment rather than letting a zero-reading meter satisfy the
  /// run-time bound vacuously.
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
  /// The slot's token epoch exhausted. It is never reused, so a stale token
  /// can never name a later pin through arithmetic wraparound.
  static let spent: UInt8 = 4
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
  /// One-based head of the intrusive free chain in `ProbeVerifiedPinSlot`.
  /// The chain is mutated only under `gate`; the atomic representation keeps
  /// the noncopyable store sendable without making the chain a second owner.
  private let firstFreePin = Atomic<Int>(0)
  /// One-based head of the free range chain and root of the live-range AVL
  /// tree. Both are mutated only under `gate`.
  private let firstFreeRange = Atomic<Int>(0)
  private let rangeRoot = Atomic<Int>(0)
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
    var rangeFreeHead = 0
    var index = rangeStorage.count
    while index > 0 {
      index -= 1
      var slot = ProbeVerifiedRangeSlot()
      slot.nextFree = rangeFreeHead
      unsafe (rangeBase + index).pointee = slot
      rangeFreeHead = index + 1
    }
    firstFreeRange.store(rangeFreeHead, ordering: .relaxed)
    rangeRoot.store(0, ordering: .relaxed)
    var freeHead = 0
    index = pinStorage.count
    while index > 0 {
      index -= 1
      var slot = ProbeVerifiedPinSlot()
      slot.nextFree = freeHead
      unsafe (pinBase + index).pointee = slot
      freeHead = index + 1
    }
    firstFreePin.store(freeHead, ordering: .relaxed)
  }

  public var rangeCount: UInt64 { activeRanges.load(ordering: .relaxed) }
  public var pinCount: UInt64 { activePins.load(ordering: .relaxed) }
  /// Unknown-token unpins and unseals that named no exact live range. These
  /// are composition bugs; the count is diagnostic evidence, never a recovery
  /// path.
  public var failureCount: UInt64 { failures.load(ordering: .relaxed) }

  // The range tree and both free chains use one-based slot numbers so zero
  // can mean none without an optional payload in fixed storage. Every helper
  // in this group is called with `gate` held; platform primitives remain
  // outside the lock as documented on the store.

  private func rangeHeight(_ node: Int) -> Int {
    guard node != 0 else { return 0 }
    return unsafe (ranges + (node - 1)).pointee.height
  }

  private func updateRangeHeight(_ node: Int) {
    guard node != 0 else { return }
    let slot = unsafe ranges + (node - 1)
    let left = unsafe slot.pointee.left
    let right = unsafe slot.pointee.right
    unsafe slot.pointee.height = 1 + max(rangeHeight(left), rangeHeight(right))
  }

  private func rangeBalance(_ node: Int) -> Int {
    guard node != 0 else { return 0 }
    let slot = unsafe ranges + (node - 1)
    let left = unsafe slot.pointee.left
    let right = unsafe slot.pointee.right
    return rangeHeight(left) - rangeHeight(right)
  }

  private func rangeParent(_ node: Int) -> Int {
    guard node != 0 else { return 0 }
    return unsafe (ranges + (node - 1)).pointee.parent
  }

  private func rotateRangeLeft(_ x: Int) -> Int {
    let xSlot = unsafe ranges + (x - 1)
    let y = unsafe xSlot.pointee.right
    guard y != 0 else { return x }
    let ySlot = unsafe ranges + (y - 1)
    let middle = unsafe ySlot.pointee.left
    let xParent = unsafe xSlot.pointee.parent

    unsafe xSlot.pointee.right = middle
    if middle != 0 {
      unsafe (ranges + (middle - 1)).pointee.parent = x
    }
    unsafe ySlot.pointee.parent = xParent
    if xParent == 0 {
      rangeRoot.store(y, ordering: .relaxed)
    } else {
      let parentSlot = unsafe ranges + (xParent - 1)
      if unsafe parentSlot.pointee.left == x {
        unsafe parentSlot.pointee.left = y
      } else {
        unsafe parentSlot.pointee.right = y
      }
    }
    unsafe ySlot.pointee.left = x
    unsafe xSlot.pointee.parent = y
    updateRangeHeight(x)
    updateRangeHeight(y)
    return y
  }

  private func rotateRangeRight(_ y: Int) -> Int {
    let ySlot = unsafe ranges + (y - 1)
    let x = unsafe ySlot.pointee.left
    guard x != 0 else { return y }
    let xSlot = unsafe ranges + (x - 1)
    let middle = unsafe xSlot.pointee.right
    let yParent = unsafe ySlot.pointee.parent

    unsafe ySlot.pointee.left = middle
    if middle != 0 {
      unsafe (ranges + (middle - 1)).pointee.parent = y
    }
    unsafe xSlot.pointee.parent = yParent
    if yParent == 0 {
      rangeRoot.store(x, ordering: .relaxed)
    } else {
      let parentSlot = unsafe ranges + (yParent - 1)
      if unsafe parentSlot.pointee.left == y {
        unsafe parentSlot.pointee.left = x
      } else {
        unsafe parentSlot.pointee.right = x
      }
    }
    unsafe xSlot.pointee.right = y
    unsafe ySlot.pointee.parent = x
    updateRangeHeight(y)
    updateRangeHeight(x)
    return x
  }

  private func rebalanceRanges(from start: Int) {
    var node = start
    while node != 0 {
      updateRangeHeight(node)
      let balance = rangeBalance(node)
      var subtreeRoot = node
      if balance > 1 {
        let left = unsafe (ranges + (node - 1)).pointee.left
        if rangeBalance(left) < 0 {
          _ = rotateRangeLeft(left)
        }
        subtreeRoot = rotateRangeRight(node)
      } else if balance < -1 {
        let right = unsafe (ranges + (node - 1)).pointee.right
        if rangeBalance(right) > 0 {
          _ = rotateRangeRight(right)
        }
        subtreeRoot = rotateRangeLeft(node)
      }
      node = rangeParent(subtreeRoot)
    }
  }

  /// Whether inserting `[base, spanEnd)` would overlap a live or transitional
  /// range. Because the tree contains only nonoverlapping ranges, the nearest
  /// predecessor and successor around the insertion point are the only two
  /// possible witnesses.
  private func rangeWouldOverlap(base: UInt64, spanEnd: UInt64) -> Bool {
    var node = rangeRoot.load(ordering: .relaxed)
    var predecessor = 0
    var successor = 0
    while node != 0 {
      let slot = unsafe ranges + (node - 1)
      let nodeBase = unsafe slot.pointee.base
      if nodeBase == base { return true }
      if base < nodeBase {
        successor = node
        node = unsafe slot.pointee.left
      } else {
        predecessor = node
        node = unsafe slot.pointee.right
      }
    }
    if successor != 0 {
      let slot = unsafe ranges + (successor - 1)
      if unsafe slot.pointee.base < spanEnd { return true }
    }
    if predecessor != 0 {
      let slot = unsafe ranges + (predecessor - 1)
      let predecessorEnd = unsafe slot.pointee.spanEnd
      if base < predecessorEnd { return true }
    }
    return false
  }

  private func insertRangeNode(_ node: Int, base: UInt64) {
    let slot = unsafe ranges + (node - 1)
    unsafe slot.pointee.parent = 0
    unsafe slot.pointee.left = 0
    unsafe slot.pointee.right = 0
    unsafe slot.pointee.height = 1

    var current = rangeRoot.load(ordering: .relaxed)
    guard current != 0 else {
      rangeRoot.store(node, ordering: .relaxed)
      return
    }
    var parent = 0
    var insertLeft = false
    while current != 0 {
      parent = current
      let parentSlot = unsafe ranges + (current - 1)
      let parentBase = unsafe parentSlot.pointee.base
      if base < parentBase {
        current = unsafe parentSlot.pointee.left
        insertLeft = true
      } else {
        current = unsafe parentSlot.pointee.right
        insertLeft = false
      }
    }
    let parentSlot = unsafe ranges + (parent - 1)
    unsafe slot.pointee.parent = parent
    if insertLeft {
      unsafe parentSlot.pointee.left = node
    } else {
      unsafe parentSlot.pointee.right = node
    }
    rebalanceRanges(from: parent)
  }

  private func rangeMinimum(_ node: Int) -> Int {
    var current = node
    while current != 0 {
      let left = unsafe (ranges + (current - 1)).pointee.left
      if left == 0 { return current }
      current = left
    }
    return 0
  }

  private func transplantRange(_ old: Int, _ new: Int) {
    let oldSlot = unsafe ranges + (old - 1)
    let parent = unsafe oldSlot.pointee.parent
    if parent == 0 {
      rangeRoot.store(new, ordering: .relaxed)
    } else {
      let parentSlot = unsafe ranges + (parent - 1)
      if unsafe parentSlot.pointee.left == old {
        unsafe parentSlot.pointee.left = new
      } else {
        unsafe parentSlot.pointee.right = new
      }
    }
    if new != 0 {
      unsafe (ranges + (new - 1)).pointee.parent = parent
    }
  }

  /// Remove `node` from the AVL tree and return its physical slot to the free
  /// chain. A two-child delete relinks the successor node into the removed
  /// position rather than copying ownership facts: range slots may be in a
  /// platform primitive outside the gate, so every live or transitional slot
  /// must keep the physical identity its seal or unseal operation will finish.
  private func removeRangeNode(_ node: Int) {
    let slot = unsafe ranges + (node - 1)
    let left = unsafe slot.pointee.left
    let right = unsafe slot.pointee.right
    var rebalanceStart = 0

    if left == 0 || right == 0 {
      let child = left != 0 ? left : right
      rebalanceStart = unsafe slot.pointee.parent
      transplantRange(node, child)
    } else {
      let successor = rangeMinimum(right)
      let successorSlot = unsafe ranges + (successor - 1)
      let successorParent = unsafe successorSlot.pointee.parent
      let nodeHeight = unsafe slot.pointee.height

      if successorParent == node {
        transplantRange(node, successor)
        rebalanceStart = successor
      } else {
        let successorChild = unsafe successorSlot.pointee.right
        transplantRange(successor, successorChild)
        transplantRange(node, successor)
        unsafe successorSlot.pointee.right = right
        unsafe (ranges + (right - 1)).pointee.parent = successor
        rebalanceStart = successorParent
      }
      unsafe successorSlot.pointee.left = left
      unsafe (ranges + (left - 1)).pointee.parent = successor
      unsafe successorSlot.pointee.height = nodeHeight
      // In the indirect case the first transplant detached the successor
      // before the second installed it in the removed position.
    }

    unsafe slot.pointee.state = ProbeVerifiedRangeState.free
    unsafe slot.pointee.base = 0
    unsafe slot.pointee.bytes = 0
    unsafe slot.pointee.spanEnd = 0
    unsafe slot.pointee.parent = 0
    unsafe slot.pointee.left = 0
    unsafe slot.pointee.right = 0
    unsafe slot.pointee.height = 0
    unsafe slot.pointee.nextFree = firstFreeRange.load(ordering: .relaxed)
    firstFreeRange.store(node, ordering: .relaxed)
    rebalanceRanges(from: rebalanceStart)
  }

  private func reserveRange(
    _ buffer: UnsafeMutableRawBufferPointer, sealingState: UInt8
  ) -> Int? {
    guard let baseAddress = buffer.baseAddress else { return nil }
    let base = UInt64(UInt(bitPattern: baseAddress))
    let bytes = UInt64(buffer.count)
    guard let spanEnd = probeVerifiedPageSpanEnd(base: base, bytes: bytes) else { return nil }
    gate.lock()
    guard !rangeWouldOverlap(base: base, spanEnd: spanEnd) else {
      gate.unlock()
      return nil
    }
    let freeHead = firstFreeRange.load(ordering: .relaxed)
    guard freeHead != 0, freeHead <= rangeCapacity else {
      gate.unlock()
      return nil
    }
    let free = freeHead - 1
    let slot = unsafe ranges + free
    guard unsafe slot.pointee.state == ProbeVerifiedRangeState.free else {
      gate.unlock()
      return nil
    }
    let nextFreeRange = unsafe slot.pointee.nextFree
    firstFreeRange.store(nextFreeRange, ordering: .relaxed)
    unsafe slot.pointee.nextFree = 0
    unsafe slot.pointee.state = sealingState
    unsafe slot.pointee.base = base
    unsafe slot.pointee.bytes = bytes
    unsafe slot.pointee.spanEnd = spanEnd
    insertRangeNode(freeHead, base: base)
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
    gate.lock()
    removeRangeNode(slotIndex + 1)
    gate.unlock()
  }

  private func takeSealedRange(
    _ buffer: UnsafeMutableRawBufferPointer, sealedState: UInt8, unsealingState: UInt8
  ) -> Int? {
    guard let baseAddress = buffer.baseAddress else { return nil }
    let base = UInt64(UInt(bitPattern: baseAddress))
    let bytes = UInt64(buffer.count)
    gate.lock()
    var node = rangeRoot.load(ordering: .relaxed)
    while node != 0 {
      let slot = unsafe ranges + (node - 1)
      let nodeBase = unsafe slot.pointee.base
      if base < nodeBase {
        node = unsafe slot.pointee.left
      } else if base > nodeBase {
        node = unsafe slot.pointee.right
      } else {
        if unsafe slot.pointee.state == sealedState,
          unsafe slot.pointee.bytes == bytes
        {
          unsafe slot.pointee.state = unsealingState
          gate.unlock()
          return node - 1
        }
        break
      }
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

  /// The unique nonzero token a slot mints at its current epoch. The mixed
  /// radix representation makes the slot index recoverable without a table
  /// scan: tokens are `epoch * pinCapacity + index + 1`. Overflow refuses the
  /// reservation rather than allowing arithmetic to alias two pins.
  private func tokenForPin(_ index: Int) -> UInt64? {
    let slot = unsafe pins + index
    let epoch = unsafe slot.pointee.tokenEpoch
    let (product, overflow) = epoch.multipliedReportingOverflow(by: UInt64(pinCapacity))
    guard !overflow else { return nil }
    let (token, addOverflow) = product.addingReportingOverflow(UInt64(index + 1))
    guard !addOverflow, token != 0 else { return nil }
    return token
  }

  /// Pin exactly the Memory object bytes needed by one probe map. The
  /// returned token is nonzero, generation-protected and directly names its
  /// owning slot; it remains opaque to callers. Nil means the object,
  /// extent, platform pin or fixed capacity was invalid or unavailable and
  /// leaves no reservation behind.
  public func pinVerifiedProbeMap(
    _ memory: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> ProbeMapMemory? {
    guard bytes != 0, bytes <= UInt64(Int.max) else { return nil }
    let object = UInt64(UInt(bitPattern: memory))
    guard object != 0 else { return nil }

    gate.lock()
    var freeHead = firstFreePin.load(ordering: .relaxed)
    var free = -1
    var token: UInt64 = 0
    while freeHead != 0 && freeHead <= pinCapacity {
      let candidate = freeHead - 1
      let candidateSlot = unsafe pins + candidate
      guard unsafe candidateSlot.pointee.state == ProbeVerifiedPinState.free else {
        gate.unlock()
        return nil
      }
      if let minted = tokenForPin(candidate) {
        free = candidate
        token = minted
        break
      }
      // Arithmetic exhaustion never reenters the free chain: a future token
      // from this slot could otherwise alias one already released.
      let nextFreePin = unsafe candidateSlot.pointee.nextFree
      unsafe candidateSlot.pointee.state = ProbeVerifiedPinState.spent
      unsafe candidateSlot.pointee.nextFree = 0
      firstFreePin.store(nextFreePin, ordering: .relaxed)
      freeHead = nextFreePin
    }
    guard free != -1 else {
      gate.unlock()
      return nil
    }
    let slot = unsafe pins + free
    let nextFreePin = unsafe slot.pointee.nextFree
    firstFreePin.store(nextFreePin, ordering: .relaxed)
    unsafe slot.pointee.nextFree = 0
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
      releasePinReservation(free, advancingEpoch: false)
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

  private func releasePinReservation(_ slotIndex: Int, advancingEpoch: Bool) {
    let slot = unsafe pins + slotIndex
    gate.lock()
    if advancingEpoch {
      let advanced = unsafe slot.pointee.tokenEpoch.addingReportingOverflow(1)
      guard !advanced.overflow else {
        unsafe slot.pointee.state = ProbeVerifiedPinState.spent
        unsafe slot.pointee.token = 0
        unsafe slot.pointee.object = 0
        unsafe slot.pointee.bytes = 0
        unsafe slot.pointee.memoryBase = 0
        unsafe slot.pointee.memoryBytes = 0
        gate.unlock()
        return
      }
      unsafe slot.pointee.tokenEpoch = advanced.partialValue
    }
    unsafe slot.pointee.state = ProbeVerifiedPinState.free
    unsafe slot.pointee.token = 0
    unsafe slot.pointee.object = 0
    unsafe slot.pointee.bytes = 0
    unsafe slot.pointee.memoryBase = 0
    unsafe slot.pointee.memoryBytes = 0
    unsafe slot.pointee.nextFree = firstFreePin.load(ordering: .relaxed)
    firstFreePin.store(slotIndex + 1, ordering: .relaxed)
    gate.unlock()
  }

  /// Release the live pin named exactly by `token`. The operation is
  /// constant-time in the fixed table: the token carries its slot position
  /// and generation. Zero, stale, already released and otherwise unknown
  /// tokens invoke no platform unpin and are counted as composition
  /// failures; a valid token invalidates its generation only after the
  /// platform pin has actually been released.
  public func unpinVerifiedProbeMap(_ token: UInt64) {
    guard token != 0 else {
      failures.wrappingAdd(1, ordering: .relaxed)
      return
    }
    // The token itself names its slot in mixed radix. A stale token may
    // collide with the slot numerically only after epoch wraparound, which
    // reservation refuses rather than minting.
    let position = (token - 1) % UInt64(pinCapacity)
    guard position <= UInt64(Int.max) else {
      failures.wrappingAdd(1, ordering: .relaxed)
      return
    }
    let found = Int(position)
    var reserved = false
    gate.lock()
    let slot = unsafe pins + found
    if unsafe slot.pointee.token == token,
      unsafe slot.pointee.state == ProbeVerifiedPinState.active
    {
      unsafe slot.pointee.state = ProbeVerifiedPinState.releasing
      reserved = true
    }
    gate.unlock()
    guard reserved else {
      failures.wrappingAdd(1, ordering: .relaxed)
      return
    }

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
    releasePinReservation(found, advancingEpoch: true)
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
