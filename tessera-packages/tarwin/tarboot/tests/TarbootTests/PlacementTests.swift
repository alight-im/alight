import Testing
@testable import Tarboot

@Test func fullVirtualEntropyOrNoPlacement() throws {
  let align: UInt64 = 1 << 21
  let slots: UInt64 = 1 << 18
  let start: UInt64 = 0xffff_8000_0000_0000
  let end = start + (slots - 1) * align + 4096
  for word: UInt64 in [0, 1, slots - 1, slots, .max] {
    #expect(virtualBase(region: start..<end, bytes: 4096, alignment: align, word: word) == start + word % slots * align)
  }
  #expect(virtualBase(region: start..<(end-1), bytes: 4096, alignment: align, word: 0) == nil)
  #expect(virtualBase(region: start..<end, bytes: .max, alignment: align, word: 0) == nil)
  #expect(virtualBase(region: (start+1)..<end, bytes: 4096, alignment: align, word: 0) == nil)
  #expect(virtualBase(region: 0..<end, bytes: 4096, alignment: align, word: 0) == nil)
}

@Test func weightedPhysicalSlotsExcludeReservedAndWrappingExtents() {
  let p: UInt64 = 4096
  func region(_ base: UInt64, _ pages: UInt64, type: UInt32 = 7, attrs: UInt64 = 8) -> FirmwareRegion {
    FirmwareRegion(base: base*p, length: pages*p, type: type, attributes: attrs)
  }
  let map = [region(0,3), region(3,6,type: 2), region(9,4,attrs: 8 | (1<<18)), region(13,5),
    region(20,1,attrs: 0), region(21,2,attrs: 8 | (1<<63))]
  map.withUnsafeBufferPointer { entries in
    for (rank, expected): (UInt64, UInt64) in [(0,1),(1,2),(2,13),(3,14),(4,15),(5,16),(6,17)] {
      #expect(physicalBase(entries, bytes: p, alignment: p, word: 7+rank) == expected*p)
    }
    for (word, expected): (UInt64, UInt64) in [(2,14), (3,16)] {
      #expect(physicalBase(entries, bytes: 2*p, alignment: 2*p, word: word) == expected*p)
    }
    #expect(physicalBase(entries, bytes: 6*p, alignment: p, word: .max) == nil)
  }
  #expect(unbiasedRank(0, count: 3) == nil)
  #expect(unbiasedRank(1, count: 3) == 1)
  #expect(unbiasedRank(0, count: 0) == nil)
  #expect(CandidateSpan(FirmwareRegion(base: .max-4095, length: 4096, type: 7, attributes: 8), bytes: p, alignment: p) == nil)
}

#if arch(arm64) || (arch(x86_64) && TARBOOT_EFI_PE_COFF)
  nonisolated(unsafe) private var rngTable: UnsafeRawPointer?
  @Test func failedFirmwareSeedIsNeverPublished() {
    var scratch = [UInt](repeating: 0, count: 64)
    func seed(_ locate: LocateProtocol?, handles: LocateHandles? = nil,
      protocolFor: HandleProtocol? = nil, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
      scratch.withUnsafeMutableBytes {
        FirmwareRNG.readSeed(locate, handles: handles, protocolFor: protocolFor, scratch: $0, into: bytes)
      }
    }
    func word(_ locate: LocateProtocol?, handles: LocateHandles? = nil,
      protocolFor: HandleProtocol? = nil) -> UInt64? {
      scratch.withUnsafeMutableBytes {
        FirmwareRNG.readWord(locate, handles: handles, protocolFor: protocolFor, scratch: $0)
      }
    }
    let forbidden: LocateProtocol = { _, _, _ in
      preconditionFailure("invalid output must not call firmware")
    }
    let wrapping = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(bitPattern: UInt.max - 31), count: 64)
    #expect(!seed(forbidden, into: wrapping))
    scratch.withUnsafeMutableBytes {
      #expect(!FirmwareRNG.readSeed(forbidden, scratch: $0,
        into: .init(rebasing: $0.prefix(64))))
    }
    var validOutput = [UInt8](repeating: 0xa5, count: 64)
    let wrappingScratch = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(bitPattern: UInt.max - 7), count: 16)
    validOutput.withUnsafeMutableBytes {
      #expect(!FirmwareRNG.readSeed(forbidden, scratch: wrappingScratch, into: $0))
    }
    #expect(validOutput.allSatisfy { $0 == 0xa5 })
    let locate: LocateProtocol = { id, _, out in
      precondition(id.load(as: UInt64.self) == 0x433d_eade_3152_bca5)
      out.pointee = rngTable
      return 0
    }
    let generate: RandomBytes = { _, algorithm, count, output in
      precondition(algorithm?.load(as: UInt64.self) == 0x4827_b6e8_e431_76d7
        && algorithm?.load(fromByteOffset: 8, as: UInt64.self) == 0x6185_b6c4_fd7f_84b7
        && count == 64)
      output.storeBytes(of: UInt64.max, as: UInt64.self)
      return 1
    }
    var table = [UInt64](repeating: 0, count: 2)
    var storage = [UInt8](repeating: 127, count: 66)
    table.withUnsafeMutableBytes { raw in
      raw.storeBytes(of: generate, toByteOffset: 8, as: RandomBytes.self)
      rngTable = UnsafeRawPointer(raw.baseAddress!)
      defer { rngTable = nil }
      storage.withUnsafeMutableBytes { bytes in
        let result = seed(locate, into: .init(rebasing: bytes[1...64]))
        #expect(!result)
      }
    }
    #expect(storage[0] == 127 && storage[65] == 127 && storage[1...64].allSatisfy { $0 == 0 })
    let refusedWord: RandomBytes = { _, algorithm, count, output in
      let id = algorithm?.load(as: UInt64.self)
      let tail = algorithm?.load(fromByteOffset: 8, as: UInt64.self)
      precondition(count == 8 && ((id == 0x4045_4d8c_44f0_de6e && tail == 0x9e6b_8568_d14d_c7a8)
        || (id == 0x4f53_ae85_c514_9b43 && tail == 0xe7a9_d335_43b9_8299)
        || (id == 0x4d42_603b_a7af_67cb && tail == 0x963f_29b6_bf70_21ba)))
      output.storeBytes(of: UInt64.max, as: UInt64.self)
      return 1
    }
    table.withUnsafeMutableBytes { raw in
      raw.storeBytes(of: refusedWord, toByteOffset: 8, as: RandomBytes.self)
      rngTable = UnsafeRawPointer(raw.baseAddress!)
      defer { rngTable = nil }
      #expect(word(locate) == nil)
    }
    let hmacWord: RandomBytes = { _, algorithm, count, output in
      precondition(count == 8)
      let id = algorithm?.load(as: UInt64.self)
      let tail = algorithm?.load(fromByteOffset: 8, as: UInt64.self)
      if id == 0x4045_4d8c_44f0_de6e { return 1 }
      precondition(id == 0x4f53_ae85_c514_9b43 && tail == 0xe7a9_d335_43b9_8299)
      output.storeBytes(of: UInt64(0x5555_5555_5555_5555), as: UInt64.self)
      return 0
    }
    table.withUnsafeMutableBytes { raw in
      raw.storeBytes(of: hmacWord, toByteOffset: 8, as: RandomBytes.self)
      rngTable = UnsafeRawPointer(raw.baseAddress!)
      defer { rngTable = nil }
      #expect(word(locate) == 0x5555_5555_5555_5555)
    }
    if #available(macOS 26, *) {
      let handles: LocateHandles = { kind, _, _, length, out in
        precondition(kind == 2 && length.pointee >= 8)
        out.storeBytes(of: UInt(1), as: UInt.self)
        length.pointee = 8
        return 0
      }
      let lookup: HandleProtocol = { handle, _, out in
        precondition(UInt(bitPattern: handle) == 1)
        out.pointee = rngTable
        return 0
      }
      let fill: RandomBytes = { _, alg, count, output in
        let id = alg?.load(as: UInt64.self)
        let tail = alg?.load(fromByteOffset: 8, as: UInt64.self)
        precondition((count == 64 && id == 0x4827_b6e8_e431_76d7
          && tail == 0x6185_b6c4_fd7f_84b7)
          || (count == 8 && id == 0x4045_4d8c_44f0_de6e && tail == 0x9e6b_8568_d14d_c7a8))
        for i in 0..<Int(count) { output.storeBytes(of: UInt8(i), toByteOffset: i, as: UInt8.self) }
        return 0
      }
      table.withUnsafeMutableBytes { raw in
        raw.storeBytes(of: fill, toByteOffset: 8, as: RandomBytes.self)
        rngTable = UnsafeRawPointer(raw.baseAddress!)
        defer { rngTable = nil }
        storage.withUnsafeMutableBytes { bytes in
          #expect(seed(nil, handles: handles, protocolFor: lookup,
            into: .init(rebasing: bytes[1...64])))
        }
        #expect(word(locate) == 0x0706_0504_0302_0100)
        #expect(word(nil, handles: handles, protocolFor: lookup)
          == 0x0706_0504_0302_0100)
      }
      #expect(storage == [127] + (0..<64).map(UInt8.init) + [127])
      let many: LocateHandles = { _, _, _, length, out in
        guard length.pointee >= 40 * 8 else { return 1 }
        for i in 0..<40 { out.storeBytes(of: UInt(i + 1), toByteOffset: i * 8, as: UInt.self) }
        length.pointee = 40 * 8
        return 0
      }
      let last: HandleProtocol = { handle, _, out in
        guard UInt(bitPattern: handle) == 40 else { return 1 }
        out.pointee = rngTable
        return 0
      }
      table.withUnsafeMutableBytes { raw in
        raw.storeBytes(of: fill, toByteOffset: 8, as: RandomBytes.self)
        rngTable = UnsafeRawPointer(raw.baseAddress!)
        defer { rngTable = nil }
        storage.withUnsafeMutableBytes { bytes in
          #expect(seed(nil, handles: many, protocolFor: last, into: .init(rebasing: bytes[1...64])))
        }
        #expect(word(nil, handles: many, protocolFor: last) == 0x0706_0504_0302_0100)
        var small = [UInt](repeating: 0, count: 32)
        storage.withUnsafeMutableBytes { bytes in
          small.withUnsafeMutableBytes { short in
            #expect(!FirmwareRNG.readSeed(nil, handles: many, protocolFor: last, scratch: short,
              into: .init(rebasing: bytes[1...64])))
          }
        }
        #expect(storage[1...64].allSatisfy { $0 == 0 })
      }
    }
  }
#endif
