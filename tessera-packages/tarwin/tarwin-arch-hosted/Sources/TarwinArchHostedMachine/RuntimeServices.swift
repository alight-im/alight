import KCore

/// A firmware status, as a UEFI service returns it (UEFI 2.9 appendix D).
public enum HostedFirmwareStatus: UInt8, Equatable, Sendable {
  case success
  case invalidParameter
  case unsupported
  case bufferTooSmall
  case writeProtected
  case outOfResources
  case deviceError
  case notFound
  case securityViolation

  /// The `EFI_STATUS` value of the status on a 64-bit platform.
  public var code: UInt64 {
    switch self {
    case .success: return 0
    case .invalidParameter: return 1 << 63 | 2
    case .unsupported: return 1 << 63 | 3
    case .bufferTooSmall: return 1 << 63 | 5
    case .deviceError: return 1 << 63 | 7
    case .writeProtected: return 1 << 63 | 8
    case .outOfResources: return 1 << 63 | 9
    case .notFound: return 1 << 63 | 14
    case .securityViolation: return 1 << 63 | 26
    }
  }
}

/// A GUID as its 16 bytes in memory.
public struct HostedGUID: Hashable, Sendable {
  public var low: UInt64
  public var high: UInt64
  public init(low: UInt64, high: UInt64) {
    self.low = low
    self.high = high
  }

  /// The GUID written `data1-data2-data3-data4[0...1]-data4[2...7]`.
  public init(_ data1: UInt32, _ data2: UInt16, _ data3: UInt16, _ data4: UInt64) {
    low = UInt64(data1) | UInt64(data2) << 32 | UInt64(data3) << 48
    high = data4.byteSwapped
  }

  public var bytes: [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: low >> (8 * $0)) }
      + (0..<8).map { UInt8(truncatingIfNeeded: high >> (8 * $0)) }
  }

  /// `EFI_GLOBAL_VARIABLE`, the vendor of the variables UEFI itself defines.
  public static var global: HostedGUID { HostedGUID(0x8BE4_DF61, 0x93CA, 0x11D2, 0xAA0D_00E0_9803_2B8C) }
  /// `EFI_CAPSULE_REPORT_GUID`, the vendor of the capsule result variables.
  public static var capsuleReport: HostedGUID {
    HostedGUID(0x39B6_8C46, 0xF7FB, 0x441B, 0xB6EC_16B0_F698_21F3)
  }
}

/// What names a firmware variable: its name in UCS-2, without the
/// terminator, and its vendor.
public struct HostedVariableKey: Hashable, Sendable {
  public var name: [UInt16]
  public var vendor: HostedGUID
  public init(name: [UInt16], vendor: HostedGUID) {
    self.name = name
    self.vendor = vendor
  }
  public init(_ name: String, vendor: HostedGUID = .global) {
    self.init(name: Array(name.utf16), vendor: vendor)
  }
}

/// The attributes of a firmware variable (UEFI 2.9 section 8.2).
public struct HostedVariableAttributes: OptionSet, Hashable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static var nonVolatile: Self { Self(rawValue: 0x01) }
  public static var bootServiceAccess: Self { Self(rawValue: 0x02) }
  public static var runtimeAccess: Self { Self(rawValue: 0x04) }
  public static var hardwareErrorRecord: Self { Self(rawValue: 0x08) }
  /// Deprecated by UEFI; firmware refuses it.
  public static var authenticatedWriteAccess: Self { Self(rawValue: 0x10) }
  public static var timeBasedAuthenticatedWriteAccess: Self { Self(rawValue: 0x20) }
  public static var appendWrite: Self { Self(rawValue: 0x40) }
  public static var enhancedAuthenticatedAccess: Self { Self(rawValue: 0x80) }
  static var known: Self { Self(rawValue: 0xFF) }
}

/// The runtime services a platform may leave out once boot services have
/// ended, as its `EFI_RT_PROPERTIES_TABLE` says.
public struct HostedRuntimeServiceSet: OptionSet, Hashable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static var getTime: Self { Self(rawValue: 0x0001) }
  public static var setTime: Self { Self(rawValue: 0x0002) }
  public static var getWakeupTime: Self { Self(rawValue: 0x0004) }
  public static var setWakeupTime: Self { Self(rawValue: 0x0008) }
  public static var getVariable: Self { Self(rawValue: 0x0010) }
  public static var getNextVariableName: Self { Self(rawValue: 0x0020) }
  public static var setVariable: Self { Self(rawValue: 0x0040) }
  public static var setVirtualAddressMap: Self { Self(rawValue: 0x0080) }
  public static var convertPointer: Self { Self(rawValue: 0x0100) }
  public static var getNextHighMonotonicCount: Self { Self(rawValue: 0x0200) }
  public static var resetSystem: Self { Self(rawValue: 0x0400) }
  public static var updateCapsule: Self { Self(rawValue: 0x0800) }
  public static var queryCapsuleCapabilities: Self { Self(rawValue: 0x1000) }
  public static var queryVariableInfo: Self { Self(rawValue: 0x2000) }
  public static var all: Self { Self(rawValue: 0x3FFF) }
}

/// A range of the firmware's memory map that stays the firmware's at run
/// time: its code, its data or a device it uses. Pages are 4 KiB, the
/// unit of the UEFI memory map.
public struct HostedRuntimeRegion: Equatable, Sendable {
  public var physicalBase: UInt64
  public var pageCount: UInt64
  public init(physicalBase: UInt64, pageCount: UInt64) {
    self.physicalBase = physicalBase
    self.pageCount = pageCount
  }
}

/// Where the kernel maps one runtime region (`SetVirtualAddressMap`).
public struct HostedVirtualMapEntry: Equatable, Sendable {
  public var physicalBase: UInt64
  public var virtualBase: UInt64
  public var pageCount: UInt64
  public init(physicalBase: UInt64, virtualBase: UInt64, pageCount: UInt64) {
    self.physicalBase = physicalBase
    self.virtualBase = virtualBase
    self.pageCount = pageCount
  }
}

/// A time as firmware states it (`EFI_TIME`).
public struct HostedFirmwareTime: Equatable, Sendable {
  public static var unspecifiedTimeZone: Int16 { 0x07FF }
  public var year: UInt16
  public var month: UInt8
  public var day: UInt8
  public var hour: UInt8
  public var minute: UInt8
  public var second: UInt8
  public var nanosecond: UInt32
  /// Minutes from UTC, or `unspecifiedTimeZone`.
  public var timeZone: Int16
  /// Bit 0: the time is subject to daylight saving; bit 1: it is in it.
  public var daylight: UInt8

  public init(
    year: UInt16, month: UInt8, day: UInt8, hour: UInt8 = 0, minute: UInt8 = 0, second: UInt8 = 0,
    nanosecond: UInt32 = 0, timeZone: Int16 = HostedFirmwareTime.unspecifiedTimeZone,
    daylight: UInt8 = 0
  ) {
    self.year = year
    self.month = month
    self.day = day
    self.hour = hour
    self.minute = minute
    self.second = second
    self.nanosecond = nanosecond
    self.timeZone = timeZone
    self.daylight = daylight
  }

  static func daysInMonth(year: UInt16, month: UInt8) -> UInt8 {
    switch month {
    case 2: return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
    case 4, 6, 9, 11: return 30
    default: return 31
    }
  }

  /// Whether every field is one `EFI_TIME` allows.
  public var isValid: Bool {
    year >= 1900 && year <= 9999 && month >= 1 && month <= 12 && day >= 1
      && day <= Self.daysInMonth(year: year, month: month) && hour < 24 && minute < 60
      && second < 60 && nanosecond < 1_000_000_000
      && (timeZone == Self.unspecifiedTimeZone || (timeZone >= -1440 && timeZone <= 1440))
      && daylight & ~0x03 == 0
  }

  /// The seconds of the hosted real-time clock, which counts from the
  /// start of 1970, at this time; nil for a time before that. The time
  /// zone takes no part: a real-time clock holds the time it was given.
  var clockSeconds: UInt64? {
    guard year >= 1970 else { return nil }
    let y = Int64(year) - (month <= 2 ? 1 : 0)
    let era = y / 400
    let yearOfEra = y - era * 400
    let shifted = Int64(month) + (month > 2 ? -3 : 9)
    let dayOfYear = (153 * shifted + 2) / 5 + Int64(day) - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    let days = era * 146_097 + dayOfEra - 719_468
    return UInt64(days) * 86_400 + UInt64(hour) * 3_600 + UInt64(minute) * 60 + UInt64(second)
  }

  /// The time `seconds` of the real-time clock are; nil past year 9999.
  init?(clockSeconds seconds: UInt64, timeZone: Int16, daylight: UInt8) {
    guard seconds < 253_402_300_800 else { return nil }
    let z = Int64(seconds / 86_400) + 719_468
    let era = z / 146_097
    let dayOfEra = z - era * 146_097
    let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let shifted = (5 * dayOfYear + 2) / 153
    let month = shifted < 10 ? shifted + 3 : shifted - 9
    let rest = seconds % 86_400
    self.init(
      year: UInt16(yearOfEra + era * 400 + (month <= 2 ? 1 : 0)), month: UInt8(month),
      day: UInt8(dayOfYear - (153 * shifted + 2) / 5 + 1), hour: UInt8(rest / 3_600),
      minute: UInt8(rest % 3_600 / 60), second: UInt8(rest % 60), timeZone: timeZone,
      daylight: daylight)
  }
}

/// What the real-time clock can do (`EFI_TIME_CAPABILITIES`).
public struct HostedTimeCapabilities: Equatable, Sendable {
  /// Counts a second.
  public var resolution: UInt32
  /// The error in parts per million, times a million.
  public var accuracy: UInt32
  /// Whether setting the time clears what is below the resolution.
  public var setsToZero: Bool
}

/// A capsule handed to firmware (`EFI_CAPSULE_HEADER` and what follows it).
public struct HostedCapsule: Equatable, Sendable {
  public static var persistAcrossReset: UInt32 { 0x0001_0000 }
  public static var populateSystemTable: UInt32 { 0x0002_0000 }
  public static var initiateReset: UInt32 { 0x0004_0000 }
  public var guid: HostedGUID
  public var flags: UInt32
  public var body: [UInt8]
  public init(guid: HostedGUID, flags: UInt32, body: [UInt8]) {
    self.guid = guid
    self.flags = flags
    self.body = body
  }
}

/// The reset a `ResetSystem` call asks for.
public enum HostedFirmwareReset: UInt8, Equatable, Sendable {
  case cold, warm, shutdown, platformSpecific
}

/// What a UEFI platform's runtime firmware is like.
public struct HostedRuntimeServicesConfiguration: Sendable {
  /// Bytes of variables the non-volatile store, the volatile store and the
  /// hardware error record store hold. A variable takes its name, its data
  /// and `HostedRuntimeServices.variableOverheadBytes`.
  public var nonVolatileBytes: Int
  public var volatileBytes: Int
  public var hardwareErrorBytes: Int
  /// The most data one variable holds.
  public var maximumVariableBytes: Int
  /// The services the firmware still offers once boot services have ended.
  public var runtimeSupported: HostedRuntimeServiceSet
  /// How long the firmware takes to write the non-volatile store.
  public var nonVolatileWriteMicroseconds: UInt32
  /// The firmware's runtime ranges of the memory map.
  public var runtimeRegions: [HostedRuntimeRegion]
  /// The capsules the firmware knows, the most bytes of capsules it keeps
  /// for the next reset, and the reset that delivers them.
  public var capsuleGUIDs: [HostedGUID]
  public var maximumCapsuleBytes: Int
  public var capsuleReset: HostedResetKind

  public init(
    nonVolatileBytes: Int = 256 * 1024, volatileBytes: Int = 256 * 1024,
    hardwareErrorBytes: Int = 32 * 1024, maximumVariableBytes: Int = 32 * 1024,
    runtimeSupported: HostedRuntimeServiceSet = .all, nonVolatileWriteMicroseconds: UInt32 = 500,
    runtimeRegions: [HostedRuntimeRegion] = [
      HostedRuntimeRegion(physicalBase: 0x7F00_0000, pageCount: 64),
      HostedRuntimeRegion(physicalBase: 0x7F10_0000, pageCount: 32),
    ],
    capsuleGUIDs: [HostedGUID] = [], maximumCapsuleBytes: Int = 16 * 1024 * 1024,
    capsuleReset: HostedResetKind = .warm
  ) {
    self.nonVolatileBytes = nonVolatileBytes
    self.volatileBytes = volatileBytes
    self.hardwareErrorBytes = hardwareErrorBytes
    self.maximumVariableBytes = maximumVariableBytes
    self.runtimeSupported = runtimeSupported
    self.nonVolatileWriteMicroseconds = nonVolatileWriteMicroseconds
    self.runtimeRegions = runtimeRegions
    self.capsuleGUIDs = capsuleGUIDs
    self.maximumCapsuleBytes = maximumCapsuleBytes
    self.capsuleReset = capsuleReset
  }
}

/// What authorizes a write to a variable with
/// `timeBasedAuthenticatedWriteAccess`: when it was signed, and the code of
/// `HostedRuntimeServices.authenticationCode` under an enrolled key.
public struct HostedVariableAuthentication: Equatable, Sendable {
  public var timestamp: UInt64
  public var code: [UInt8]
  public init(timestamp: UInt64, code: [UInt8]) {
    self.timestamp = timestamp
    self.code = code
  }
}

/// What the firmware has been asked, for a test to read.
public struct HostedRuntimeServiceCounts: Equatable, Sendable {
  /// Calls made, whatever they returned.
  public var calls: UInt64 = 0
  /// Calls made while another was in the firmware.
  public var reentries: UInt64 = 0
  /// Writes that reached the non-volatile store.
  public var nonVolatileWrites: UInt64 = 0
  /// Capsules the firmware processed, and capsules a reset of the wrong
  /// kind lost.
  public var capsulesProcessed: UInt64 = 0
  public var capsulesLost: UInt64 = 0
}

/// The runtime firmware of a UEFI platform (sections 4.2 and 6.6: the
/// kernel reaches "the runtime services" through the UEFI system table):
/// the variable store, the real-time clock's services, reset, capsules and
/// the virtual address map. It belongs to a `HostedResetDomain`: the
/// non-volatile variables outlive every reset and machine, and each reset
/// runs the firmware again, which brings boot services back, forgets the
/// volatile variables, the variable locks and the virtual address map, and
/// processes the capsules kept for it.
///
/// A kernel calls the services through `HostedRuntimeServicesAccess`. The
/// members here are the platform's and the boot loader's side.
public final class HostedRuntimeServices: @unchecked Sendable {
  /// What a variable takes in its store beside its name and data.
  public static var variableOverheadBytes: Int { 64 }
  public static var maximumStoreBytes: Int { 64 * 1024 * 1024 }
  public static var maximumRuntimeRegions: Int { 256 }
  static let pageBytes: UInt64 = 4096

  private struct Variable {
    var key: HostedVariableKey
    var attributes: HostedVariableAttributes
    var data: [UInt8]
    var timestamp: UInt64 = 0
    /// Published by firmware: read-only, and there again after a reset.
    var published = false
    var cost: Int
  }
  /// A doubly linked order over variable slots.
  private struct Chain {
    var head = -1
    var tail = -1
    var previous: [Int] = []
    var next: [Int] = []
    mutating func append(_ slot: Int) {
      while previous.count <= slot {
        previous.append(-1)
        next.append(-1)
      }
      previous[slot] = tail
      next[slot] = -1
      if tail >= 0 { next[tail] = slot } else { head = slot }
      tail = slot
    }
    mutating func remove(_ slot: Int) {
      let before = previous[slot]
      let after = next[slot]
      if before >= 0 { next[before] = after } else { head = after }
      if after >= 0 { previous[after] = before } else { tail = before }
      previous[slot] = -1
      next[slot] = -1
    }
  }
  private enum Pool: Int { case nonVolatile, volatile, hardwareError }

  public let configuration: HostedRuntimeServicesConfiguration
  private let lock = HostMonitor()

  // The variable store.
  private var slots: [Variable?] = []
  private var free: [Int] = []
  private var index: [HostedVariableKey: Int] = [:]
  /// Every variable, and those a kernel sees at run time, in the order
  /// they were made.
  private var everything = Chain()
  private var visible = Chain()
  private var used = [0, 0, 0]
  private var locks: Set<HostedVariableKey> = []
  private var keys: [[UInt8]] = []
  private var failingWrites = false

  // This run of the firmware.
  private var runtime = false
  private var epoch: UInt64 = 0
  private var busy = false
  private var map: [HostedVirtualMapEntry]?
  private var wake: (seconds: UInt64, boot: UInt64)?

  // The real-time clock's settings and the capsules.
  private var timeZone = HostedFirmwareTime.unspecifiedTimeZone
  private var daylight: UInt8 = 0
  private var pendingCapsules: [HostedCapsule] = []
  private var pendingCapsuleBytes = 0
  private var tableCapsules: [HostedCapsule] = []
  private var capsuleSequence: UInt16 = 0
  private var capsuleCheck: (@Sendable (HostedCapsule) -> HostedFirmwareStatus)?
  private var request: (reset: HostedFirmwareReset, status: HostedFirmwareStatus, data: [UInt8])?
  private var tally = HostedRuntimeServiceCounts()
  /// The platform's monotonic counter's high word. It is non-volatile
  /// firmware state: a reset must never decrease or restart it, so
  /// `platformReset` leaves it alone, and every read answers a value the
  /// platform never answered before.
  private var monotonicHigh: UInt32 = 0
  /// Run while a call is in the firmware, for a test to call again from.
  var duringCall: (@Sendable () -> Void)?

  init?(_ configuration: HostedRuntimeServicesConfiguration) {
    let sizes = [
      configuration.nonVolatileBytes, configuration.volatileBytes,
      configuration.hardwareErrorBytes, configuration.maximumVariableBytes,
      configuration.maximumCapsuleBytes,
    ]
    guard sizes.allSatisfy({ $0 >= 0 && $0 <= Self.maximumStoreBytes }),
      configuration.runtimeRegions.count <= Self.maximumRuntimeRegions
    else { return nil }
    // The runtime ranges are whole pages that neither wrap nor overlap.
    var ranges: [(UInt64, UInt64)] = []
    for region in configuration.runtimeRegions {
      guard region.pageCount > 0, region.physicalBase % Self.pageBytes == 0 else { return nil }
      let (bytes, overflow) = region.pageCount.multipliedReportingOverflow(by: Self.pageBytes)
      let (end, wraps) = region.physicalBase.addingReportingOverflow(bytes)
      guard !overflow, !wraps else { return nil }
      ranges.append((region.physicalBase, end))
    }
    ranges.sort { $0.0 < $1.0 }
    for i in ranges.indices.dropFirst() where ranges[i].0 < ranges[i - 1].1 { return nil }
    self.configuration = configuration
  }

  // MARK: The platform's and the boot loader's side

  /// True once boot services have ended in this run of the firmware.
  public var atRuntime: Bool { lock.withLock { runtime } }

  /// The boot loader ends boot services. False when they already have.
  @discardableResult
  public func exitBootServices() -> Bool {
    lock.withLock {
      guard !runtime else { return false }
      runtime = true
      return true
    }
  }

  /// The services the firmware offers now: all of them during boot
  /// services, what its properties table says afterwards.
  public var supportedServices: HostedRuntimeServiceSet {
    lock.withLock { runtime ? configuration.runtimeSupported : .all }
  }

  /// Firmware publishes a variable of its own (`SecureBoot`, `SetupMode`):
  /// nobody can write it, and it is there again after every reset. False
  /// when it does not fit its store or the attributes are not a variable's.
  @discardableResult
  public func publish(_ key: HostedVariableKey, attributes: HostedVariableAttributes, data: [UInt8]) -> Bool {
    lock.withLock {
      guard !key.name.isEmpty, Self.check(attributes) == .success, !data.isEmpty else { return false }
      if let slot = index[key] { drop(slot) }
      guard store(key, attributes, data, timestamp: 0, published: true) == .success else { return false }
      return true
    }
  }

  /// The boot loader locks a variable for the rest of this run of the
  /// firmware: from the end of boot services nothing writes or deletes it.
  /// False once boot services have ended.
  @discardableResult
  public func lockVariable(_ key: HostedVariableKey) -> Bool {
    lock.withLock {
      guard !runtime else { return false }
      locks.insert(key)
      return true
    }
  }

  /// Enrolls a key whose codes authorize writes to authenticated variables.
  public func enrollAuthenticationKey(_ key: [UInt8]) { lock.withLock { keys.append(key) } }

  /// The code that authorizes writing `data` with `attributes` to `key` at
  /// `timestamp` under an enrolled `key`.
  public static func authenticationCode(
    key secret: [UInt8], variable key: HostedVariableKey, attributes: HostedVariableAttributes,
    timestamp: UInt64, data: [UInt8]
  ) -> [UInt8] {
    var message: [UInt8] = []
    message.reserveCapacity(key.name.count * 2 + 28 + data.count)
    for unit in key.name { message += [UInt8(truncatingIfNeeded: unit), UInt8(unit >> 8)] }
    message += key.vendor.bytes
    message += (0..<4).map { UInt8(truncatingIfNeeded: attributes.rawValue >> (8 * $0)) }
    message += (0..<8).map { UInt8(truncatingIfNeeded: timestamp >> (8 * $0)) }
    message += data
    return HostedSHA256.authenticationCode(key: secret, message: message)
  }

  /// Makes the non-volatile store fail every write, as worn flash does.
  public func setNonVolatileWritesFail(_ fail: Bool) { lock.withLock { failingWrites = fail } }

  /// What decides whether firmware accepts a capsule's contents when it
  /// processes it; every known capsule is accepted without one.
  public func setCapsuleCheck(_ check: (@Sendable (HostedCapsule) -> HostedFirmwareStatus)?) {
    lock.withLock { capsuleCheck = check }
  }

  /// The capsules the last reset left in the system table's configuration
  /// table for this boot.
  public var systemTableCapsules: [HostedCapsule] { lock.withLock { tableCapsules } }

  /// The last `ResetSystem` call: what it asked for and the status and
  /// data it gave as the reason.
  public var lastResetRequest: (reset: HostedFirmwareReset, status: HostedFirmwareStatus, data: [UInt8])? {
    lock.withLock { request }
  }

  public var counts: HostedRuntimeServiceCounts { lock.withLock { tally } }
  public var variableCount: Int { lock.withLock { index.count } }

  /// A variable as the store holds it, whatever a kernel may see of it.
  public func storedVariable(_ key: HostedVariableKey) -> (attributes: HostedVariableAttributes, data: [UInt8])? {
    lock.withLock {
      guard let slot = index[key], let variable = slots[slot] else { return nil }
      return (variable.attributes, variable.data)
    }
  }

  /// The virtual address map the kernel gave, once it has.
  public var virtualAddressMap: [HostedVirtualMapEntry]? { lock.withLock { map } }

  /// Where the firmware's runtime services are entered: the physical
  /// address of its first runtime range until a virtual address map is
  /// set, the address that map gives it afterwards. That first range is
  /// the firmware entry window: table writers place one sixteen-byte entry
  /// slot per service there, and boot compositions must describe it as
  /// runtime-service code in the handoff memory map. Nil for firmware with
  /// no runtime range.
  public var serviceEntryAddress: UInt64? {
    lock.withLock {
      guard let first = configuration.runtimeRegions.first else { return nil }
      return map?.first { $0.physicalBase == first.physicalBase }?.virtualBase ?? first.physicalBase
    }
  }

  // MARK: Reset

  /// The platform reset: the firmware runs again. Called with the reset
  /// domain's state held.
  func platformReset(kind: HostedResetKind, clockSeconds: UInt64?) {
    lock.lock()
    defer { lock.unlock() }
    epoch &+= 1
    busy = false
    runtime = false
    map = nil
    wake = nil
    locks.removeAll()
    // Volatile variables are memory; firmware publishes its own again.
    var slot = everything.head
    while slot >= 0 {
      let following = everything.next[slot]
      if let variable = slots[slot], !variable.attributes.contains(.nonVolatile), !variable.published {
        drop(slot)
      }
      slot = following
    }
    // Capsules kept in memory reach the firmware only through the reset
    // that keeps that memory.
    tableCapsules.removeAll()
    let capsules = pendingCapsules
    pendingCapsules.removeAll()
    pendingCapsuleBytes = 0
    guard kind == configuration.capsuleReset else {
      tally.capsulesLost &+= UInt64(capsules.count)
      return
    }
    for capsule in capsules {
      let status = capsuleCheck?(capsule) ?? .success
      report(capsule, status: status, clockSeconds: clockSeconds)
      tally.capsulesProcessed &+= 1
      if status == .success, capsule.flags & HostedCapsule.populateSystemTable != 0 {
        tableCapsules.append(capsule)
      }
    }
  }

  /// Writes the result variable of a processed capsule (UEFI 2.9 section
  /// 8.5.6) and names it in `CapsuleLast`. A full store reports nothing.
  private func report(_ capsule: HostedCapsule, status: HostedFirmwareStatus, clockSeconds: UInt64?) {
    let digits = Array("0123456789ABCDEF".utf16)
    let number = (0..<4).map { digits[Int(capsuleSequence >> (12 - 4 * $0)) & 0xF] }
    let name = Array("Capsule".utf16) + number
    capsuleSequence &+= 1
    var data: [UInt8] = []
    func put(_ value: UInt64, _ bytes: Int) {
      for i in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * i))) }
    }
    put(48, 4)
    put(0, 4)
    data += capsule.guid.bytes
    if let seconds = clockSeconds,
      let time = HostedFirmwareTime(clockSeconds: seconds, timeZone: timeZone, daylight: daylight)
    {
      put(UInt64(time.year), 2)
      data += [time.month, time.day, time.hour, time.minute, time.second, 0]
      put(0, 4)
      put(UInt64(UInt16(bitPattern: time.timeZone)), 2)
      data += [time.daylight, 0]
    } else {
      put(0, 8)
      put(0, 8)
    }
    put(status.code, 8)
    let attributes: HostedVariableAttributes = [.nonVolatile, .bootServiceAccess, .runtimeAccess]
    let key = HostedVariableKey(name: name, vendor: .capsuleReport)
    if let slot = index[key] { drop(slot) }
    guard store(key, attributes, data, timestamp: 0, published: false) == .success else { return }
    let last = HostedVariableKey("CapsuleLast", vendor: .capsuleReport)
    if let slot = index[last] { drop(slot) }
    _ = store(
      last, attributes, name.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] },
      timestamp: 0, published: false)
  }

  // MARK: The variable store, with the lock held

  private static func check(_ attributes: HostedVariableAttributes) -> HostedFirmwareStatus {
    guard attributes.isSubset(of: .known) else { return .invalidParameter }
    if attributes.contains(.authenticatedWriteAccess) || attributes.contains(.enhancedAuthenticatedAccess) {
      return .unsupported
    }
    if attributes.contains(.runtimeAccess), !attributes.contains(.bootServiceAccess) {
      return .invalidParameter
    }
    if attributes.contains(.hardwareErrorRecord),
      !attributes.isSuperset(of: [.nonVolatile, .bootServiceAccess, .runtimeAccess])
    {
      return .invalidParameter
    }
    return .success
  }

  private static func pool(_ attributes: HostedVariableAttributes) -> Pool {
    if attributes.contains(.hardwareErrorRecord) { return .hardwareError }
    return attributes.contains(.nonVolatile) ? .nonVolatile : .volatile
  }

  private func capacity(_ pool: Pool) -> Int {
    switch pool {
    case .nonVolatile: return configuration.nonVolatileBytes
    case .volatile: return configuration.volatileBytes
    case .hardwareError: return configuration.hardwareErrorBytes
    }
  }

  private func drop(_ slot: Int) {
    guard let variable = slots[slot] else { return }
    used[Self.pool(variable.attributes).rawValue] -= variable.cost
    everything.remove(slot)
    if variable.attributes.contains(.runtimeAccess) { visible.remove(slot) }
    index[variable.key] = nil
    slots[slot] = nil
    free.append(slot)
  }

  private func store(
    _ key: HostedVariableKey, _ attributes: HostedVariableAttributes, _ data: [UInt8],
    timestamp: UInt64, published: Bool
  ) -> HostedFirmwareStatus {
    let pool = Self.pool(attributes)
    let cost = Self.variableOverheadBytes + key.name.count * 2 + data.count
    guard used[pool.rawValue] + cost <= capacity(pool) else { return .outOfResources }
    let variable = Variable(
      key: key, attributes: attributes, data: data, timestamp: timestamp, published: published,
      cost: cost)
    let slot: Int
    if let reused = free.popLast() {
      slot = reused
      slots[slot] = variable
    } else {
      slot = slots.count
      slots.append(variable)
    }
    used[pool.rawValue] += cost
    index[key] = slot
    everything.append(slot)
    if attributes.contains(.runtimeAccess) { visible.append(slot) }
    return .success
  }

  private func authorized(
    _ key: HostedVariableKey, _ attributes: HostedVariableAttributes, _ data: [UInt8],
    _ authentication: HostedVariableAuthentication?, after stored: UInt64?, append: Bool
  ) -> Bool {
    guard let authentication else { return false }
    // Anything but an append must be newer than what the variable holds.
    if let stored, !append, authentication.timestamp <= stored { return false }
    return keys.contains {
      Self.authenticationCode(
        key: $0, variable: key, attributes: attributes, timestamp: authentication.timestamp,
        data: data) == authentication.code
    }
  }

  /// `SetVariable`. The second value is whether the non-volatile store was
  /// written.
  fileprivate func setVariable(
    _ key: HostedVariableKey, _ given: HostedVariableAttributes, _ data: UnsafeRawBufferPointer,
    _ authentication: HostedVariableAuthentication?
  ) -> (HostedFirmwareStatus, Bool) {
    guard !key.name.isEmpty else { return (.invalidParameter, false) }
    let verdict = Self.check(given)
    guard verdict == .success else { return (verdict, false) }
    let append = given.contains(.appendWrite)
    let attributes = given.subtracting(.appendWrite)
    let existing = index[key].flatMap { slot in slots[slot].map { (slot, $0) } }
    let deletes = attributes.isEmpty || (data.isEmpty && !append)
    if runtime {
      // Only non-volatile variables with runtime access are written once
      // boot services have ended; the rest are read-only or unseen.
      if let (_, variable) = existing {
        guard variable.attributes.contains(.runtimeAccess) else {
          return (deletes ? .notFound : .invalidParameter, false)
        }
        guard variable.attributes.contains(.nonVolatile) else { return (.writeProtected, false) }
      }
      if !attributes.isEmpty, !attributes.isSuperset(of: [.nonVolatile, .runtimeAccess]) {
        return (.invalidParameter, false)
      }
      if locks.contains(key) { return (.writeProtected, false) }
    }
    if let (_, variable) = existing, variable.published { return (.writeProtected, false) }
    if deletes {
      guard let (slot, variable) = existing else { return (.notFound, false) }
      if variable.attributes.contains(.timeBasedAuthenticatedWriteAccess) {
        guard
          authorized(
            key, variable.attributes, [], authentication, after: variable.timestamp, append: false)
        else { return (.securityViolation, false) }
      }
      let durable = variable.attributes.contains(.nonVolatile)
      if durable, failingWrites { return (.deviceError, false) }
      drop(slot)
      if durable { tally.nonVolatileWrites &+= 1 }
      return (.success, durable)
    }
    if let (_, variable) = existing, variable.attributes != attributes {
      return (.invalidParameter, false)
    }
    let bytes = [UInt8](data)
    let previous = existing?.1
    let whole = append ? (previous?.data ?? []) + bytes : bytes
    let limit =
      attributes.contains(.hardwareErrorRecord)
      ? min(configuration.maximumVariableBytes, configuration.hardwareErrorBytes)
      : configuration.maximumVariableBytes
    guard whole.count <= limit else { return (.invalidParameter, false) }
    var timestamp = previous?.timestamp ?? 0
    if attributes.contains(.timeBasedAuthenticatedWriteAccess) {
      guard authorized(key, given, bytes, authentication, after: previous?.timestamp, append: append)
      else { return (.securityViolation, false) }
      timestamp = max(timestamp, authentication?.timestamp ?? 0)
    }
    if append, bytes.isEmpty, previous != nil { return (.success, false) }
    guard !whole.isEmpty else { return (.notFound, false) }
    let durable = attributes.contains(.nonVolatile)
    if durable, failingWrites { return (.deviceError, false) }
    // The new contents must fit once the old are gone.
    let pool = Self.pool(attributes)
    let cost = Self.variableOverheadBytes + key.name.count * 2 + whole.count
    guard used[pool.rawValue] - (previous?.cost ?? 0) + cost <= capacity(pool) else {
      return (.outOfResources, false)
    }
    if let (slot, variable) = existing {
      // In place, so the variable keeps its position in the enumeration.
      used[pool.rawValue] += cost - variable.cost
      slots[slot]?.data = whole
      slots[slot]?.cost = cost
      slots[slot]?.timestamp = timestamp
    } else {
      _ = store(key, attributes, whole, timestamp: timestamp, published: false)
    }
    if durable { tally.nonVolatileWrites &+= 1 }
    return (.success, durable)
  }

  fileprivate func getVariable(
    _ key: HostedVariableKey, into buffer: UnsafeMutableRawBufferPointer
  ) -> HostedVariableRead {
    guard !key.name.isEmpty else {
      return HostedVariableRead(status: .invalidParameter, attributes: [], byteCount: 0)
    }
    guard let slot = index[key], let variable = slots[slot],
      !runtime || variable.attributes.contains(.runtimeAccess)
    else { return HostedVariableRead(status: .notFound, attributes: [], byteCount: 0) }
    guard buffer.count >= variable.data.count else {
      return HostedVariableRead(
        status: .bufferTooSmall, attributes: variable.attributes, byteCount: variable.data.count)
    }
    buffer.copyBytes(from: variable.data)
    return HostedVariableRead(
      status: .success, attributes: variable.attributes, byteCount: variable.data.count)
  }

  fileprivate func nextVariable(after key: HostedVariableKey?) -> (HostedFirmwareStatus, HostedVariableKey?) {
    let chain = runtime ? visible : everything
    var slot = chain.head
    if let key {
      guard !key.name.isEmpty, let current = index[key], let variable = slots[current],
        !runtime || variable.attributes.contains(.runtimeAccess)
      else { return (.invalidParameter, nil) }
      slot = chain.next[current]
    }
    guard slot >= 0, let variable = slots[slot] else { return (.notFound, nil) }
    return (.success, variable.key)
  }

  fileprivate func variableInfo(_ attributes: HostedVariableAttributes) -> HostedVariableInfo {
    guard !attributes.isEmpty, Self.check(attributes) == .success, !attributes.contains(.appendWrite),
      !runtime || attributes.contains(.runtimeAccess)
    else { return HostedVariableInfo(status: .invalidParameter) }
    let pool = Self.pool(attributes)
    let room = capacity(pool) - used[pool.rawValue]
    return HostedVariableInfo(
      status: .success, maximumStorageBytes: UInt64(capacity(pool)),
      remainingStorageBytes: UInt64(max(room, 0)),
      maximumVariableBytes: UInt64(
        max(min(configuration.maximumVariableBytes, capacity(pool) - Self.variableOverheadBytes), 0)))
  }

  // MARK: The other services, with the lock held

  /// `GetNextHighMonotonicCount`. The firmware's high word advances on
  /// every read: it is never repeated within or across boots, which is the
  /// whole of what the interface's callers may rely on. The low word and
  /// its hardware oscillator are not modelled; a platform whose high word
  /// moves at least this fast is a legal reading of the interface.
  fileprivate func nextMonotonicHigh() -> UInt32 {
    monotonicHigh &+= 1
    return monotonicHigh
  }

  fileprivate func setMap(_ entries: [HostedVirtualMapEntry]) -> HostedFirmwareStatus {
    // Only once, and only once boot services have ended.
    guard runtime, map == nil else { return .unsupported }
    let regions = configuration.runtimeRegions
    guard entries.count == regions.count else { return .invalidParameter }
    var given: [UInt64: HostedVirtualMapEntry] = [:]
    for entry in entries {
      let (bytes, overflow) = entry.pageCount.multipliedReportingOverflow(by: Self.pageBytes)
      guard !overflow, entry.virtualBase % Self.pageBytes == 0,
        !entry.virtualBase.addingReportingOverflow(bytes).overflow,
        given.updateValue(entry, forKey: entry.physicalBase) == nil
      else { return .invalidParameter }
    }
    for region in regions {
      guard given[region.physicalBase]?.pageCount == region.pageCount else { return .invalidParameter }
    }
    let sorted = entries.sorted { $0.virtualBase < $1.virtualBase }
    for i in sorted.indices.dropFirst()
    where sorted[i].virtualBase < sorted[i - 1].virtualBase + sorted[i - 1].pageCount * Self.pageBytes {
      return .invalidParameter
    }
    map = entries
    return .success
  }

  fileprivate func convert(_ physical: UInt64) -> UInt64? {
    guard let map else { return nil }
    for entry in map
    where physical >= entry.physicalBase && physical - entry.physicalBase < entry.pageCount * Self.pageBytes {
      return entry.virtualBase + (physical - entry.physicalBase)
    }
    return nil
  }

  fileprivate func capsuleVerdict(_ capsules: [HostedCapsule]) -> HostedFirmwareStatus {
    guard !capsules.isEmpty else { return .invalidParameter }
    var total = 0
    for capsule in capsules {
      let persists = capsule.flags & HostedCapsule.persistAcrossReset != 0
      let dependent = HostedCapsule.populateSystemTable | HostedCapsule.initiateReset
      if capsule.flags & dependent != 0, !persists { return .invalidParameter }
      guard configuration.capsuleGUIDs.contains(capsule.guid) else { return .unsupported }
      // What is not kept for a reset is processed at once, which firmware
      // can do only while boot services last.
      if !persists, runtime { return .outOfResources }
      total += capsule.body.count
      guard total <= configuration.maximumCapsuleBytes else { return .invalidParameter }
    }
    return .success
  }

  /// `UpdateCapsule`. The second value is whether a capsule asked the
  /// firmware to reset the platform itself.
  fileprivate func update(_ capsules: [HostedCapsule], clockSeconds: UInt64?) -> (HostedFirmwareStatus, Bool) {
    let verdict = capsuleVerdict(capsules)
    guard verdict == .success else { return (verdict, false) }
    let kept = capsules.filter { $0.flags & HostedCapsule.persistAcrossReset != 0 }
    let bytes = kept.reduce(0) { $0 + $1.body.count }
    guard pendingCapsuleBytes + bytes <= configuration.maximumCapsuleBytes else {
      return (.outOfResources, false)
    }
    for capsule in capsules where capsule.flags & HostedCapsule.persistAcrossReset == 0 {
      report(capsule, status: capsuleCheck?(capsule) ?? .success, clockSeconds: clockSeconds)
      tally.capsulesProcessed &+= 1
    }
    pendingCapsules += kept
    pendingCapsuleBytes += bytes
    return (.success, kept.contains { $0.flags & HostedCapsule.initiateReset != 0 })
  }

  // MARK: Calls

  fileprivate enum Entry {
    case entered(UInt64)
    case refused(HostedFirmwareStatus)
  }

  /// A call enters the firmware, which is not reentrant: a call made while
  /// another is inside is refused.
  fileprivate func enter(_ service: HostedRuntimeServiceSet) -> Entry {
    lock.lock()
    tally.calls &+= 1
    if busy {
      tally.reentries &+= 1
      lock.unlock()
      return .refused(.deviceError)
    }
    if runtime, !configuration.runtimeSupported.contains(service) {
      lock.unlock()
      return .refused(.unsupported)
    }
    busy = true
    let entered = epoch
    let hook = duringCall
    lock.unlock()
    hook?()
    return .entered(entered)
  }

  /// The call returns. A reset since it entered already ended it.
  fileprivate func leave(_ entered: UInt64) {
    lock.withLock { if epoch == entered { busy = false } }
  }

  /// Runs `body` on the state of the run of the firmware the call entered;
  /// nil when the platform has reset since.
  fileprivate func state<R>(_ entered: UInt64, _ body: (HostedRuntimeServices) -> R) -> R? {
    lock.withLock { epoch == entered ? body(self) : nil }
  }

  fileprivate func note(_ reset: HostedFirmwareReset, _ status: HostedFirmwareStatus, _ data: [UInt8]) {
    lock.withLock {
      tally.calls &+= 1
      request = (reset, status, data)
    }
  }

  fileprivate var clockSettings: (timeZone: Int16, daylight: UInt8) {
    get { (timeZone, daylight) }
    set { (timeZone, daylight) = newValue }
  }

  fileprivate var wakeTime: (seconds: UInt64, boot: UInt64)? {
    get { wake }
    set { wake = newValue }
  }
}

/// What `GetVariable` returned: the variable's attributes and size when it
/// was read or the buffer was too small for it.
public struct HostedVariableRead: Equatable, Sendable {
  public var status: HostedFirmwareStatus
  public var attributes: HostedVariableAttributes
  public var byteCount: Int
}

/// What `QueryVariableInfo` returned.
public struct HostedVariableInfo: Equatable, Sendable {
  public var status: HostedFirmwareStatus
  public var maximumStorageBytes: UInt64 = 0
  public var remainingStorageBytes: UInt64 = 0
  public var maximumVariableBytes: UInt64 = 0
}

/// What `GetWakeupTime` returned.
public struct HostedWakeupTime: Equatable, Sendable {
  public var status: HostedFirmwareStatus
  public var enabled = false
  /// The alarm's time has come and it has not been disabled since.
  public var pending = false
  public var time: HostedFirmwareTime?
}

extension HostedResetDomain {
  /// Gives the platform UEFI runtime firmware. Nil when it already has it
  /// or the configuration is not one firmware can have. A platform never
  /// given it (one booted by a SoC boot chain) has no runtime services.
  public func installRuntimeServices(
    _ configuration: HostedRuntimeServicesConfiguration = HostedRuntimeServicesConfiguration()
  ) -> HostedRuntimeServices? {
    withState { domain in
      guard domain.runtimeServicesSlot == nil, let services = HostedRuntimeServices(configuration)
      else { return nil }
      domain.runtimeServicesSlot = services
      return services
    }
  }

  /// The platform's runtime firmware, when it has it.
  public var runtimeServices: HostedRuntimeServices? { withState { $0.runtimeServicesSlot } }
}

/// The runtime services as one machine's code calls them (UEFI 2.9 section
/// 8), each from a thread that executes for one of the machine's CPUs.
/// From anywhere else, and on a machine that is over, a service answers
/// `deviceError`. The firmware is not reentrant: the caller serializes its
/// calls, and one made while another is inside is refused with
/// `deviceError`; only `resetSystem` may be called at any time. A call that
/// writes the non-volatile store keeps its CPU in the firmware for the time
/// the write takes.
public struct HostedRuntimeServicesAccess: Sendable {
  public let machine: HostedMachine
  public let services: HostedRuntimeServices

  /// Nil when the platform has no runtime firmware.
  public init?(machine: HostedMachine) {
    guard let services = machine.resetDomain.runtimeServices else { return nil }
    self.machine = machine
    self.services = services
  }

  private func call<R>(
    _ service: HostedRuntimeServiceSet, failure: (HostedFirmwareStatus) -> R,
    _ body: (UInt64) -> R?
  ) -> R {
    guard machine.currentCPU != nil, machine.resetState.loadSeqCst() == 0 else {
      return failure(.deviceError)
    }
    switch services.enter(service) {
    case .refused(let status): return failure(status)
    case .entered(let entered):
      defer { services.leave(entered) }
      return body(entered) ?? failure(.deviceError)
    }
  }

  /// The CPU is in the firmware for `microseconds`: the counter is that
  /// much further on. A manual counter is moved; the host's is waited for.
  private func spend(microseconds: UInt32) {
    guard microseconds > 0 else { return }
    let ticks = UInt64(microseconds) * (machine.counterFrequency / 1_000_000)
    let (end, wrapped) = machine.counter().addingReportingOverflow(ticks)
    if machine.advanceCounter(by: ticks) { return }
    while machine.counter() < (wrapped ? .max : end) { hostedSpinPause() }
  }

  /// The real-time clock in nanoseconds; nil until it has been set.
  private var clockNanos: UInt64? {
    let now = machine.counter()
    return machine.resetDomain.withState { $0.realTimeNanos(at: now) }
  }

  // MARK: Variables

  /// `GetVariable`: copies the variable's data into `buffer`. With a
  /// buffer too small it copies nothing and says how large the data is.
  public func getVariable(
    _ key: HostedVariableKey, into buffer: UnsafeMutableRawBufferPointer
  ) -> HostedVariableRead {
    call(.getVariable, failure: { HostedVariableRead(status: $0, attributes: [], byteCount: 0) }) {
      services.state($0) { $0.getVariable(key, into: buffer) }
    }
  }

  /// `GetNextVariableName`: the variable after `key` in the firmware's
  /// order, or the first one for nil. `notFound` after the last;
  /// `invalidParameter` for a key that names no variable.
  public func nextVariable(
    after key: HostedVariableKey?
  ) -> (status: HostedFirmwareStatus, key: HostedVariableKey?) {
    call(.getNextVariableName, failure: { ($0, nil) }) { entered in
      services.state(entered) { $0.nextVariable(after: key) }.map { (status: $0.0, key: $0.1) }
    }
  }

  /// `SetVariable`: creates, replaces, appends to (`appendWrite`) or, with
  /// no data or no attributes, deletes a variable.
  public func setVariable(
    _ key: HostedVariableKey, attributes: HostedVariableAttributes, data: UnsafeRawBufferPointer,
    authentication: HostedVariableAuthentication? = nil
  ) -> HostedFirmwareStatus {
    call(.setVariable, failure: { $0 }) { entered in
      guard let (status, wrote) = services.state(entered, { $0.setVariable(key, attributes, data, authentication) })
      else { return nil }
      if wrote { spend(microseconds: services.configuration.nonVolatileWriteMicroseconds) }
      return status
    }
  }

  /// `QueryVariableInfo` for the store variables of `attributes` are in.
  public func queryVariableInfo(_ attributes: HostedVariableAttributes) -> HostedVariableInfo {
    call(.queryVariableInfo, failure: { HostedVariableInfo(status: $0) }) {
      services.state($0) { $0.variableInfo(attributes) }
    }
  }

  /// `GetNextHighMonotonicCount`: a high word the platform never answered
  /// before. The counter is non-volatile, so warm and cold resets neither
  /// restart nor decrease it.
  public func getNextHighMonotonicCount() -> (status: HostedFirmwareStatus, count: UInt32) {
    call(.getNextHighMonotonicCount, failure: { ($0, 0) }) { entered in
      services.state(entered) { $0.nextMonotonicHigh() }.map { (status: .success, count: $0) }
    }
  }

  // MARK: Time

  /// `GetTime`: the real-time clock, with the time zone and daylight
  /// setting it was last given. `deviceError` for a clock never set.
  public func getTime() -> (status: HostedFirmwareStatus, time: HostedFirmwareTime?, capabilities: HostedTimeCapabilities) {
    let capabilities = HostedTimeCapabilities(resolution: 1, accuracy: 50_000_000, setsToZero: false)
    return call(.getTime, failure: { ($0, nil, capabilities) }) { entered in
      guard let settings = services.state(entered, { $0.clockSettings }) else { return nil }
      guard let nanos = clockNanos,
        var time = HostedFirmwareTime(
          clockSeconds: nanos / 1_000_000_000, timeZone: settings.timeZone, daylight: settings.daylight)
      else { return (.deviceError, nil, capabilities) }
      time.nanosecond = UInt32(nanos % 1_000_000_000)
      return (.success, time, capabilities)
    }
  }

  /// `SetTime`. `invalidParameter` for a field out of range and for a time
  /// the hosted clock cannot hold: before 1970, where it begins, or past
  /// the 64 bits of nanoseconds it counts in.
  public func setTime(_ time: HostedFirmwareTime) -> HostedFirmwareStatus {
    call(.setTime, failure: { $0 }) { entered in
      guard time.isValid, let seconds = time.clockSeconds else { return .invalidParameter }
      let (whole, overflow) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
      guard !overflow else { return .invalidParameter }
      let nanos = whole + UInt64(time.nanosecond)
      let now = machine.counter()
      let boot = machine.bootSequence
      let set = machine.resetDomain.withState { domain -> Bool in
        guard domain.runs(boot: boot) else { return false }
        domain.rtcNanos = nanos
        domain.rtcAnchor = now
        return true
      }
      guard set else { return .deviceError }
      return services.state(entered) {
        $0.clockSettings = (time.timeZone, time.daylight)
        return .success
      }
    }
  }

  /// `GetWakeupTime`: the wake alarm as `setWakeupTime` left it in this
  /// boot.
  public func getWakeupTime() -> HostedWakeupTime {
    call(.getWakeupTime, failure: { HostedWakeupTime(status: $0) }) { entered in
      guard let (wake, settings) = services.state(entered, { ($0.wakeTime, $0.clockSettings) })
      else { return nil }
      guard let wake, wake.boot == machine.bootSequence else { return HostedWakeupTime(status: .success) }
      let now = clockNanos.map { $0 / 1_000_000_000 } ?? 0
      return HostedWakeupTime(
        status: .success, enabled: true, pending: now >= wake.seconds,
        time: HostedFirmwareTime(
          clockSeconds: wake.seconds, timeZone: settings.timeZone, daylight: settings.daylight))
    }
  }

  /// `SetWakeupTime`: arms the machine's wake alarm (`armWakeAlarm`) for
  /// when the real-time clock reaches `time`, delivered on the calling
  /// CPU, or disarms it for nil. A time already past fires at once.
  public func setWakeupTime(_ time: HostedFirmwareTime?) -> HostedFirmwareStatus {
    call(.setWakeupTime, failure: { $0 }) { entered in
      guard let time else {
        machine.cancelWakeAlarm()
        return services.state(entered) {
          $0.wakeTime = nil
          return .success
        }
      }
      guard time.isValid, let seconds = time.clockSeconds, let cpu = machine.currentCPU else {
        return .invalidParameter
      }
      let (target, overflow) = seconds.multipliedReportingOverflow(by: 1_000_000_000)
      guard !overflow else { return .invalidParameter }
      let counter = machine.counter()
      guard let now = machine.resetDomain.withState({ $0.realTimeNanos(at: counter) }) else {
        return .deviceError
      }
      let (deadline, wraps) = counter.addingReportingOverflow(target > now ? target - now : 0)
      guard machine.armWakeAlarm(wraps ? .max : deadline, target: cpu) else { return .deviceError }
      let boot = machine.bootSequence
      return services.state(entered) {
        $0.wakeTime = (seconds, boot)
        return .success
      }
    }
  }

  // MARK: The virtual address map

  /// `SetVirtualAddressMap`: tells the firmware where the kernel mapped
  /// each of its runtime ranges. Once per run of the firmware, after boot
  /// services have ended; a map that does not give every runtime range
  /// exactly one page-aligned place of its size, or whose places overlap,
  /// is `invalidParameter`.
  public func setVirtualAddressMap(_ entries: [HostedVirtualMapEntry]) -> HostedFirmwareStatus {
    call(.setVirtualAddressMap, failure: { $0 }) { services.state($0) { $0.setMap(entries) } }
  }

  /// `ConvertPointer`, for the kernel's own bookkeeping: where the map put
  /// a physical address of a runtime range.
  public func convertPointer(_ physical: UInt64) -> (status: HostedFirmwareStatus, address: UInt64) {
    call(.convertPointer, failure: { ($0, 0) }) { entered in
      services.state(entered) { firmware -> (status: HostedFirmwareStatus, address: UInt64) in
        firmware.convert(physical).map { (.success, $0) } ?? (.notFound, 0)
      }
    }
  }

  // MARK: Reset and capsules

  /// `ResetSystem`: resets the machine (`HostedMachine.reset`) and records
  /// what was asked for. A shutdown or a platform-specific reset removes
  /// power, as a cold reset does. On hardware the call does not return;
  /// here the caller executes nothing more of the kernel. False when the
  /// machine was already over. It may be called while another call is in
  /// the firmware.
  @discardableResult
  public func resetSystem(
    _ reset: HostedFirmwareReset, status: HostedFirmwareStatus = .success, data: [UInt8] = []
  ) -> Bool {
    guard machine.resetState.loadSeqCst() == 0 else { return false }
    services.note(reset, status, data)
    return machine.reset(reset == .warm ? .warm : .cold)
  }

  /// `UpdateCapsule`. A capsule kept across a reset is processed by the
  /// reset `queryCapsuleCapabilities` names, and its result is in the
  /// capsule report variables afterwards; one that asks the firmware to
  /// reset has reset the machine when this returns.
  public func updateCapsule(_ capsules: [HostedCapsule]) -> HostedFirmwareStatus {
    var resets = false
    let status: HostedFirmwareStatus = call(.updateCapsule, failure: { $0 }) { entered in
      let seconds = clockNanos.map { $0 / 1_000_000_000 }
      guard let (status, reset) = services.state(entered, { $0.update(capsules, clockSeconds: seconds) })
      else { return nil }
      resets = reset
      return status
    }
    if resets { machine.reset(services.configuration.capsuleReset) }
    return status
  }

  /// `QueryCapsuleCapabilities`: whether the firmware takes `capsules`,
  /// the most bytes of capsules it takes, and the reset that delivers one
  /// kept across a reset.
  public func queryCapsuleCapabilities(
    _ capsules: [HostedCapsule]
  ) -> (status: HostedFirmwareStatus, maximumBytes: UInt64, reset: HostedResetKind) {
    let limit = UInt64(services.configuration.maximumCapsuleBytes)
    let kind = services.configuration.capsuleReset
    return call(.queryCapsuleCapabilities, failure: { ($0, limit, kind) }) { entered in
      services.state(entered) { $0.capsuleVerdict(capsules) }.map { ($0, limit, kind) }
    }
  }
}
