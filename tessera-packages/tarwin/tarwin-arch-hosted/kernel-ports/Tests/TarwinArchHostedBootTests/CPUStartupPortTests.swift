import Darwin
import TarwinArchHostedMachine
import TarwinBoot
import XCTest

@testable import TarwinArchHostedBoot

/// tarwin-boot's production ACPI inventory, startup controller and
/// security-first secondary drive running over the hosted machine's real
/// start firmware and entry state.
final class CPUStartupPortTests: XCTestCase {
  private let tablesAt: UInt64 = 0x0000_0008_0010_0000
  private let entry: UInt64 = 0xFFFF_8000_0020_0000

  private func range(_ base: UInt64, _ bytes: UInt64) throws -> HostedFirmwareRange {
    try XCTUnwrap(HostedFirmwareRange(base: base, byteCount: bytes))
  }

  private func board(bootCPU: Int) throws -> HostedFirmwareDescription {
    try HostedFirmwareDescription(
      model: "Hosted startup validation",
      memory: [range(0x0000_0008_0000_0000, 2 * 1024 * 1024 * 1024)],
      reserved: [range(tablesAt, 1 << 20)],
      bootCPU: bootCPU)
  }

  private func machine(
    cpus: Int, bootCPU: Int, latency: UInt64 = 0
  ) throws -> (HostedMachine, HostedACPITables) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, counter: .host))
    XCTAssertTrue(machine.installStartFirmware(HostedCPUStartFirmware(startLatency: latency)))
    let tables = try XCTUnwrap(machine.acpiTables(try board(bootCPU: bootCPU), at: tablesAt))
    return (machine, tables)
  }

  /// Run `body` with the production ACPI inventory and startup controller
  /// whose unsafe buffers remain pinned for the whole use.
  private func withStartupController<R>(
    cpus: Int,
    tables: HostedACPITables,
    bootHardwareID: UInt64,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ body: (
      UnsafeBufferPointer<FirmwareProcessor>, inout CPUStartupController
    ) throws -> R
  ) rethrows -> R? {
    var processors = [FirmwareProcessor](repeating: .empty, count: cpus)
    var states = [UInt8](repeating: 0, count: cpus)
    return try processors.withUnsafeMutableBufferPointer { processorStorage in
      try states.withUnsafeMutableBufferPointer { stateStorage in
        let discovered = admitHostedACPIProcessors(
          tables, family: .arm64, into: processorStorage)
        guard case .success(let evidence) = discovered else {
          XCTFail("hosted ACPI inventory did not admit: \(discovered)", file: file, line: line)
          return nil
        }
        XCTAssertEqual(evidence.processorCount, cpus, file: file, line: line)
        let inventory = UnsafeBufferPointer(
          start: processorStorage.baseAddress, count: evidence.processorCount)
        var controller: CPUStartupController
        switch CPUStartupController.admit(
          family: .arm64, transport: .psciCPUOn,
          processors: inventory, states: stateStorage, bootHardwareID: bootHardwareID)
        {
        case .success(let admitted):
          controller = admitted
        case .failure(let failure):
          XCTFail("hosted startup controller did not admit: \(failure)", file: file, line: line)
          return nil
        }
        return try body(inventory, &controller)
      }
    }
  }

  func testProductionDriveStartsEverySecondaryThroughFirmwareACPIAndPSCI() throws {
    let cpuCount = 6
    let bootCPU = 2
    let (machine, tables) = try self.machine(cpus: cpuCount, bootCPU: bootCPU, latency: 20)
    var publishedCount = 0
    var publicationRows: [PublishedCPU] = []
    var driveReport: SecondaryCPUStartupDriveReport?
    var facts: [HostedCPUStartupEntryFacts] = []

    let expectedHardwareIDs = [bootCPU] + (0..<cpuCount).filter { $0 != bootCPU }

    let completed: Bool? = try withStartupController(
      cpus: cpuCount, tables: tables, bootHardwareID: UInt64(bootCPU)
    ) { inventory, controller in
      XCTAssertEqual(inventory.map(\.hardwareID), expectedHardwareIDs.map(UInt64.init))
      XCTAssertEqual(inventory.map(\.acpiUID), expectedHardwareIDs.map { Optional(UInt32($0)) })
      let port = try XCTUnwrap(
        HostedCPUStartupPort(
          machine: machine, entryAddress: entry, processorCount: inventory.count))
      let driven = machine.run(cpu: bootCPU) {
        port.driveStartup(controller: &controller)
      }
      switch try XCTUnwrap(driven) {
      case .success(let report):
        driveReport = report
      case .failure(let failure):
        XCTFail("production startup drive failed: \(failure)")
        return false
      }

      var publication = [PublishedCPU](
        repeating: PublishedCPU(inventoryIndex: 0, hardwareID: 0, acpiUID: nil, role: .boot),
        count: inventory.count)
      switch publication.withUnsafeMutableBufferPointer({ buffer in
        controller.publishKernelEnteredCPUs(into: buffer)
      }) {
      case .success(let count):
        publishedCount = count
        publicationRows = publication
      case .failure(let failure):
        XCTFail("entered CPUs did not publish: \(failure)")
        return false
      }
      facts = (1..<inventory.count).compactMap { port.entryFacts(forInventoryIndex: $0) }
      return true
    }

    XCTAssertEqual(completed, true)
    XCTAssertEqual(driveReport?.enteredSecondaryCount, cpuCount - 1)
    XCTAssertGreaterThanOrEqual(driveReport?.probeCount ?? 0, UInt64(cpuCount - 1))
    XCTAssertEqual(publishedCount, cpuCount)
    XCTAssertEqual(publicationRows.map(\.hardwareID), expectedHardwareIDs.map(UInt64.init))
    XCTAssertEqual(
      publicationRows.map(\.role), [.boot] + Array(repeating: .secondary, count: cpuCount - 1))
    XCTAssertEqual(facts.count, cpuCount - 1)
    for fact in facts {
      XCTAssertTrue(fact.interruptsMasked)
      XCTAssertTrue(fact.perCPUBaseZero)
      XCTAssertTrue(fact.executionControlsClear)
      XCTAssertTrue(fact.securityControlsInstalled)
    }
    machine.joinStartedCPUs()
    for cpu in 0..<cpuCount where cpu != bootCPU {
      XCTAssertEqual(machine.cpuStartCount(cpu: cpu), 1)
      XCTAssertEqual(machine.cpuPowerState(cpu), .off, "the validation entry returns after publishing")
    }
    XCTAssertEqual(machine.cpuStartCount(cpu: bootCPU), 0)
  }

  func testFirmwareRefusalIsTerminalEvidenceAndStartsNoProcessor() throws {
    let cpuCount = 4
    let bootCPU = 1
    let (machine, tables) = try self.machine(cpus: cpuCount, bootCPU: bootCPU)
    // Inventory order is boot first, then CPU zero; that first secondary is
    // the one firmware is told to deny.
    XCTAssertTrue(machine.setCPUStartFault(.denied, cpu: 0))
    var terminal: SecondaryCPUStartupDriveFailure<HostedCPUStartupIssueFailure>?

    let completed: Bool? = try withStartupController(
      cpus: cpuCount, tables: tables, bootHardwareID: UInt64(bootCPU)
    ) { inventory, controller in
      let port = try XCTUnwrap(
        HostedCPUStartupPort(
          machine: machine, entryAddress: entry + 0x100, processorCount: inventory.count))
      let driven = machine.run(cpu: bootCPU) {
        port.driveStartup(controller: &controller)
      }
      switch try XCTUnwrap(driven) {
      case .success(let report):
        XCTFail("a denied firmware start completed: \(report)")
        return false
      case .failure(let failure):
        terminal = failure
        return true
      }
    }

    XCTAssertEqual(completed, true)
    guard case .startupIssueFailure(let inventoryIndex, let hardwareID, let issue)? = terminal
    else { return XCTFail("the refusal did not name the startup issue: \(String(describing: terminal))") }
    XCTAssertEqual(inventoryIndex, 1)
    XCTAssertEqual(hardwareID, 0)
    XCTAssertEqual(issue, .transaction(.firmwareRefusal(.denied)))
    machine.joinStartedCPUs()
    for cpu in 0..<cpuCount { XCTAssertEqual(machine.cpuStartCount(cpu: cpu), 0) }
  }

  func testProductionPSCIValidationPrecedesTheHostedDoorbell() throws {
    let (machine, _) = try self.machine(cpus: 3, bootCPU: 0)
    let port = try XCTUnwrap(
      HostedCPUStartupPort(machine: machine, entryAddress: entry, processorCount: 3))

    let malformedMPIDR = CPUStartupRequest(
      inventoryIndex: 1, hardwareID: UInt64(1) << 40, acpiUID: 1)
    let malformedResult = machine.run(cpu: 0) { port.issue(malformedMPIDR) }
    guard case .failure(.transaction(.targetHardwareIDNotMPIDR(hardwareID: UInt64(1) << 40))) = malformedResult
    else {
      return XCTFail(
        "an unencodable MPIDR must be refused before firmware is invoked: \(malformedResult)")
    }

    let unknownProcessor = CPUStartupRequest(inventoryIndex: 1, hardwareID: 3, acpiUID: 1)
    let unknownResult = machine.run(cpu: 0) { port.issue(unknownProcessor) }
    guard case .failure(.transaction(.firmwareRefusal(.invalidParameters))) = unknownResult
    else {
      return XCTFail(
        "an encodable target outside the machine is firmware's invalid-parameters answer: \(unknownResult)")
    }

    machine.joinStartedCPUs()
    for cpu in 0..<3 { XCTAssertEqual(machine.cpuStartCount(cpu: cpu), 0) }
    XCTAssertNil(
      HostedCPUStartupPort(machine: machine, entryAddress: 0, processorCount: 3),
      "a null physical entry cannot be a secondary kernel entry")
  }

  func testHostedPhysicalSourceBehavesAsPhysicalMemoryForTheRootChain() throws {
    let (machine, tables) = try self.machine(cpus: 2, bootCPU: 0)
    let source = HostedACPIPhysicalSource(tables: tables)
    XCTAssertEqual(source.byteCount(), tablesAt + UInt64(tables.bytes.count))
    XCTAssertEqual(source.byteAt(tablesAt), UInt8(ascii: "R"))
    XCTAssertEqual(source.byteAt(tablesAt - 1), 0)
    XCTAssertEqual(source.byteAt(tablesAt + UInt64(tables.bytes.count)), 0)

    switch locateACPIMADT(source, rsdp: tables.rootPointer) {
    case .success(let location):
      XCTAssertEqual(location.rsdpAddress, tablesAt)
      XCTAssertGreaterThanOrEqual(location.byteCount, ACPIFirmwareTableLayout.madtMinimumBytes)
    case .failure(let failure):
      XCTFail("the hosted root chain did not locate its MADT: \(failure)")
    }
    machine.joinStartedCPUs()
  }

  func testStartupEvidenceLookupCostDoesNotScanTheProcessorPopulation() throws {
    let (smallMachine, _) = try self.machine(cpus: 1, bootCPU: 0)
    let (largeMachine, _) = try self.machine(cpus: 64, bootCPU: 0)
    let small = try XCTUnwrap(
      HostedCPUStartupPort(machine: smallMachine, entryAddress: entry, processorCount: 1))
    let large = try XCTUnwrap(
      HostedCPUStartupPort(machine: largeMachine, entryAddress: entry, processorCount: 64))
    let request = CPUStartupRequest(inventoryIndex: 0, hardwareID: 0, acpiUID: 0)

    func measure(_ port: HostedCPUStartupPort, _ count: Int) -> UInt64 {
      let begin = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
      var evidence = 0
      for _ in 0..<count {
        if port.kernelEntryEvidence(request) { evidence += 1 }
        if port.securityEvidence(request) != nil { evidence += 1 }
      }
      let elapsed = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - begin
      XCTAssertEqual(evidence, 0, "no processor was started in this scale measurement")
      return elapsed / UInt64(count)
    }
    let smallCost = measure(small, 2_048)
    let largeCost = measure(large, 16_384)
    print(
      "benchmark hosted startup evidence lookup: \(smallCost) ns at 1 CPU,",
      "\(largeCost) ns at 64 CPUs")
    XCTAssertLessThan(
      largeCost, smallCost * 8 + 1_000,
      "inventory-indexed atomic evidence must not scan the processor population")
    smallMachine.joinStartedCPUs()
    largeMachine.joinStartedCPUs()
  }
}
