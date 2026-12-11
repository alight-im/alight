import TarwinIPC
import TarwinIPCChannels
import TarwinObject

/// One registration in the boot object's capability directory. The directory
/// borrows the object reference: the composition already holds every boot
/// resource, job, node and unpublished channel end for the whole boot chain.
/// Not owning a second reference is what lets an endpoint's exactly-once
/// consumption release the kernel's reference without a hidden directory
/// reference keeping the end alive.
@safe
public struct BootStartupObjectSlot {
  var active = false
  var koid: UInt64 = 0
  var header: UnsafePointer<ObjectHeader>? = nil
  var rights: UInt64 = 0
  var nextFree: Int32 = -1
  var chainNext: Int32 = -1

  public init() {}
}

/// The object-identity half of a kernel-started service's startup write.
///
/// `BootWiring` and `BootServiceTable` speak in kernel object identifiers:
/// they must, because registration, discovery and death attribution are about
/// object identity. A channel write, in contrast, moves handle names out of a
/// source `HandleTable`. Treating the first representation as the second makes
/// a correct boot composition impossible: handle names are salted and chosen
/// by the table, so they cannot be made equal to KOIDs. This directory is the
/// explicit boundary between the two representations. The composition
/// registers the object pointer and narrowed rights for each KOID its wiring
/// may pass; the transport below mints a fresh staging-table capability for
/// every entry while it reserves the write, and the channel consumes those
/// staging names exactly once.
///
/// Lookup and registration each walk one hash chain. The caller serializes
/// the directory like the rest of the boot chain. The directory does not scan
/// its slots and its cost does not grow with unrelated registrations when the
/// bucket array is sized with them.
@safe
public struct BootStartupObjectDirectory {
  private let slots: IPCPinnedSlab<BootStartupObjectSlot>
  private let buckets: UnsafeMutableBufferPointer<Int32>
  private var freeHead: Int32 = -1
  public private(set) var count = 0

  /// `slots` is initialized storage and `buckets` initialized storage of the
  /// same count, both pinned for the directory's life. Nil when they disagree
  /// or there is no slot.
  // Invariant: the caller's promise above, taken once; every index stored in
  // a bucket or free link is a slot index or -1.
  @_semantics("tarwin.context.any")
  public init?(
    slots storage: UnsafeMutableBufferPointer<BootStartupObjectSlot>,
    buckets: UnsafeMutableBufferPointer<Int32>
  ) {
    guard storage.count > 0, storage.count < 1 << 30, buckets.count == storage.count
    else { return nil }
    self.slots = unsafe IPCPinnedSlab(storage)
    unsafe self.buckets = buckets
    for index in buckets.indices { unsafe buckets[index] = -1 }
    for index in storage.indices {
      unsafe storage[index].nextFree = index + 1 < storage.count ? Int32(index + 1) : -1
    }
    freeHead = 0
  }

  public var capacity: Int {
    @_semantics("tarwin.context.any") get { slots.count }
  }

  @inline(__always)
  private func bucket(_ koid: UInt64) -> Int {
    var mix = koid &* 0x9e37_79b9_7f4a_7c15
    mix ^= mix >> 29
    mix = mix &* 0xbf58_476d_1ce4_e5b9
    mix ^= mix >> 32
    return Int(mix % UInt64(slots.count))
  }

  /// Register the capability rights with which `header` may be put into a
  /// startup message. False when the object identifier is zero, the rights
  /// exceed the object's maximum, the object is already registered or the
  /// fixed directory is full. The object reference remains the caller's;
  /// `unregister` must run before that reference can go away.
  // Invariant: `header` is alive for the registration because the caller's
  // boot-chain reference is; the directory stores only the pointer it was
  // given and never follows it after unregistering the KOID.
  @_semantics("tarwin.context.any")
  public mutating func register(
    _ header: UnsafePointer<ObjectHeader>, rights: UInt64
  ) -> Bool {
    let koid = unsafe header.pointee.koid
    let maximumRights = unsafe header.pointee.maximumRights
    guard koid != 0, rights & maximumRights == rights else { return false }
    let chain = bucket(koid)
    var cursor = unsafe buckets[chain]
    while cursor >= 0 {
      if slots[Int(cursor)].active, slots[Int(cursor)].koid == koid { return false }
      cursor = slots[Int(cursor)].chainNext
    }
    guard freeHead >= 0 else { return false }
    let index = Int(freeHead)
    freeHead = slots[index].nextFree
    slots[index].active = true
    slots[index].koid = koid
    unsafe slots[index].header = header
    slots[index].rights = rights
    slots[index].chainNext = unsafe buckets[chain]
    unsafe buckets[chain] = Int32(index)
    count += 1
    return true
  }

  /// The object and narrowed rights registered for `koid`, or nil.
  @_semantics("tarwin.context.any")
  public func lookup(_ koid: UInt64) -> (header: UnsafePointer<ObjectHeader>, rights: UInt64)? {
    guard koid != 0 else { return nil }
    var cursor = unsafe buckets[bucket(koid)]
    while cursor >= 0 {
      let slot = slots[Int(cursor)]
      if slot.active, slot.koid == koid, let header = unsafe slot.header {
        return unsafe (header, slot.rights)
      }
      cursor = slot.chainNext
    }
    return nil
  }

  /// Remove `koid`'s registration. True when it was present. The caller is
  /// withdrawing the directory's borrowed pointer because its own reference
  /// keeps the object alive for at least the rest of the boot chain.
  @_semantics("tarwin.context.any")
  public mutating func unregister(_ koid: UInt64) -> Bool {
    guard koid != 0 else { return false }
    let chain = bucket(koid)
    var previous: Int32 = -1
    var cursor = unsafe buckets[chain]
    while cursor >= 0 {
      let index = Int(cursor)
      if slots[index].active, slots[index].koid == koid {
        if previous < 0 {
          unsafe buckets[chain] = slots[index].chainNext
        } else {
          slots[Int(previous)].chainNext = slots[index].chainNext
        }
        slots[index].active = false
        slots[index].koid = 0
        unsafe slots[index].header = nil
        slots[index].rights = 0
        slots[index].chainNext = -1
        slots[index].nextFree = freeHead
        freeHead = cursor
        count -= 1
        return true
      }
      previous = cursor
      cursor = slots[index].chainNext
    }
    return false
  }
}

/// A startup-write reservation whose object-identified capabilities were
/// minted in the transport's staging table. `names` are not the KOIDs the
/// wiring passed; they are the staging table's own ephemeral handle names,
/// which exist only from reservation to publication or withdrawal.
public struct BootStartupReservation {
  public let byteCount: Int
  public let handleCount: Int
  var staged = 0
  var names = InlineArray<64, UInt64>(repeating: 0)

  init(byteCount: Int, handleCount: Int) {
    self.byteCount = byteCount
    self.handleCount = handleCount
  }
}

/// The production startup transport for object-identified boot wiring. It
/// uses the same real channel pair and queue as `StartupChannelWrite`, but
/// its input handles are kernel object identifiers. Reservation first proves
/// the exclusively owned channel has room, then resolves every identifier
/// through `objects` and mints that exact capability in the staging table
/// supplied by `StartupChannelWriteOwner`. A refusal therefore happens before
/// anything moves; withdrawal closes the ephemeral staging names; publication
/// moves them into the channel as one batch.
///
/// The transport is only for the serialized, unpublished bootstrap channels
/// of the kernel-started services. As with `StartupChannelWrite`, using it on
/// a published or concurrently written channel violates the ownership
/// contract of `StartupChannelWriteOwner`.
@safe
public struct BootStartupChannelWrite<Owner: StartupChannelWriteOwner>: StartupWriteTransport {
  public typealias Reservation = BootStartupReservation

  public var owner: Owner
  public var end: ChannelEnd
  /// The pinned object-capability directory the boot chain mutates. The
  /// transport only looks objects up, but it must look in the directory
  /// itself rather than a copy whose free-chain state can diverge from the
  /// registrations the chain is making.
  public let objects: UnsafePointer<BootStartupObjectDirectory>

  /// `objects` is the pinned directory of the whole serialized boot chain.
  // Invariant: the caller's pinning promise is taken once; lookups below do
  // not mutate it.
  public init(owner: Owner, end: ChannelEnd, objects: UnsafePointer<BootStartupObjectDirectory>) {
    self.owner = owner
    self.end = end
    unsafe self.objects = objects
  }

  /// Reserve the queue shape and mint the whole capability batch. Every
  /// object identifier resolves before the reservation exists; any failure
  /// closes the ephemeral names already minted, leaving neither the channel
  /// nor the staging table changed.
  // Invariant: `handles.count` is the startup plan's fixed maximum of at
  // most 64; `names` is written only below `staged`, which is incremented
  // once per successful installation and never exceeds that bound.
  public mutating func reserve(
    byteCount: Int, handles: UnsafeBufferPointer<UInt64>
  ) -> BootStartupReservation? {
    guard handles.count <= 64 else { return nil }
    var names = InlineArray<64, UInt64>(repeating: 0)
    var staged = 0
    // Copy the small values before the owner's mutable access: capturing the
    // directory through `self` inside the owner's serialization closure would
    // overlap with that exclusive access even though the two fields are disjoint.
    let objects = unsafe self.objects
    let end = self.end
    let reserved = unsafe owner.withStartupWrite { pair, table, _, retire, _ in
      guard pair.canSendStartup(from: end, byteCount: byteCount, handleCount: handles.count)
      else { return false }
      for index in handles.indices {
        guard let object = unsafe objects.pointee.lookup(handles[index]) else {
          while staged > 0 {
            staged -= 1
            _ = unsafe table.close(names[staged], retire: retire)
          }
          return false
        }
        switch unsafe table.install(object.header, rights: object.rights) {
        case .installed(let name):
          names[staged] = name
          staged += 1
        case .accessDenied, .invalidHandle, .limit:
          while staged > 0 {
            staged -= 1
            _ = unsafe table.close(names[staged], retire: retire)
          }
          return false
        }
      }
      return true
    }
    guard reserved else { return nil }
    var reservation = BootStartupReservation(byteCount: byteCount, handleCount: handles.count)
    reservation.staged = staged
    reservation.names = names
    return reservation
  }

  /// Withdraw an unpublished reservation: close every ephemeral staging
  /// capability, dropping each object reference through the owner's ordinary
  /// retirement continuation.
  public mutating func withdraw(_ reservation: BootStartupReservation) {
    let names = reservation.names
    _ = unsafe owner.withStartupWrite { _, table, _, retire, _ in
      var index = reservation.staged
      while index > 0 {
        index -= 1
        _ = unsafe table.close(names[index], retire: retire)
      }
    }
  }

  /// Publish the reserved message. The input `handles` remain the object
  /// identities used only for shape validation; the channel receives the
  /// staging names minted by `reserve`. Under the exclusive-bootstrap
  /// ownership contract the shape proved then cannot change before this
  /// publish, and every capability was already minted, so the channel write
  /// cannot fail without a broken owner or lock-order invariant.
  public mutating func publish(
    _ reservation: BootStartupReservation,
    bytes: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<UInt64>
  ) {
    precondition(
      reservation.byteCount == bytes.count && reservation.handleCount == handles.count,
      "startup publication shape differs from its reservation")
    var names = reservation.names
    let result = unsafe withUnsafeMutableBytes(of: &names) { raw in
      let stagedNames = unsafe UnsafeBufferPointer(
        start: raw.baseAddress?.assumingMemoryBound(to: UInt64.self),
        count: reservation.staged)
      return unsafe owner.withStartupWrite { pair, table, invalidate, retire, notify in
        unsafe pair.sendKernelStartup(
          from: end, bytes, names: stagedNames, table: &table,
          invalidate: invalidate, retire: retire, notify: notify)
      }
    }
    precondition(result == .ok, "reserved object startup write failed during publication")
  }
}
