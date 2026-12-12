import TarwinArchRv64
import Testing

private struct CppcFirmware {
  var available = true
  var responses: [UInt32: RvSBIReturn] = [:]
  var writeError: Int64 = 0
  var readHighValue: Int64 = 0
  var probes: [UInt32] = []
  var calls: [(function: UInt32, a0: UInt64, a1: UInt64)] = []
}

private struct CppcTransport: Rv64SBITransport {
  var firmware: CppcFirmware

  mutating func probeExtension(_ extensionID: UInt32) -> Bool {
    firmware.probes.append(extensionID)
    return extensionID == Rv64CppcABI.extensionID && firmware.available
  }

  mutating func call(
    extensionID: UInt32, functionID: UInt32, arguments: Rv64SBIArguments
  ) -> RvSBIReturn {
    firmware.calls.append((functionID, arguments.a0, arguments.a1))
    guard extensionID == Rv64CppcABI.extensionID else {
      return RvSBIReturn(error: -2, value: 0)
    }
    switch functionID {
    case Rv64CppcABI.probeFunction:
      return firmware.responses[UInt32(arguments.a0)] ?? RvSBIReturn(error: 0, value: 0)
    case Rv64CppcABI.readFunction:
      return firmware.responses[0x1000_0000 | UInt32(arguments.a0)]
        ?? RvSBIReturn(error: -2, value: 0)
    case Rv64CppcABI.readHighFunction:
      return RvSBIReturn(error: 0, value: firmware.readHighValue)
    case Rv64CppcABI.writeFunction:
      return RvSBIReturn(error: firmware.writeError, value: 0)
    default:
      return RvSBIReturn(error: -2, value: 0)
    }
  }
}

private func evidence(
  _ register: Rv64CppcRegister,
  width: UInt64 = 32
) throws -> Rv64CppcRegisterEvidence {
  try #require(Rv64CppcRegisterEvidence(register: register, probedWidth: width))
}

@Test func cppcRegisterIdentifiersAndAttributesAreTheArchitecturalTable() throws {
  #expect(Rv64CppcABI.extensionID == 0x4350_5043)
  #expect(Rv64CppcABI.probeFunction == 0)
  #expect(Rv64CppcABI.readFunction == 1)
  #expect(Rv64CppcABI.readHighFunction == 2)
  #expect(Rv64CppcABI.writeFunction == 3)

  #expect(Rv64CppcRegisterID(rawValue: 0) != nil)
  #expect(Rv64CppcRegisterID(rawValue: 0x14) != nil)
  #expect(Rv64CppcRegisterID(rawValue: 0x15) == nil)
  #expect(Rv64CppcRegisterID(rawValue: 0x8000_0000) != nil)
  #expect(Rv64CppcRegisterID(rawValue: 0x8000_0001) == nil)

  #expect(Rv64CppcRegister.desiredPerformance.id.rawValue == 5)
  #expect(Rv64CppcRegister.maximumPerformance.id.rawValue == 7)
  #expect(Rv64CppcRegister.referencePerformanceCounter.id.rawValue == 11)
  #expect(Rv64CppcRegister.transitionLatency.id.rawValue == 0x8000_0000)
  #expect(Rv64CppcRegister.desiredPerformance.writable)
  #expect(Rv64CppcRegister.performanceLimited.writable)
  #expect(!Rv64CppcRegister.referencePerformanceCounter.writable)
  #expect(!Rv64CppcRegister.transitionLatency.writable)
  #expect(Rv64CppcRegister.counterWraparoundTime.permits64BitWidth)
  #expect(Rv64CppcRegister.referencePerformanceCounter.permits64BitWidth)
  #expect(Rv64CppcRegister.deliveredPerformanceCounter.permits64BitWidth)
  #expect(!Rv64CppcRegister.desiredPerformance.permits64BitWidth)

  let desired = try evidence(.desiredPerformance)
  #expect(desired.bitWidth == 32)
  #expect(desired.valueLimit == 0xffff_ffff)
  #expect(desired.accepts(value: 0xffff_ffff))
  #expect(!desired.accepts(value: 0x1_0000_0000))
  #expect(Rv64CppcRegisterEvidence(register: .desiredPerformance, probedWidth: 64) == nil)
  #expect(Rv64CppcRegisterEvidence(register: .desiredPerformance, probedWidth: 0) == nil)
  #expect(Rv64CppcRegisterEvidence(register: .referencePerformanceCounter, probedWidth: 64) != nil)
  #expect(Rv64CppcRegisterEvidence(register: .referencePerformanceCounter, probedWidth: 33) == nil)
}

@Test func cppcProbeUsesPositiveWidthEvidenceAndExactErrorContract() throws {
  var machine = CppcTransport(firmware: CppcFirmware(responses: [
    5: RvSBIReturn(error: 0, value: 32)
  ]))
  switch rv64ProbeCppcRegister(.desiredPerformance, machine: &machine) {
  case .implemented(let probed):
    #expect(probed.register == .desiredPerformance && probed.bitWidth == 32)
  default:
    Issue.record("implemented CPPC probe was not decoded")
  }
  #expect(machine.firmware.calls.count == 1)
  #expect(machine.firmware.calls[0].function == Rv64CppcABI.probeFunction)
  #expect(machine.firmware.calls[0].a0 == 5)

  #expect(rv64ProbeCppcRegister(.minimumPerformance, machine: &machine) == .absent)

  machine.firmware.responses[6] = RvSBIReturn(error: 0, value: 64)
  #expect(rv64ProbeCppcRegister(.minimumPerformance, machine: &machine)
    == .malformed(RvSBIReturn(error: 0, value: 64)))
  machine.firmware.responses[11] = RvSBIReturn(error: 0, value: 64)
  #expect(rv64ProbeCppcRegister(.referencePerformanceCounter, machine: &machine)
    == .implemented(try evidence(.referencePerformanceCounter, width: 64)))

  machine.firmware.responses[7] = RvSBIReturn(error: -3, value: 0)
  #expect(rv64ProbeCppcRegister(.maximumPerformance, machine: &machine) == .failure(.invalidParameter))
  machine.firmware.responses[8] = RvSBIReturn(error: -4, value: 0)
  #expect(
    rv64ProbeCppcRegister(.performanceReductionTolerance, machine: &machine)
      == .malformed(RvSBIReturn(error: -4, value: 0)))

  machine.firmware.available = false
  let calls = machine.firmware.calls.count
  #expect(rv64ProbeCppcRegister(.desiredPerformance, machine: &machine) == .extensionUnavailable)
  #expect(machine.firmware.calls.count == calls)
}

@Test func cppcReadPreservesExactWidthAndErrorEvidence() throws {
  let reference = try evidence(.referencePerformanceCounter, width: 64)
  var machine = CppcTransport(firmware: CppcFirmware(responses: [
    0x1000_0000 | 11: RvSBIReturn(error: 0, value: Int64(bitPattern: 0xffff_ffff_ffff_fffe))
  ]))
  switch rv64ReadCppcRegister(reference, machine: &machine) {
  case .value(let value):
    #expect(value.rawValue == 0xffff_ffff_ffff_fffe)
    #expect(value.value == 0xffff_ffff_ffff_fffe)
    #expect(!value.hasOutOfWidthBits)
  default:
    Issue.record("64-bit CPPC counter read was not decoded")
  }
  #expect(machine.firmware.calls[0].function == Rv64CppcABI.readFunction)
  #expect(machine.firmware.calls[0].a0 == 11)

  let desired = try evidence(.desiredPerformance)
  machine.firmware.responses[0x1000_0000 | 5] = RvSBIReturn(
    error: 0, value: Int64(bitPattern: 0x1_0000_0007))
  switch rv64ReadCppcRegister(desired, machine: &machine) {
  case .value(let value):
    #expect(value.rawValue == 0x1_0000_0007)
    #expect(value.value == 7)
    #expect(value.hasOutOfWidthBits)
  default:
    Issue.record("32-bit CPPC read was not decoded")
  }

  machine.firmware.responses[0x1000_0000 | 6] = RvSBIReturn(error: -4, value: 0)
  #expect(rv64ReadCppcRegister(try evidence(.minimumPerformance), machine: &machine) == .failure(.denied))
  machine.firmware.responses[0x1000_0000 | 7] = RvSBIReturn(error: -6, value: 0)
  #expect(
    rv64ReadCppcRegister(try evidence(.maximumPerformance), machine: &machine)
      == .malformed(RvSBIReturn(error: -6, value: 0)))

  // Positive evidence carries the static extension-presence proof: a read
  // does not turn extension unavailability into a second discovery round or
  // suppress the one CPPC ECALL its evidence authorizes.
  machine.firmware.available = false
  machine.firmware.calls.removeAll()
  machine.firmware.probes.removeAll()
  machine.firmware.responses[0x1000_0000 | 5] = RvSBIReturn(error: 0, value: 9)
  #expect(
    rv64ReadCppcRegister(desired, machine: &machine)
      == .value(Rv64CppcRegisterValue(evidence: desired, rawValue: 9)))
  #expect(machine.firmware.probes.isEmpty)
  #expect(machine.firmware.calls.map { $0.function } == [Rv64CppcABI.readFunction])
}

@Test func cppcReadHighMustBeExactlyZeroOnRv64() throws {
  let desired = try evidence(.desiredPerformance)
  var machine = CppcTransport(firmware: CppcFirmware())
  #expect(
    rv64ReadCppcRegisterHigh(desired, machine: &machine)
      == .value(Rv64CppcRegisterValue(evidence: desired, rawValue: 0)))
  #expect(machine.firmware.calls[0].function == Rv64CppcABI.readHighFunction)

  machine.firmware.readHighValue = 1
  #expect(
    rv64ReadCppcRegisterHigh(desired, machine: &machine)
      == .malformed(RvSBIReturn(error: 0, value: 1)))
}

@Test func cppcWriteIsEvidenceGatedAndNeverTruncatesAValue() throws {
  let desired = try evidence(.desiredPerformance)
  var machine = CppcTransport(firmware: CppcFirmware())
  #expect(rv64WriteCppcRegister(0x1234, to: desired, machine: &machine) == .written)
  #expect(machine.firmware.calls.count == 1)
  #expect(machine.firmware.calls[0].function == Rv64CppcABI.writeFunction)
  #expect(machine.firmware.calls[0].a0 == 5)
  #expect(machine.firmware.calls[0].a1 == 0x1234)

  let calls = machine.firmware.calls.count
  #expect(rv64WriteCppcRegister(0x1_0000_0000, to: desired, machine: &machine) == .valueExceedsWidth)
  #expect(machine.firmware.calls.count == calls)
  #expect(
    rv64WriteCppcRegister(
      1, to: try evidence(.referencePerformanceCounter), machine: &machine) == .readOnly)
  #expect(machine.firmware.calls.count == calls)

  let counter = try evidence(.deliveredPerformanceCounter, width: 64)
  #expect(rv64WriteCppcRegister(.max, to: counter, machine: &machine) == .readOnly)

  machine.firmware.writeError = -4
  #expect(rv64WriteCppcRegister(2, to: desired, machine: &machine) == .failure(.denied))
  machine.firmware.writeError = -14
  #expect(
    rv64WriteCppcRegister(2, to: desired, machine: &machine)
      == .malformed(RvSBIReturn(error: -14, value: 0)))

  machine.firmware.writeError = 0
  machine.firmware.available = false
  machine.firmware.calls.removeAll()
  machine.firmware.probes.removeAll()
  #expect(rv64WriteCppcRegister(2, to: desired, machine: &machine) == .written)
  #expect(machine.firmware.probes.isEmpty)
  #expect(machine.firmware.calls.map { $0.function } == [Rv64CppcABI.writeFunction])
}

@Test func cppcProbeAndWriteUsesOnlyFreshPositiveEvidence() throws {
  var machine = CppcTransport(firmware: CppcFirmware(responses: [
    5: RvSBIReturn(error: 0, value: 32)
  ]))
  #expect(rv64ProbeAndWriteCppcRegister(0x44, to: .desiredPerformance, machine: &machine) == .written)
  #expect(machine.firmware.calls.map { $0.function } == [
    Rv64CppcABI.probeFunction,
    Rv64CppcABI.writeFunction,
  ])

  machine.firmware.calls.removeAll()
  #expect(rv64ProbeAndWriteCppcRegister(1, to: .minimumPerformance, machine: &machine) == .absent)
  #expect(machine.firmware.calls.map { $0.function } == [Rv64CppcABI.probeFunction])

  machine.firmware.calls.removeAll()
  machine.firmware.responses[7] = RvSBIReturn(error: 0, value: 64)
  #expect(
    rv64ProbeAndWriteCppcRegister(1, to: .maximumPerformance, machine: &machine)
      == .malformed(RvSBIReturn(error: 0, value: 64)))
  #expect(machine.firmware.calls.map { $0.function } == [Rv64CppcABI.probeFunction])

  machine.firmware.calls.removeAll()
  machine.firmware.probes.removeAll()
  machine.firmware.available = false
  #expect(
    rv64ProbeAndWriteCppcRegister(1, to: .desiredPerformance, machine: &machine)
      == .extensionUnavailable)
  #expect(machine.firmware.calls.isEmpty)
  #expect(machine.firmware.probes == [Rv64CppcABI.extensionID])
}
