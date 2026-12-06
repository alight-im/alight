#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  import TarwinBoot

  typealias TPMSubmit =
    @convention(c) (UnsafeRawPointer, UInt32, UnsafeRawPointer, UInt32, UnsafeMutableRawPointer) ->
    UInt

  struct FirmwareTPMPort: TpmPort {
    let instance: UnsafeRawPointer
    let send: TPMSubmit
    let command, reply: UnsafeMutableRawBufferPointer
    func byteCount() -> UInt64 { UInt64(reply.count) }
    func byteAt(_ offset: UInt64) -> UInt8 { reply[Int(offset)] }
    func putByte(_ offset: UInt64, value: UInt8) { command[Int(offset)] = value }
    mutating func submit(_ size: UInt64) -> UInt64 {
      guard size <= UInt64(command.count) else { return 0 }
      reply.initializeMemory(as: UInt8.self, repeating: 0xff)
      guard send(instance, UInt32(size), command.baseAddress!, UInt32(reply.count), reply.baseAddress!) == 0
      else { return 0 }
      return UInt64(UInt32(bigEndian: reply.loadUnaligned(fromByteOffset: 2, as: UInt32.self)))
    }
  }

  extension FirmwareTCG {
    @available(macOS 26, *)
    func securityFloor(
      index: UInt32, name: UnsafeRawBufferPointer, writer: TPMCounterWriter = .platformHierarchy
    ) -> UInt64? {
      guard let send = instance.load(fromByteOffset: 24, as: TPMSubmit?.self) else { return nil }
      var command = InlineArray<62, UInt8>(repeating: 0)
      var reply = InlineArray<62, UInt8>(repeating: 0xff)
      return withUnsafeMutableBytes(of: &command) { c in
        withUnsafeMutableBytes(of: &reply) { r in
          var port = FirmwareTPMPort(instance: instance, send: send, command: c, reply: r)
          return readTPMSecurityFloor(&port, index: index, name: name, writer: writer)
        }
      }
    }

    @available(macOS 26, *)
    func advanceConfirmedFloor(
      slot: SlotState, authenticated: Bool, version: UInt64, index: UInt32,
      name: UnsafeRawBufferPointer, authorization: UnsafeRawBufferPointer, budget: UInt64,
      writer: TPMCounterWriter = .platformHierarchy
    ) -> Bool {
      guard slot.confirmed, slot.tries <= 3, authenticated,
        let send = instance.load(fromByteOffset: 24, as: TPMSubmit?.self) else { return false }
      var command = InlineArray<95, UInt8>(repeating: 0)
      var reply = InlineArray<95, UInt8>(repeating: 0)
      return withUnsafeMutableBytes(of: &command) { c in
        withUnsafeMutableBytes(of: &reply) { r in
          var port = FirmwareTPMPort(instance: instance, send: send, command: c, reply: r)
          return advanceConfirmedSlotSecurityFloor(
            &port, slot: slot, authenticated: authenticated, version: version, index: index,
            name: name, platformAuthorization: authorization, incrementBudget: budget,
            writer: writer)
        }
      }
    }

    /// Fill the boot seed or placement sample from the TPM itself.
    ///
    /// Section 5.2 names the TPM as an accepted hardware entropy source. Two
    /// independent TPM2_GetRandom samples fill the 64-byte boot entropy form;
    /// no UEFI RNG protocol output is accepted as entropy evidence because
    /// the protocol does not establish the provenance of its source. Every
    /// failure clears the whole output so a partial first sample cannot be
    /// mistaken for fresh entropy.
    @available(macOS 26, *)
    func readEntropy64(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
      guard bytes.count == 64 else { return false }
      guard let send = instance.load(fromByteOffset: 24, as: TPMSubmit?.self)
      else {
        bytes.initializeMemory(as: UInt8.self, repeating: 0)
        return false
      }
      var command = InlineArray<44, UInt8>(repeating: 0)
      var reply = InlineArray<44, UInt8>(repeating: 0xff)
      return withUnsafeMutableBytes(of: &command) { c in
        withUnsafeMutableBytes(of: &reply) { r in
          var port = FirmwareTPMPort(instance: instance, send: send, command: c, reply: r)
          var first = InlineArray<32, UInt8>(repeating: 0)
          var second = InlineArray<32, UInt8>(repeating: 0)
          defer {
            // The published seed is the caller's output. TPM transport bytes
            // and the two staging samples must not become extra stack copies
            // of that seed after this evidence draw returns.
            for index in 0..<32 {
              first[index] = 0
              second[index] = 0
            }
            for index in 0..<c.count { c[index] = 0 }
            for index in 0..<r.count { r[index] = 0 }
          }
          guard readTPMEntropy32(&port, into: &first), readTPMEntropy32(&port, into: &second)
          else {
            bytes.initializeMemory(as: UInt8.self, repeating: 0)
            return false
          }
          for index in 0..<32 {
            bytes[index] = first[index]
            bytes[32 + index] = second[index]
          }
          return true
        }
      }
    }

    /// Write-lock an `indexUntilLocked` counter for the rest of this boot.
    @available(macOS 26, *)
    func lockFloor(index: UInt32, name: UnsafeRawBufferPointer) -> Bool {
      guard let send = instance.load(fromByteOffset: 24, as: TPMSubmit?.self) else { return false }
      var command = InlineArray<62, UInt8>(repeating: 0)
      var reply = InlineArray<62, UInt8>(repeating: 0xff)
      return withUnsafeMutableBytes(of: &command) { c in
        withUnsafeMutableBytes(of: &reply) { r in
          var port = FirmwareTPMPort(instance: instance, send: send, command: c, reply: r)
          return lockTPMSecurityFloor(&port, index: index, name: name)
        }
      }
    }
  }
#endif
