import TarwinBlockWire
import TarwinIPC

/// One caller-pinned slot of the block device control directory. A slot with
/// `device == 0` is empty; its `next` link is then the empty-slot chain.
/// Live slots use `next` and `previous` as their hash-bucket chain.
public struct BlockDeviceControlSlot {
  var device: UInt64 = 0
  var driver: UInt64 = 0
  var registration: BlockDeviceRegistration?
  var health: BlockDeviceHealth?
  var healthDriver: UInt64 = 0
  var next: Int32 = -1
  var previous: Int32 = -1
  /// Registration-order enumeration links. They are independent of the
  /// hash chain so lookup stays indexed while discovery walks only live
  /// registrations, never empty fixed storage.
  var registrationPrevious: Int32 = -1
  var registrationNext: Int32 = -1
  /// Incarnation of the registration currently in this slot. A bounded
  /// enumeration cursor names the next unconsumed slot together with this
  /// value, so removal or reuse of exactly that registration invalidates
  /// the cursor instead of silently skipping or repeating device evidence.
  var registrationIncarnation: UInt64 = 0
  public init() {}
}

/// One live block-device registration entry exposed to bounded discovery.
/// The registration is the immutable shape admitted by the control plane;
/// health is the newest report admitted from the serving driver instance,
/// when one exists. The entry is copied value evidence: mutating it cannot
/// mutate the control directory.
public struct BlockDeviceControlEntry: Equatable {
  public let device: UInt64
  public let driver: UInt64
  public let registration: BlockDeviceRegistration
  public let health: BlockDeviceHealth?

  public init(
    device: UInt64, driver: UInt64, registration: BlockDeviceRegistration,
    health: BlockDeviceHealth?
  ) {
    self.device = device
    self.driver = driver
    self.registration = registration
    self.health = health
  }
}

/// Opaque bounded-enumeration position of `BlockDeviceControl`.
/// `.start` begins with the oldest live registration. A cursor returned
/// with `complete == false` names the next unconsumed registration and the
/// incarnation it had when the page ended. If exactly that registration is
/// removed or its slot is reused before enumeration resumes, the cursor is
/// invalid and enumeration fails closed rather than manufacturing a total
/// ordering across concurrent structural mutation. Removal of registrations
/// behind the cursor does not invalidate it.
public struct BlockDeviceControlCursor: Equatable, Sendable {
  let slot: Int32
  let incarnation: UInt64

  public static let start = BlockDeviceControlCursor(slot: -1, incarnation: 0)
  public static let end = BlockDeviceControlCursor(slot: -2, incarnation: 0)
}

/// The result of one bounded control-directory discovery page. `count` is
/// the number of entries visited by the closure. `complete` means every
/// registration reachable in registration order was visited; otherwise
/// `cursor` resumes the page stream. Enumeration visits live chain links
/// only: its cost is the entries emitted, not the capacity or empty slots
/// of the fixed control table.
public struct BlockDeviceControlEnumeration: Equatable {
  public let count: UInt32
  public let cursor: BlockDeviceControlCursor
  public let complete: Bool

  public init(
    count: UInt32, cursor: BlockDeviceControlCursor, complete: Bool
  ) {
    self.count = count
    self.cursor = cursor
    self.complete = complete
  }
}

/// Why control-plane mutation was refused. These are typed authority and
/// capacity facts, not strings for presentation.
public enum BlockDeviceControlRejection: Equatable {
  /// A device or driver instance identity was zero.
  case zeroIdentity
  /// The device already has a live registration.
  case duplicateDevice
  /// `replace` named the driver instance already serving the device; restart
  /// replacement must be exact and therefore cannot be a duplicate re-use.
  case duplicateDriver
  /// Fixed storage had no empty device slot.
  case capacity
  /// The device is not registered.
  case missingDevice
  /// A health report or replacement did not come from the serving driver.
  case wrongDriver
  /// A replacement driver declared a different device shape. Restart may
  /// resume the same device, never redefine it underneath existing clients.
  case registrationChanged
  /// A health report did not advance the reporting driver instance's
  /// generation. Reports of a new instance are admitted once because the
  /// instance itself authenticates the generation boundary.
  case staleHealth
  /// A control ring record was not a strictly valid record of the kind the
  /// operation requires. The directory never coerces a data-ring operation or
  /// a partially valid control record into device evidence.
  case malformedRecord
}

/// Fixed-capacity kernel control-plane projection of registered block
/// devices. The device identity is the composition's stable nonzero device
/// name (normally the DeviceKit node); the driver identity is the nonzero
/// instance/session name the composition authenticated when it connected to
/// the Block family. This directory owns neither the ring memory nor the
/// scheduler: it is the exact registration and health evidence from which
/// the composition constructs them.
///
/// Restart is explicit. `replace` admits a new driver instance only for the
/// same live device and byte-identical logical registration, so a restarted
/// driver cannot narrow queues or features beneath operations the scheduler
/// kept. Health reports are accepted only from the current instance. Within
/// one instance they must advance their generation; a replacement instance's
/// first report is admitted because the instance boundary itself orders it
/// after the old driver's reports.
///
/// Every lookup and mutation is a hash-bucket operation over caller-pinned
/// storage. Nothing scans devices, request history or driver history, and
/// nothing allocates after construction.
public struct BlockDeviceControl: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<BlockDeviceControlSlot>
  private let buckets: UnsafeMutableBufferPointer<Int32>
  private var vacantHead: Int32 = -1
  /// Oldest and newest live registrations. Discovery follows this chain
  /// rather than scanning the fixed slot table. Registration order is a
  /// stable device-composition order, not a media or QoS ordering rule.
  private var registrationHead: Int32 = -1
  private var registrationTail: Int32 = -1
  private var nextRegistrationIncarnation: UInt64 = 1
  public private(set) var count = 0
  /// Permanent boot-capacity evidence that a new device registration was
  /// refused for lack of fixed control storage. Later removals or successful
  /// registrations do not erase the fact.
  public private(set) var didOverflow = false

  /// Construct over initialized empty slots and bucket storage at least as
  /// wide as the slot table. Both stay pinned and exclusive for the
  /// directory's lifetime. Nil when the shape cannot sustain indexed lookup.
  public init?(
    slots: UnsafeMutableBufferPointer<BlockDeviceControlSlot>,
    buckets: UnsafeMutableBufferPointer<Int32>
  ) {
    guard !slots.isEmpty, buckets.count >= slots.count,
      slots.count <= Int(Int32.max), buckets.count <= Int(Int32.max)
    else { return nil }
    for index in slots.indices where slots[index].device != 0 { return nil }
    self.slots = slots
    self.buckets = buckets
    for index in buckets.indices { buckets[index] = -1 }
    for index in slots.indices {
      slots[index].driver = 0
      slots[index].registration = nil
      slots[index].health = nil
      slots[index].healthDriver = 0
      slots[index].previous = -1
      slots[index].next = index + 1 < slots.count ? Int32(index + 1) : -1
      slots[index].registrationPrevious = -1
      slots[index].registrationNext = -1
      slots[index].registrationIncarnation = 0
    }
    vacantHead = 0
  }

  private static func mixed(_ device: UInt64) -> UInt64 {
    var x = device &* 0x9e37_79b9_7f4a_7c15
    x ^= x >> 29
    x &*= 0xbf58_476d_1ce4_e5b9
    x ^= x >> 32
    return x
  }

  private func bucketIndex(of device: UInt64) -> Int {
    Int(Self.mixed(device) % UInt64(buckets.count))
  }

  private func slot(of device: UInt64) -> Int? {
    var at = buckets[bucketIndex(of: device)]
    while at >= 0 {
      let index = Int(at)
      if slots[index].device == device { return index }
      at = slots[index].next
    }
    return nil
  }

  /// The live registration of `device`, or nil when absent.
  public func registration(for device: UInt64) -> BlockDeviceRegistration? {
    guard device != 0, let index = slot(of: device) else { return nil }
    return slots[index].registration
  }

  /// The serving driver instance of `device`, or nil when absent.
  public func driver(for device: UInt64) -> UInt64? {
    guard device != 0, let index = slot(of: device) else { return nil }
    return slots[index].driver
  }

  /// The newest admitted health report of `device`, or nil when no current
  /// evidence exists.
  public func health(for device: UInt64) -> BlockDeviceHealth? {
    guard device != 0, let index = slot(of: device) else { return nil }
    return slots[index].health
  }

  /// Visit up to `budget` live registrations in registration order. Nil
  /// means the supplied cursor does not name the exact live registration it
  /// was minted for; the caller must restart at `.start` rather than treat
  /// a structurally changed table as if a stable snapshot had existed. The
  /// closure receives copied entry evidence and runs at most once per live
  /// registration in this page. Passing `.end` is a valid empty page.
  ///
  /// This is the discovery boundary used by a kernel composition that must
  /// answer block-device listing without walking fixed empty storage. The
  /// directory itself remains noncopying and allocation-free: output sizing
  /// and copying to a user buffer belong to that serialized caller, which
  /// can bound each page independently.
  @discardableResult
  public func enumerateRegistered(
    from cursor: BlockDeviceControlCursor = .start, budget: UInt32,
    body: (BlockDeviceControlEntry) -> Void
  ) -> BlockDeviceControlEnumeration? {
    var at: Int32
    if cursor == .start {
      at = registrationHead
    } else if cursor == .end {
      return BlockDeviceControlEnumeration(count: 0, cursor: .end, complete: true)
    } else {
      guard cursor.slot >= 0, Int(cursor.slot) < slots.count else { return nil }
      let index = Int(cursor.slot)
      guard slots[index].device != 0,
        slots[index].registrationIncarnation == cursor.incarnation
      else { return nil }
      at = cursor.slot
    }

    var visited: UInt32 = 0
    while at >= 0, visited < budget {
      let index = Int(at)
      guard slots[index].device != 0,
        let registration = slots[index].registration
      else { return nil }
      body(
        BlockDeviceControlEntry(
          device: slots[index].device, driver: slots[index].driver,
          registration: registration, health: slots[index].health))
      visited += 1
      at = slots[index].registrationNext
    }
    guard at >= 0 else {
      return BlockDeviceControlEnumeration(count: visited, cursor: .end, complete: true)
    }
    let next = Int(at)
    guard slots[next].device != 0 else { return nil }
    return BlockDeviceControlEnumeration(
      count: visited,
      cursor: BlockDeviceControlCursor(
        slot: at, incarnation: slots[next].registrationIncarnation),
      complete: false)
  }

  /// Admit the first registration of a live device. The registration value
  /// has already been strictly decoded; this directory adds exact identity,
  /// uniqueness and fixed-capacity authority.
  @discardableResult
  public mutating func register(
    device: UInt64, driver: UInt64, registration: BlockDeviceRegistration
  ) -> BlockDeviceControlRejection? {
    guard device != 0, driver != 0 else { return .zeroIdentity }
    guard slot(of: device) == nil else { return .duplicateDevice }
    guard vacantHead >= 0 else {
      didOverflow = true
      return .capacity
    }
    let index = Int(vacantHead)
    vacantHead = slots[index].next
    let bucket = bucketIndex(of: device)
    let oldHead = buckets[bucket]
    slots[index].device = device
    slots[index].driver = driver
    slots[index].registration = registration
    slots[index].health = nil
    slots[index].healthDriver = 0
    slots[index].next = oldHead
    slots[index].previous = -1
    slots[index].registrationIncarnation = nextRegistrationIncarnation
    nextRegistrationIncarnation &+= 1
    if nextRegistrationIncarnation == 0 { nextRegistrationIncarnation = 1 }
    slots[index].registrationPrevious = registrationTail
    slots[index].registrationNext = -1
    if registrationTail >= 0 {
      slots[Int(registrationTail)].registrationNext = Int32(index)
    } else {
      registrationHead = Int32(index)
    }
    registrationTail = Int32(index)
    if oldHead >= 0 { slots[Int(oldHead)].previous = Int32(index) }
    buckets[bucket] = Int32(index)
    count += 1
    return nil
  }

  /// Strictly decode and admit one registration control record. This is the
  /// wire boundary of `register`; a record that is valid health, a data-ring
  /// operation or malformed control evidence is refused rather than being
  /// interpreted through the wrong shape.
  @discardableResult
  public mutating func register(
    device: UInt64, driver: UInt64, record: borrowing RingRecord
  ) -> BlockDeviceControlRejection? {
    guard let control = BlockControlRecord(record: record),
      case .registration(let registration) = control
    else { return .malformedRecord }
    return register(device: device, driver: driver, registration: registration)
  }

  /// Replace the serving instance after a driver restart. The device must be
  /// live, the replacement must be a different nonzero instance, and the
  /// declared registration must equal the shape the outstanding scheduler
  /// and clients already know. Existing health evidence remains device
  /// evidence, but generation comparison restarts at the instance boundary.
  @discardableResult
  public mutating func replace(
    device: UInt64, driver: UInt64, registration: BlockDeviceRegistration
  ) -> BlockDeviceControlRejection? {
    guard device != 0, driver != 0 else { return .zeroIdentity }
    guard let index = slot(of: device) else { return .missingDevice }
    guard slots[index].driver != driver else { return .duplicateDriver }
    guard slots[index].registration == registration else { return .registrationChanged }
    slots[index].driver = driver
    slots[index].healthDriver = 0
    return nil
  }

  /// Strictly decode and admit a replacement registration control record.
  /// The same exact-shape rule applies as to the typed `replace` operation.
  @discardableResult
  public mutating func replace(
    device: UInt64, driver: UInt64, record: borrowing RingRecord
  ) -> BlockDeviceControlRejection? {
    guard let control = BlockControlRecord(record: record),
      case .registration(let registration) = control
    else { return .malformedRecord }
    return replace(device: device, driver: driver, registration: registration)
  }

  /// Admit one health report from the current driver instance. Reports from
  /// a stale driver instance are evidence of restart confusion and are not
  /// merged; reports within one instance must move forward exactly by their
  /// declared generation.
  @discardableResult
  public mutating func reportHealth(
    device: UInt64, driver: UInt64, health: BlockDeviceHealth
  ) -> BlockDeviceControlRejection? {
    guard device != 0, driver != 0 else { return .zeroIdentity }
    guard let index = slot(of: device) else { return .missingDevice }
    guard slots[index].driver == driver else { return .wrongDriver }
    if slots[index].healthDriver == driver,
      let existing = slots[index].health, health.generation <= existing.generation
    { return .staleHealth }
    slots[index].health = health
    slots[index].healthDriver = driver
    return nil
  }

  /// Strictly decode and admit one health control record. A registration on
  /// this path is malformed use of the control plane, not evidence of current
  /// health merely because both records share the family endpoint.
  @discardableResult
  public mutating func reportHealth(
    device: UInt64, driver: UInt64, record: borrowing RingRecord
  ) -> BlockDeviceControlRejection? {
    guard let control = BlockControlRecord(record: record),
      case .health(let health) = control
    else { return .malformedRecord }
    return reportHealth(device: device, driver: driver, health: health)
  }

  /// Construct a scheduler directly from the live registration of `device`.
  /// This keeps queue count, per-queue depth and immutable media geometry on
  /// one control-plane fact rather than letting the scheduler composition
  /// transcribe them. The caller still owns the fixed pending-operation slab.
  public func makeQueue(
    for device: UInt64, pendingLimit: Int, slots: UnsafeMutableBufferPointer<BlockSlot>
  ) -> BlockQueue? {
    guard let registration = self.registration(for: device) else { return nil }
    return registration.makeQueue(pendingLimit: pendingLimit, slots: slots)
  }

  /// Construct a port-backed scheduler directly from the live registration
  /// of `device`, under the same no-transcription rule as `makeQueue`.
  public func makePortQueue(
    for device: UInt64, slots: UnsafeMutableBufferPointer<BlockSlot>
  ) -> PortBlockQueue? {
    guard let registration = self.registration(for: device) else { return nil }
    return registration.makePortQueue(slots: slots)
  }

  /// Remove exactly the live device registration. Scheduler terminal removal
  /// and ring teardown are the composition's adjacent work; this directory's
  /// contract is that the device identity cannot resolve afterward.
  @discardableResult
  public mutating func remove(device: UInt64) -> Bool {
    guard device != 0, let index = slot(of: device) else { return false }
    let next = slots[index].next
    let previous = slots[index].previous
    if previous >= 0 {
      slots[Int(previous)].next = next
    } else {
      buckets[bucketIndex(of: device)] = next
    }
    if next >= 0 { slots[Int(next)].previous = previous }
    slots[index].device = 0
    slots[index].driver = 0
    slots[index].registration = nil
    slots[index].health = nil
    slots[index].healthDriver = 0
    slots[index].previous = -1
    let registrationNext = slots[index].registrationNext
    let registrationPrevious = slots[index].registrationPrevious
    if registrationPrevious >= 0 {
      slots[Int(registrationPrevious)].registrationNext = registrationNext
    } else {
      registrationHead = registrationNext
    }
    if registrationNext >= 0 {
      slots[Int(registrationNext)].registrationPrevious = registrationPrevious
    } else {
      registrationTail = registrationPrevious
    }
    slots[index].registrationPrevious = -1
    slots[index].registrationNext = -1
    slots[index].registrationIncarnation = 0
    slots[index].next = vacantHead
    vacantHead = Int32(index)
    count -= 1
    return true
  }
}
