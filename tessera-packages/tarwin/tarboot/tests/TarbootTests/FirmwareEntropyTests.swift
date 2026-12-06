#if arch(arm64) || (arch(x86_64) && TARBOOT_EFI_PE_COFF)
import Testing
@testable import Tarboot

private typealias EntropyMap = @convention(c) (
  UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer, UnsafeMutablePointer<UInt>,
  UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt32>
) -> UInt
private typealias EntropyExit = @convention(c) (UnsafeRawPointer, UInt) -> UInt
private typealias EntropyAllocate =
  @convention(c) (UInt32, UInt32, UInt, UnsafeMutablePointer<UInt64>) -> UInt
private typealias EntropyRelease = @convention(c) (UInt64, UInt) -> UInt

nonisolated(unsafe) private var entropyAllocatedBase: UInt64 = 0

// The instance is the mock TCG table itself. Words 0...3 are the protocol
// methods, word 5 the number of GetRandom commands and word 6 the call to fail.
private let entropySubmit: TPMSubmit = { instance, size, command, capacity, output in
  let state = UnsafeMutableRawPointer(mutating: instance)
  let call = state.load(fromByteOffset: 40, as: UInt64.self) + 1
  state.storeBytes(of: call, toByteOffset: 40, as: UInt64.self)
  guard size == 12, capacity >= 44,
    command.load(fromByteOffset: 0, as: UInt8.self) == 128,
    command.load(fromByteOffset: 1, as: UInt8.self) == 1,
    command.loadUnaligned(fromByteOffset: 2, as: UInt32.self).bigEndian == 12,
    command.loadUnaligned(fromByteOffset: 6, as: UInt32.self).bigEndian == 0x17b,
    command.load(fromByteOffset: 10, as: UInt8.self) == 0,
    command.load(fromByteOffset: 11, as: UInt8.self) == 32
  else { return 1 }
  let failAt = state.load(fromByteOffset: 48, as: UInt64.self)
  guard failAt == 0 || call != failAt else { return 1 }
  var reply: [UInt8] = [128, 1, 0, 0, 0, 44, 0, 0, 0, 0, 0, 32]
  for index in 0..<32 {
    reply.append(UInt8(truncatingIfNeeded: (call - 1) * 32 + UInt64(index)))
  }
  for index in reply.indices {
    output.storeBytes(of: reply[index], toByteOffset: index, as: UInt8.self)
  }
  return 0
}

private typealias EntropyCapability = @convention(c) (UnsafeRawPointer, UnsafeMutableRawPointer) -> UInt

private let entropyExtend: HashLogExtend = { _, _, _, _, _ in 1 }

private let entropyCapability: EntropyCapability = { _, raw in
  let bytes = UnsafeMutableRawBufferPointer(start: raw, count: 36)
  for index in 1...4 { bytes[index] = 1 }
  bytes[8] = 2
  bytes[12] = 2
  bytes[16] = 1
  bytes[32] = 2
  return 0
}

private func entropyTCGTable(_ bytes: UnsafeMutableRawBufferPointer, failAt: UInt64 = 0) {
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  bytes.storeBytes(of: entropyCapability, toByteOffset: 0, as: EntropyCapability.self)
  bytes.storeBytes(of: entropyExtend, toByteOffset: 16, as: HashLogExtend.self)
  bytes.storeBytes(of: entropySubmit, toByteOffset: 24, as: TPMSubmit.self)
  bytes.storeBytes(of: failAt, toByteOffset: 48, as: UInt64.self)
}

@Test func firmwareTPMEntropy64UsesTwoIndependentSamples() {
  var table = [UInt64](repeating: 0, count: 8)
  table.withUnsafeMutableBytes { raw in
    entropyTCGTable(raw)
    let tcg = FirmwareTCG(instance: UnsafeRawPointer(raw.baseAddress!), extend: { _, _, _, _, _ in 1 })
    var output = [UInt8](repeating: 0xa5, count: 64)
    let accepted = output.withUnsafeMutableBytes { tcg.readEntropy64(into: $0) }
    #expect(accepted)
    #expect(output == Array(0..<64).map { UInt8($0) })
    #expect(raw.load(fromByteOffset: 40, as: UInt64.self) == 2)
  }
}

@Test func firmwareTPMEntropy64IsNothingWhenEitherSampleFails() {
  for failAt in [UInt64(1), 2] {
    var table = [UInt64](repeating: 0, count: 8)
    table.withUnsafeMutableBytes { raw in
      entropyTCGTable(raw, failAt: failAt)
      let tcg = FirmwareTCG(instance: UnsafeRawPointer(raw.baseAddress!), extend: { _, _, _, _, _ in 1 })
      var output = [UInt8](repeating: 0xa5, count: 64)
      let accepted = output.withUnsafeMutableBytes { tcg.readEntropy64(into: $0) }
      #expect(!accepted)
      #expect(output.allSatisfy { $0 == 0 })
    }
  }
}

private let entropyAllocate: EntropyAllocate = { method, type, count, address in
  let base = address.pointee
  let bytes = UInt64(count) << 12
  guard method == 2, type == 2, count > 0, base >= 0x100000, base & 4095 == 0,
    bytes <= 0x200000 - base
  else { return 1 }
  entropyAllocatedBase = base
  return 0
}

private let entropyRelease: EntropyRelease = { _, _ in 0 }

private func entropyTableHeader(_ bytes: UnsafeMutableRawBufferPointer, _ signature: UInt64) {
  bytes.storeBytes(of: signature, as: UInt64.self)
  bytes.storeBytes(of: UInt32(bytes.count), toByteOffset: 12, as: UInt32.self)
  var crc = UInt32.max
  for byte in bytes {
    crc ^= UInt32(byte)
    for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 }
  }
  bytes.storeBytes(of: ~crc, toByteOffset: 16, as: UInt32.self)
}

nonisolated(unsafe) private var entropyLocatedTable: UnsafeRawPointer?

private let entropyLocate: LocateProtocol = { guid, _, result in
  guard guid.loadUnaligned(as: UInt64.self) == 0x42be_7455_607f_766c,
    guid.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == 0x0f72_b26d_d7e4_0b93,
    let table = entropyLocatedTable
  else { return 1 }
  result.pointee = table
  return 0
}

@Test func bootSeedAndPlacementComeFromTheTPMWithoutAnRNGProtocol() {
  let map: EntropyMap = { size, output, key, stride, version in
    guard size.pointee >= 40 else { return 1 }
    UnsafeMutableRawBufferPointer(start: output, count: 40)
      .initializeMemory(as: UInt8.self, repeating: 0)
    output.storeBytes(of: UInt32(7), as: UInt32.self)
    output.storeBytes(of: UInt64(0x100000), toByteOffset: 8, as: UInt64.self)
    output.storeBytes(of: UInt64(0), toByteOffset: 16, as: UInt64.self)
    output.storeBytes(of: UInt64(0x100), toByteOffset: 24, as: UInt64.self)
    output.storeBytes(of: UInt64(8), toByteOffset: 32, as: UInt64.self)
    size.pointee = 40
    key.pointee = 1
    stride.pointee = 40
    version.pointee = 1
    return 0
  }
  let exit: EntropyExit = { _, _ in 1 }
  entropyAllocatedBase = 0
  var table = [UInt64](repeating: 0, count: 8)
  var boot = [UInt64](repeating: 0, count: 41)
  var system = [UInt64](repeating: 0, count: 15)
  var image: UInt = 0
  table.withUnsafeMutableBytes { tcgBytes in
    entropyTCGTable(tcgBytes)
    entropyLocatedTable = UnsafeRawPointer(tcgBytes.baseAddress!)
    boot.withUnsafeMutableBytes { bootBytes in
      bootBytes.storeBytes(of: entropyAllocate, toByteOffset: 40, as: EntropyAllocate.self)
      bootBytes.storeBytes(of: entropyRelease, toByteOffset: 48, as: EntropyRelease.self)
      bootBytes.storeBytes(of: map, toByteOffset: 56, as: EntropyMap.self)
      bootBytes.storeBytes(of: exit, toByteOffset: 232, as: EntropyExit.self)
      bootBytes.storeBytes(of: entropyLocate, toByteOffset: 320, as: LocateProtocol.self)
      entropyTableHeader(bootBytes, 0x5652_4553_544f_4f42)
      system.withUnsafeMutableBytes { systemBytes in
        systemBytes.storeBytes(
          of: bootBytes.baseAddress!, toByteOffset: 96, as: UnsafeMutableRawPointer.self)
        entropyTableHeader(systemBytes, 0x5453_5953_2049_4249)
        withUnsafePointer(to: &image) { imagePointer in
          guard let firmware = FirmwareBootServices(
            image: UnsafeRawPointer(imagePointer), system: systemBytes.baseAddress!)
          else {
            Issue.record("entropy firmware fixture was not accepted")
            return
          }
          var scratch = [UInt8](repeating: 0, count: 64)
          entropyLocatedTable = nil
          var absentSeed = [UInt8](repeating: 0xa5, count: 64)
          let absentAccepted = scratch.withUnsafeMutableBytes { scratchBytes in
            absentSeed.withUnsafeMutableBytes { seedBytes in
              firmware.readBootSeed(into: seedBytes, scratch: scratchBytes)
            }
          }
          #expect(!absentAccepted)
          #expect(absentSeed.allSatisfy { $0 == 0 })
          entropyLocatedTable = UnsafeRawPointer(tcgBytes.baseAddress!)

          var seed = [UInt8](repeating: 0xa5, count: 64)
          let accepted = scratch.withUnsafeMutableBytes { scratchBytes in
            seed.withUnsafeMutableBytes { seedBytes in
              firmware.readBootSeed(into: seedBytes, scratch: scratchBytes)
            }
          }
          #expect(accepted)
          #expect(seed == Array(0..<64).map { UInt8($0) })
          #expect(tcgBytes.load(fromByteOffset: 40, as: UInt64.self) == 2)

          let mapStorage = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8)
          let regionStorage = UnsafeMutablePointer<FirmwareRegion>.allocate(capacity: 1)
          mapStorage.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
          regionStorage.initialize(to: .empty)
          var regions = UnsafeMutableBufferPointer(start: regionStorage, count: 1)
          let placement = firmware.reserveImage(
            count: 1, alignment: 4096,
            positions: KernelPositions(
              region: 0xffff_8000_0000_0000..<0xffff_8000_4000_0000, spacing: 4096)!,
            map: UnsafeMutableRawBufferPointer(start: mapStorage, count: 64), into: &regions)
          guard let placement else {
            regionStorage.deallocate()
            mapStorage.deallocate()
            Issue.record("TPM-seeded image placement failed")
            return
          }
          #expect(placement.virtual >= 0xffff_8000_0000_0000)
          #expect(entropyAllocatedBase >= 0x100000 && entropyAllocatedBase < 0x200000)
          #expect(tcgBytes.load(fromByteOffset: 40, as: UInt64.self) == 4)
          _ = consume placement
          regionStorage.deallocate()
          mapStorage.deallocate()
        }
      }
    }
  }
  entropyLocatedTable = nil
}
#endif
