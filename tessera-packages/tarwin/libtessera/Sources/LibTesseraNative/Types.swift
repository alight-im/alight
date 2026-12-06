// LibTessera.md sections 2 to 4: the types every domain shares.

/// A process-local name for a kernel object (LibTessera.md section 3.1).
/// Zero is never valid; other values are opaque to user code.
public struct Handle: Equatable, Hashable, Sendable {
  public var raw: UInt64
  public init(raw: UInt64) { self.raw = raw }
  public static let invalid = Handle(raw: 0)
  public var isValid: Bool { raw != 0 }
}

/// LibTessera.md section 3.3. Bits 0–15 are generic, 16–31 type-specific.
public struct Rights: OptionSet, Sendable {
  public var rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }
  public static let duplicate = Rights(rawValue: 1 << 0)
  public static let transfer = Rights(rawValue: 1 << 1)
  public static let read = Rights(rawValue: 1 << 2)
  public static let write = Rights(rawValue: 1 << 3)
  public static let map = Rights(rawValue: 1 << 4)
  public static let execute = Rights(rawValue: 1 << 5)
  public static let signal = Rights(rawValue: 1 << 6)
  public static let wait = Rights(rawValue: 1 << 7)
  public static let inspect = Rights(rawValue: 1 << 8)
  public static let manage = Rights(rawValue: 1 << 9)
  public static let setProperty = Rights(rawValue: 1 << 10)
  public static let enumerate = Rights(rawValue: 1 << 11)
  public static let create = Rights(rawValue: 1 << 12)
  public static let delete = Rights(rawValue: 1 << 13)
  public static let traverse = Rights(rawValue: 1 << 14)
  public static let grant = Rights(rawValue: 1 << 15)
  /// Every right bit defined by the version-1 object model: the sixteen
  /// generic bits and sixteen type-specific bits. Bits 32...63 are reserved
  /// wire space, while `same` is a separate all-ones sentinel valid only in
  /// handle duplication.
  public static let validMask = Rights(rawValue: 0xffff_ffff)
  /// "The same rights as the source"; valid only where a call says so.
  public static let same = Rights(rawValue: .max)
  /// The rights an object gets when the calling process creates it.
  public static let defaults = Rights(
    rawValue: Rights.duplicate.rawValue | Rights.transfer.rawValue | Rights.read.rawValue
      | Rights.write.rawValue | Rights.signal.rawValue | Rights.wait.rawValue
      | Rights.inspect.rawValue | Rights.manage.rawValue | Rights.setProperty.rawValue)
}

/// LibTessera.md section 3.4.
public struct Signals: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let readable = Signals(rawValue: 1 << 0)
  public static let writable = Signals(rawValue: 1 << 1)
  public static let peerClosed = Signals(rawValue: 1 << 2)
  public static let signaled = Signals(rawValue: 1 << 3)
  public static let terminated = Signals(rawValue: 1 << 4)
  public static let error = Signals(rawValue: 1 << 5)
  public static let overrun = Signals(rawValue: 1 << 6)
  /// `user(0)` … `user(7)` are bits 24–31, settable on Event and EventPair.
  public static func user(_ index: Int) -> Signals {
    precondition((0..<8).contains(index))
    return Signals(rawValue: 1 << UInt32(24 + index))
  }
  public static let allUser = Signals(rawValue: 0xFF00_0000)
}

/// LibTessera.md section 3.2 plus Tarwin.md section 9.2. Open: a newer
/// kernel of the same train family may report a code this build never names.
public struct ObjectType: RawRepresentable, Equatable, Hashable, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let none = ObjectType(rawValue: 0)
  public static let port = ObjectType(rawValue: 1)
  public static let event = ObjectType(rawValue: 2)
  public static let eventPair = ObjectType(rawValue: 3)
  public static let timer = ObjectType(rawValue: 4)
  public static let channel = ObjectType(rawValue: 5)
  public static let memory = ObjectType(rawValue: 6)
  public static let thread = ObjectType(rawValue: 7)
  public static let process = ObjectType(rawValue: 8)
  public static let job = ObjectType(rawValue: 9)
  public static let node = ObjectType(rawValue: 10)
  public static let file = ObjectType(rawValue: 11)
  public static let watch = ObjectType(rawValue: 12)
  public static let endpoint = ObjectType(rawValue: 13)
  public static let stream = ObjectType(rawValue: 14)
  public static let wakeLock = ObjectType(rawValue: 15)
  public static let presence = ObjectType(rawValue: 16)
  public static let interrupt = ObjectType(rawValue: 19)
  public static let mmioRange = ObjectType(rawValue: 20)
  public static let dmaBuffer = ObjectType(rawValue: 21)
  public static let iommuDomain = ObjectType(rawValue: 22)
  public static let deviceSlot = ObjectType(rawValue: 23)
  public static let virtualMachine = ObjectType(rawValue: 24)
  public static let virtualCpu = ObjectType(rawValue: 25)
  public static let probe = ObjectType(rawValue: 26)
  public static let resource = ObjectType(rawValue: 27)
  public static let service = ObjectType(rawValue: 28)
  public static let ring = ObjectType(rawValue: 29)
  public static let workInterval = ObjectType(rawValue: 30)
  public static let performanceSession = ObjectType(rawValue: 31)
  public static let fence = ObjectType(rawValue: 32)
}

/// LibTessera.md section 4. Open for the same reason as `ObjectType`, and
/// because 100–139 belong to DeviceKit.
public struct ErrorCode: RawRepresentable, Equatable, Hashable, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let ok = ErrorCode(rawValue: 0)
  public static let invalidArgument = ErrorCode(rawValue: 1)
  public static let invalidHandle = ErrorCode(rawValue: 2)
  public static let wrongType = ErrorCode(rawValue: 3)
  public static let accessDenied = ErrorCode(rawValue: 4)
  public static let notEntitled = ErrorCode(rawValue: 5)
  public static let outOfRange = ErrorCode(rawValue: 6)
  public static let bufferTooSmall = ErrorCode(rawValue: 7)
  public static let nameTooLong = ErrorCode(rawValue: 8)
  public static let invalidPath = ErrorCode(rawValue: 9)
  public static let unsupported = ErrorCode(rawValue: 10)
  public static let notFound = ErrorCode(rawValue: 20)
  public static let alreadyExists = ErrorCode(rawValue: 21)
  public static let busy = ErrorCode(rawValue: 22)
  public static let badState = ErrorCode(rawValue: 23)
  public static let shouldWait = ErrorCode(rawValue: 24)
  public static let timeout = ErrorCode(rawValue: 25)
  public static let cancelled = ErrorCode(rawValue: 26)
  public static let peerClosed = ErrorCode(rawValue: 27)
  public static let outOfMemory = ErrorCode(rawValue: 30)
  public static let noSpace = ErrorCode(rawValue: 31)
  public static let quotaExceeded = ErrorCode(rawValue: 32)
  public static let tooManyHandles = ErrorCode(rawValue: 33)
  public static let notDirectory = ErrorCode(rawValue: 40)
  public static let isDirectory = ErrorCode(rawValue: 41)
  public static let notEmpty = ErrorCode(rawValue: 42)
  public static let protectedNode = ErrorCode(rawValue: 43)
  public static let grantExpired = ErrorCode(rawValue: 44)
  public static let grantRevoked = ErrorCode(rawValue: 45)
  public static let noInteraction = ErrorCode(rawValue: 50)
  public static let notFrontmost = ErrorCode(rawValue: 51)
  public static let notMainProcess = ErrorCode(rawValue: 52)
  public static let userDenied = ErrorCode(rawValue: 53)
  public static let connectionRefused = ErrorCode(rawValue: 60)
  public static let connectionReset = ErrorCode(rawValue: 61)
  public static let unreachable = ErrorCode(rawValue: 62)
  public static let addressInUse = ErrorCode(rawValue: 63)
  public static let addressNotAvailable = ErrorCode(rawValue: 64)
  public static let deviceLost = ErrorCode(rawValue: 70)
  public static let deviceBusy = ErrorCode(rawValue: 71)
  public static let formatUnsupported = ErrorCode(rawValue: 72)
  public static let overrun = ErrorCode(rawValue: 73)
  public static let underrun = ErrorCode(rawValue: 74)
  public static let `internal` = ErrorCode(rawValue: 90)

  /// Policy failures always carry an audit reference in `detail`.
  public var isPolicyFailure: Bool {
    self == .notEntitled || self == .userDenied || self == .protectedNode
      || self == .grantExpired || self == .grantRevoked
  }
}

public struct Subsystem: RawRepresentable, Equatable, Hashable, Sendable {
  public var rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }
  public static let libTessera = Subsystem(rawValue: 0)
  public static let kernel = Subsystem(rawValue: 1)
  public static let namespace = Subsystem(rawValue: 2)
  public static let presence = Subsystem(rawValue: 3)
  public static let launcher = Subsystem(rawValue: 4)
  public static let devices = Subsystem(rawValue: 5)
  public static let network = Subsystem(rawValue: 6)
  public static let display = Subsystem(rawValue: 7)
  public static let power = Subsystem(rawValue: 8)
  public static let audit = Subsystem(rawValue: 9)
  public static let deviceKit = Subsystem(rawValue: 10)
}

/// The 16-byte structured error of LibTessera.md section 4.
public struct TesseraError: Error, Equatable, Sendable {
  public var code: ErrorCode
  public var subsystem: Subsystem
  public var flags: UInt16
  public var detail: UInt64

  public static let hasAuditReference: UInt16 = 1 << 0
  public static let hasBackendCode: UInt16 = 1 << 1
  public static let retryable: UInt16 = 1 << 2
  public static let byteCount = 16

  public init(_ code: ErrorCode, subsystem: Subsystem = .libTessera, flags: UInt16? = nil,
    detail: UInt64 = 0)
  {
    self.code = code
    self.subsystem = subsystem
    self.flags = flags ?? Self.impliedFlags(code)
    self.detail = detail
  }

  /// The flag bits a code implies by definition: policy failures carry an
  /// audit reference, `Internal` a backend code, and the two transient
  /// states that clear by waiting are retryable.
  public static func impliedFlags(_ code: ErrorCode) -> UInt16 {
    if code.isPolicyFailure { return hasAuditReference }
    if code == .internal { return hasBackendCode }
    if code == .shouldWait || code == .busy { return retryable }
    return 0
  }

  /// Tarwin.md section 10.2: `code | (subsystem << 32)` and the detail word.
  public init?(status: UInt64, detail: UInt64) {
    guard status != 0 else { return nil }
    let code = ErrorCode(rawValue: UInt32(truncatingIfNeeded: status))
    self.init(
      code, subsystem: Subsystem(rawValue: UInt16(truncatingIfNeeded: status >> 32)),
      detail: detail)
  }

  public var status: UInt64 { UInt64(code.rawValue) | UInt64(subsystem.rawValue) << 32 }

  /// Read the 16-byte wire form; nil when it holds `Ok`.
  public init?(wire bytes: UnsafeRawBufferPointer) {
    precondition(bytes.count >= Self.byteCount)
    let code = ErrorCode(rawValue: Wire.u32(bytes, 0))
    guard code != .ok else { return nil }
    self.code = code
    subsystem = Subsystem(rawValue: Wire.u16(bytes, 4))
    flags = Wire.u16(bytes, 6)
    detail = Wire.u64(bytes, 8)
  }

  public func encode(into bytes: UnsafeMutableRawBufferPointer) {
    precondition(bytes.count >= Self.byteCount)
    Wire.put(code.rawValue, bytes, 0)
    Wire.put(subsystem.rawValue, bytes, 4)
    Wire.put(flags, bytes, 6)
    Wire.put(detail, bytes, 8)
  }
}

/// Caller memory (LibTessera.md section 2.1).
public struct Buffer: Sendable {
  public var address: UInt64
  public var length: UInt64
  public init(address: UInt64, length: UInt64) {
    self.address = address
    self.length = length
  }
  public init(_ bytes: UnsafeRawBufferPointer) {
    address = UInt64(UInt(bitPattern: bytes.baseAddress))
    length = UInt64(bytes.count)
  }
  public init(_ bytes: UnsafeMutableRawBufferPointer) { self.init(UnsafeRawBufferPointer(bytes)) }
  public static let empty = Buffer(address: 0, length: 0)
}

/// Deadlines are Monotonic instants in nanoseconds: 0 polls, `never` waits.
public enum Deadline {
  public static let poll: UInt64 = 0
  public static let never: UInt64 = .max
}

/// Little-endian fixed-width access to records that keep their stated byte
/// layout across the boundary. Unaligned on purpose: callers own the bytes.
public enum Wire {
  @inline(__always) public static func u8(_ b: UnsafeRawBufferPointer, _ at: Int) -> UInt8 {
    b.loadUnaligned(fromByteOffset: at, as: UInt8.self)
  }
  @inline(__always) public static func u16(_ b: UnsafeRawBufferPointer, _ at: Int) -> UInt16 {
    UInt16(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt16.self))
  }
  @inline(__always) public static func u32(_ b: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
    UInt32(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt32.self))
  }
  @inline(__always) public static func u64(_ b: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
    UInt64(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt64.self))
  }
  @inline(__always) public static func i64(_ b: UnsafeRawBufferPointer, _ at: Int) -> Int64 {
    Int64(bitPattern: u64(b, at))
  }
  @inline(__always)
  public static func put<T: FixedWidthInteger>(
    _ value: T, _ b: UnsafeMutableRawBufferPointer, _ at: Int
  ) {
    b.storeBytes(of: value.littleEndian, toByteOffset: at, as: T.self)
  }
  public static func zero(_ b: UnsafeMutableRawBufferPointer, _ range: Range<Int>) {
    for i in range { b[i] = 0 }
  }
}
