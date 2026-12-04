import TarwinBoot
import TarwinUpdateDigest

// Tarwin §33: the train version, the windows derived from it and the
// admission checks that keep a train's private interfaces private.

package func packedTrain(_ train: TarwinTrainVersion) -> UInt32 {
  UInt32(train.year) << 16 | UInt32(train.month) << 8 | UInt32(train.week)
}

package func unpackedTrain(_ packed: UInt32) -> TarwinTrainVersion? {
  TarwinTrainVersion(
    year: UInt8(truncatingIfNeeded: packed >> 16), month: UInt8(truncatingIfNeeded: packed >> 8),
    week: UInt8(truncatingIfNeeded: packed))
}

extension TarwinTrainVersion {
  /// Trains are ordered by year, then month, then week.
  public func precedes(_ other: TarwinTrainVersion) -> Bool {
    packedTrain(self) < packedTrain(other)
  }

  /// Parse the canonical `YY.M.W` spelling: decimal fields without leading
  /// zeros, signs or surrounding bytes.
  public init?(text: UnsafeRawBufferPointer) {
    var fields = InlineArray<3, UInt8>(repeating: 0)
    var field = 0
    var digits = 0
    var value = 0
    for byte in text {
      if byte == 0x2e {
        guard digits != 0, field < 2 else { return nil }
        fields[field] = UInt8(value)
        field += 1
        digits = 0
        value = 0
        continue
      }
      guard byte >= 0x30, byte <= 0x39, digits < 2 else { return nil }
      if digits == 1 && value == 0 { return nil }
      value = value * 10 + Int(byte - 0x30)
      digits += 1
    }
    guard field == 2, digits != 0 else { return nil }
    fields[2] = UInt8(value)
    self.init(year: fields[0], month: fields[1], week: fields[2])
  }

  /// Write the canonical `YY.M.W` spelling; returns the byte count, or zero
  /// when `output` is too small (nothing is then written).
  public func write(into output: UnsafeMutableRawBufferPointer) -> Int {
    let needed = 2 + (year >= 10 ? 2 : 1) + (month >= 10 ? 2 : 1) + (week >= 10 ? 2 : 1)
    guard output.count >= needed else { return 0 }
    var position = 0
    func put(_ value: UInt8, _ position: inout Int) {
      if value >= 10 {
        output[position] = 0x30 + value / 10
        position += 1
      }
      output[position] = 0x30 + value % 10
      position += 1
    }
    put(year, &position)
    output[position] = 0x2e
    position += 1
    put(month, &position)
    output[position] = 0x2e
    position += 1
    put(week, &position)
    return position
  }

  /// The Driver API version released with this train's month (DeviceKit §19.1).
  public var driverAPI: DriverAPIVersion {
    DriverAPIVersion(uncheckedYear: year, month: month)
  }
}

/// The trains whose boot information blocks a kernel accepts: at most the 52
/// trains ending at its own (§33.4). The release pipeline supplies the exact
/// train sequence; weeks per month are not derived from calendar arithmetic.
public struct TrainWindow: Sendable {
  public static var capacity: Int { 52 }

  var trains: InlineArray<52, UInt32>
  public private(set) var count: Int

  /// A strictly ascending history of 1...52 trains. Its last train is the
  /// receiving kernel's own.
  public init?(history: UnsafeBufferPointer<TarwinTrainVersion>) {
    guard !history.isEmpty, history.count <= TrainWindow.capacity else { return nil }
    trains = InlineArray(repeating: 0)
    count = history.count
    for i in 0..<history.count {
      let packed = packedTrain(history[i])
      if i != 0 && trains[i - 1] >= packed { return nil }
      trains[i] = packed
    }
  }

  /// The window of the very first train.
  public init(first: TarwinTrainVersion) {
    trains = InlineArray(repeating: 0)
    trains[0] = packedTrain(first)
    count = 1
  }

  package init?(packed: InlineArray<52, UInt32>, count: Int) {
    guard count >= 1, count <= TrainWindow.capacity else { return nil }
    for i in 0..<TrainWindow.capacity {
      if i < count {
        guard unpackedTrain(packed[i]) != nil, i == 0 || packed[i - 1] < packed[i]
        else { return nil }
      } else if packed[i] != 0 {
        return nil
      }
    }
    trains = packed
    self.count = count
  }

  public subscript(index: Int) -> TarwinTrainVersion {
    precondition(index >= 0 && index < count)
    return unpackedTrain(trains[index])!
  }

  /// The receiving kernel's train, T.
  public var current: TarwinTrainVersion { self[count - 1] }

  /// The train before T, when the window has one.
  public var previous: TarwinTrainVersion? { count >= 2 ? self[count - 2] : nil }

  /// Whether `train` is one of the trains ending at T. Binary search over the
  /// ascending window.
  public func contains(_ train: TarwinTrainVersion) -> Bool {
    let key = packedTrain(train)
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) >> 1
      if trains[middle] == key { return true }
      if trains[middle] < key { low = middle + 1 } else { high = middle }
    }
    return false
  }

  /// The window as the list TarwinBoot's `bootTrainAccepted` and
  /// `validBootTrainWindow` take: the trains in ascending order, ending at T.
  public func withHistory<R>(_ body: (UnsafeBufferPointer<TarwinTrainVersion>) -> R) -> R {
    var history = InlineArray<52, TarwinTrainVersion>(repeating: current)
    for i in 0..<count { history[i] = self[i] }
    let count = count
    return withUnsafePointer(to: &history) {
      $0.withMemoryRebound(to: TarwinTrainVersion.self, capacity: TrainWindow.capacity) {
        body(UnsafeBufferPointer(start: $0, count: count))
      }
    }
  }

  /// The window of the train that follows T: the oldest train leaves once 52
  /// are held. `next` must be newer than T.
  public func advanced(to next: TarwinTrainVersion) -> TrainWindow? {
    guard current.precedes(next) else { return nil }
    var result = self
    if count == TrainWindow.capacity {
      for i in 1..<TrainWindow.capacity { result.trains[i - 1] = trains[i] }
      result.trains[TrainWindow.capacity - 1] = packedTrain(next)
    } else {
      result.trains[count] = packedTrain(next)
      result.count = count + 1
    }
    return result
  }
}

extension TrainWindow: Equatable {
  /// The same trains.
  public static func == (lhs: TrainWindow, rhs: TrainWindow) -> Bool {
    guard lhs.count == rhs.count else { return false }
    for i in 0..<lhs.count where lhs.trains[i] != rhs.trains[i] { return false }
    return true
  }
}

/// Appendix A.1 block revisions this kernel parses.
public func bootBlockRevisionSupported(_ revision: UInt8) -> Bool { revision == 1 }

public enum BootBlockAdmission: Equatable {
  /// The block comes from `tarboot` or a kernel of a train inside the window.
  case accepted(producer: TarwinTrainVersion)
  case truncated
  case wrongMagic
  case unsupportedRevision(UInt8)
  case malformedTrain
  /// A valid train, but not one of the 52 ending at the receiving kernel's.
  case producerOutsideWindow(TarwinTrainVersion)
}

/// Decide from the first eight bytes of a boot information block whether the
/// kernel owning `window` may use the block (§33.4, Appendix A.1 offset 0).
public func admitBootBlock(
  header: UnsafeRawBufferPointer, window: borrowing TrainWindow
) -> BootBlockAdmission {
  guard header.count >= 8 else { return .truncated }
  guard header[0] == 0x54, header[1] == 0x42, header[2] == 0x49, header[3] == 0x42
  else { return .wrongMagic }
  guard bootBlockRevisionSupported(header[7]) else { return .unsupportedRevision(header[7]) }
  guard let producer = TarwinTrainVersion(year: header[4], month: header[5], week: header[6])
  else { return .malformedTrain }
  guard window.contains(producer) else { return .producerOutsideWindow(producer) }
  return .accepted(producer: producer)
}

/// A Driver API version, `YY.M` (DeviceKit §19.1).
public struct DriverAPIVersion: Equatable, Sendable {
  public let year: UInt8
  public let month: UInt8

  public init?(year: UInt8, month: UInt8) {
    guard (1...99).contains(year), (1...12).contains(month) else { return nil }
    self.year = year
    self.month = month
  }

  init(uncheckedYear year: UInt8, month: UInt8) {
    self.year = year
    self.month = month
  }

  /// The first Driver API version.
  public static var first: DriverAPIVersion { DriverAPIVersion(uncheckedYear: 26, month: 11) }

  /// Months since year zero; consecutive versions differ by one.
  var ordinal: Int { Int(year) * 12 + Int(month) - 1 }
}

/// The twelve Driver API versions ending with a train's own month
/// (§33.3, DeviceKit §19.2). Versions before the first never existed.
public struct DriverAPIWindow: Equatable, Sendable {
  public let newest: DriverAPIVersion

  public init(train: TarwinTrainVersion) { newest = train.driverAPI }

  /// How many versions the window holds: twelve, fewer in the first year.
  public var count: Int {
    let span = newest.ordinal - DriverAPIVersion.first.ordinal + 1
    return span < 0 ? 0 : (span > 12 ? 12 : span)
  }

  /// Whether a driver built against `version` keeps working on this train.
  public func supports(_ version: DriverAPIVersion) -> Bool {
    let age = newest.ordinal - version.ordinal
    return age >= 0 && age < 12 && version.ordinal >= DriverAPIVersion.first.ordinal
  }
}

/// A driver a built-in device of this system requires (DeviceKit §19.2).
public struct RequiredDriver: Equatable, Sendable {
  /// The DeviceKit manager's identifier for the bound driver package.
  public let identifier: UInt64
  public let api: DriverAPIVersion

  public init(identifier: UInt64, api: DriverAPIVersion) {
    self.identifier = identifier
    self.api = api
  }
}

/// The drivers the built-in devices of this system require, as the DeviceKit
/// manager's registry reports them.
public protocol RequiredDriverInventory {
  var requiredDriverCount: Int { get }
  func requiredDriver(at index: Int) -> RequiredDriver
}

/// The first required driver whose Driver API version `train` no longer
/// supports, so the update service can report which driver blocks the train.
public func driverBlocking<I: RequiredDriverInventory>(
  train: TarwinTrainVersion, inventory: borrowing I
) -> RequiredDriver? {
  let window = DriverAPIWindow(train: train)
  for index in 0..<inventory.requiredDriverCount {
    let driver = inventory.requiredDriver(at: index)
    if !window.supports(driver.api) { return driver }
  }
  return nil
}

/// The private system-call interface of one train (§33.2): the train and the
/// digest of its system-call table.
public struct SystemCallInterface: Equatable {
  public let train: TarwinTrainVersion
  public let table: Digest256

  public init(train: TarwinTrainVersion, table: Digest256) {
    self.train = train
    self.table = table
  }
}

public enum SystemCallAdmission: Equatable, Sendable {
  case admitted
  /// LibTessera of another train: its calls are not this kernel's.
  case wrongTrain
  /// The same train label over a different call table.
  case wrongTable
}

/// LibTessera and the kernel of a train always ship together: a LibTessera
/// image may issue system calls only to the kernel whose interface it was
/// built with.
public func admitLibTessera(
  kernel: SystemCallInterface, library: SystemCallInterface
) -> SystemCallAdmission {
  guard kernel.train == library.train else { return .wrongTrain }
  guard kernel.table == library.table, !kernel.table.isZero else { return .wrongTable }
  return .admitted
}

/// A LibTessera ABI version (LibTessera §2.5), the calendar version its
/// declarations are introduced under. The hypervisor API is a LibTessera
/// domain and is versioned the same way (§33.5).
public struct LibTesseraABIVersion: Equatable, Sendable {
  public let year: UInt16
  public let month: UInt8

  public init?(year: UInt16, month: UInt8) {
    guard year >= 2026, year <= 9999, (1...12).contains(month) else { return nil }
    self.year = year
    self.month = month
  }

  var ordinal: Int { Int(year) * 12 + Int(month) - 1 }

  /// Whether this version is earlier than `other`.
  public func precedes(_ other: LibTesseraABIVersion) -> Bool { ordinal < other.ordinal }
}

/// One hypervisor-domain declaration's availability lifecycle (LibTessera
/// §2.5, Tarwin §33.5). A deprecated declaration keeps resolving in the
/// kernel's ABI for at least four years; `compatibilityShim` is the first
/// ABI version in which it is instead resolved through the compatibility
/// shim. Nil for `deprecated` is a declaration that has never been
/// deprecated.
public struct HypervisorDeclaration: Equatable, Sendable {
  public let introduced: LibTesseraABIVersion
  public let deprecated: LibTesseraABIVersion?
  public let compatibilityShim: LibTesseraABIVersion?

  /// Nil when the lifecycle cannot be one LibTessera permits: deprecation
  /// before introduction, a shim with no deprecation, a deprecated
  /// declaration with no shim version, or a shim less than four years after
  /// the deprecation.
  public init?(
    introduced: LibTesseraABIVersion, deprecated: LibTesseraABIVersion?,
    compatibilityShim: LibTesseraABIVersion?
  ) {
    if let deprecated {
      guard !deprecated.precedes(introduced), let compatibilityShim,
        compatibilityShim.ordinal - deprecated.ordinal >= 48
      else { return nil }
    } else if compatibilityShim != nil {
      return nil
    }
    self.introduced = introduced
    self.deprecated = deprecated
    self.compatibilityShim = compatibilityShim
  }
}

public enum HypervisorDeclarationResolution: Equatable, Sendable {
  /// The kernel's ABI predates the declaration.
  case unavailable
  /// The declaration resolves in the kernel's ABI and is not deprecated.
  case current
  /// The declaration is deprecated but still inside its direct-support
  /// window, so it resolves in the kernel's ABI.
  case deprecated
  /// The declaration's direct-support window has ended; it still resolves,
  /// through the compatibility shim.
  case compatibilityShim

  /// Whether a client reference to the declaration resolves at all.
  public var resolves: Bool { self != .unavailable }
}

extension HypervisorDeclaration {
  /// How a reference to this declaration resolves in a kernel implementing
  /// ABI version `kernel`.
  public func resolution(in kernel: LibTesseraABIVersion) -> HypervisorDeclarationResolution {
    guard !kernel.precedes(introduced) else { return .unavailable }
    guard let deprecated else { return .current }
    guard !kernel.precedes(deprecated) else { return .current }
    guard let compatibilityShim, !kernel.precedes(compatibilityShim) else {
      return .deprecated
    }
    return .compatibilityShim
  }
}

/// Whether a hypervisor-domain declaration introduced at `introduced` exists
/// in a kernel implementing `kernel`. Declarations are never removed or
/// renamed, so one that exists stays callable; deprecation does not end it.
public func hypervisorDeclarationAvailable(
  introduced: LibTesseraABIVersion, kernel: LibTesseraABIVersion
) -> Bool {
  introduced.ordinal <= kernel.ordinal
}

/// Whether `declaration` resolves in a kernel implementing `kernel`, either
/// in the ABI or through its compatibility shim.
public func hypervisorDeclarationAvailable(
  _ declaration: HypervisorDeclaration, kernel: LibTesseraABIVersion
) -> Bool {
  declaration.resolution(in: kernel).resolves
}

/// Whether a virtual machine monitor built against `client` runs on a kernel
/// implementing `kernel`: every declaration it can name was introduced no
/// later than its own ABI version.
public func hypervisorClientSupported(
  client: LibTesseraABIVersion, kernel: LibTesseraABIVersion
) -> Bool {
  client.ordinal <= kernel.ordinal
}

/// Whether version `requested` of an info topic is served when the kernel's
/// newest version of that topic is `newest`: older versions keep being served.
public func hypervisorInfoVersionServed(requested: UInt32, newest: UInt32) -> Bool {
  requested >= 1 && requested <= newest
}
