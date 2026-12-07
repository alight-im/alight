import LibTesseraTarwin
import TarwinABI

/// LibTessera.md section 3.5.
public struct HandleInfo: Equatable, Sendable {
  public var type: ObjectType
  public var rights: Rights
  public var objectId: UInt64
  public static let byteCount = 32
  public init(type: ObjectType, rights: Rights, objectId: UInt64) {
    self.type = type
    self.rights = rights
    self.objectId = objectId
  }
  public init(wire b: UnsafeRawBufferPointer) {
    type = ObjectType(rawValue: Wire.u32(b, 0))
    rights = Rights(rawValue: Wire.u64(b, 8))
    objectId = Wire.u64(b, 16)
  }
}

/// LibTessera.md section 3.6.
public enum WaitOptions: UInt32, Sendable {
  case once = 0
  case `repeat` = 1
  case edge = 2
}

extension LibTessera {
  // MARK: Handle

  public mutating func handleClose(_ handle: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.handleClose, handle.raw)
  }

  /// Closes every valid handle; the error, if any, is the first failure.
  public mutating func handleCloseMany(_ handles: UnsafeBufferPointer<Handle>)
    throws(TesseraError)
  {
    guard handles.count <= Int(UInt32.max) else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.handleCloseMany, address(handles.baseAddress), UInt64(handles.count))
  }

  /// Duplicates with reduced rights, or with the exact `Rights.same`
  /// sentinel. Reserved bits outside the object model cannot be a rights
  /// reduction and never enter the kernel; whether otherwise valid rights
  /// exceed the source remains kernel evidence.
  public mutating func handleDuplicate(_ handle: Handle, rights: Rights) throws(TesseraError)
    -> Handle
  {
    guard rights == .same || rights.isSubset(of: .validMask) else {
      throw TesseraError(.invalidArgument)
    }
    return Handle(raw: try call(TarwinCall.handleDuplicate, handle.raw, rights.rawValue).first)
  }

  /// Atomically replaces `handle` with a reduced one; the old value is dead
  /// on success. `Rights.same` and reserved bits are not accepted here.
  public mutating func handleReplace(_ handle: Handle, rights: Rights) throws(TesseraError)
    -> Handle
  {
    guard rights != .same, rights.isSubset(of: .validMask) else {
      throw TesseraError(.invalidArgument)
    }
    return Handle(raw: try call(TarwinCall.handleReplace, handle.raw, rights.rawValue).first)
  }

  public mutating func handleInfo(_ handle: Handle) throws(TesseraError) -> HandleInfo {
    try withRecord(HandleInfo.byteCount) { (bytes) throws(TesseraError) in
      _ = try call(TarwinCall.handleInfo, handle.raw, address(bytes.baseAddress))
      return HandleInfo(wire: UnsafeRawBufferPointer(bytes))
    }
  }

  // MARK: Object

  /// Returns the bytes written. `BufferTooSmall` carries the needed size in
  /// the error's detail.
  public mutating func objectInfo(
    _ handle: Handle, topic: UInt32, version: UInt32, out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> UInt64 {
    try call(
      TarwinCall.objectInfo, handle.raw, UInt64(topic), UInt64(version), address(out.baseAddress),
      UInt64(out.count)
    ).first
  }

  /// Reads one fixed-size version-1 `Object.info` record. The typed query
  /// helpers share this exact contract: they ask for the record's topic at
  /// version 1 and require the kernel to write the complete version-1
  /// record. A shorter answer is not partially decoded, and a longer one is
  /// not silently truncated into a value of the wrong schema.
  @inline(__always)
  mutating func objectRecord<Record>(
    _ handle: Handle, topic: UInt32, byteCount: Int,
    decode: (UnsafeRawBufferPointer) throws(TesseraError) -> Record
  ) throws(TesseraError) -> Record {
    try withRecord(byteCount) { (bytes) throws(TesseraError) in
      let written = try objectInfo(handle, topic: topic, version: 1, out: bytes)
      guard written == UInt64(byteCount) else { throw TesseraError(.badState, subsystem: .kernel) }
      return try decode(UnsafeRawBufferPointer(bytes))
    }
  }

  /// Names are at most 64 bytes of UTF-8; longer is refused before entry.
  public mutating func objectSetName(_ handle: Handle, name: UnsafeRawBufferPointer)
    throws(TesseraError)
  {
    guard name.count <= 64 else { throw TesseraError(.nameTooLong) }
    guard wireValidUTF8(name) else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.objectSetName, handle.raw, address(name.baseAddress), UInt64(name.count))
  }

  /// Arms a wait that completes on `port` with kind `Signal`; result0 holds
  /// the signals observed.
  public mutating func objectWaitAsync(
    _ handle: Handle, signals: Signals, options: WaitOptions, port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !signals.isEmpty else { throw TesseraError(.invalidArgument) }
    _ = try call(
      TarwinCall.objectWaitAsync, handle.raw, UInt64(signals.rawValue), UInt64(options.rawValue),
      port.raw, key)
  }

  /// Only the user bits and `signaled` may be set or cleared.
  public mutating func objectSignal(_ handle: Handle, set: Signals, clear: Signals)
    throws(TesseraError)
  {
    let allowed = Signals.allUser.union(.signaled)
    guard set.isSubset(of: allowed), clear.isSubset(of: allowed) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.objectSignal, handle.raw, UInt64(set.rawValue), UInt64(clear.rawValue))
  }

  /// Blocking wait for any of `signals` (train-private `Object.wait`): the
  /// direct path under synchronous helpers, with no port round trip.
  public mutating func objectWait(_ handle: Handle, signals: Signals, deadline: UInt64)
    throws(TesseraError) -> Signals
  {
    guard !signals.isEmpty else { throw TesseraError(.invalidArgument) }
    let r = try call(TarwinCall.objectWait, handle.raw, UInt64(signals.rawValue), deadline)
    return Signals(rawValue: UInt32(truncatingIfNeeded: r.first))
  }

  // MARK: Event

  public mutating func eventCreate(initial: Signals = Signals(rawValue: 0)) throws(TesseraError) -> Handle {
    guard initial.isSubset(of: Signals.allUser.union(.signaled)) else {
      throw TesseraError(.invalidArgument)
    }
    return Handle(raw: try call(TarwinCall.eventCreate, UInt64(initial.rawValue)).first)
  }

  public mutating func eventPairCreate() throws(TesseraError) -> (Handle, Handle) {
    let r = try call(TarwinCall.eventPairCreate)
    return (Handle(raw: r.first), Handle(raw: r.second))
  }
}
