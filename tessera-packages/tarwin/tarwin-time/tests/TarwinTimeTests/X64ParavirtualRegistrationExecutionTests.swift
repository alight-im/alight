import TarwinTime
import Testing

private let executionHostFeatures = ParavirtualHypervisor(
  tarwin: true, clock: true, stealTime: true, kick: false, yield: false,
  stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)

/// A small independent KVM-compatible MSR endpoint. It applies the placement
/// contract when a write reaches it, retains only successfully written MSR
/// state and faults a read of an MSR it does not implement.
private final class ParavirtualMSREndpoint {
  private(set) var writes: [(UInt32, UInt64)] = []
  private(set) var reads: [UInt32] = []
  private var values: [UInt32: UInt64] = [:]
  var refuseWriteMSR: UInt32?
  var readbackOverride: UInt64?
  var unreadable = false

  private func accepts(_ msr: UInt32, _ value: UInt64, physicalBits: UInt8) -> Bool {
    let enabled = value & 1 != 0
    let address = value & ~1
    guard physicalBits < 64, address >> UInt64(physicalBits) == 0 else { return false }
    switch msr {
    case ParavirtualGuestABI.x64SystemTimeMSR:
      return address & 3 == 0
        && (!enabled || address & 0xfff <= 4096 - UInt64(ParavirtualClock.recordSize))
    case ParavirtualGuestABI.x64WallClockMSR:
      return value & 3 == 0 && value & 0xfff <= 4096 - UInt64(ParavirtualWallClock.recordSize)
    case ParavirtualGuestABI.x64StealTimeMSR:
      return address & 63 == 0
    default:
      return false
    }
  }

  func write(_ msr: UInt32, _ value: UInt64) -> Bool {
    guard msr != refuseWriteMSR, accepts(msr, value, physicalBits: 48) else { return false }
    writes.append((msr, value))
    values[msr] = value
    return true
  }

  func read(_ msr: UInt32) -> UInt64? {
    reads.append(msr)
    guard !unreadable else { return nil }
    if let override = readbackOverride { return override }
    return values[msr]
  }
}

@Suite struct X64ParavirtualRegistrationExecutionTests {
  @Test func completeClockRegistrationPublishesWallTimeBeforeSystemRegistration() throws {
    let plan = try #require(
      X64ParavirtualRegistration.clock(
        wallClockAddress: 0x3000, systemTimeAddress: 0x3100, physicalBits: 48,
        hypervisor: executionHostFeatures))
    let endpoint = ParavirtualMSREndpoint()
    let outcome = X64ParavirtualRegistrationExecution.invokeClock(
      plan, writeMSR: endpoint.write, readMSR: endpoint.read)

    #expect(outcome == .completed)
    #expect(
      endpoint.writes.map { $0.0 } == [
        ParavirtualGuestABI.x64WallClockMSR,
        ParavirtualGuestABI.x64SystemTimeMSR,
      ])
    #expect(endpoint.writes.map { $0.1 } == [0x3000, 0x3100 | 1])
    #expect(endpoint.reads == [ParavirtualGuestABI.x64SystemTimeMSR])
  }

  @Test func clockWriteFailuresStopAtTheirExactStage() throws {
    let plan = try #require(
      X64ParavirtualRegistration.clock(
        wallClockAddress: 0x3000, systemTimeAddress: 0x3100, physicalBits: 48,
        hypervisor: executionHostFeatures))

    let wallRefused = ParavirtualMSREndpoint()
    wallRefused.refuseWriteMSR = ParavirtualGuestABI.x64WallClockMSR
    #expect(
      X64ParavirtualRegistrationExecution.invokeClock(
        plan, writeMSR: wallRefused.write, readMSR: wallRefused.read)
        == .wallClockWriteRefused)
    #expect(wallRefused.writes.isEmpty)
    #expect(wallRefused.reads.isEmpty)

    let systemRefused = ParavirtualMSREndpoint()
    systemRefused.refuseWriteMSR = ParavirtualGuestABI.x64SystemTimeMSR
    #expect(
      X64ParavirtualRegistrationExecution.invokeClock(
        plan, writeMSR: systemRefused.write, readMSR: systemRefused.read)
        == .systemTimeWriteRefused)
    // The wall publication is the one mutation that did complete; execution
    // stops before a system-time retry or a meaningless readback.
    #expect(systemRefused.writes.map { $0.0 } == [ParavirtualGuestABI.x64WallClockMSR])
    #expect(systemRefused.reads.isEmpty)
  }

  @Test func clockReadbackUncertaintyAndMismatchAreExact() throws {
    let plan = try #require(
      X64ParavirtualRegistration.clock(
        wallClockAddress: 0x3000, systemTimeAddress: 0x3100, physicalBits: 48,
        hypervisor: executionHostFeatures))

    let unreadable = ParavirtualMSREndpoint()
    unreadable.unreadable = true
    #expect(
      X64ParavirtualRegistrationExecution.invokeClock(
        plan, writeMSR: unreadable.write, readMSR: unreadable.read)
        == .systemTimeReadbackUnavailable)

    let mismatched = ParavirtualMSREndpoint()
    mismatched.readbackOverride = 0x3100
    #expect(
      X64ParavirtualRegistrationExecution.invokeClock(
        plan, writeMSR: mismatched.write, readMSR: mismatched.read)
        == .systemTimeReadbackMismatch(0x3100))
  }

  @Test func secondarySystemTimeRegistrationNeverRewritesTheGlobalWallClock() throws {
    let plan = try #require(
      X64ParavirtualRegistration.systemTime(
        address: 0x5200, physicalBits: 48, hypervisor: executionHostFeatures))
    let endpoint = ParavirtualMSREndpoint()
    let outcome = X64ParavirtualRegistrationExecution.invokeSystemTime(
      plan, writeMSR: endpoint.write, readMSR: endpoint.read)

    #expect(outcome == .completed)
    #expect(endpoint.writes.map { $0.0 } == [ParavirtualGuestABI.x64SystemTimeMSR])
    #expect(endpoint.writes.map { $0.1 } == [0x5200 | 1])
    #expect(!endpoint.writes.contains { $0.0 == ParavirtualGuestABI.x64WallClockMSR })
  }

  @Test func malformedOrEvidencelessSecondarySystemTimeHasNoPlan() {
    #expect(
      X64ParavirtualRegistration.systemTime(
        address: 0x5202, physicalBits: 48, hypervisor: executionHostFeatures) == nil)
    let noClock = ParavirtualHypervisor(
      tarwin: true, clock: false, stealTime: true, kick: false, yield: false,
      featureBase: ParavirtualGuestABI.x64CompatibleBase)
    #expect(
      X64ParavirtualRegistration.systemTime(
        address: 0x5200, physicalBits: 48, hypervisor: noClock) == nil)
  }

  @Test func stealTimeExecutionUsesExactWriteAndReadbackEvidence() throws {
    let plan = try #require(
      X64ParavirtualRegistration.stealTime(
        address: 0x6000, physicalBits: 48, hypervisor: executionHostFeatures))
    let endpoint = ParavirtualMSREndpoint()
    #expect(
      X64ParavirtualRegistrationExecution.invokeStealTime(
        plan, writeMSR: endpoint.write, readMSR: endpoint.read) == .completed)
    #expect(endpoint.writes.map { $0.1 } == [0x6000 | 1])
    #expect(endpoint.reads == [ParavirtualGuestABI.x64StealTimeMSR])

    let mismatched = ParavirtualMSREndpoint()
    mismatched.readbackOverride = 0x6000
    #expect(
      X64ParavirtualRegistrationExecution.invokeStealTime(
        plan, writeMSR: mismatched.write, readMSR: mismatched.read)
        == .readbackMismatch(0x6000))

    let writeRefused = ParavirtualMSREndpoint()
    writeRefused.refuseWriteMSR = ParavirtualGuestABI.x64StealTimeMSR
    #expect(
      X64ParavirtualRegistrationExecution.invokeStealTime(
        plan, writeMSR: writeRefused.write, readMSR: writeRefused.read) == .writeRefused)
    #expect(writeRefused.reads.isEmpty)
  }
}
