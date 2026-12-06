import TarwinBoot

/// The boot package's protected-slot byte-store boundary over a real TPM
/// transport.
///
/// `ProtectedSlotByteStore` is the platform object the slot-selection
/// protocol trusts for durability, atomic publication, access control and
/// rollback protection. On machines whose slot is the pinned TPM NV object,
/// that object is not a fresh command encoder: every read and write goes
/// through tarwin-boot's production TPM protected-slot implementation, which
/// first rereads and validates the public NV area and its pinned name,
/// submits the password session over the supplied transport, validates the
/// exact reply shape and clears the transport buffer before returning.
///
/// `name` is the SHA-256 public-area name of `index`; both are installation
/// policy, never boot input. `authorization` is the index authValue. The
/// hosted validation constructs this store with `TPMFIFO<HostedTPMWindow>`,
/// but the adapter is generic so firmware and kernel tests use exactly the
/// same production command path rather than a copy of it.
public struct TPMProtectedSlotByteStore<Port: TpmPort>: ProtectedSlotByteStore {
  /// The exclusive TPM transport. It is copied in and out around every
  /// command because the production helper owns the complete submit/reply
  /// transaction through an `inout` port.
  public private(set) var port: Port
  /// The pinned TPM NV index; its high byte must be the TPM NV-index space.
  public let index: UInt32
  /// The number of bytes at the front of `authorization` forming the
  /// authValue. The fixed inline storage is zero-padded and never exposed.
  public let authorizationByteCount: Int

  private let name: InlineArray<32, UInt8>
  private let authorization: InlineArray<64, UInt8>

  /// Bind one pinned index to one transport. The public-area name must be
  /// exactly a SHA-256 digest and the authorization must fit the TPM2
  /// password-session representation used by tarwin-boot; invalid installation
  /// policy is refused here rather than encoded into a command stream.
  public init?(
    port: Port, index: UInt32, name: UnsafeRawBufferPointer,
    authorization: UnsafeRawBufferPointer
  ) {
    guard index >> 24 == 1, name.count == 32, authorization.count <= 64 else { return nil }
    var storedName = InlineArray<32, UInt8>(repeating: 0)
    for i in name.indices { storedName[i] = name[i] }
    var storedAuthorization = InlineArray<64, UInt8>(repeating: 0)
    for i in authorization.indices { storedAuthorization[i] = authorization[i] }
    self.port = port
    self.index = index
    authorizationByteCount = authorization.count
    self.name = storedName
    self.authorization = storedAuthorization
  }

  private func withCredentials<Result>(
    _ body: (UnsafeRawBufferPointer, UnsafeRawBufferPointer) -> Result
  ) -> Result {
    withUnsafeBytes(of: name) { nameRaw in
      withUnsafeBytes(of: authorization) { authorizationRaw in
        body(nameRaw, UnsafeRawBufferPointer(rebasing: authorizationRaw.prefix(authorizationByteCount)))
      }
    }
  }

  /// Read the complete 16-byte slot object. False means no complete,
  /// authenticated reply was accepted; `bytes` is not partially written by
  /// this adapter because the production TPM helper writes only after the
  /// whole reply validates.
  public mutating func read(into bytes: inout InlineArray<16, UInt8>) -> Bool {
    var port = self.port
    defer { self.port = port }
    return withCredentials { nameRaw, authorizationRaw in
      withUnsafeMutableBytes(of: &bytes) { output in
        readTPMProtectedSlotBytes(
          &port, index: index, name: nameRaw, authorization: authorizationRaw, into: output)
      }
    }
  }

  /// Publish exactly the canonical 16-byte slot object. False can mean that
  /// the TPM committed the write without producing a valid acknowledgement;
  /// the selection protocol's mandatory readback decides whether the value
  /// is usable, and callers never retry blindly.
  public mutating func write(_ bytes: InlineArray<16, UInt8>) -> Bool {
    var port = self.port
    defer { self.port = port }
    return withCredentials { nameRaw, authorizationRaw in
      withUnsafeBytes(of: bytes) { input in
        writeTPMProtectedSlotBytes(
          &port, index: index, name: nameRaw, authorization: authorizationRaw, bytes: input)
      }
    }
  }
}
