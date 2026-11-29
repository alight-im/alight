#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  typealias RandomBytes = @convention(c) (UnsafeRawPointer, UnsafeRawPointer?, UInt, UnsafeMutableRawPointer) -> UInt
  typealias LocateHandles = @convention(c) (
    UInt32, UnsafeRawPointer, UnsafeRawPointer?, UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer
  ) -> UInt

  // Only live EFI RNG_PROTOCOL tables in the identity mapping. Seeds request
  // RAW entropy; placement requests a named DRBG, never an unspecified default.
  struct FirmwareRNG {
    let table: UnsafeRawPointer
    let generate: RandomBytes

    init?(_ locate: LocateProtocol) {
      var id = (UInt64(0x433d_eade_3152_bca5), UInt64(0x441f_29dc_1cc0_2e86))
      var instance: UnsafeRawPointer?
      guard withUnsafeBytes(of: &id, { locate($0.baseAddress!, nil, &instance) }) == 0,
        let instance, let generate = instance.load(fromByteOffset: 8, as: RandomBytes?.self)
        else { return nil }
      self.table = instance
      self.generate = generate
    }

    static func readSeed(_ locate: LocateProtocol?, handles: LocateHandles? = nil,
      protocolFor: HandleProtocol? = nil, scratch: UnsafeMutableRawBufferPointer,
      into bytes: UnsafeMutableRawBufferPointer) -> Bool {
      guard bytes.count == 64 else { return false }
      return read(
        (0x4827_b6e8_e431_76d7, 0x6185_b6c4_fd7f_84b7),
        locate: locate, handles: handles, protocolFor: protocolFor, scratch: scratch, into: bytes)
    }

    static func readWord(_ locate: LocateProtocol?, handles: LocateHandles? = nil,
      protocolFor: HandleProtocol? = nil, scratch: UnsafeMutableRawBufferPointer) -> UInt64? {
      var word: UInt64 = 0
      let ok = withUnsafeMutableBytes(of: &word) {
        // UEFI GUIDs for SP 800-90 CTR-256, HMAC-256 and HASH-256, respectively.
        read((0x4045_4d8c_44f0_de6e, 0x9e6b_8568_d14d_c7a8),
          locate: locate, handles: handles, protocolFor: protocolFor, scratch: scratch, into: $0)
          || read((0x4f53_ae85_c514_9b43, 0xe7a9_d335_43b9_8299),
            locate: locate, handles: handles, protocolFor: protocolFor, scratch: scratch, into: $0)
          || read((0x4d42_603b_a7af_67cb, 0x963f_29b6_bf70_21ba),
            locate: locate, handles: handles, protocolFor: protocolFor, scratch: scratch, into: $0)
      }
      return ok ? word : nil
    }

    private static func read(_ requested: (UInt64, UInt64), locate: LocateProtocol?,
      handles: LocateHandles?, protocolFor: HandleProtocol?,
      scratch: UnsafeMutableRawBufferPointer,
      into bytes: UnsafeMutableRawBufferPointer) -> Bool {
      guard bytes.count > 0, let p = bytes.baseAddress, let list = scratch.baseAddress,
        scratch.count >= MemoryLayout<UInt>.stride, UInt(bitPattern: list) & 7 == 0,
        UInt(bytes.count) <= UInt.max - UInt(bitPattern: p),
        UInt(scratch.count) <= UInt.max - UInt(bitPattern: list),
        UInt(bitPattern: p) + UInt(bytes.count) <= UInt(bitPattern: list)
          || UInt(bitPattern: list) + UInt(scratch.count) <= UInt(bitPattern: p)
      else { return false }
      var algorithm = requested
      if let locate, let rng = FirmwareRNG(locate),
        withUnsafeBytes(of: &algorithm, {
          rng.generate(rng.table, $0.baseAddress, UInt(bytes.count), p)
        }) == 0 {
        return true
      }
      // The first registered RNG may not support the requested algorithm,
      // even when another provider does. Never silently use a default.
      if let handles, let protocolFor {
        var id = (UInt64(0x433d_eade_3152_bca5), UInt64(0x441f_29dc_1cc0_2e86))
        let ok = withUnsafeBytes(of: &id) { guid in
          var length = UInt(scratch.count)
          guard handles(2, guid.baseAddress!, nil, &length, list) == 0,
            length <= scratch.count, length % 8 == 0 else { return false }
          for i in 0..<Int(length / 8) {
            var table: UnsafeRawPointer?
            guard let handle = UnsafeRawPointer(bitPattern: list.load(fromByteOffset: 8*i, as: UInt.self)),
              protocolFor(handle, guid.baseAddress!, &table) == 0, let table,
              let get = table.load(fromByteOffset: 8, as: RandomBytes?.self) else { continue }
            if withUnsafeBytes(of: &algorithm, {
              get(table, $0.baseAddress, UInt(bytes.count), p)
            }) == 0 {
              return true
            }
          }
          return false
        }
        if ok { return true }
      }
      for i in bytes.indices { bytes[i] = 0 }
      return false
    }
  }
#endif
