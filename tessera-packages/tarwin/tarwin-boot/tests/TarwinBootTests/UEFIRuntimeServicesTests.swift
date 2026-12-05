import KCore
import TarwinBoot
import Testing

private final class FirmwareBacking {
  var bytes: [UInt8]

  init(count: Int) {
    bytes = Array(repeating: 0, count: count)
  }
}

private struct FirmwareMemory: ByteBuffer {
  let backing: FirmwareBacking

  func byteCount() -> UInt64 { UInt64(backing.bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { backing.bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { backing.bytes[Int(offset)] = value }

  mutating func putLE(_ offset: UInt64, _ value: UInt64, bytes: Int) {
    for i in 0..<bytes {
      putByte(offset + UInt64(i), value: UInt8((value >> UInt64(8 * i)) & 255))
    }
  }
}

// CRC32 identical to the implementation's envelope function, built here
// from first principles over an array slice with the checksum field zeroed
// so a regression in either direction is caught by the comparison.
private func fixtureCRC32(_ bytes: [UInt8], count: Int, zeroing checksumOffset: Int) -> UInt32 {
  var crc: UInt32 = 0xffff_ffff
  for i in 0..<count {
    let byte = (checksumOffset..<(checksumOffset + 4)).contains(i) ? UInt8(0) : bytes[i]
    crc ^= UInt32(byte)
    for _ in 0..<8 {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
    }
  }
  return ~crc
}

private struct Fixture {
  static let systemBase: UInt64 = 0x100
  static let systemBytes = 120
  static let runtimeBase: UInt64 = 0x200
  static let runtimeBytes = 24 + 14 * 8

  let backing = FirmwareBacking(count: 0x400)
  var memory: FirmwareMemory

  init() {
    memory = FirmwareMemory(backing: backing)
    memory.putLE(Fixture.systemBase + 0, UEFITableLayout.systemTableSignature, bytes: 8)
    memory.putLE(Fixture.systemBase + 8, UInt64(2 << 16), bytes: 4)
    memory.putLE(Fixture.systemBase + 12, UInt64(Fixture.systemBytes), bytes: 4)
    memory.putLE(Fixture.systemBase + 88, Fixture.runtimeBase, bytes: 8)

    memory.putLE(Fixture.runtimeBase + 0, UEFITableLayout.runtimeServicesSignature, bytes: 8)
    memory.putLE(Fixture.runtimeBase + 8, UInt64(2 << 16), bytes: 4)
    memory.putLE(Fixture.runtimeBase + 12, UInt64(Fixture.runtimeBytes), bytes: 4)
    for raw in UInt8(0)..<UInt8(14) {
      if let service = UEFIRuntimeService(rawValue: raw) {
        memory.putLE(Fixture.runtimeBase + service.tableOffset, 0x5000 + UInt64(raw) * 16, bytes: 8)
      }
    }
    writeChecksums()
  }

  private mutating func writeChecksums() {
    memory.putLE(Fixture.systemBase + 16, 0, bytes: 4)
    memory.putLE(Fixture.runtimeBase + 16, 0, bytes: 4)
    let systemSlice = Array(backing.bytes[Int(Fixture.systemBase)..<(Int(Fixture.systemBase) + Fixture.systemBytes)])
    memory.putLE(
      Fixture.systemBase + 16,
      UInt64(fixtureCRC32(systemSlice, count: Fixture.systemBytes, zeroing: 16)),
      bytes: 4)
    let runtimeSlice = Array(backing.bytes[Int(Fixture.runtimeBase)..<(Int(Fixture.runtimeBase) + Fixture.runtimeBytes)])
    memory.putLE(
      Fixture.runtimeBase + 16,
      UInt64(fixtureCRC32(runtimeSlice, count: Fixture.runtimeBytes, zeroing: 16)),
      bytes: 4)
  }

  mutating func corruptSystemByte(_ offset: UInt64, value: UInt8) {
    memory.putByte(Fixture.systemBase + offset, value: value)
    writeChecksumsPreservingCorruption()
  }

  // Writes checksums over the current bytes so any field change other than
  // the checksum itself produces a checksum-valid table, isolating the
  // semantic refusal from the integrity refusal.
  mutating func writeChecksumsPreservingCorruption() {
    writeChecksums()
  }
}

@Test func validFirmwareTablesAdmitEveryRequiredServiceEntryPoint() {
  let fixture = Fixture()
  guard case .success(let table) = admitUEFIRuntimeServices(
    fixture.memory, systemTable: Fixture.systemBase)
  else {
    Issue.record("valid tables refused")
    return
  }
  #expect(table.entryPoint(.getTime) == 0x5000)
  #expect(table.entryPoint(.resetSystem) == 0x5000 + 10 * 16)
  #expect(table.entryPoint(.queryVariableInfo) == 0x5000 + 13 * 16)
  #expect(
    table.systemTableAddress == Fixture.systemBase && table.systemTableBytes == 120
      && table.runtimeTableAddress == Fixture.runtimeBase
      && table.runtimeTableBytes == UInt64(Fixture.runtimeBytes))
}

@Test func overlappingChecksummedTablesAreExactEvidence() {
  var fixture = Fixture()
  // Lengthen the checksum-valid system table until it covers the start of
  // the runtime table. Both checksums are valid; the ownership shape is not.
  fixture.memory.putLE(Fixture.systemBase + 12, 0x120, bytes: 4)
  fixture.memory.putLE(Fixture.systemBase + 16, 0, bytes: 4)
  let systemSlice = Array(
    fixture.backing.bytes[Int(Fixture.systemBase)..<(Int(Fixture.systemBase) + 0x120)])
  fixture.memory.putLE(
    Fixture.systemBase + 16,
    UInt64(fixtureCRC32(systemSlice, count: 0x120, zeroing: 16)),
    bytes: 4)
  #expect(
    admitUEFIRuntimeServices(fixture.memory, systemTable: Fixture.systemBase)
      == .failure(.overlappingRuntimeServiceTables))
}

@Test func systemTableSignatureMismatchIsExactEvidence() {
  var fixture = Fixture()
  fixture.memory.putLE(Fixture.systemBase + 0, 0, bytes: 8)
  fixture.writeChecksumsPreservingCorruption()
  #expect(
    admitUEFIRuntimeServices(fixture.memory, systemTable: Fixture.systemBase)
    == .failure(.invalidSystemTableSignature(0)))
}

@Test func systemTableChecksumMismatchIsTerminalEvidence() {
  var fixture = Fixture()
  fixture.memory.putByte(Fixture.systemBase + 30, value: 0xff)
  // The checksum is left stale deliberately: any single flipped payload
  // byte must surface as the integrity failure and nothing else.
  guard case .failure(let failure) = admitUEFIRuntimeServices(
    fixture.memory, systemTable: Fixture.systemBase)
  else {
    Issue.record("corrupt table admitted")
    return
  }
  #expect(failure == .systemTableChecksumMismatch)
}

@Test func runtimeServicesChecksumMismatchIsExactEvidence() {
  var fixture = Fixture()
  fixture.memory.putByte(Fixture.runtimeBase + 30, value: 0xff)
  fixture.writeChecksumsPreservingCorruption()
  // Re-corrupt after resealing: the runtime table's checksum field must
  // not cover the byte, so flip the byte back without resealing.
  fixture.memory.putByte(Fixture.runtimeBase + 30, value: 0x11)
  guard case .failure(let failure) = admitUEFIRuntimeServices(
    fixture.memory, systemTable: Fixture.systemBase)
  else {
    Issue.record("corrupt runtime table admitted")
    return
  }
  #expect(failure == .runtimeServicesChecksumMismatch)
}

@Test func nullRuntimeServicesPointerIsExactEvidence() {
  var fixture = Fixture()
  fixture.memory.putLE(Fixture.systemBase + 88, 0, bytes: 8)
  fixture.writeChecksumsPreservingCorruption()
  #expect(
    admitUEFIRuntimeServices(fixture.memory, systemTable: Fixture.systemBase)
    == .failure(.nullRuntimeServicesPointer))
}

@Test func nullRequiredServiceEntryPointIsExactEvidence() {
  var fixture = Fixture()
  fixture.memory.putLE(Fixture.runtimeBase + UEFIRuntimeService.resetSystem.tableOffset, 0, bytes: 8)
  fixture.writeChecksumsPreservingCorruption()
  #expect(
    admitUEFIRuntimeServices(fixture.memory, systemTable: Fixture.systemBase)
    == .failure(.absentRequiredService(.resetSystem)))
}

@Test func optionalCapsuleServiceMayBeAbsent() {
  var fixture = Fixture()
  fixture.memory.putLE(
    Fixture.runtimeBase + UEFIRuntimeService.updateCapsule.tableOffset, 0, bytes: 8)
  fixture.writeChecksumsPreservingCorruption()
  guard case .success(let table) = admitUEFIRuntimeServices(
    fixture.memory, systemTable: Fixture.systemBase)
  else {
    Issue.record("capsule-free table refused")
    return
  }
  #expect(table.entryPoint(.updateCapsule) == nil)
}

@Test func runtimeTableOutsideWindowIsRefusedBeforeAnyRead() {
  var fixture = Fixture()
  fixture.memory.putLE(Fixture.systemBase + 88, 0x3ff8, bytes: 8)
  fixture.writeChecksumsPreservingCorruption()
  guard case .failure(let failure) = admitUEFIRuntimeServices(
    fixture.memory, systemTable: Fixture.systemBase)
  else {
    Issue.record("out-of-window runtime table admitted")
    return
  }
  #expect(failure == .runtimeServicesOutsideWindow(
    pointer: 0x3ff8, requiredBytes: UEFITableLayout.headerBytes, windowBytes: 0x400))
}

@Test func majorRevisionOneIsUnsupported() {
  var fixture = Fixture()
  fixture.memory.putLE(Fixture.systemBase + 8, UInt64(1 << 16 | 10), bytes: 4)
  fixture.writeChecksumsPreservingCorruption()
  guard case .failure(let failure) = admitUEFIRuntimeServices(
    fixture.memory, systemTable: Fixture.systemBase)
  else {
    Issue.record("revision-one table admitted")
    return
  }
  #expect(failure == .unsupportedSystemTableRevision(UInt32(1 << 16 | 10)))
}
