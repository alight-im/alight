/// Platform byte transport for the protected slot variable.
///
/// This is the boundary supplied by UEFI, a TPM/secure-element driver or an
/// SoC boot ROM chain. A conforming store must make the complete object
/// durable and must publish it atomically: after reset or power failure a
/// read returns either the whole prior value or the whole new value, never a
/// mixture. Access control and rollback protection are properties of this
/// platform object; the 16-byte payload format does not provide them.
///
/// `read` writes all 16 bytes only after receiving a complete value and
/// returns false without a partial write otherwise. `write` receives exactly
/// the canonical bytes to publish.
public protocol ProtectedSlotByteStore {
  mutating func read(into bytes: inout InlineArray<16, UInt8>) -> Bool
  mutating func write(_ bytes: InlineArray<16, UInt8>) -> Bool
}

/// Adapt one authenticated atomic platform byte object to the typed slot
/// selection protocol. Malformed bytes fail closed as no selection state;
/// they are never reinterpreted as exhausted tries.
public struct EncodedProtectedSlotStore<Backend: ProtectedSlotByteStore>: ProtectedSlotStore {
  private var backend: Backend

  public init(backend: Backend) {
    self.backend = backend
  }

  public mutating func read() -> ProtectedSlotConfiguration? {
    var bytes = InlineArray<16, UInt8>(repeating: 0)
    guard backend.read(into: &bytes) else { return nil }
    return withUnsafeBytes(of: bytes) { raw in
      raw.count == protectedSlotFormatBytes ? decodeProtectedSlotConfiguration(raw) : nil
    }
  }

  public mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    var bytes = InlineArray<16, UInt8>(repeating: 0)
    let encoded = withUnsafeMutableBytes(of: &bytes) { raw in
      encodeProtectedSlotConfiguration(configuration, into: raw)
    }
    return encoded && backend.write(bytes)
  }
}
