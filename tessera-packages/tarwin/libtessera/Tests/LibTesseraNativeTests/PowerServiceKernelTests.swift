import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinPower
import TarwinPowerKernel
import TarwinSyscall
import Testing

// The power service's train-private calls (PW-110 to PW-115 and PW-135) from
// LibTessera's methods through the kernel's own `PowerServiceCalls` decoder,
// on each instruction set's calling convention. The context is the machine
// side the kernel leaves to a composition; it records what the decoder
// understood and writes the kernel's listing records.

private func put32(_ value: UInt32, _ bytes: UnsafeMutableRawBufferPointer, _ at: Int) {
  Wire.put(value, bytes, at)
}
private func put64(_ value: UInt64, _ bytes: UnsafeMutableRawBufferPointer, _ at: Int) {
  Wire.put(value, bytes, at)
}

private final class PowerServiceModel {
  var calls: [(number: UInt64, words: [UInt64])] = []
  var allowOutcome: PowerServiceOutcome = .done(first: 0, second: 0)
  var sleepOutcome: PowerServiceOutcome = .done(first: 0, second: 0)

  func record(_ number: UInt64, _ words: [UInt64]) { calls.append((number, words)) }
  func words(_ number: UInt64) -> [UInt64]? { calls.last { $0.number == number }?.words }
}

private struct PowerServiceTestContext: PowerServiceContext {
  let model: PowerServiceModel
  var userRange: Range<UInt64> { wholeUserRange }

  private func write(
    _ address: UInt64, bytes byteCount: Int, _ make: (UnsafeMutableRawBufferPointer) -> Void
  ) {
    var bytes = [UInt8](repeating: 0, count: byteCount)
    bytes.withUnsafeMutableBytes { make($0) }
    _ = bytes.withUnsafeBytes { poke(address, from: $0) }
  }

  mutating func wakeLocks(resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64)
    -> PowerServiceOutcome
  {
    model.record(TarwinCall.powerWakeLocks, [resource, 1, cursor, address, bytes])
    guard bytes >= UInt64(PowerWakeLockRecord.byteCount) else {
      return .bufferTooSmall(UInt64(PowerWakeLockRecord.byteCount))
    }
    write(address, bytes: PowerWakeLockRecord.byteCount) { out in
      put64(0x881, out, 0)
      put64(0x882, out, 8)
      put32(UInt32(TarwinPower.WakeLockKind.audio.rawValue), out, 16)
      put32(1, out, 20)
      put64(44, out, 24)
      put64(999, out, 32)
      put64(4, out, 40)
      out[48] = 112; out[49] = 97; out[50] = 121; out[51] = 101
    }
    return .done(first: 1, second: 77)
  }

  mutating func revokeWakeLock(resource: UInt64, lock: UInt64) -> PowerServiceOutcome {
    model.record(TarwinCall.powerRevokeWakeLock, [resource, lock])
    return .done(first: 0, second: 0)
  }
  mutating func registerThermalZone(
    resource: UInt64, role: ThermalZoneRole, fair: Int, serious: Int, critical: Int,
    staleAfter: UInt64
  ) -> PowerServiceOutcome {
    model.record(
      TarwinCall.powerRegisterThermalZone,
      [resource, UInt64(role.rawValue), UInt64(bitPattern: Int64(fair)),
        UInt64(bitPattern: Int64(serious)), UInt64(bitPattern: Int64(critical)), staleAfter])
    return .done(first: 918, second: 0)
  }
  mutating func recordThermalSample(resource: UInt64, zone: UInt64, millidegrees: Int)
    -> PowerServiceOutcome
  {
    model.record(
      TarwinCall.powerRecordThermalSample,
      [resource, zone, UInt64(bitPattern: Int64(millidegrees))])
    return .done(first: 0, second: 0)
  }
  mutating func removeThermalZone(resource: UInt64, zone: UInt64) -> PowerServiceOutcome {
    model.record(TarwinCall.powerRemoveThermalZone, [resource, zone])
    return .done(first: 0, second: 0)
  }
  mutating func thermalState(resource: UInt64) -> PowerServiceOutcome {
    model.record(TarwinCall.powerThermalState, [resource])
    return .done(first: 2 | (1 << 8) | (3 << 16) | (4 << 32), second: 12_345)
  }
  mutating func allowPolling(resource: UInt64, process: UInt64, cpu: UInt32)
    -> PowerServiceOutcome
  {
    model.record(TarwinCall.powerAllowPolling, [resource, process, UInt64(cpu)])
    return model.allowOutcome
  }
  mutating func withdrawPolling(resource: UInt64, process: UInt64) -> PowerServiceOutcome {
    model.record(TarwinCall.powerWithdrawPolling, [resource, process])
    return .done(first: 0, second: 0)
  }
  mutating func setFrequencyCeiling(resource: UInt64, cluster: UInt32, hertz: UInt64)
    -> PowerServiceOutcome
  {
    model.record(TarwinCall.powerSetFrequencyCeiling, [resource, UInt64(cluster), hertz])
    return .done(first: 0, second: 0)
  }
  mutating func wakeSources(resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64)
    -> PowerServiceOutcome
  {
    model.record(TarwinCall.powerWakeSources, [resource, 1, cursor, address, bytes])
    guard bytes >= UInt64(PowerWakeSourceRecord.byteCount) else {
      return .bufferTooSmall(UInt64(PowerWakeSourceRecord.byteCount))
    }
    write(address, bytes: PowerWakeSourceRecord.byteCount) { out in
      put64(0x911, out, 0)
      put64(0x912, out, 8)
      put64(77, out, 16)
      put32(2, out, 24)
      put32(3, out, 28)
      put64(12, out, 32)
      put64(6, out, 40)
    }
    return .done(first: 1, second: 0)
  }
  mutating func registerWakeSource(
    resource: UInt64, owner: UInt64, device: UInt64, kind: WakeSourceKind,
    patternAddress: UInt64
  ) -> PowerServiceOutcome {
    model.record(
      TarwinCall.powerRegisterWakeSource,
      [resource, owner, device, kind == .interrupt ? 0 : kind == .timer ? 1 : 2, patternAddress])
    if kind == .networkPattern {
      var wire = [UInt8](repeating: 0, count: PowerWakePattern.wireByteCount)
      wire.withUnsafeMutableBytes { _ = peek(patternAddress, into: $0) }
      guard wire.withUnsafeBytes({ raw in
        Wire.u64(raw, 0) == 1 && Wire.u64(raw, 8) == 12 && Wire.u64(raw, 16) == 6
          && raw[32] == 8 && raw[33] == 0 && raw[160] == 0xff && raw[161] == 0xff
      }) else { return .invalidArgument }
    }
    return .done(first: 818, second: 0)
  }
  mutating func unregisterWakeSource(resource: UInt64, owner: UInt64, source: UInt64)
    -> PowerServiceOutcome
  {
    model.record(TarwinCall.powerUnregisterWakeSource, [resource, owner, source])
    return .done(first: 0, second: 0)
  }
  mutating func setWakeSourceEnabled(
    resource: UInt64, owner: UInt64, source: UInt64, enabled: Bool
  ) -> PowerServiceOutcome {
    model.record(TarwinCall.powerSetWakeSourceEnabled, [resource, owner, source, enabled ? 1 : 0])
    return .done(first: 0, second: 0)
  }
  mutating func selectWakeSource(resource: UInt64, source: UInt64, selected: Bool)
    -> PowerServiceOutcome
  {
    model.record(TarwinCall.powerSelectWakeSource, [resource, source, selected ? 1 : 0])
    return .done(first: 0, second: 0)
  }
  mutating func readWakeSourcePattern(resource: UInt64, source: UInt64, address: UInt64)
    -> PowerServiceOutcome
  {
    model.record(TarwinCall.powerReadWakeSourcePattern, [resource, source, address])
    write(address, bytes: PowerWakePattern.wireByteCount) { out in
      put64(1, out, 0)
      put64(12, out, 8)
      put64(6, out, 16)
      out[32] = 8; out[33] = 0; out[34] = 69; out[35] = 0; out[36] = 192; out[37] = 168
      out[160] = 0xff; out[161] = 0xff; out[162] = 0xf0; out[163] = 0
      out[164] = 0xff; out[165] = 0xff
    }
    return .done(first: 0, second: 0)
  }
  mutating func shutdown(resource: UInt64, kind: ShutdownKind) -> PowerServiceOutcome {
    model.record(TarwinCall.powerShutdown, [resource, kind == .powerOff ? 0 : 1])
    return .done(first: 3, second: 0)
  }
  mutating func sleep(resource: UInt64, mode: SleepMode) -> PowerServiceOutcome {
    model.record(TarwinCall.powerSleep, [resource, mode == .suspendToIdle ? 0 : 1])
    return model.sleepOutcome
  }

  mutating func publishInfo(
    resource: UInt64, percent: UInt32, state: UInt32, external: UInt32, lowPower: Bool,
    timeToEmpty: UInt64, timeToFull: UInt64, drawMilliwatts: UInt32, gpuThrottle: UInt32
  ) -> PowerServiceOutcome {
    model.record(
      TarwinCall.powerPublishInfo,
      [
        resource,
        UInt64(percent) | (UInt64(state) << 32),
        UInt64(external) | ((lowPower ? UInt64(1) : 0) << 32),
        timeToEmpty,
        timeToFull,
        UInt64(drawMilliwatts) | (UInt64(gpuThrottle) << 32),
      ])
    return .done(first: 0, second: 0)
  }

  mutating func energyAccounts(resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64)
    -> PowerServiceOutcome
  {
    model.record(TarwinCall.powerEnergyAccounts, [resource, 1, cursor, address, bytes])
    guard bytes >= UInt64(PowerEnergyAccount.byteCount) else {
      return .bufferTooSmall(UInt64(PowerEnergyAccount.byteCount))
    }
    write(address, bytes: PowerEnergyAccount.byteCount) { out in
      put64(0xA11, out, 0)
      put64(1_000, out, 8)
      put64(20, out, 16)
      put64(300, out, 24)
      put64(40, out, 32)
      put64(50, out, 40)
      put64(60, out, 48)
      put64(7, out, 56)
      put64(1, out, 64)
    }
    return .done(first: 1, second: 0)
  }
}

private struct PowerServiceGate: NativeGate {
  let isa: CallISA
  var provider: PowerServiceCalls<PowerServiceTestContext>

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: wholeUserRange,
        number: number, registers: registers, scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private func eachPowerService(
  _ body: (inout LibTessera<PowerServiceGate>, PowerServiceModel) throws -> Void
) throws {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let model = PowerServiceModel()
    var tessera = LibTessera(
      gate: PowerServiceGate(
        isa: isa, provider: PowerServiceCalls(context: PowerServiceTestContext(model: model))))
    try body(&tessera, model)
  }
}

@Test func powerServiceListingsAndPolicyCallsReachTheKernelDecoder() throws {
  try eachPowerService { tessera, model in
    let power = Handle(raw: 0x1040)
    var lockBytes = [UInt8](repeating: 0, count: PowerWakeLockRecord.byteCount)
    try lockBytes.withUnsafeMutableBytes { out in
      let page = try tessera.powerWakeLocks(power, cursor: 5, into: out)
      #expect(page.count == 1 && page.nextCursor == 77)
      let lock = try page.record(0)
      #expect(lock.id == 0x881 && lock.process == 0x882)
      #expect(lock.kind == .audio && lock.scope == .device(44) && lock.deadline == 999)
      #expect(string(lock.reason) == "paye")
    }
    #expect(model.words(TarwinCall.powerWakeLocks)?[1] == 1)
    #expect(model.words(TarwinCall.powerWakeLocks)?[2] == 5)

    try tessera.powerRevokeWakeLock(power, lock: 918)
    #expect(model.words(TarwinCall.powerRevokeWakeLock) == [power.raw, 918])

    let zone = try tessera.powerRegisterThermalZone(
      power, role: .skin, fairMillidegrees: 40_000, seriousMillidegrees: 70_000,
      criticalMillidegrees: 90_000, staleAfter: 55)
    #expect(zone == 918)
    #expect(model.words(TarwinCall.powerRegisterThermalZone)?[1] == PowerThermalZoneRole.skin.rawValue)
    #expect(model.words(TarwinCall.powerRegisterThermalZone)?[2] == 40_000)
    try tessera.powerRecordThermalSample(power, zone: zone, millidegrees: -250)
    #expect(model.words(TarwinCall.powerRecordThermalSample)?[2]
      == UInt64(bitPattern: Int64(Int32(-250))))
    try tessera.powerRemoveThermalZone(power, zone: zone)

    let thermal = try tessera.powerThermalState(power)
    #expect(thermal.band == .serious && thermal.complete)
    #expect(thermal.staleZoneCount == 3 && thermal.zoneCount == 4 && thermal.evaluatedAt == 12_345)

    try tessera.powerAllowPolling(power, process: 707, cpu: 3)
    #expect(model.words(TarwinCall.powerAllowPolling) == [power.raw, 707, 3])
    model.allowOutcome = .cpuTaken(808)
    do throws(TesseraError) {
      try tessera.powerAllowPolling(power, process: 707, cpu: 3)
      Issue.record("a taken polling CPU was accepted")
    } catch {
      #expect(error.code == .busy && error.detail == 808)
    }
    model.allowOutcome = .done(first: 0, second: 0)
    try tessera.powerWithdrawPolling(power, process: 707)
    try tessera.powerSetFrequencyCeiling(power, cluster: 2, hertz: 1_800_000_000)
    #expect(model.words(TarwinCall.powerSetFrequencyCeiling) == [power.raw, 2, 1_800_000_000])
  }
}

@Test func powerServiceWakeSourcesAndEnergyAccountsReachTheKernelDecoder() throws {
  try eachPowerService { tessera, model in
    let power = Handle(raw: 0x1041)
    var sourceBytes = [UInt8](repeating: 0, count: PowerWakeSourceRecord.byteCount)
    try sourceBytes.withUnsafeMutableBytes { out in
      let page = try tessera.powerWakeSources(power, into: out)
      #expect(page.count == 1 && page.nextCursor == 0)
      let source = try page.record(0)
      #expect(source.id == 0x911 && source.owner == 0x912 && source.device == 77)
      #expect(source.kind == .networkPattern && source.ownerEnabled && source.selected)
      #expect(source.patternOffset == 12 && source.patternBytes == 6)
    }

    let data: [UInt8] = [8, 0, 69, 0, 192, 168]
    let mask: [UInt8] = [0xff, 0xff, 0xf0, 0, 0xff, 0xff]
    let pattern = data.withUnsafeBytes { significant in
      mask.withUnsafeBytes { maskBytes in
        PowerWakePattern(offset: 12, data: significant, mask: maskBytes)
      }
    }
    #expect(pattern != nil)
    let id = try tessera.powerRegisterWakeSource(
      power, owner: 606, device: 77, kind: .networkPattern, pattern: pattern)
    #expect(id == 818)
    #expect(model.words(TarwinCall.powerRegisterWakeSource)?[3] == 2)
    #expect(model.words(TarwinCall.powerRegisterWakeSource)?[4] != 0)

    let read = try tessera.powerReadWakeSourcePattern(power, source: id)
    #expect(read == pattern)

    try tessera.powerUnregisterWakeSource(power, owner: 606, source: id)
    try tessera.powerSetWakeSourceEnabled(power, owner: 606, source: id, enabled: false)
    try tessera.powerSelectWakeSource(power, source: id, selected: true)
    #expect(model.words(TarwinCall.powerSelectWakeSource) == [power.raw, id, 1])

    #expect(try tessera.powerShutdown(power, kind: .restart) == .rollbackInProgress)
    #expect(model.words(TarwinCall.powerShutdown) == [power.raw, 1])

    var energyBytes = [UInt8](repeating: 0, count: PowerEnergyAccount.byteCount)
    try energyBytes.withUnsafeMutableBytes { out in
      let page = try tessera.powerEnergyAccounts(power, cursor: 9, into: out)
      #expect(page.count == 1 && page.nextCursor == 0)
      let account = try page.record(0)
      #expect(account.process == 0xA11)
      #expect(account.runtimeNanoseconds == 1_000 && account.unmodelledNanoseconds == 20)
      #expect(account.cpuMicrojoules == 300 && account.gpuMicrojoules == 40)
      #expect(account.displayMicrojoules == 50 && account.radioMicrojoules == 60)
      #expect(account.lostDriverReports == 7 && account.cpuAccountingUnavailable)
    }
    #expect(model.words(TarwinCall.powerEnergyAccounts)?[1] == 1)
    #expect(model.words(TarwinCall.powerEnergyAccounts)?[2] == 9)
  }
}

@Test func powerPublishInfoPacksTheBaselineForTheKernelDecoder() throws {
  try eachPowerService { tessera, model in
    let power = Handle(raw: 0x1044)
    let publication = PowerInfoPublication(
      batteryPercent: PowerInfo.noBattery, batteryState: .notCharging,
      externalPower: .mains, lowPowerMode: true,
      timeToEmpty: 0x1_0000_0001, timeToFull: 0xffff_ffff_ffff_fffe,
      powerDrawMilliwatts: 0xf000_0001, gpuThrottlePercent: 100)
    try tessera.powerPublishInfo(power, publication)
    #expect(
      model.words(TarwinCall.powerPublishInfo) == [
        power.raw,
        UInt64(PowerInfo.noBattery) | (UInt64(PowerBatteryState.notCharging.rawValue) << 32),
        UInt64(PowerExternalPower.mains.rawValue) | (UInt64(1) << 32),
        0x1_0000_0001,
        0xffff_ffff_ffff_fffe,
        UInt64(0xf000_0001) | (UInt64(100) << 32),
      ])
  }
}

@Test func powerSleepReachesTheKernelDecoderWithEveryOutcome() throws {
  try eachPowerService { tessera, model in
    let power = Handle(raw: 0x1043)
    let outcomes: [PowerSleepOutcome] = [
      .wakeInterrupt, .wakeTimer, .wakeNetworkPattern, .wakePolicyChange,
      .armingFailed, .deviceRefused, .platformRefused, .platformReturned, .recovering,
    ]
    for (index, outcome) in outcomes.enumerated() {
      model.sleepOutcome = .done(first: outcome.rawValue, second: 0)
      let mode: PowerSleepMode = index.isMultiple(of: 2) ? .suspendToIdle : .connectedStandby
      let reached = try tessera.powerSleep(power, mode: mode)
      #expect(reached == outcome)
      #expect(model.words(TarwinCall.powerSleep) == [power.raw, mode.rawValue])
    }

    model.sleepOutcome = .done(first: 9, second: 0)
    #expect(refusal { _ = try tessera.powerSleep(power, mode: .suspendToIdle) } == .badState)
    model.sleepOutcome = .busy
    #expect(refusal { _ = try tessera.powerSleep(power, mode: .connectedStandby) } == .busy)
    model.sleepOutcome = .unsupported
    #expect(refusal { _ = try tessera.powerSleep(power, mode: .connectedStandby) } == .unsupported)
  }
}

@Test func powerServiceRejectsMalformedLocalArgumentsBeforeEntry() throws {
  try eachPowerService { tessera, model in
    let power = Handle(raw: 0x1042)
    let before = model.calls.count
    #expect(refusal { _ = try tessera.powerRevokeWakeLock(power, lock: 0) } == .invalidArgument)
    #expect(refusal {
      _ = try tessera.powerRegisterThermalZone(
        power, role: .platform, fairMillidegrees: 3, seriousMillidegrees: 3,
        criticalMillidegrees: 4, staleAfter: 1)
    } == .invalidArgument)
    #expect(refusal { try tessera.powerRemoveThermalZone(power, zone: 0) } == .invalidArgument)
    #expect(refusal { try tessera.powerAllowPolling(power, process: 0, cpu: 1) } == .invalidArgument)
    #expect(refusal {
      _ = try tessera.powerRegisterWakeSource(power, owner: 1, device: 0, kind: .interrupt)
    } == .invalidArgument)
    #expect(refusal {
      _ = try tessera.powerRegisterWakeSource(power, owner: 1, device: 1, kind: .networkPattern)
    } == .invalidArgument)
    #expect(refusal { try tessera.powerSelectWakeSource(power, source: 0, selected: true) }
      == .invalidArgument)
    var publication = PowerInfoPublication(
      batteryPercent: 50, batteryState: .discharging, externalPower: .usb,
      lowPowerMode: false, timeToEmpty: 1, timeToFull: 2,
      powerDrawMilliwatts: 3, gpuThrottlePercent: 4)
    publication.batteryPercent = 101
    #expect(refusal { try tessera.powerPublishInfo(power, publication) }
      == .invalidArgument)
    publication.batteryPercent = 50
    publication.gpuThrottlePercent = 101
    #expect(refusal { try tessera.powerPublishInfo(power, publication) }
      == .invalidArgument)
    #expect(model.calls.count == before)
  }
}

@Test func powerServiceWireRecordsRejectMalformedKernelBytes() {
  var lock = [UInt8](repeating: 0, count: PowerWakeLockRecord.byteCount)
  lock.withUnsafeMutableBytes { bytes in
    put32(UInt32(TarwinPower.WakeLockKind.audio.rawValue), bytes, 16)
    put64(.max, bytes, 40)
  }
  lock.withUnsafeBytes { bytes in
    #expect(refusal { _ = try PowerWakeLockRecord(wire: bytes) } == .badState)
  }

  var source = [UInt8](repeating: 0, count: PowerWakeSourceRecord.byteCount)
  source.withUnsafeMutableBytes { bytes in
    put32(0, bytes, 24)
    put64(1, bytes, 32)
  }
  source.withUnsafeBytes { bytes in
    #expect(refusal { _ = try PowerWakeSourceRecord(wire: bytes) } == .badState)
  }

  var energy = [UInt8](repeating: 0, count: PowerEnergyAccount.byteCount)
  energy.withUnsafeMutableBytes { bytes in put64(2, bytes, 64) }
  energy.withUnsafeBytes { bytes in
    #expect(refusal { _ = try PowerEnergyAccount(wire: bytes) } == .badState)
  }
}
