import TarwinBoot
import Testing

private enum InitSipiEvent: Equatable {
  case send(UInt64)
  case wait(UInt64)
}

private func initSipiRequest(hardwareID: UInt64 = 22) -> CPUStartupRequest {
  CPUStartupRequest(inventoryIndex: 1, hardwareID: hardwareID, acpiUID: 22)
}

@Test func initSipiSipiIssuesTheArchitecturalSequenceWithExactSeparation() {
  var events: [InitSipiEvent] = []
  let result = X64InitSipiSipiTransaction.start(
    request: initSipiRequest(), trampolinePhysical: 0x8000,
    send: { events.append(.send($0)) },
    wait: { events.append(.wait($0)) })

  guard case .success(let commands) = result else {
    Issue.record("valid INIT-SIPI-SIPI start was refused")
    return
  }
  let destination = UInt64(22) << 32
  let initLow = UInt64(5) << 8 | 1 << 14 | 1 << 15
  let startupLow = UInt64(8) | UInt64(6) << 8
  #expect(commands.initCommand == destination | initLow)
  #expect(commands.startupCommand == destination | startupLow)
  #expect(commands.startupVector == 8)
  #expect(events == [
    .send(commands.initCommand),
    .wait(X64InitSipiSipiTransaction.initWaitNanoseconds),
    .send(commands.startupCommand),
    .wait(X64InitSipiSipiTransaction.startupWaitNanoseconds),
    .send(commands.startupCommand),
  ])
}

@Test func initSipiSipiUsesTheWholeLowMemoryPageWindow() {
  #expect(X64InitSipiSipiTransaction.commands(
    for: initSipiRequest(), trampolinePhysical: 0xff000
  ).map { $0.startupVector } == .success(255))
  #expect(X64InitSipiSipiTransaction.commands(
    for: initSipiRequest(), trampolinePhysical: 0x1000
  ).map { $0.startupVector } == .success(1))
}

@Test func initSipiSipiRefusesMalformedTargetsAndPagesBeforeAnyWrite() {
  var events: [InitSipiEvent] = []
  func start(
    hardwareID: UInt64 = 22, trampoline: UInt64 = 0x8000
  ) -> Result<X64InitSipiSipiCommands, X64InitSipiSipiStartFailure> {
    X64InitSipiSipiTransaction.start(
      request: initSipiRequest(hardwareID: hardwareID), trampolinePhysical: trampoline,
      send: { events.append(.send($0)) },
      wait: { events.append(.wait($0)) })
  }

  #expect(
    start(hardwareID: UInt64(UInt32.max))
      == .failure(.targetHardwareIDNotAPICID(hardwareID: UInt64(UInt32.max))))
  #expect(
    start(hardwareID: UInt64(UInt32.max) + 1)
      == .failure(.targetHardwareIDNotAPICID(hardwareID: UInt64(UInt32.max) + 1)))
  #expect(start(trampoline: 0) == .failure(.malformedTrampolinePage(address: 0)))
  #expect(start(trampoline: 0x1800) == .failure(.malformedTrampolinePage(address: 0x1800)))
  #expect(start(trampoline: 1 << 20) == .failure(.malformedTrampolinePage(address: 1 << 20)))
  #expect(events.isEmpty)
}
