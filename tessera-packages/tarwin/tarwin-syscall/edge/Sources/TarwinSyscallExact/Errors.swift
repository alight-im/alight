import TarwinABI
import TarwinSyscall

/// LibTessera's `ErrorCode` wire values. The kernel ABI carries this code in
/// the low 32 bits of the status word; the names here keep kernel providers
/// from carrying a second, drifting copy of the enumeration.
public enum SyscallErrorCode: UInt32, CaseIterable, Sendable {
  case ok = 0
  case invalidArgument = 1
  case invalidHandle = 2
  case wrongType = 3
  case accessDenied = 4
  case notEntitled = 5
  case outOfRange = 6
  case bufferTooSmall = 7
  case nameTooLong = 8
  case invalidPath = 9
  case unsupported = 10
  case notFound = 20
  case alreadyExists = 21
  case busy = 22
  case badState = 23
  case shouldWait = 24
  case timeout = 25
  case cancelled = 26
  case peerClosed = 27
  case outOfMemory = 30
  case noSpace = 31
  case quotaExceeded = 32
  case tooManyHandles = 33
  case notDirectory = 40
  case isDirectory = 41
  case notEmpty = 42
  case protectedNode = 43
  case grantExpired = 44
  case grantRevoked = 45
  case noInteraction = 50
  case notFrontmost = 51
  case notMainProcess = 52
  case userDenied = 53
  case connectionRefused = 60
  case connectionReset = 61
  case unreachable = 62
  case addressInUse = 63
  case addressNotAvailable = 64
  case deviceLost = 70
  case deviceBusy = 71
  case formatUnsupported = 72
  case overrun = 73
  case underrun = 74
  case `internal` = 90

  /// DeviceKit's reserved range. These are not kernel errors: they belong to
  /// completions and service replies whose subsystem is DeviceKit.
  public static func isDeviceKitReserved(_ code: UInt32) -> Bool {
    code >= 100 && code <= 139
  }
}

/// LibTessera's `Subsystem` wire values.
public enum SyscallSubsystem: UInt16, CaseIterable, Sendable {
  case libTessera = 0
  case kernel = 1
  case namespace = 2
  case presence = 3
  case launcher = 4
  case devices = 5
  case network = 6
  case display = 7
  case power = 8
  case audit = 9
  case deviceKit = 10
}

/// What the Error contract permits in the detail word for one code. The ABI
/// has no flags word; detail itself is therefore the only exact evidence a
/// kernel result can carry.
public enum ErrorDetailRule: Equatable, Sendable {
  /// The contract says the detail word is zero.
  case forbidden
  /// A nonzero central-audit reference is mandatory.
  case auditReference
  /// A nonzero required byte count is mandatory.
  case requiredSize
  /// A backend-defined code is meaningful, including zero.
  case backendCode
  /// The code's own definition gives detail a meaning whose zero value is a
  /// valid value (an InvalidPath byte offset or a QuotaExceeded limit ordinal).
  case semantic
}

public extension SyscallErrorCode {
  var detailRule: ErrorDetailRule {
    switch self {
    case .notEntitled, .protectedNode, .grantExpired, .grantRevoked, .userDenied:
      .auditReference
    case .bufferTooSmall:
      .requiredSize
    case .invalidPath, .quotaExceeded:
      .semantic
    case .internal:
      .backendCode
    default:
      .forbidden
    }
  }
}

/// The first exactness violation of a packed syscall result, in the order the
/// trap layer must reject ambiguity: shape first, then ownership, then detail.
public enum ErrorExactnessIssue: Equatable, Sendable {
  case successDetailNonzero
  case zeroCodeWithSubsystem
  case statusBitsAboveSubsystem
  case unknownSubsystem(UInt16)
  case unknownErrorCode(UInt32)
  case deviceKitCodeOutsideDeviceKit
  case nonKernelSubsystem(SyscallSubsystem)
  case missingAuditReference
  case missingRequiredSize
  case forbiddenDetail
  case missingErrorFlags(UInt16)
  case unexpectedErrorFlags(UInt16)
}

/// The flag bits LibTessera's structured Error carries by definition for a
/// code: policy failures have an audit reference, Internal a backend code,
/// and the two transient states that clear by waiting are retryable.
public func impliedSyscallErrorFlags(_ error: SyscallErrorCode) -> UInt16 {
  switch error {
  case .notEntitled, .protectedNode, .grantExpired, .grantRevoked, .userDenied:
    1 << 0
  case .internal:
    1 << 1
  case .shouldWait, .busy:
    1 << 2
  default:
    0
  }
}

private func detailIssue(of error: SyscallErrorCode, detail: UInt64) -> ErrorExactnessIssue? {
  switch error.detailRule {
  case .forbidden:
    detail == 0 ? nil : .forbiddenDetail
  case .auditReference:
    detail == 0 ? .missingAuditReference : nil
  case .requiredSize:
    detail == 0 ? .missingRequiredSize : nil
  case .backendCode, .semantic:
    nil
  }
}

/// Assess a packed result against the Error wire contract independent of who
/// produced it. Success is exactly a zero status and a zero detail word; an
/// error is a known nonzero code, a known subsystem in bits 32...47, zero
/// above bit 47, and the detail shape that code's contract states.
public func errorExactnessIssue(of result: CallResult) -> ErrorExactnessIssue? {
  if result.status == 0 {
    return result.detail == 0 ? nil : .successDetailNonzero
  }
  let code = UInt32(truncatingIfNeeded: result.status)
  if code == 0 { return .zeroCodeWithSubsystem }
  if (result.status >> 48) != 0 { return .statusBitsAboveSubsystem }
  let subsystemWord = UInt16(truncatingIfNeeded: result.status >> 32)
  guard let subsystem = SyscallSubsystem(rawValue: subsystemWord) else {
    return .unknownSubsystem(subsystemWord)
  }
  if SyscallErrorCode.isDeviceKitReserved(code) {
    guard subsystem == .deviceKit else { return .deviceKitCodeOutsideDeviceKit }
    return nil
  }
  guard let error = SyscallErrorCode(rawValue: code) else {
    return .unknownErrorCode(code)
  }
  return detailIssue(of: error, detail: result.detail)
}

/// Assess the packed first word and detail word of the 16-byte structured
/// Error used inside completions and service replies. Unlike the syscall
/// status word, bits 48...63 are meaningful flags here; they must be exactly
/// the flags the error code implies, neither missing nor invented.
public func errorWireExactnessIssue(packed: UInt64, detail: UInt64) -> ErrorExactnessIssue? {
  if packed == 0 {
    return detail == 0 ? nil : .successDetailNonzero
  }
  let code = UInt32(truncatingIfNeeded: packed)
  if code == 0 { return .zeroCodeWithSubsystem }
  let subsystemWord = UInt16(truncatingIfNeeded: packed >> 32)
  guard let subsystem = SyscallSubsystem(rawValue: subsystemWord) else {
    return .unknownSubsystem(subsystemWord)
  }
  if SyscallErrorCode.isDeviceKitReserved(code) {
    guard subsystem == .deviceKit else { return .deviceKitCodeOutsideDeviceKit }
    // DeviceKit owns the meaning of its reserved errors, including their
    // detail and backend flags. Only their ownership is kernel-ABI exactness.
    return nil
  }
  guard let error = SyscallErrorCode(rawValue: code) else {
    return .unknownErrorCode(code)
  }
  if let issue = detailIssue(of: error, detail: detail) { return issue }
  let flags = UInt16(truncatingIfNeeded: packed >> 48)
  let implied = impliedSyscallErrorFlags(error)
  let missing = implied & ~flags
  if missing != 0 { return .missingErrorFlags(missing) }
  let unexpected = flags & ~implied
  if unexpected != 0 { return .unexpectedErrorFlags(unexpected) }
  return nil
}

/// Assess a result produced by the kernel itself. Besides the wire shape, the
/// producer must be subsystem Kernel: forwarding a service's error as a
/// kernel result would misattribute the layer that produced it.
public func kernelErrorExactnessIssue(of result: CallResult) -> ErrorExactnessIssue? {
  if let issue = errorExactnessIssue(of: result) { return issue }
  guard result.status != 0 else { return nil }
  let subsystemWord = UInt16(truncatingIfNeeded: result.status >> 32)
  guard let subsystem = SyscallSubsystem(rawValue: subsystemWord) else {
    return .unknownSubsystem(subsystemWord)
  }
  return subsystem == .kernel ? nil : .nonKernelSubsystem(subsystem)
}

/// Pack a kernel error whose detail has already been checked by the caller.
@inlinable @inline(__always)
public func kernelErrorResult(_ code: SyscallErrorCode, detail: UInt64 = 0) -> CallResult {
  CallResult(status: syscallStatus(code.rawValue, SyscallSubsystem.kernel.rawValue), detail: detail)
}

/// A validating constructor for errors produced by kernel syscall providers.
/// It refuses a result the Error contract cannot represent; the unchecked
/// packing helper above remains for hot paths whose detail rule is static.
public struct ExactKernelError: Equatable, Sendable {
  public let code: SyscallErrorCode
  public let detail: UInt64

  public init?(code: SyscallErrorCode, detail: UInt64 = 0) {
    guard code != .ok else { return nil }
    guard detailIssue(of: code, detail: detail) == nil else { return nil }
    self.code = code
    self.detail = detail
  }

  public var result: CallResult { kernelErrorResult(code, detail: detail) }
}
