private let speculationSafeReferenceFree: UInt8 = 0
private let speculationSafeReferenceLive: UInt8 = 1
private let speculationSafeReferenceSpent: UInt8 = 2
private let speculationSafeReferenceNoFree = UInt32.max

/// One metadata slot of a fixed speculation-safe kernel reference table.
///
/// The slot intentionally contains no object payload. Kernel subsystems place
/// their payload in their own pinned storage at the backing index carried by a
/// table allocation. Keeping this record small lets a table live beside a
/// payload table without prescribing the payload's representation.
///
/// Slot zero is never a valid allocation. It is permanent sacrificial metadata
/// for `speculationSafeIndex`: when a user-controlled out-of-range reference is
/// mistranslated speculatively, the transiently read metadata is slot zero,
/// whose spent state and maximum generation cannot validate as a live object.
public struct SpeculationSafeReferenceSlot {
  fileprivate var generation: UInt32 = 1
  fileprivate var nextFree = speculationSafeReferenceNoFree
  fileprivate var state = speculationSafeReferenceFree

  /// Creates metadata suitable for pinned caller-owned table storage.
  public init() {}
}

/// The result of allocating one speculation-safe object reference.
///
/// `reference` is the opaque 64-bit value distributed outside the kernel. Its
/// low 32 bits encode the nonzero backing index; its high 32 bits are the slot
/// generation. `payloadIndex` is the backing index at which the owning table
/// writes its object payload. Payload index zero is never returned, so zero can
/// remain a sacrificial payload row in the owner's storage as well.
public struct SpeculationSafeReferenceAllocation: Equatable, Sendable {
  public let reference: UInt64
  public let payloadIndex: Int

  fileprivate init(reference: UInt64, payloadIndex: Int) {
    self.reference = reference
    self.payloadIndex = payloadIndex
  }
}

/// A fixed-size generation-checked object-reference table whose untrusted
/// lookups are bounded through `speculationSafeIndex`.
///
/// Tarwin's speculation rule is architectural, not local to the keyring: every
/// kernel read whose index is influenced by a user-controlled reference must be
/// masked before it can reach unrelated memory. Handle, object, port and
/// descriptor tables therefore need one canonical metadata mechanism rather
/// than a succession of hand-written index decoders. This table supplies that
/// mechanism in kernel-profile form:
///
/// - metadata and payload storage are caller-pinned and no allocation occurs
///   after initialization;
/// - allocation, resolution and retirement are indexed operations whose cost
///   does not grow with table occupancy;
/// - slot zero is permanently spent and acts as the sacrificial entry for a
///   mistranslated out-of-range index;
/// - references carry a 32-bit generation, so retirement followed by slot reuse
///   cannot make a stale reference resolve to the new occupant;
/// - a slot that reaches the maximum generation is spent forever rather than
///   wrapping into an ABA collision;
/// - reference zero never resolves.
///
/// Resolution validates only metadata and returns the payload index. The owner
/// must then validate any payload contents required by its own object type. The
/// table performs no locking: kernel compositions serialize the table through
/// the same ownership or synchronization discipline as the object storage it
/// indexes.
///
/// The backing count is the supplied storage count minus one because metadata
/// slot zero is sacrificial. A table intended for `n` objects therefore needs
/// `n + 1` slots.
public struct SpeculationSafeReferenceTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  private var firstFree = speculationSafeReferenceNoFree

  /// Number of live references in the table.
  public private(set) var liveCount = 0

  /// Number of usable payload positions, excluding sacrificial slot zero.
  public let capacity: Int

  static func storageShapeValid(count: Int) -> Bool {
    count >= 2 && UInt64(count - 1) <= UInt64(UInt32.max)
  }

  /// Initializes pinned reference metadata and its free chain.
  ///
  /// Initialization is all-or-nothing. It returns `nil` when storage cannot
  /// represent at least one allocation or when the payload count could not be
  /// encoded in the reference's low 32 bits.
  public init?(storage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>) {
    guard SpeculationSafeReferenceTable.storageShapeValid(count: storage.count)
    else { return nil }

    for index in storage.indices {
      storage[index].generation = 1
      storage[index].nextFree = speculationSafeReferenceNoFree
      storage[index].state = speculationSafeReferenceFree
    }

    slots = storage
    capacity = storage.count - 1

    slots[0].generation = UInt32.max
    slots[0].state = speculationSafeReferenceSpent

    var index = capacity
    while index >= 1 {
      let backingIndex = index
      slots[backingIndex].nextFree = backingIndex == capacity
        ? speculationSafeReferenceNoFree
        : UInt32(backingIndex + 1)
      index -= 1
    }
    firstFree = 1
  }

  /// Allocates one reference in constant time, or returns `nil` when full.
  ///
  /// The caller must initialize the payload at `payloadIndex` before publishing
  /// the reference to a context in which another thread may resolve it. The
  /// reference itself is generation-checked, but payload initialization remains
  /// the owner's publication invariant.
  public mutating func allocate() -> SpeculationSafeReferenceAllocation? {
    guard firstFree != speculationSafeReferenceNoFree else { return nil }
    let index = Int(firstFree)
    let next = slots[index].nextFree
    slots[index].nextFree = speculationSafeReferenceNoFree
    slots[index].state = speculationSafeReferenceLive
    firstFree = next
    liveCount += 1
    return SpeculationSafeReferenceAllocation(
      reference: speculationSafeReference(
        generation: slots[index].generation, payloadIndex: index),
      payloadIndex: index)
  }

  /// Resolves an untrusted reference to its payload index in constant time.
  ///
  /// The low reference bits are passed through `speculationSafeIndex` before
  /// the metadata read. An architecturally invalid index therefore reads only
  /// sacrificial slot zero in both ordered and transient execution. Stale
  /// generations, retired entries, spent entries, zero and out-of-range values
  /// all return `nil`.
  public func resolve(_ reference: UInt64) -> Int? {
    let encodedIndex = UInt(UInt32(truncatingIfNeeded: reference))
    guard encodedIndex != 0 else { return nil }
    let index = speculationSafeIndex(encodedIndex, bound: UInt(slots.count))
    let slot = slots[Int(index)]
    guard slot.state == speculationSafeReferenceLive,
      slot.generation == UInt32(truncatingIfNeeded: reference >> 32)
    else { return nil }
    return Int(index)
  }

  /// Returns the current opaque reference for a known live payload index.
  ///
  /// This is used by trusted kernel compositions that hold a payload position
  /// and need to publish or compare its opaque reference. The index is trusted
  /// kernel state rather than user input, so it is bounds-checked directly.
  public func reference(atPayloadIndex payloadIndex: Int) -> UInt64? {
    guard payloadIndex > 0, payloadIndex < slots.count else { return nil }
    let slot = slots[payloadIndex]
    guard slot.state == speculationSafeReferenceLive else { return nil }
    return speculationSafeReference(
      generation: slot.generation, payloadIndex: payloadIndex)
  }

  /// Retires exactly the live generation named by `reference`.
  ///
  /// On success the returned value is the payload index whose contents the
  /// owner must erase or otherwise retire. The slot generation advances before
  /// reuse, making the old reference stale even if the same backing position is
  /// allocated again. Retiring an already stale or malformed reference writes
  /// nothing. Once generation reaches `UInt32.max` the slot is spent forever;
  /// wrapping it would allow a very old reference to become valid again.
  @discardableResult
  public mutating func retire(_ reference: UInt64) -> Int? {
    guard let index = resolve(reference) else { return nil }
    slots[index].state = speculationSafeReferenceFree
    slots[index].generation &+= 1
    liveCount -= 1

    if slots[index].generation == UInt32.max {
      slots[index].state = speculationSafeReferenceSpent
      slots[index].nextFree = speculationSafeReferenceNoFree
    } else {
      slots[index].nextFree = firstFree
      firstFree = UInt32(index)
    }
    return index
  }
}

@inline(__always)
private func speculationSafeReference(
  generation: UInt32, payloadIndex: Int
) -> UInt64 {
  UInt64(generation) << 32 | UInt64(UInt32(payloadIndex))
}
