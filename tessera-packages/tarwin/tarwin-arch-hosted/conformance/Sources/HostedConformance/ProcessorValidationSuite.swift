import TarwinArchHostedBoot
import TarwinArchHostedMachine
import TarwinBoot

// Supplemental hosted processor-startup evidence. Sections 6.6 and 6.7 are
// architecture rows rather than a section 34.1 catalog row of their own, so
// this key keeps the `hosted.` prefix. The case is deliberately not a model
// of PSCI: discovery consumes the machine's ACPI bytes, startup is issued by
// the machine's start firmware, and the evidence words are published by the
// hosted secondary entry before tarwin-boot's production drive may admit it.

private func processorConformanceRange(_ base: UInt64, _ bytes: UInt64) -> HostedFirmwareRange? {
  HostedFirmwareRange(base: base, byteCount: bytes)
}

private func processorConformanceBoard(bootCPU: Int) -> HostedFirmwareDescription? {
  guard
    let memory = processorConformanceRange(0x0000_0008_0000_0000, 2 * 1024 * 1024 * 1024),
    let reserved = processorConformanceRange(0x0000_0008_0010_0000, 1 << 20)
  else { return nil }
  return HostedFirmwareDescription(
    model: "Hosted processor conformance",
    memory: [memory], reserved: [reserved], bootCPU: bootCPU)
}

private func processorVerdict(_ holds: Bool) -> String {
  holds ? "completed-passed" : "completed-failed"
}

/// Execute the complete production startup chain on the case's machine.
/// Every row returned here is behavior observed after tarwin-boot admitted
/// the inventory and drove the secondaries, never a test-side imitation of
/// that admission.
private func hostedProcessorStartupSequence(
  _ context: HostedCaseContext, bootCPU: Int
) -> (
  inventoryAdmitted: Bool, driveCompleted: Bool, publicationExact: Bool,
  bareEntryState: Bool, firmwareAccounting: Bool
) {
  let machine = context.machine
  guard machine.installStartFirmware(HostedCPUStartFirmware(startLatency: 0)),
    let board = processorConformanceBoard(bootCPU: bootCPU),
    let tables = machine.acpiTables(board, at: 0x0000_0008_0010_0000)
  else {
    return (false, false, false, false, false)
  }

  var processors = [FirmwareProcessor](repeating: .empty, count: machine.cpuCount)
  var states = [UInt8](repeating: 0, count: machine.cpuCount)
  var result = (
    inventoryAdmitted: false, driveCompleted: false, publicationExact: false,
    bareEntryState: false, firmwareAccounting: false
  )

  processors.withUnsafeMutableBufferPointer { processorStorage in
    states.withUnsafeMutableBufferPointer { stateStorage in
      let discovered = admitHostedACPIProcessors(
        tables, family: .arm64, into: processorStorage)
      guard case .success(let evidence) = discovered,
        evidence.processorCount == machine.cpuCount
      else { return }
      result.inventoryAdmitted = true
      let inventory = UnsafeBufferPointer(
        start: processorStorage.baseAddress, count: evidence.processorCount)
      guard case .success(var controller) = CPUStartupController.admit(
        family: .arm64, transport: .psciCPUOn,
        processors: inventory, states: stateStorage,
        bootHardwareID: UInt64(bootCPU)),
        let port = HostedCPUStartupPort(
          machine: machine, entryAddress: 0xFFFF_8000_0020_0000,
          processorCount: inventory.count)
      else { return }

      guard let driven = context.onCPU(bootCPU, {
        port.driveStartup(controller: &controller)
      }), case .success(let report) = driven,
        report.enteredSecondaryCount == machine.cpuCount - 1
      else { return }
      result.driveCompleted = true

      var publication = [PublishedCPU](
        repeating: PublishedCPU(
          inventoryIndex: 0, hardwareID: 0, acpiUID: nil, role: .boot),
        count: inventory.count)
      guard case .success(let publishedCount) = publication.withUnsafeMutableBufferPointer({
        controller.publishKernelEnteredCPUs(into: $0)
      }) else { return }
      result.publicationExact = publishedCount == machine.cpuCount
        && publication.map(\.hardwareID) == (0..<machine.cpuCount).map { UInt64($0) }
        && publication.first?.role == .boot
        && publication.dropFirst().allSatisfy { $0.role == .secondary }

      let facts = (1..<inventory.count).compactMap { port.entryFacts(forInventoryIndex: $0) }
      result.bareEntryState = facts.count == machine.cpuCount - 1
        && facts.allSatisfy {
          $0.interruptsMasked && $0.perCPUBaseZero && $0.executionControlsClear
            && $0.securityControlsInstalled
        }
    }
  }

  machine.joinStartedCPUs()
  result.firmwareAccounting = machine.cpuStartCount(cpu: bootCPU) == 0
    && (0..<machine.cpuCount).allSatisfy {
      $0 == bootCPU || machine.cpuStartCount(cpu: $0) == 1
    }
  return result
}

func makeHostedProcessorStartupCase() -> HostedCase {
  HostedCase(
    key: "hosted.boot.cpu-startup", suite: HostedSuiteName.bootUpdate,
    title: "production processor inventory and security-first startup through hosted firmware",
    cpuCount: 8, counter: .host
  ) { context in
    let observed = hostedProcessorStartupSequence(context, bootCPU: 0)
    let rows = [
      "processor-startup\tacpi-inventory-production-admission\t" + processorVerdict(observed.inventoryAdmitted),
      "processor-startup\tsecurity-first-drive-completed\t" + processorVerdict(observed.driveCompleted),
      "processor-startup\tentered-cpu-publication-exact\t" + processorVerdict(observed.publicationExact),
      "processor-startup\tbare-entry-state-and-controls\t" + processorVerdict(observed.bareEntryState),
      "processor-startup\tfirmware-start-accounting\t" + processorVerdict(observed.firmwareAccounting),
    ]
    let holds = observed.inventoryAdmitted && observed.driveCompleted
      && observed.publicationExact && observed.bareEntryState
      && observed.firmwareAccounting
    let row = "boot-behavior\tprocessor-startup-production-chain\t" + processorVerdict(holds)
    return holds
      ? .passed(
        "the production processor startup chain ran through hosted ACPI and start firmware",
        rows: rows + [row])
      : .failed(
        "the hosted processor startup chain violated the security-first boundary",
        rows: rows + [row])
  }
}
