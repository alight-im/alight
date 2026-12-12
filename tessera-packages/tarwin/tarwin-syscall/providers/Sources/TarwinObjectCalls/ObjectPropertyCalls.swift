import KCore
import TarwinABI
import TarwinObject
import TarwinSyscall

public enum ObjectLookup<Value> {
  case invalidHandle, wrongType, accessDenied
  case value(Value)
}

public enum ObjectInfoOutcome {
  case written(UInt64)
  case bufferTooSmall(UInt64)
  case unsupported
  case fault
}

/// Type-specific topic production belongs with the object implementation. The
/// generic provider validates the handle, Inspect/SetProperty rights and the
/// user buffer; context implementations must perform all user copies through
/// the fault-recoverable unprivileged accessors required by Tarwin §10.3.
public protocol ObjectPropertyContext {
  var userRange: Range<UInt64> { get }
  mutating func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
  mutating func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool
  /// Resolve under the table read epoch and pin the object for body. `need`
  /// is the complete generic-rights mask required by the call.
  mutating func checkObject(named: UInt64, need: UInt64) -> ObjectLookup<Void>
  mutating func withObject<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R>
  /// Resolve with Inspect rights, produce one type-specific topic version and
  /// copy it to the already validated user buffer. On success/BufferTooSmall
  /// the returned size is the required size for the requested version.
  mutating func objectInfo(
    named: UInt64, topic: UInt32, version: UInt32,
    address: UInt64, bytesAvailable: UInt64
  ) -> ObjectLookup<ObjectInfoOutcome>
}

public struct ObjectPropertyCalls<C: ObjectPropertyContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.objectInfo: 5
    case TarwinCall.objectSetName: 3
    default: nil
    }
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32, detail: UInt64 = 0) -> CallResult {
    CallResult(status: syscallStatus(code, 1), detail: detail)
  }

  // Invariant: The dispatcher's `words` buffer is handed on unchanged; nothing
  // is read through it here.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number), words.count == Int(count) else {
      return Self.error(argumentCount(for: number) == nil ? 10 : 1)
    }
    if number == TarwinCall.objectSetName { return unsafe setName(words) }
    return unsafe info(words)
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. An object header comes from
  // a pinned handle, a held grant or a fresh mint and is alive for the whole
  // use. Buffers are kernel scratch, sliced only inside the size they were made
  // with; a user address is never turned into a pointer and goes to the
  // context's fault-recoverable copy.
  private mutating func setName(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let name = unsafe words[0]
    let address = unsafe words[1]
    let count = unsafe words[2]
    guard count <= 64 else { return Self.error(8) }
    guard userBufferInRange(address, count, context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    var storage: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
      (0, 0, 0, 0, 0, 0, 0, 0)
    // §9.3.2: resolve rights before any user-memory access.
    let precheck = context.checkObject(named: name, need: TarwinRights.setProperty)
    if case .value = precheck {} else {
      switch precheck {
      case .invalidHandle: return Self.error(2)
      case .wrongType: return Self.error(3)
      case .accessDenied: return Self.error(4)
      case .value: preconditionFailure()
      }
    }
    let valid = withUnsafeMutableBytes(of: &storage) { raw -> Bool in
      let exact = unsafe UnsafeMutableRawBufferPointer(rebasing: raw[..<Int(count)])
      guard unsafe count == 0 || context.readBytes(from: address, into: exact) else { return false }
      return unsafe validUTF8(UnsafeRawBufferPointer(exact))
    }
    guard valid else { return Self.error(1) }
    let lookup: ObjectLookup<Void> = unsafe context.withObject(named: name, need: TarwinRights.setProperty) { object in
      withUnsafeBytes(of: storage) { raw in
        unsafe object.pointee.setDiagnosticName(UnsafeRawBufferPointer(rebasing: raw[..<Int(count)]))
      }
    }
    switch lookup {
    case .value: return CallResult()
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it. Buffers are kernel scratch,
  // sliced only inside the size they were made with; a user address is never
  // turned into a pointer and goes to the context's fault-recoverable copy.
  private mutating func info(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let name = unsafe words[0]
    guard let topic = unsafe UInt32(exactly: words[1]), let version = unsafe UInt32(exactly: words[2]) else {
      return Self.error(1)
    }
    let address = unsafe words[3]
    let count = unsafe words[4]
    guard userBufferInRange(address, count, context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    let lookup = context.objectInfo(
      named: name, topic: topic, version: version, address: address, bytesAvailable: count)
    switch lookup {
    case .value(let outcome):
      switch outcome {
      case .written(let size): return CallResult(first: size)
      case .bufferTooSmall(let required): return Self.error(7, detail: required)
      case .unsupported: return Self.error(10)
      case .fault: return Self.error(1)
      }
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    }
  }
}
