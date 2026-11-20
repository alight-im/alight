import KCore
import TarwinBoot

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
