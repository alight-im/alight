import KCore

private func tpmSlotPut<P: TpmPort>(_ p: inout P, at: UInt64, bytes: UInt64, value: UInt64) {
  for i in 0..<bytes {
    p.putByte(at + i, value: UInt8((value >> (8 * (bytes - 1 - i))) & 255))
  }
}

private func tpmSlotBig<P: TpmPort>(_ p: P, at: UInt64, bytes: UInt64) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<bytes { value = (value << 8) | UInt64(p.byteAt(at + i)) }
  return value
}

private func tpmSlotHeader<P: TpmPort>(_ p: inout P, tag: UInt64, code: UInt64, size: UInt64) {
  tpmSlotPut(&p, at: 0, bytes: 2, value: tag)
  tpmSlotPut(&p, at: 2, bytes: 4, value: size)
  tpmSlotPut(&p, at: 6, bytes: 4, value: code)
}

private func tpmSlotSuccess<P: TpmPort>(_ p: P, size: UInt64, tag: UInt64) -> Bool {
  size >= 10 && size <= p.byteCount() && tpmSlotBig(p, at: 0, bytes: 2) == tag
    && tpmSlotBig(p, at: 2, bytes: 4) == size && tpmSlotBig(p, at: 6, bytes: 4) == 0
}

private func clearTPMSlotPort<P: TpmPort>(_ port: inout P) {
  for i in 0..<port.byteCount() { port.putByte(i, value: 0) }
}

private func validTPMSlotPublic<P: TpmPort>(
  _ port: P, size: UInt64, index: UInt32, name: UnsafeRawBufferPointer
) -> Bool {
  // Ordinary platform-created index: AUTHWRITE | WRITEALL | AUTHREAD | NO_DA
  // | WRITTEN | PLATFORMCREATE. ORDERLY is clear, so a successful write is
  // synchronous; WRITEALL forbids an implementation-visible partial write.
  guard size == 62, tpmSlotSuccess(port, size: size, tag: 0x8001),
    tpmSlotBig(port, at: 10, bytes: 2) == 14,
    tpmSlotBig(port, at: 12, bytes: 4) == UInt64(index),
    tpmSlotBig(port, at: 16, bytes: 2) == 0x000b,
    tpmSlotBig(port, at: 18, bytes: 4) == 0x6204_1004,
    tpmSlotBig(port, at: 22, bytes: 2) == 0,
    tpmSlotBig(port, at: 24, bytes: 2) == 16,
    tpmSlotBig(port, at: 26, bytes: 2) == 34,
    tpmSlotBig(port, at: 28, bytes: 2) == 0x000b
  else { return false }
  for i in name.indices where port.byteAt(30 + UInt64(i)) != name[i] { return false }
  return true
}

private func putPasswordSession<P: TpmPort>(
  _ port: inout P, authorization: UnsafeRawBufferPointer
) {
  let length = UInt64(authorization.count)
  tpmSlotPut(&port, at: 18, bytes: 4, value: 9 + length)
  tpmSlotPut(&port, at: 22, bytes: 4, value: 0x4000_0009)
  tpmSlotPut(&port, at: 26, bytes: 2, value: 0)
  port.putByte(28, value: 0)
  tpmSlotPut(&port, at: 29, bytes: 2, value: length)
  for i in authorization.indices { port.putByte(31 + UInt64(i), value: authorization[i]) }
}

private func validEmptyPasswordReply<P: TpmPort>(_ port: P, size: UInt64) -> Bool {
  size == 19 && tpmSlotSuccess(port, size: size, tag: 0x8002)
    && tpmSlotBig(port, at: 10, bytes: 4) == 0
    && tpmSlotBig(port, at: 14, bytes: 2) == 0
    && port.byteAt(16) <= 1
    && tpmSlotBig(port, at: 17, bytes: 2) == 0
}

/// Read the complete protected-slot byte object from its pinned TPM NV index.
///
/// `index` and the SHA-256 public-area `name` are installation policy, never
/// ESP or archive input. The index must have exactly the provisioned ordinary
/// attributes checked here. `authorization` is that index's authValue; the
/// caller must keep it private, protect the entire TPM transport path, and
/// hold exclusive TPM access. Output is written only after the complete reply
/// is validated. The valid-sized transport buffer is cleared before return.
public func readTPMProtectedSlotBytes<P: TpmPort>(
  _ port: inout P, index: UInt32, name: UnsafeRawBufferPointer,
  authorization: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  let capacity = port.byteCount()
  guard index >> 24 == 1, name.count == 32, output.count == protectedSlotFormatBytes,
    authorization.count <= 64, capacity >= 37,
    35 + UInt64(authorization.count) <= capacity, capacity <= 4096
  else { return false }
  defer { clearTPMSlotPort(&port) }

  tpmSlotHeader(&port, tag: 0x8001, code: 0x169, size: 14)
  tpmSlotPut(&port, at: 10, bytes: 4, value: UInt64(index))
  let publicSize = port.submit(14)
  guard validTPMSlotPublic(port, size: publicSize, index: index, name: name) else { return false }

  let commandSize = 35 + UInt64(authorization.count)
  tpmSlotHeader(&port, tag: 0x8002, code: 0x14e, size: commandSize)
  tpmSlotPut(&port, at: 10, bytes: 4, value: UInt64(index))
  tpmSlotPut(&port, at: 14, bytes: 4, value: UInt64(index))
  putPasswordSession(&port, authorization: authorization)
  let dataAt = 31 + UInt64(authorization.count)
  tpmSlotPut(&port, at: dataAt, bytes: 2, value: 16)
  tpmSlotPut(&port, at: dataAt + 2, bytes: 2, value: 0)
  let size = port.submit(commandSize)
  guard size == 37, tpmSlotSuccess(port, size: size, tag: 0x8002),
    tpmSlotBig(port, at: 10, bytes: 4) == 18,
    tpmSlotBig(port, at: 14, bytes: 2) == 16,
    tpmSlotBig(port, at: 32, bytes: 2) == 0,
    port.byteAt(34) <= 1,
    tpmSlotBig(port, at: 35, bytes: 2) == 0
  else { return false }
  for i in 0..<protectedSlotFormatBytes { output[i] = port.byteAt(16 + UInt64(i)) }
  return true
}

/// Write exactly 16 bytes to the pinned protected-slot TPM NV index.
///
/// The pinned public area is read and validated before the write. False can
/// mean the write committed without a valid acknowledgement; never retry
/// blindly. The selection protocol's mandatory persistent readback determines
/// whether the write is usable. The valid-sized transport buffer is cleared
/// before return because it contains the authorization value.
public func writeTPMProtectedSlotBytes<P: TpmPort>(
  _ port: inout P, index: UInt32, name: UnsafeRawBufferPointer,
  authorization: UnsafeRawBufferPointer, bytes: UnsafeRawBufferPointer
) -> Bool {
  let capacity = port.byteCount()
  guard index >> 24 == 1, name.count == 32, bytes.count == protectedSlotFormatBytes,
    authorization.count <= 64, capacity >= 19,
    51 + UInt64(authorization.count) <= capacity, capacity <= 4096
  else { return false }
  defer { clearTPMSlotPort(&port) }

  tpmSlotHeader(&port, tag: 0x8001, code: 0x169, size: 14)
  tpmSlotPut(&port, at: 10, bytes: 4, value: UInt64(index))
  let publicSize = port.submit(14)
  guard validTPMSlotPublic(port, size: publicSize, index: index, name: name) else { return false }

  let commandSize = 51 + UInt64(authorization.count)
  tpmSlotHeader(&port, tag: 0x8002, code: 0x137, size: commandSize)
  tpmSlotPut(&port, at: 10, bytes: 4, value: UInt64(index))
  tpmSlotPut(&port, at: 14, bytes: 4, value: UInt64(index))
  putPasswordSession(&port, authorization: authorization)
  let dataAt = 31 + UInt64(authorization.count)
  tpmSlotPut(&port, at: dataAt, bytes: 2, value: 16)
  for i in 0..<protectedSlotFormatBytes { port.putByte(dataAt + 2 + UInt64(i), value: bytes[i]) }
  tpmSlotPut(&port, at: dataAt + 18, bytes: 2, value: 0)
  let replySize = port.submit(commandSize)
  return validEmptyPasswordReply(port, size: replySize)
}

/// The runtime protected-slot byte object carried by a TPM NV index.
///
/// This is the kernel-runtime counterpart of tarboot's loader-side slot
/// transport. The runtime owns the TPM after boot services end, so durable
/// success confirmation and later slot-state transitions cannot depend on a
/// firmware variable service or on code embedded in the loader. This adapter
/// binds one exclusively held `TpmPort` to the pinned NV object and exposes
/// exactly the atomic sixteen-byte `ProtectedSlotByteStore` consumed by
/// `EncodedProtectedSlotStore`; every operation still performs the complete
/// public-area validation, authorization and TPM transaction implemented by
/// `readTPMProtectedSlotBytes` and `writeTPMProtectedSlotBytes`.
///
/// `index`, `name` and `authorization` are installation policy. The name must
/// be the SHA-256 public-area name of that same index and the authorization
/// its authValue; construction copies both into fixed storage so later caller
/// memory cannot change the object being authenticated. The port is borrowed
/// by unsafe pointer because the same exclusively owned transport commonly
/// also performs measurement, floor, entropy and hierarchy operations. The
/// caller must keep the pointed-to port alive and exclusively owned for every
/// use of the store. The store performs no allocation or caching and is not
/// itself synchronization.
///
/// A false write can mean the NV write committed while its acknowledgement
/// was lost. As with the underlying primitive, callers must use the protected
/// slot selection layer's mandatory fresh persistent readback rather than
/// blindly retrying.
public struct TPMProtectedSlotByteStore<P: TpmPort>: ProtectedSlotByteStore {
  private let port: UnsafeMutablePointer<P>
  private let index: UInt32
  private let name: InlineArray<32, UInt8>
  private let authorization: InlineArray<64, UInt8>
  private let authorizationBytes: Int

  /// Bind the runtime TPM transport to one pinned protected-slot object.
  ///
  /// Construction is purely local validation and copying; it submits no TPM
  /// command. It returns nil unless `index` is in the TPM NV-index space,
  /// `name` is exactly one SHA-256 digest and `authorization` fits the
  /// fixed-size password session used by the transport primitive.
  @unsafe public init?(
    port: UnsafeMutablePointer<P>, index: UInt32, name: UnsafeRawBufferPointer,
    authorization: UnsafeRawBufferPointer
  ) {
    guard index >> 24 == 1, name.count == 32, authorization.count <= 64 else { return nil }
    var copiedName = InlineArray<32, UInt8>(repeating: 0)
    var copiedAuthorization = InlineArray<64, UInt8>(repeating: 0)
    for i in 0..<32 { copiedName[i] = name[i] }
    for i in 0..<authorization.count { copiedAuthorization[i] = authorization[i] }
    self.port = port
    self.index = index
    self.name = copiedName
    self.authorization = copiedAuthorization
    authorizationBytes = authorization.count
  }

  /// Read the complete sixteen-byte object through the pinned TPM transport.
  ///
  /// The output value is replaced only after a complete validated reply. A
  /// transport, public-area, authorization or malformed-reply failure returns
  /// false and leaves the caller's output unchanged.
  public mutating func read(into bytes: inout InlineArray<16, UInt8>) -> Bool {
    var objectName = name
    var objectAuthorization = authorization
    var staged = InlineArray<16, UInt8>(repeating: 0)
    let objectPort = port
    let objectIndex = index
    let objectAuthorizationCount = authorizationBytes
    let complete = withUnsafeBytes(of: &objectName) { nameBytes in
      withUnsafeBytes(of: &objectAuthorization) { authorizationBytes in
        let authorization = UnsafeRawBufferPointer(
          rebasing: authorizationBytes[..<objectAuthorizationCount])
        return withUnsafeMutableBytes(of: &staged) { output in
          readTPMProtectedSlotBytes(
            &objectPort.pointee, index: objectIndex, name: nameBytes,
            authorization: authorization, into: output)
        }
      }
    }
    guard complete else { return false }
    bytes = staged
    return true
  }

  /// Atomically publish the complete sixteen-byte object through the pinned
  /// TPM transport. The primitive revalidates the public area before its one
  /// write command and never retries an uncertain acknowledgement.
  public mutating func write(_ bytes: InlineArray<16, UInt8>) -> Bool {
    var objectName = name
    var objectAuthorization = authorization
    var value = bytes
    let objectPort = port
    let objectIndex = index
    let objectAuthorizationCount = authorizationBytes
    return withUnsafeBytes(of: &objectName) { nameBytes in
      withUnsafeBytes(of: &objectAuthorization) { authorizationBytes in
        let authorization = UnsafeRawBufferPointer(
          rebasing: authorizationBytes[..<objectAuthorizationCount])
        return withUnsafeBytes(of: &value) { input in
          writeTPMProtectedSlotBytes(
            &objectPort.pointee, index: objectIndex, name: nameBytes,
            authorization: authorization, bytes: input)
        }
      }
    }
  }
}
