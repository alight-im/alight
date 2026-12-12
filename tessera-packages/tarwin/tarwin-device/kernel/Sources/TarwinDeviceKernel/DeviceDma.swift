import TarwinDevice
import TarwinObject

/// The I/O address space the platform gave one device group when it
/// isolated it: the range of I/O virtual addresses its translation tables
/// cover and the size of one translated page.
public struct DmaDomainGeometry {
  public let aperture: DeviceRange
  public let pageBytes: UInt64

  @_semantics("tarwin.context.any")
  public init(aperture: DeviceRange, pageBytes: UInt64) {
    self.aperture = aperture
    self.pageBytes = pageBytes
  }
}

/// What `prepare` did for one `DmaBuffer.create`, before the call took a
/// lock: the pages of the span pinned under `pin`, the object `bytes` long;
/// or, with `pin` zero, nothing pinned and `refusal` the call's error.
public struct DmaPrepared {
  public let pin: UInt64
  public let bytes: UInt64
  public let refusal: UInt32

  @_semantics("tarwin.context.any")
  public init(pin: UInt64, bytes: UInt64) {
    self.pin = pin
    self.bytes = bytes
    refusal = 0
  }
  /// Nothing was pinned; the call fails with `refusal` once the checks
  /// that come before the Memory object's size have passed.
  @_semantics("tarwin.context.any")
  public init(refusal: UInt32) {
    pin = 0
    bytes = 0
    self.refusal = refusal == 0 ? 90 : refusal
  }
}

/// What DMA needs from the platform (Tarwin §19.4): Memory pinning and the
/// translation unit of a group's domain. A domain is named by the group and
/// epoch `DeviceCallMachine.isolate` attached. Every function but `prepare`
/// runs under the device lock with preemption disabled, so none may sleep,
/// allocate or reenter the device space; a step that cannot finish at once
/// answers false and is tried again, with everything it concerns kept
/// quarantined.
public protocol DeviceDmaHardware {
  /// Pin the pages of `span` in `memory` ahead of the call's locks, in the
  /// calling thread, which holds a reference to the object and nothing
  /// else: the one place a pin may wait for the memory manager (a page to
  /// bring back from the compressed pool or from swap, a shared frame to
  /// copy). A machine whose pins need no waiting answers nil, the default,
  /// and pins in `pin`. A machine that answers here is not asked
  /// `memoryBytes` or `pin` for that call: the call uses the answer, and
  /// gives a pin it did not map back with `release`, which must then succeed.
  mutating func prepare(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> DmaPrepared?
  /// The address space of the domain made for (group, epoch), or nil when
  /// the group's slot offers no DMA.
  func geometry(group: UInt64, epoch: UInt64) -> DmaDomainGeometry?
  /// The size of a Memory object in bytes; nil when it cannot be read now.
  mutating func memoryBytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64?
  /// One word from the kernel's random generator; nil when none is ready.
  mutating func randomWord() -> UInt64?
  /// Pin the pages of `span` in `memory` for the access `span` names, with
  /// copy-on-write resolved and the pages charged, and answer a nonzero
  /// token that owns the pin until `release`. Zero pins nothing.
  mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64
  /// Install the pinned pages at `address` in the lease's domain with
  /// exactly the access of `span`. A unit that cannot encode a write-only
  /// page refuses a device-write mapping when `memoryReadable` is false.
  mutating func map(
    lease: GroupLease, address: UInt64, pin: UInt64, span: DmaSpan, memoryReadable: Bool
  ) -> Bool
  /// Acquire one mapping's reference to a peer consent reservation. False
  /// refuses the mapping before an IOVA entry or translation exists.
  mutating func acquirePeerConsent(_ consent: UInt64) -> Bool
  /// Install one authenticated peer-device aperture at `address` in the
  /// lease's domain (Tarwin §19.4 rule 4). The aperture's bus physical
  /// pages are device memory, so no Memory pin exists; the caller acquires
  /// the consent reservation before this operation and keeps it until the
  /// entry's mandatory retirement sequence. Installation must carry exactly
  /// `access`: a translation unit that cannot encode a write-only peer
  /// mapping refuses it rather than widening the agreement the two drivers
  /// made. False installs nothing or leaves the range in the same
  /// retirement quarantine an ordinary failed mapping uses.
  mutating func mapPeer(
    lease: GroupLease, address: UInt64, aperture: DeviceRange, access: DmaAccess
  ) -> Bool
  /// Remove the translations of a range from the domain's tables.
  mutating func detach(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64) -> Bool
  /// Invalidate the unit's cached translations of the range and wait for
  /// the invalidation to complete.
  mutating func invalidateTranslations(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64)
    -> Bool
  /// Invalidate the range in the address translation caches of the group's
  /// devices and wait for each to answer.
  mutating func invalidateDeviceCaches(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64)
    -> Bool
  /// Wait out device writes that were translated before the invalidation.
  mutating func drainWrites(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64) -> Bool
  /// Give back what a retired mapping held: a Memory pin or a peer consent.
  mutating func release(_ reservation: DmaReservation) -> Bool
  /// Developer-mode recording of a completed mapping and of its removal
  /// (Tarwin §33); cheap no-ops when no session matches the lease.
  mutating func recordDmaMap(lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64)
  mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64)
}

extension DeviceDmaHardware {
  // Invariant: Nothing is read through the header.
  @_semantics("tarwin.context.any")
  public mutating func prepare(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan)
    -> DmaPrepared?
  { nil }
  /// A machine with no peer-aperture operation has no reservation to hand
  /// out for one.
  @_semantics("tarwin.context.any")
  public mutating func acquirePeerConsent(_ consent: UInt64) -> Bool { false }
  /// A translation unit that has no peer-aperture operation has no way to
  /// prove the transfer isolated, so it refuses rather than emulating one.
  @_semantics("tarwin.context.any")
  public mutating func mapPeer(
    lease: GroupLease, address: UInt64, aperture: DeviceRange, access: DmaAccess
  ) -> Bool { false }
}

/// The DMA of a machine that has none: no slot gets a domain, so no mapping
/// can exist and nothing here is ever asked to retire one.
public struct NoDeviceDma: DeviceDmaHardware {
  @_semantics("tarwin.context.any")
  public init() {}
  public func geometry(group: UInt64, epoch: UInt64) -> DmaDomainGeometry? { nil }
  public mutating func memoryBytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64? { nil }
  public mutating func randomWord() -> UInt64? { nil }
  public mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 { 0 }
  public mutating func map(
    lease: GroupLease, address: UInt64, pin: UInt64, span: DmaSpan, memoryReadable: Bool
  ) -> Bool { false }
  public mutating func detach(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64) -> Bool {
    false
  }
  public mutating func invalidateTranslations(
    group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64
  ) -> Bool { false }
  public mutating func invalidateDeviceCaches(
    group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64
  ) -> Bool { false }
  public mutating func drainWrites(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64)
    -> Bool
  { false }
  public mutating func release(_ reservation: DmaReservation) -> Bool { false }
  public mutating func recordDmaMap(
    lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64
  ) {}
  public mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64) {}
}

/// The space's bookkeeping for one `DmaBuffer` object. Its header lives in
/// the parallel header slab at the same index.
public struct DmaBufferRecord {
  // Under the gate: the slot object whose domain holds the mapping, and
  // the free, work, retired or grace chain the buffer is on.
  var owner = -1
  var next = -1
  @_semantics("tarwin.context.any")
  public init() {}
}
