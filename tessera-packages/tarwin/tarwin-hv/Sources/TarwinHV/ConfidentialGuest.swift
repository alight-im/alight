import TarwinHVNested

// §23.6 confidential guests. This file is the machine-independent lifecycle
// that Arm CCA, AMD SEV-SNP, Intel TDX and the hosted confidential-machine
// model share: private frames are reserved before hardware donation, initial
// memory and vCPU state are measured before activation, activation closes the
// measurement, post-activation population is zeroed memory only, reclaiming
// an active guest's page leaves a tombstone, and attestation is generated only
// after both private-memory halves of the transfer have been proved.
//
// The type deliberately does not know a vendor measurement algorithm or a
// vendor CPU-control structure. Those are the platform port's hardware facts.
// What cannot be vendor-specific is the ownership and publication ordering;
// centralizing it here prevents each architecture port from inventing a
// slightly different confidential guest.

/// State of one private-page slot in the confidential-guest radix index.
/// The frame number occupies the rest of the encoded word, so no per-page
/// allocation or second lookup table exists in the kernel profile.
public enum ConfidentialGuestPageState: UInt64, Equatable, Sendable {
  /// Hardware owns the frame as this guest's private page.
  case populated = 1
  /// An active guest once had a page here. The address may never be
  /// populated again: putting new contents at an address whose old contents
  /// were part of the guest's execution would let the kernel substitute
  /// memory underneath a measurement boundary after activation.
  case reclaimedTombstone = 2
  /// Hardware donation or rollback ended in an unknown partial state. The
  /// frame remains unavailable until the machine composition drains the
  /// platform-specific quarantine; it is never silently reused.
  case quarantined = 3
}

/// One decoded private-page slot.
public struct ConfidentialGuestPage: Equatable, Sendable {
  public let address: UInt64
  public let frame: UInt64
  public let state: ConfidentialGuestPageState

  public init(address: UInt64, frame: UInt64, state: ConfidentialGuestPageState) {
    self.address = address
    self.frame = frame
    self.state = state
  }
}

public enum ConfidentialGuestPageInsert: Equatable, Sendable {
  case inserted
  case invalid
  case occupied
  case capacity
  case corruptIndex
}

/// A five-level radix index of a confidential guest's private pages.
///
/// The index exists because confidential-page lookup, insertion and reclaim
/// must cost a fixed number of memory accesses however many pages the machine
/// already has. A sorted extent or page array would make every insertion or
/// membership check a scan or a move of machine history. Here each level has
/// 512 nine-bit slots and the walk length is fixed at five, covering every
/// guest page number representable in the 52-bit physical-address ceiling.
/// Nodes are one exactly page-sized block of 512 words supplied by the
/// caller; no heap allocation, dynamically sized array or machine-global
/// registry exists here.
///
/// Empty nodes are recycled on the insertion-failure and construction-reclaim
/// paths. Active-guest tombstones intentionally retain their nodes because
/// they are architectural anti-substitution evidence for the lifetime of the
/// virtual machine.
public struct ConfidentialGuestPageIndex {
  public static let nodeSlots = 512
  public static let levels = 5

  private let storage: UnsafeMutableBufferPointer<UInt64>
  private let nodeCapacity: Int
  private let geometry: ConfidentialGuestGeometry
  private var allocatedNodes: Int
  private var freeNodes: UInt64
  private var freeNodeCount: Int

  /// Create the index over caller-owned machine storage. The first 512 words
  /// are the root node and are initialized here; remaining nodes are created
  /// only when an insertion needs them. Storage may be larger than the nodes
  /// a machine ever uses, but the unused tail is not examined or zeroed.
  ///
  /// The caller keeps the storage pinned and serialized on the virtual
  /// machine's address-space lane. Mutation outside that lane is invalid
  /// machine state, exactly as mutation of the stage-two tables would be.
  // Invariant: `storage` remains live, pinned, naturally aligned for a word
  // and exclusively accessed under the caller's serialized VM lane.
  public init?(
    storage: UnsafeMutableBufferPointer<UInt64>, geometry: ConfidentialGuestGeometry
  ) {
    guard storage.count >= Self.nodeSlots else { return nil }
    self.storage = storage
    nodeCapacity = storage.count / Self.nodeSlots
    self.geometry = geometry
    allocatedNodes = 1
    freeNodes = 0
    freeNodeCount = 0
    for index in 0..<Self.nodeSlots { storage[index] = 0 }
  }

  private func nodeBase(_ node: Int) -> Int { node * Self.nodeSlots }

  private func childIndex(_ encoded: UInt64) -> Int? {
    guard encoded != 0, encoded <= UInt64(allocatedNodes) else { return nil }
    let index = Int(encoded - 1)
    return index > 0 && index < allocatedNodes ? index : nil
  }

  private func zeroNode(_ node: Int) {
    let base = nodeBase(node)
    for index in 0..<Self.nodeSlots { storage[base + index] = 0 }
  }

  private mutating func allocateNode() -> Int? {
    let node: Int
    if freeNodes != 0 {
      guard freeNodeCount > 0, freeNodes <= UInt64(allocatedNodes) else { return nil }
      node = Int(freeNodes - 1)
      guard node > 0 && node < allocatedNodes else { return nil }
      let encodedNext = storage[nodeBase(node)]
      freeNodes = encodedNext
      freeNodeCount -= 1
    } else {
      guard allocatedNodes < nodeCapacity else { return nil }
      node = allocatedNodes
      allocatedNodes += 1
    }
    zeroNode(node)
    return node
  }

  private mutating func deallocateNode(_ node: Int) {
    guard node > 0 && node < allocatedNodes else { return }
    zeroNode(node)
    storage[nodeBase(node)] = freeNodes
    freeNodes = UInt64(node + 1)
    freeNodeCount += 1
  }

  private func pageKey(_ address: UInt64) -> UInt64? {
    guard geometry.isPrivatePageBase(address) else { return nil }
    let key = address >> geometry.pageShift
    // Five radix levels carry 45 page-number bits. This is wider than the
    // 40 bits a 52-bit 4-KiB machine can ever use, but keeping the walk
    // fixed removes a geometry-dependent algorithm shape.
    return key >> 45 == 0 ? key : nil
  }

  private func slot(_ key: UInt64, level: Int) -> Int {
    Int((key >> UInt64(level * 9)) & UInt64(Self.nodeSlots - 1))
  }

  /// The number of nodes insertion needs beyond those already linked. This
  /// preflight lets donation begin only after both frame ownership and all
  /// metadata capacity are known to exist.
  private func missingNodeCount(_ key: UInt64) -> Int? {
    var node = 0
    var level = Self.levels - 1
    while level > 0 {
      let encoded = storage[nodeBase(node) + slot(key, level: level)]
      if encoded == 0 { return level }
      guard let child = childIndex(encoded) else { return nil }
      node = child
      level -= 1
    }
    return 0
  }

  /// Decode the slot at one private page base. Absence, tombstone and
  /// quarantine are distinct states because their reuse rules differ.
  public func page(at address: UInt64) -> ConfidentialGuestPage? {
    guard let key = pageKey(address) else { return nil }
    var node = 0
    var level = Self.levels - 1
    while level > 0 {
      let encoded = storage[nodeBase(node) + slot(key, level: level)]
      guard encoded != 0, let child = childIndex(encoded) else { return nil }
      node = child
      level -= 1
    }
    let encoded = storage[nodeBase(node) + slot(key, level: 0)]
    guard encoded != 0, let state = ConfidentialGuestPageState(rawValue: encoded & 0xf)
    else { return nil }
    let frame = (encoded >> 4) << geometry.pageShift
    return ConfidentialGuestPage(address: address, frame: frame, state: state)
  }

  /// Whether inserting a currently absent private page can allocate every
  /// radix node it needs. This is a pure capacity proof; it does not reserve
  /// or mutate the index. Serialization on the VM lane turns it into an exact
  /// precondition of the insertion that follows.
  public func canInsertPage(at address: UInt64) -> Bool {
    guard let key = pageKey(address), page(at: address) == nil,
      let missing = missingNodeCount(key)
    else { return false }
    return missing <= freeNodeCount + (nodeCapacity - allocatedNodes)
  }

  private mutating func insertPopulatedUnchecked(address: UInt64, frame: UInt64) -> Bool {
    guard let key = pageKey(address) else { return false }
    var node = 0
    var level = Self.levels - 1
    while level > 0 {
      let parent = nodeBase(node) + slot(key, level: level)
      let encoded = storage[parent]
      if encoded == 0 {
        guard let child = allocateNode() else { return false }
        storage[parent] = UInt64(child + 1)
        node = child
      } else {
        guard let child = childIndex(encoded) else { return false }
        node = child
      }
      level -= 1
    }
    let leaf = nodeBase(node) + slot(key, level: 0)
    guard storage[leaf] == 0 else { return false }
    storage[leaf] = ((frame >> geometry.pageShift) << 4)
      | ConfidentialGuestPageState.populated.rawValue
    return true
  }

  /// Insert one donated frame as a populated private page. The frame must be
  /// naturally aligned to the machine page and inside Tarwin's 52-bit machine
  /// physical-address ceiling. Capacity failures happen before any linkage is
  /// changed; corruption of the caller-serialized index is reported rather
  /// than repaired by guessing.
  public mutating func insertPopulated(address: UInt64, frame: UInt64) -> ConfidentialGuestPageInsert {
    guard geometry.isPrivatePageBase(address),
      frame < UInt64(1) << 52, frame & (geometry.pageBytes - 1) == 0,
      let key = pageKey(address)
    else { return .invalid }
    guard page(at: address) == nil else { return .occupied }
    guard let missing = missingNodeCount(key) else { return .corruptIndex }
    guard missing <= freeNodeCount + (nodeCapacity - allocatedNodes) else { return .capacity }
    return insertPopulatedUnchecked(address: address, frame: frame) ? .inserted : .corruptIndex
  }

  private func nodeIsEmpty(_ node: Int) -> Bool {
    let base = nodeBase(node)
    for index in 0..<Self.nodeSlots where storage[base + index] != 0 { return false }
    return true
  }

  /// Clear a leaf and recycle every now-empty node beneath the root. The
  /// walk is bounded by five levels and each node has exactly 512 slots, so
  /// trimming does not cost more as the number of other private pages grows.
  private mutating func clearLeaf(address: UInt64) -> Bool {
    guard let key = pageKey(address) else { return false }
    var nodes = InlineArray<5, Int>(repeating: 0)
    var slots = InlineArray<5, Int>(repeating: 0)
    var node = 0
    var level = Self.levels - 1
    nodes[level] = node
    while level > 0 {
      let s = slot(key, level: level)
      slots[level] = s
      let encoded = storage[nodeBase(node) + s]
      guard encoded != 0, let child = childIndex(encoded) else { return false }
      node = child
      level -= 1
      nodes[level] = node
    }
    let leafSlot = slot(key, level: 0)
    slots[0] = leafSlot
    guard storage[nodeBase(node) + leafSlot] != 0 else { return false }
    storage[nodeBase(node) + leafSlot] = 0

    var trimLevel = 0
    while trimLevel < Self.levels - 1 {
      let child = nodes[trimLevel]
      guard nodeIsEmpty(child) else { break }
      let parent = nodes[trimLevel + 1]
      storage[nodeBase(parent) + slots[trimLevel + 1]] = 0
      deallocateNode(child)
      trimLevel += 1
    }
    return true
  }

  /// Remove one leaf. A false answer means the address was absent or the
  /// serialized radix structure is corrupt; the platform's reclaim decision
  /// is made by `ConfidentialGuestMachine`, not here.
  public mutating func removePage(at address: UInt64) -> ConfidentialGuestPage? {
    guard let page = page(at: address) else { return nil }
    guard clearLeaf(address: address) else { return nil }
    return page
  }

  /// Change a leaf's state without changing its frame. Tombstones preserve
  /// the anti-substitution evidence of an active machine; they are not free
  /// memory metadata and are therefore never trimmed as an empty node.
  public mutating func changeState(at address: UInt64, to state: ConfidentialGuestPageState) -> Bool {
    guard let key = pageKey(address), let old = page(at: address) else { return false }
    var node = 0
    var level = Self.levels - 1
    while level > 0 {
      let encoded = storage[nodeBase(node) + slot(key, level: level)]
      guard encoded != 0, let child = childIndex(encoded) else { return false }
      node = child
      level -= 1
    }
    let leaf = nodeBase(node) + slot(key, level: 0)
    guard storage[leaf] != 0 else { return false }
    storage[leaf] = ((old.frame >> geometry.pageShift) << 4) | state.rawValue
    return true
  }

  /// Find one populated page using a fixed-depth depth-first radix walk.
  /// This is teardown evidence, not a lookup used for ordinary population;
  /// its cost is proportional to allocated metadata nodes, never to unrelated
  /// guests or machine history. Callers must not mutate the index until the
  /// returned page has been processed.
  public func firstPopulatedPage() -> ConfidentialGuestPage? {
    var nodes = InlineArray<5, Int>(repeating: 0)
    var nextSlots = InlineArray<5, Int>(repeating: 0)
    var keys = InlineArray<5, UInt64>(repeating: 0)
    var depth = 0
    nodes[0] = 0

    while depth >= 0 {
      let level = Self.levels - 1 - depth
      if nextSlots[depth] >= Self.nodeSlots {
        depth -= 1
        continue
      }
      let s = nextSlots[depth]
      nextSlots[depth] += 1
      let node = nodes[depth]
      let encoded = storage[nodeBase(node) + s]
      guard encoded != 0 else { continue }
      let key = (keys[depth] << 9) | UInt64(s)
      if level == 0 {
        guard let state = ConfidentialGuestPageState(rawValue: encoded & 0xf),
          state == .populated
        else { continue }
        let address = key << geometry.pageShift
        let frame = (encoded >> 4) << geometry.pageShift
        return ConfidentialGuestPage(address: address, frame: frame, state: state)
      }
      guard let child = childIndex(encoded), depth + 1 < Self.levels else { return nil }
      depth += 1
      nodes[depth] = child
      nextSlots[depth] = 0
      keys[depth] = key
    }
    return nil
  }

  /// Reconcile every populated page in one depth-first pass. The closure's
  /// true answer is exact evidence that the page no longer belongs to the
  /// guest; only then is its leaf cleared. False leaves the leaf populated
  /// and traversal continues with later pages, so one platform refusal cannot
  /// hide unrelated reclaimable frames behind the first radix entry.
  ///
  /// Empty radix nodes are deliberately not trimmed during this teardown pass:
  /// cutting links while walking them would make the traversal depend on the
  /// mutation it performs. The index itself is expected to die with the
  /// machine after reconciliation. The result is the number of pages still
  /// populated. The closure must not mutate this index.
  public mutating func reconcilePopulatedPages(
    _ body: (ConfidentialGuestPage) -> Bool
  ) -> UInt64 {
    var remaining: UInt64 = 0
    var nodes = InlineArray<5, Int>(repeating: 0)
    var nextSlots = InlineArray<5, Int>(repeating: 0)
    var keys = InlineArray<5, UInt64>(repeating: 0)
    var depth = 0
    nodes[0] = 0

    while depth >= 0 {
      let level = Self.levels - 1 - depth
      if nextSlots[depth] >= Self.nodeSlots {
        depth -= 1
        continue
      }
      let s = nextSlots[depth]
      nextSlots[depth] += 1
      let node = nodes[depth]
      let entryAddress = nodeBase(node) + s
      let encoded = storage[entryAddress]
      guard encoded != 0 else { continue }
      let key = (keys[depth] << 9) | UInt64(s)
      if level == 0 {
        guard let state = ConfidentialGuestPageState(rawValue: encoded & 0xf)
        else { return UInt64.max }
        if state != .populated { continue }
        let address = key << geometry.pageShift
        let frame = (encoded >> 4) << geometry.pageShift
        let page = ConfidentialGuestPage(address: address, frame: frame, state: state)
        if body(page) {
          storage[entryAddress] = 0
        } else {
          remaining += 1
        }
        continue
      }
      guard let child = childIndex(encoded), depth + 1 < Self.levels else {
        return UInt64.max
      }
      depth += 1
      nodes[depth] = child
      nextSlots[depth] = 0
      keys[depth] = key
    }
    return remaining
  }

  /// The number of radix nodes currently allocated, including the root.
  /// This is diagnostic and sizing evidence for machine compositions.
  public var allocatedNodeCount: Int { allocatedNodes - freeNodeCount }
}

/// The vendor-hardware half of confidential memory and measurement. Every
/// method is atomic at the single operation boundary:
///
/// - false from `populatePrivate` means no frame was donated, no measurement
///   changed and no hardware page state was published;
/// - true means hardware owns the frame until a later successful reclaim;
/// - false from `reclaimPrivate` means the page remains hardware-owned and
///   usable to the guest;
/// - true means instructions in flight have ended, the guest faults on later
///   access, and the returned frame has been scrubbed of confidential data;
/// - false from CPU creation or activation publishes no partial state.
///
/// The platform also owns the vendor measurement. In construction, a
/// successful population, construction reclaim or CPU creation extends it in
/// exact operation order; activation finalizes it. This policy object never
/// substitutes a software hash for platform evidence.
public protocol ConfidentialGuestPlatform {
  mutating func populatePrivate(
    address: UInt64, frame: UInt64, source: UnsafeRawPointer?, measured: Bool
  ) -> Bool
  mutating func reclaimPrivate(address: UInt64, frame: UInt64) -> Bool
  mutating func makeCPU(index: UInt64, entry: UInt64) -> Bool
  mutating func activate() -> Bool
  /// Quiesce every vCPU and end architectural execution without reclaiming
  /// private memory. False is exact pre-destruction state and may be retried;
  /// true permits the lifecycle's explicit page reclamation phase. There is
  /// no result that means “probably destroyed”: uncertain hardware teardown
  /// belongs in platform quarantine, not in this Boolean.
  mutating func destroy() -> Bool
  /// Produce platform-authenticated evidence for this exact challenge. Nil
  /// means the guest principal is not presently protected by admitted
  /// confidential hardware; it is not a memory failure.
  mutating func attestationReport(
    challenge: TVISAAttestationChallenge
  ) -> TVISAAttestationReport?
}

extension ConfidentialGuestPlatform {
  public mutating func attestationReport(
    challenge _: TVISAAttestationChallenge
  ) -> TVISAAttestationReport? { nil }
}

/// Machine-wide ownership of frames donated to confidential guests. A frame
/// is one guest's page at a time across every confidential machine, not merely
/// within one VM. Implementations serialize with the machine composition's
/// memory ownership lane.
public protocol ConfidentialFrameOwnership {
  mutating func takeFrame(_ frame: UInt64) -> Bool
  mutating func giveFrame(_ frame: UInt64)
}

/// Fixed-memory bitmap ownership for a contiguous range of machine frames.
///
/// Confidential platforms normally expose donated backing as a frame range
/// rather than as individually allocated objects. This implementation makes
/// that machine-wide rule explicit with one bit per frame: taking a clear bit
/// reserves the frame and giving it back clears the same bit. The storage is
/// supplied by the machine composition, so the owner works in the kernel's
/// allocation-free profile. Operations are one range division and one bitmap
/// access; they never scan frames already owned by other guests.
///
/// The owner is intentionally single-machine policy, not synchronization.
/// A composition that can populate two confidential machines concurrently
/// must serialize `takeFrame`/`giveFrame` on its memory-ownership lane, just
/// as it serializes the frame allocator whose range this bitmap shadows.
public struct ConfidentialFrameRangeOwnership: ConfidentialFrameOwnership {
  private let storage: UnsafeMutableBufferPointer<UInt64>
  private let baseFrame: UInt64
  private let frameCount: UInt64
  private let pageBytes: UInt64

  /// Create an owner for `frameCount` naturally aligned frames beginning at
  /// `baseFrame`. Every frame must fit below Tarwin's 52-bit machine
  /// physical-address ceiling and there must be one bitmap bit for each.
  /// Only the bits in use are initialized; bitmap tail storage is caller
  /// padding and is not scanned.
  public init?(
    storage: UnsafeMutableBufferPointer<UInt64>, baseFrame: UInt64,
    frameCount: UInt64, pageBytes: UInt64
  ) {
    guard pageBytes == 4096 || pageBytes == 16384,
      frameCount != 0,
      baseFrame & (pageBytes - 1) == 0,
      baseFrame < UInt64(1) << 52,
      frameCount <= UInt64(storage.count) &* 64
    else { return nil }
    let highestFrame = (UInt64(1) << 52) - pageBytes
    guard baseFrame <= highestFrame else { return nil }
    let availableFrameCount = ((highestFrame - baseFrame) / pageBytes) + 1
    guard frameCount <= availableFrameCount else { return nil }
    self.storage = storage
    self.baseFrame = baseFrame
    self.frameCount = frameCount
    self.pageBytes = pageBytes
    let usedBits = (frameCount + 63) / 64
    var word = 0
    while word < usedBits {
      storage[Int(word)] = 0
      word += 1
    }
  }

  private func bitIndex(of frame: UInt64) -> UInt64? {
    guard frame >= baseFrame else { return nil }
    let byteOffset = frame - baseFrame
    guard byteOffset % pageBytes == 0 else { return nil }
    let index = byteOffset / pageBytes
    return index < frameCount ? index : nil
  }

  /// Reserve one aligned frame in the range. False means it was malformed,
  /// outside the range or already held by a confidential guest. Success and
  /// failure are both exact because the composition serializes this bitmap
  /// with donation.
  public mutating func takeFrame(_ frame: UInt64) -> Bool {
    guard let index = bitIndex(of: frame) else { return false }
    let word = Int(index / 64)
    let bit = UInt64(1) << (index % 64)
    guard storage[word] & bit == 0 else { return false }
    storage[word] |= bit
    return true
  }

  /// Return one frame after the platform has proved private reclaim. Bits
  /// outside the range are ignored: ownership cannot manufacture authority
  /// over memory the machine composition did not place in this range.
  public mutating func giveFrame(_ frame: UInt64) {
    guard let index = bitIndex(of: frame) else { return }
    storage[Int(index / 64)] &= ~(UInt64(1) << (index % 64))
  }

  /// Whether the frame is currently reserved. This is diagnostic evidence
  /// for compositions and tests; reservation decisions remain `takeFrame`.
  public func holdsFrame(_ frame: UInt64) -> Bool {
    guard let index = bitIndex(of: frame) else { return false }
    return storage[Int(index / 64)] & (UInt64(1) << (index % 64)) != 0
  }
}

public enum ConfidentialGuestPhase: Equatable, Sendable {
  case constructing
  case active
  case destroyed
  /// Platform or index state diverged in a way rollback could not prove.
  /// Nothing is reusable through this object; teardown must use vendor
  /// quarantine evidence outside the ordinary lifecycle.
  case quarantined
}

public enum ConfidentialPopulationOutcome: Equatable, Sendable {
  case populated
  case invalid
  case occupied
  case capacity
  case frameUnavailable
  case hardwareRefused
  case destroyed
  case quarantined
}

public enum ConfidentialCPUOutcome: Equatable, Sendable {
  case created
  case invalid
  case hardwareRefused
  case unavailable
  /// The architectural 512-vCPU machine-object bound is already full. This
  /// is a lifecycle admission fact, not a platform measurement refusal.
  case limit
}

public enum ConfidentialAttestationOutcome: Equatable, Sendable {
  case written
  case unavailable
  case unprotected
  case challengeMemoryFault
  case reportMemoryFault
  case reportPublicationFailed
}

/// Fixed-shape private-memory access used by guest attestation. These are
/// platform/confidential-memory operations, not ordinary kernel reads of
/// private memory. Implementations preflight every touched page before use;
/// report publication is all-or-nothing or restores the original bytes on a
/// backing failure, matching the nested-attestation contract.
public protocol ConfidentialGuestMemoryPort {
  mutating func loadAttestationChallenge(address: UInt64) -> TVISAAttestationChallenge?
  mutating func validateAttestationReportDestination(address: UInt64) -> Bool
  mutating func storeAttestationReport(address: UInt64, report: TVISAAttestationReport) -> Bool
}

/// The allocation-free lifecycle of one confidential virtual machine.
///
/// Instances are value state inside the machine object and are serialized on
/// the same VM lane as mappings and vCPU creation. The type composes three
/// authorities without merging them: the radix index proves page state and
/// anti-substitution, frame ownership proves that no other confidential guest
/// holds the frame, and the platform performs donation, measurement, CPU
/// creation, activation and attestation.
public struct ConfidentialGuestMachine {
  public let geometry: ConfidentialGuestGeometry
  public private(set) var phase: ConfidentialGuestPhase = .constructing
  public private(set) var cpuCount: UInt64 = 0
  public private(set) var populatedPageCount: UInt64 = 0

  public init(geometry: ConfidentialGuestGeometry) {
    self.geometry = geometry
  }

  /// Donate one frame as a private page. Before hardware is asked, the exact
  /// page slot is proved absent, all radix metadata capacity exists and the
  /// machine-wide frame owner has reserved the frame. Only then may the
  /// platform publish or measure the donation. A platform refusal therefore
  /// has exact pre-donation state; corruption after donation quarantines the
  /// machine rather than releasing a frame whose hardware ownership is
  /// unknown.
  public mutating func populate<P: ConfidentialGuestPlatform, F: ConfidentialFrameOwnership>(
    index: inout ConfidentialGuestPageIndex,
    address: UInt64,
    frame: UInt64,
    source: UnsafeRawPointer?,
    platform: inout P,
    ownership: inout F
  ) -> ConfidentialPopulationOutcome {
    switch phase {
    case .destroyed: return .destroyed
    case .quarantined: return .quarantined
    case .constructing, .active: break
    }
    // An active machine may gain zeroed pages, but never bytes supplied by
    // the host: after activation those bytes would be outside the finalized
    // measurement and therefore indistinguishable from host injection.
    guard phase == .constructing || source == nil else { return .invalid }
    guard geometry.isPrivatePageBase(address),
      frame < UInt64(1) << 52, frame & (geometry.pageBytes - 1) == 0
    else { return .invalid }
    guard index.page(at: address) == nil else { return .occupied }
    guard index.canInsertPage(at: address) else { return .capacity }
    guard ownership.takeFrame(frame) else { return .frameUnavailable }
    guard platform.populatePrivate(
      address: address, frame: frame, source: source, measured: phase == .constructing)
    else {
      ownership.giveFrame(frame)
      return .hardwareRefused
    }
    guard index.insertPopulated(address: address, frame: frame) == .inserted else {
      // Capacity and shape were proved before the donation, so reaching this
      // point means serialized metadata and reality no longer agree. Reuse of
      // either the address or the frame would be a guess.
      phase = .quarantined
      return .quarantined
    }
    populatedPageCount += 1
    return .populated
  }

  /// Reclaim one private page. The platform operation must finish guest use
  /// and scrub the frame before ownership is returned. In construction a
  /// reclaimed address can be populated again because the measured reclaim is
  /// part of the pre-activation history; after activation the tombstone is
  /// permanent. Reclaim remains available after destruction because private
  /// frames must return to the machine even though the guest itself is over.
  @discardableResult
  public mutating func reclaim<P: ConfidentialGuestPlatform, F: ConfidentialFrameOwnership>(
    index: inout ConfidentialGuestPageIndex,
    address: UInt64,
    platform: inout P,
    ownership: inout F
  ) -> Bool {
    guard phase != .quarantined, let page = index.page(at: address), page.state == .populated
    else { return false }
    guard platform.reclaimPrivate(address: address, frame: page.frame) else { return false }
    switch phase {
    case .active:
      guard index.changeState(at: address, to: .reclaimedTombstone) else {
        phase = .quarantined
        return false
      }
    case .constructing, .destroyed:
      guard index.removePage(at: address) != nil else {
        phase = .quarantined
        return false
      }
    case .quarantined:
      return false
    }
    // Ownership is returned only after the exact index transition exists.
    // Otherwise index corruption could make a later retry donate or release
    // one hardware frame twice.
    ownership.giveFrame(page.frame)
    populatedPageCount -= 1
    return true
  }

  /// Make one confidential vCPU before activation. `entryAlignment` is the
  /// architecture's exact instruction-entry alignment (four on aarch64, two
  /// or four as admitted on rv64, one on x64). The hypervisor validates only
  /// shape common to all confidential architectures; vendor state formation
  /// remains the platform port's operation.
  public mutating func makeCPU<P: ConfidentialGuestPlatform>(
    entry: UInt64, entryAlignment: UInt64, platform: inout P
  ) -> ConfidentialCPUOutcome {
    guard phase == .constructing else { return .unavailable }
    guard cpuCount < 512 else { return .limit }
    guard entryAlignment != 0, entryAlignment & (entryAlignment - 1) == 0,
      entry < geometry.privateLimit, entry & (entryAlignment - 1) == 0
    else { return .invalid }
    guard platform.makeCPU(index: cpuCount, entry: entry) else { return .hardwareRefused }
    cpuCount += 1
    return .created
  }

  /// Close construction. The platform's success is the only activation
  /// evidence: it has the final measurement and knows whether its vendor
  /// rules require initial pages or processors. This policy does not invent a
  /// minimum content shape beyond the confidential architecture's own rules.
  @discardableResult
  public mutating func activate<P: ConfidentialGuestPlatform>(platform: inout P) -> Bool {
    guard phase == .constructing, platform.activate() else { return false }
    phase = .active
    return true
  }

  /// End guest execution. Private pages remain donated and must be reclaimed
  /// individually or through `reclaimAll`; destruction is not license to drop
  /// frame ownership.
  @discardableResult
  public mutating func destroy<P: ConfidentialGuestPlatform>(platform: inout P) -> Bool {
    guard phase != .destroyed else { return true }
    guard phase != .quarantined, platform.destroy() else { return false }
    phase = .destroyed
    return true
  }

  /// Reclaim every remaining private page after destruction. Reclaims are
  /// attempted independently; one platform refusal does not strand pages
  /// whose hardware state is still exact. A false answer means at least one
  /// page remains hardware-owned and the teardown is incomplete, never that
  /// ownership was silently forgotten.
  @discardableResult
  public mutating func reclaimAll<P: ConfidentialGuestPlatform, F: ConfidentialFrameOwnership>(
    index: inout ConfidentialGuestPageIndex,
    platform: inout P,
    ownership: inout F
  ) -> Bool {
    guard phase == .destroyed else { return false }
    var released: UInt64 = 0
    let remaining = index.reconcilePopulatedPages { page in
      guard platform.reclaimPrivate(address: page.address, frame: page.frame)
      else { return false }
      ownership.giveFrame(page.frame)
      released += 1
      return true
    }
    guard remaining != UInt64.max else {
      phase = .quarantined
      return false
    }
    populatedPageCount -= released
    return remaining == 0
  }

  /// Execute the fixed-shape guest attestation transfer. Challenge collection
  /// and destination validation happen before platform evidence is requested,
  /// so a memory fault cannot consume attestation state and an unattestable
  /// destination cannot be partially written. Platform refusal is an
  /// unprotected-access result, while memory and publication failures remain
  /// distinct for the architecture run path's exact exit classification.
  public func attestation<M: ConfidentialGuestMemoryPort, P: ConfidentialGuestPlatform>(
    challengeAddress: UInt64,
    reportAddress: UInt64,
    memory: inout M,
    platform: inout P
  ) -> ConfidentialAttestationOutcome {
    guard phase == .active else { return .unavailable }
    guard geometry.isPrivateRange(
      base: challengeAddress, length: UInt64(TVISAAttestationFormat.challengeByteCount)),
      geometry.isPrivateRange(
        base: reportAddress, length: UInt64(TVISAAttestationFormat.reportByteCount))
    else { return .unprotected }
    guard let challenge = memory.loadAttestationChallenge(address: challengeAddress)
    else { return .challengeMemoryFault }
    guard memory.validateAttestationReportDestination(address: reportAddress)
    else { return .reportMemoryFault }
    guard let report = platform.attestationReport(challenge: challenge)
    else { return .unprotected }
    guard memory.storeAttestationReport(address: reportAddress, report: report)
    else { return .reportPublicationFailed }
    return .written
  }
}
