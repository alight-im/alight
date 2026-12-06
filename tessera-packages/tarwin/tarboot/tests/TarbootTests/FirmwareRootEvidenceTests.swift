#if arch(arm64) || (arch(x86_64) && TARBOOT_EFI_PE_COFF)
import Testing
@testable import Tarboot

private typealias EvidenceMap = @convention(c) (
  UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer, UnsafeMutablePointer<UInt>,
  UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt32>
) -> UInt
private typealias EvidenceExit = @convention(c) (UnsafeRawPointer, UInt) -> UInt
private typealias EvidenceCapability = @convention(c) (UnsafeRawPointer, UnsafeMutableRawPointer) -> UInt

nonisolated(unsafe) private var evidenceLocatedTable: UnsafeRawPointer?

private let evidenceLocate: LocateProtocol = { guid, _, result in
  guard guid.loadUnaligned(as: UInt64.self) == 0x42be_7455_607f_766c,
    guid.loadUnaligned(fromByteOffset: 8, as: UInt64.self) == 0x0f72_b26d_d7e4_0b93,
    let table = evidenceLocatedTable
  else { return 1 }
  result.pointee = table
  return 0
}

private let evidenceCapability: EvidenceCapability = { _, raw in
  let bytes = UnsafeMutableRawBufferPointer(start: raw, count: 36)
  for index in 1...4 { bytes[index] = 1 }
  bytes[8] = 2
  bytes[12] = 2
  bytes[16] = 1
  bytes[32] = 2
  return 0
}

private let evidenceExtend: HashLogExtend = { _, _, _, _, _ in 1 }

private func evidenceWriteReply(
  _ reply: [UInt8], capacity: UInt32, output: UnsafeMutableRawPointer
) -> UInt {
  guard capacity >= UInt32(reply.count) else { return 1 }
  for index in reply.indices {
    output.storeBytes(of: reply[index], toByteOffset: index, as: UInt8.self)
  }
  return 0
}

// The instance is the mock TCG table itself. Words 0, 2 and 3 are the
// protocol methods, word 5 the submit count, word 6 the call to fail and
// bytes 64...95 the expected protected-slot Name.
private let evidenceSubmit: TPMSubmit = { instance, size, command, capacity, output in
  let state = UnsafeMutableRawPointer(mutating: instance)
  let call = state.load(fromByteOffset: 40, as: UInt64.self) + 1
  state.storeBytes(of: call, toByteOffset: 40, as: UInt64.self)
  let failAt = state.load(fromByteOffset: 48, as: UInt64.self)
  guard failAt == 0 || call != failAt else { return 1 }
  let code = command.loadUnaligned(fromByteOffset: 6, as: UInt32.self).bigEndian
  if code == 0x169 {
    guard size == 14 else { return 1 }
    var reply: [UInt8] = [
      128, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 14,
      1, 80, 84, 1, 0, 11, 98, 4, 16, 4, 0, 0, 0, 16, 0, 34, 0, 11,
    ]
    for index in 0..<32 {
      reply.append(state.load(fromByteOffset: 64 + index, as: UInt8.self))
    }
    return evidenceWriteReply(reply, capacity: capacity, output: output)
  }
  guard code == 0x14e, size == 35 else { return 1 }
  let payload = (0..<16).map { UInt8(truncatingIfNeeded: 0x40 + $0) }
  let reply: [UInt8] = [
    128, 2, 0, 0, 0, 37, 0, 0, 0, 0, 0, 0, 0, 18, 0, 16,
  ] + payload + [0, 0, 0, 0, 0]
  return evidenceWriteReply(reply, capacity: capacity, output: output)
}

private func evidenceTableHeader(_ bytes: UnsafeMutableRawBufferPointer, _ signature: UInt64) {
  bytes.storeBytes(of: signature, as: UInt64.self)
  bytes.storeBytes(of: UInt32(bytes.count), toByteOffset: 12, as: UInt32.self)
  var crc = UInt32.max
  for byte in bytes {
    crc ^= UInt32(byte)
    for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 }
  }
  bytes.storeBytes(of: ~crc, toByteOffset: 16, as: UInt32.self)
}

private func withEvidenceFirmware<R>(
  failAt: UInt64 = 0,
  body: (borrowing FirmwareBootServices, UnsafeMutableRawBufferPointer) throws -> R
) rethrows -> R? {
  let map: EvidenceMap = { _, _, _, _, _ in 1 }
  let exit: EvidenceExit = { _, _ in 1 }
  var table = [UInt64](repeating: 0, count: 16)
  var boot = [UInt64](repeating: 0, count: 41)
  var system = [UInt64](repeating: 0, count: 15)
  var image: UInt = 0
  return try table.withUnsafeMutableBytes { tableBytes in
    tableBytes.initializeMemory(as: UInt8.self, repeating: 0)
    tableBytes.storeBytes(of: evidenceCapability, toByteOffset: 0, as: EvidenceCapability.self)
    tableBytes.storeBytes(of: evidenceExtend, toByteOffset: 16, as: HashLogExtend.self)
    tableBytes.storeBytes(of: evidenceSubmit, toByteOffset: 24, as: TPMSubmit.self)
    tableBytes.storeBytes(of: failAt, toByteOffset: 48, as: UInt64.self)
    var name = socProtectedSlotNVName()!
    withUnsafeBytes(of: &name) { nameBytes in
      for index in 0..<32 { tableBytes[64 + index] = nameBytes[index] }
    }
    evidenceLocatedTable = UnsafeRawPointer(tableBytes.baseAddress!)
    defer { evidenceLocatedTable = nil }
    return try boot.withUnsafeMutableBytes { bootBytes in
      bootBytes.storeBytes(of: map, toByteOffset: 56, as: EvidenceMap.self)
      bootBytes.storeBytes(of: exit, toByteOffset: 232, as: EvidenceExit.self)
      bootBytes.storeBytes(of: evidenceLocate, toByteOffset: 320, as: LocateProtocol.self)
      evidenceTableHeader(bootBytes, 0x5652_4553_544f_4f42)
      return try system.withUnsafeMutableBytes { systemBytes in
        systemBytes.storeBytes(
          of: bootBytes.baseAddress!, toByteOffset: 96, as: UnsafeMutableRawPointer.self)
        evidenceTableHeader(systemBytes, 0x5453_5953_2049_4249)
        return try withUnsafePointer(to: &image) { imagePointer in
          guard let firmware = FirmwareBootServices(
            image: UnsafeRawPointer(imagePointer), system: systemBytes.baseAddress!)
          else { return nil }
          return try body(firmware, tableBytes)
        }
      }
    }
  }
}

@Suite(.serialized) struct FirmwareRootEvidenceTests {

@Test func firmwareRootAndSealedStorageEvidenceAreIndependent() {
  guard var slotName = socProtectedSlotNVName() else {
    Issue.record("slot name derivation failed")
    return
  }
  let result = withEvidenceFirmware { firmware, tableBytes in
    let rootEvidence = firmware.protectedRootOfTrustEvidence()
    #expect(rootEvidence)
    let sealed = withUnsafeBytes(of: &slotName) { name in
      firmware.protectedSlotStorageEvidence(
        index: socProtectedSlotNVIndex,
        name: name,
        authorization: UnsafeRawBufferPointer(start: nil, count: 0))
    }
    #expect(sealed)
    return tableBytes.load(fromByteOffset: 40, as: UInt64.self)
  }
  #expect(result == 2)
}

@Test func sealedStorageEvidenceFailsWithoutDamagingRootEvidence() {
  guard var slotName = socProtectedSlotNVName() else {
    Issue.record("slot name derivation failed")
    return
  }
  for failAt in [UInt64(1), 2] {
    guard
      let rootAndSealed = withEvidenceFirmware(
        failAt: failAt,
        body: { firmware, _ in
          let sealed = withUnsafeBytes(of: &slotName) { name in
            firmware.protectedSlotStorageEvidence(
              index: socProtectedSlotNVIndex,
              name: name,
              authorization: UnsafeRawBufferPointer(start: nil, count: 0))
          }
          return (firmware.protectedRootOfTrustEvidence(), sealed)
        })
    else {
      Issue.record("firmware fixture was not accepted")
      continue
    }
    #expect(rootAndSealed.0)
    #expect(!rootAndSealed.1)
  }
}

@Test func rootEvidenceIsAbsentWhenFirmwareHasNoProtectedTCGTransport() {
  guard
    let root = withEvidenceFirmware(body: { firmware, _ in
      evidenceLocatedTable = nil
      return firmware.protectedRootOfTrustEvidence()
    })
  else {
    Issue.record("firmware fixture was not accepted")
    return
  }
  #expect(!root)
}

}
#endif
