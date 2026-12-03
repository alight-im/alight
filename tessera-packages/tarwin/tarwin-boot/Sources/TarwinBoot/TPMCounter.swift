import KCore

/// Who may write the pinned anti-rollback counter index.
public enum TPMCounterWriter: Sendable {
  /// PPWRITE: only the platform hierarchy's authorization increments it. For
  /// a loader that still holds that authorization (a raw SoC payload).
  case platformHierarchy
  /// AUTHWRITE with an empty index password and WRITE_STCLEAR: the index
  /// itself authorizes an increment until `lockTPMSecurityFloor` write-locks
  /// it for the rest of the boot. For a loader that firmware starts after it
  /// has closed the platform hierarchy (a UEFI application).
  case indexUntilLocked

  /// TPMA_NV of the written, unlocked index.
  var attributes: UInt64 {
    switch self {
    case .platformHierarchy: 0x6204_0011
    case .indexUntilLocked: 0x6204_4014
    }
  }
}

/// Read the pinned SHA-256 NV counter with an empty read password. Only
/// ReadPublic and Read are issued. Hold exclusive access to the provisioned
/// TPM and its command buffer across both; never obtain index/name from ESP.
public func readTPMSecurityFloor<P: TpmPort>(
  _ port: inout P, index: UInt32, name: UnsafeRawBufferPointer,
  writer: TPMCounterWriter = .platformHierarchy
) -> UInt64? {
  guard index >> 24 == 1, name.count == 32, (62...4096).contains(port.byteCount()) else { return nil }
  tpmHeader(&port, 0x8001, 0x169, 14)
  putField(&port, p: 10, bytes: 4, value: UInt64(index), big: true)
  let size = port.submit(14)
  // Platform-created, AUTHREAD, NO_DA, written counter, writable only as
  // `writer` says; reject an ordinary writable value, policy or other index
  // even with a claimed Name. An index already write-locked has another
  // Name, so it reads only for a caller that pinned that one.
  let attributes = big(port, p: 18, n: 4)
  guard size == 62, tpmSuccess(port, size, tag: 0x8001),
    big(port, p: 10, n: 2) == 14, big(port, p: 12, n: 4) == UInt64(index),
    big(port, p: 16, n: 2) == 0x000b, (attributes == writer.attributes
      || (writer == .indexUntilLocked && attributes == writer.attributes | 0x0800)),
    big(port, p: 22, n: 2) == 0, big(port, p: 24, n: 2) == 8,
    big(port, p: 26, n: 2) == 34, big(port, p: 28, n: 2) == 0x000b
  else { return nil }
  for i in name.indices where port.byteAt(30 + UInt64(i)) != name[i] { return nil }
  tpmHeader(&port, 0x8002, 0x14e, 35)
  putField(&port, p: 10, bytes: 4, value: UInt64(index), big: true)
  putField(&port, p: 14, bytes: 4, value: UInt64(index), big: true)
  putField(&port, p: 18, bytes: 4, value: 9, big: true)
  putField(&port, p: 22, bytes: 4, value: 0x4000_0009, big: true)
  putField(&port, p: 26, bytes: 5, value: 0, big: true)
  putField(&port, p: 31, bytes: 2, value: 8, big: true)
  putField(&port, p: 33, bytes: 2, value: 0, big: true)
  let valueSize = port.submit(35)
  guard valueSize == 29, tpmSuccess(port, valueSize, tag: 0x8002),
    big(port, p: 10, n: 4) == 10, big(port, p: 14, n: 2) == 8,
    big(port, p: 24, n: 2) == 0, port.byteAt(26) <= 1, big(port, p: 27, n: 2) == 0
  else { return nil }
  return big(port, p: 16, n: 8)
}

/// Advance the pinned counter to the confirmed boot set's security version.
///
/// The caller must establish confirmation and authenticate `confirmedVersion`
/// independently, authorize use of the platform hierarchy, and hold exclusive
/// TPM access for the entire operation. `name` and `platformAuthorization`
/// must remain private and disjoint from the transport buffer. This uses a
/// TPM password session; the caller must protect the complete transport path.
/// The increment budget is checked before issuing any write.
///
/// Counter increments are irreversible. False can mean an increment occurred
/// without a valid acknowledgement or readback. Never retry blindly: first
/// re-establish TPM access, reread the pinned counter and reauthorize against
/// the same confirmed boot. A valid-sized command buffer is cleared on return.
public func advanceTPMSecurityFloor<P: TpmPort>(
  _ port: inout P, index: UInt32, name: UnsafeRawBufferPointer,
  platformAuthorization: UnsafeRawBufferPointer, confirmedVersion: UInt64,
  incrementBudget: UInt64, writer: TPMCounterWriter = .platformHierarchy
) -> Bool {
  let capacity = port.byteCount()
  guard (62...4096).contains(capacity) else { return false }
  defer {
    for i in 0..<capacity { port.putByte(i, value: 0) }
  }
  guard platformAuthorization.count <= 64,
    UInt64(platformAuthorization.count) <= capacity - 31
  else { return false }
  // The index authorizes with its own, empty, password.
  guard writer == .platformHierarchy || platformAuthorization.isEmpty else { return false }
  let authority: UInt64 = writer == .platformHierarchy ? 0x4000_000c : UInt64(index)
  guard let initial = readTPMSecurityFloor(&port, index: index, name: name, writer: writer),
    initial <= confirmedVersion, confirmedVersion - initial <= incrementBudget
  else { return false }
  var floor = initial
  while floor < confirmedVersion {
    let length = UInt64(platformAuthorization.count)
    tpmHeader(&port, 0x8002, 0x134, 31 + length)
    putField(&port, p: 10, bytes: 4, value: authority, big: true)
    putField(&port, p: 14, bytes: 4, value: UInt64(index), big: true)
    putField(&port, p: 18, bytes: 4, value: 9 + length, big: true)
    putField(&port, p: 22, bytes: 4, value: 0x4000_0009, big: true)
    putField(&port, p: 26, bytes: 3, value: 0, big: true)
    putField(&port, p: 29, bytes: 2, value: length, big: true)
    for i in platformAuthorization.indices {
      port.putByte(31 + UInt64(i), value: platformAuthorization[i])
    }
    let size = port.submit(31 + length)
    guard size == 19, tpmSuccess(port, size, tag: 0x8002),
      big(port, p: 10, n: 4) == 0, big(port, p: 14, n: 2) == 0,
      port.byteAt(16) <= 1, big(port, p: 17, n: 2) == 0,
      let observed = readTPMSecurityFloor(&port, index: index, name: name, writer: writer),
      observed == floor + 1
    else { return false }
    floor = observed
  }
  return true
}

/// Write-lock an `indexUntilLocked` counter until the TPM next restarts, so
/// nothing that runs after the loader can raise the anti-rollback counter.
/// True only when the TPM then reports the index, still otherwise the pinned
/// one, as write-locked. Hold exclusive TPM access across the two commands.
public func lockTPMSecurityFloor<P: TpmPort>(
  _ port: inout P, index: UInt32, name: UnsafeRawBufferPointer
) -> Bool {
  guard readTPMSecurityFloor(&port, index: index, name: name, writer: .indexUntilLocked) != nil
  else { return false }
  // TPM2_NV_WriteLock, authorized by the index's empty password.
  tpmHeader(&port, 0x8002, 0x138, 31)
  putField(&port, p: 10, bytes: 4, value: UInt64(index), big: true)
  putField(&port, p: 14, bytes: 4, value: UInt64(index), big: true)
  putField(&port, p: 18, bytes: 4, value: 9, big: true)
  putField(&port, p: 22, bytes: 4, value: 0x4000_0009, big: true)
  putField(&port, p: 26, bytes: 5, value: 0, big: true)
  let size = port.submit(31)
  guard size == 19, tpmSuccess(port, size, tag: 0x8002) else { return false }
  tpmHeader(&port, 0x8001, 0x169, 14)
  putField(&port, p: 10, bytes: 4, value: UInt64(index), big: true)
  let publicSize = port.submit(14)
  return publicSize == 62 && tpmSuccess(port, publicSize, tag: 0x8001)
    && big(port, p: 12, n: 4) == UInt64(index)
    && big(port, p: 18, n: 4) == TPMCounterWriter.indexUntilLocked.attributes | 0x0800
}
