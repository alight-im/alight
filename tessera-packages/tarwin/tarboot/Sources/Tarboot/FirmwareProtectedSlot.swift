#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  extension FirmwareTCG {
    @available(macOS 26, *)
    func readProtectedSlot(
      index: UInt32, name: UnsafeRawBufferPointer, authorization: UnsafeRawBufferPointer,
      into output: UnsafeMutableRawBufferPointer
    ) -> Bool {
      guard let send = instance.load(fromByteOffset: 24, as: TPMSubmit?.self) else { return false }
      var command = InlineArray<115, UInt8>(repeating: 0)
      var reply = InlineArray<115, UInt8>(repeating: 0)
      return withUnsafeMutableBytes(of: &command) { c in
        withUnsafeMutableBytes(of: &reply) { r in
          var port = FirmwareTPMPort(instance: instance, send: send, command: c, reply: r)
          return readTPMProtectedSlotBytes(
            &port, index: index, name: name, authorization: authorization, into: output)
        }
      }
    }

    @available(macOS 26, *)
    func writeProtectedSlot(
      index: UInt32, name: UnsafeRawBufferPointer, authorization: UnsafeRawBufferPointer,
      bytes: UnsafeRawBufferPointer
    ) -> Bool {
      guard let send = instance.load(fromByteOffset: 24, as: TPMSubmit?.self) else { return false }
      var command = InlineArray<115, UInt8>(repeating: 0)
      var reply = InlineArray<115, UInt8>(repeating: 0)
      return withUnsafeMutableBytes(of: &command) { c in
        withUnsafeMutableBytes(of: &reply) { r in
          var port = FirmwareTPMPort(instance: instance, send: send, command: c, reply: r)
          return writeTPMProtectedSlotBytes(
            &port, index: index, name: name, authorization: authorization, bytes: bytes)
        }
      }
    }
  }

  /// A UEFI TPM NV byte object carrying the protected slot variable. Use it
  /// only while boot services and the protected TPM transport are live, never
  /// after an ExitBootServices attempt. The index secret and public Name are
  /// copied into the store; callers must still treat their sources as secrets
  /// and erase those sources when appropriate.
  @available(macOS 26, *)
  public struct FirmwareProtectedSlotStore: ProtectedSlotByteStore {
    private let tcg: FirmwareTCG
    private let index: UInt32
    private var name: InlineArray<32, UInt8>
    private var authorization: InlineArray<64, UInt8>
    private let authorizationCount: Int

    init?(tcg: FirmwareTCG, index: UInt32, name: UnsafeRawBufferPointer,
      authorization: UnsafeRawBufferPointer
    ) {
      guard index >> 24 == 1, name.count == 32, authorization.count <= 64 else { return nil }
      self.tcg = tcg
      self.index = index
      self.name = InlineArray<32, UInt8>(repeating: 0)
      self.authorization = InlineArray<64, UInt8>(repeating: 0)
      self.authorizationCount = authorization.count
      for i in name.indices { self.name[i] = name[i] }
      for i in authorization.indices { self.authorization[i] = authorization[i] }
    }

    private func authorizationBytes(
      _ all: UnsafeRawBufferPointer
    ) -> UnsafeRawBufferPointer {
      UnsafeRawBufferPointer(rebasing: all[..<authorizationCount])
    }

    public mutating func read(into bytes: inout InlineArray<16, UInt8>) -> Bool {
      withUnsafeMutableBytes(of: &bytes) { output in
        withUnsafeBytes(of: name) { n in
          withUnsafeBytes(of: authorization) { auth in
            tcg.readProtectedSlot(
              index: index, name: n, authorization: authorizationBytes(auth), into: output)
          }
        }
      }
    }

    public mutating func write(_ bytes: InlineArray<16, UInt8>) -> Bool {
      withUnsafeBytes(of: bytes) { input in
        withUnsafeBytes(of: name) { n in
          withUnsafeBytes(of: authorization) { auth in
            tcg.writeProtectedSlot(
              index: index, name: n, authorization: authorizationBytes(auth), bytes: input)
          }
        }
      }
    }
  }
#endif
