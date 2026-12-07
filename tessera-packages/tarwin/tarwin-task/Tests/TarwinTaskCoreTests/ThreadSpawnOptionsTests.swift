import TarwinTaskCore
import Testing

@Test func spawnOptionsNormalizeWireDefaultsAndCopyTheDiagnosticName() {
  let bytes: [UInt8] = [0x61, 0, 0xe2, 0x82, 0xac]
  bytes.withUnsafeBytes { raw in
    let options = ThreadSpawnOptionsContract(
      isa: .aarch64, stackSize: 0, guardSize: 0, qos: 4,
      flags: ThreadSpawnOptionsContract.detachedFlag, name: raw,
      defaultStackSize: 128 * 1024)
    #expect(
      options?.requestedStackBytes == 128 * 1024
        && options?.requestedGuardBytes == TaskISA.aarch64.pageSize
        && options?.qos == 4
        && options?.detached == true
        && options?.name.byteCount == bytes.count
        && options?.name.byte(at: 0) == 0x61
        && options?.name.byte(at: 1) == 0
        && options?.name.byte(at: 4) == 0xac)
  }
}

@Test func spawnOptionsLayoutRaisesTheDefaultGuardToTheArchitecturalFloor() {
  let options = ThreadSpawnOptionsContract(
    isa: .x64, stackSize: 65_536, guardSize: 0, qos: 2, flags: 0,
    name: UnsafeRawBufferPointer(start: nil, count: 0), defaultStackSize: 128 * 1024)
  #expect(options?.layout()?.userGuardBytes == 64 * 1024)
}

@Test func spawnOptionsRefuseMalformedUTF8RatherThanTruncatingIt() {
  let overlong: [UInt8] = [0xc0, 0x80]
  let refused = overlong.withUnsafeBytes { raw in
    ThreadSpawnOptionsContract(
      isa: .aarch64, stackSize: 65_536, guardSize: 65_536, qos: 2, flags: 0,
      name: raw, defaultStackSize: 128 * 1024)
  }
  #expect(refused == nil)
}

@Test func spawnOptionsRefuseTruncatedUTF8() {
  let truncated: [UInt8] = [0xe2, 0x82]
  let refused = truncated.withUnsafeBytes { raw in
    ThreadSpawnOptionsContract(
      isa: .aarch64, stackSize: 65_536, guardSize: 65_536, qos: 2, flags: 0,
      name: raw, defaultStackSize: 128 * 1024)
  }
  #expect(refused == nil)
}

@Test func spawnOptionsRefuseUnknownFlagsAndClassesBeforeAnyLayout() {
  let empty = UnsafeRawBufferPointer(start: nil, count: 0)
  let badFlag = ThreadSpawnOptionsContract(
    isa: .aarch64, stackSize: 65_536, guardSize: 65_536, qos: 2, flags: 2,
    name: empty, defaultStackSize: 128 * 1024)
  let badQoS = ThreadSpawnOptionsContract(
    isa: .aarch64, stackSize: 65_536, guardSize: 65_536, qos: 6, flags: 0,
    name: empty, defaultStackSize: 128 * 1024)
  #expect(badFlag == nil && badQoS == nil)
}

@Test func spawnOptionsRefuseAnAbsentDefaultStack() {
  let empty = UnsafeRawBufferPointer(start: nil, count: 0)
  let options = ThreadSpawnOptionsContract(
    isa: .aarch64, stackSize: 0, guardSize: 65_536, qos: 2, flags: 0,
    name: empty, defaultStackSize: 0)
  #expect(options == nil)
}

@Test func diagnosticNamesUseByteCountNotNulTermination() {
  let bytes: [UInt8] = [0x61, 0, 0x62]
  bytes.withUnsafeBytes { raw in
    let name = ThreadDiagnosticName(raw)
    #expect(name?.byteCount == 3 && name?.byte(at: 1) == 0 && name?.byte(at: 2) == 0x62)
  }
}
