import TarwinBoot
import Testing

private enum DriveIssueFailure: Error, Equatable {
  case denied
}

private enum DriveEvent: Equatable {
  case issue(UInt64)
  case security(UInt64)
  case entry(UInt64)
}

private func driveMADT(_ records: [UInt8]) -> [UInt8] {
  var table = Array(repeating: UInt8(0), count: 44) + records
  table.replaceSubrange(0..<4, with: "APIC".utf8)
  for i in 0..<4 { table[4 + i] = UInt8(truncatingIfNeeded: table.count >> (8 * i)) }
  table[8] = 5
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

private func driveLocalAPIC(_ id: UInt8) -> [UInt8] {
  [0, 8, id, id, 1, 0, 0, 0]
}

private func driveInventory(_ ids: [UInt8]) -> [FirmwareProcessor]? {
  var output = Array(repeating: FirmwareProcessor.empty, count: ids.count)
  return output.withUnsafeMutableBufferPointer { storage in
    guard let count = madtProcessors(
      HostBytes(driveMADT(ids.flatMap(driveLocalAPIC))), family: .x64, into: storage)
    else { return nil }
    return Array(storage.prefix(count))
  }
}

private func withDriveController<T>(
  _ ids: [UInt8], _ body: (inout CPUStartupController) throws -> T
) throws -> T {
  let inventory = try #require(driveInventory(ids))
  var states = [UInt8](repeating: 0xee, count: inventory.count)
  return try inventory.withUnsafeBufferPointer { processors in
    try states.withUnsafeMutableBufferPointer { state in
      var controller = try #require(CPUStartupController(
        family: .x64, transport: .x64InitSipiSipi, processors: processors,
        states: state, bootHardwareID: UInt64(ids[0])))
      return try body(&controller)
    }
  }
}

@Test func secondaryStartupDriveStartsEachProcessorInOrderAfterEntry() throws {
  var events: [DriveEvent] = []
  let required = CPUStartupSecurityFeatureSet.required(for: .x64)
  let result = try withDriveController([11, 22, 33]) { controller in
    driveSecondaryCPUStartup(
      controller: &controller,
      issue: { request -> Result<Void, DriveIssueFailure> in
        events.append(.issue(request.hardwareID))
        return .success(())
      },
      securityEvidence: { request in
        events.append(.security(request.hardwareID))
        return required
      },
      kernelEntryEvidence: { request in
        events.append(.entry(request.hardwareID))
        return true
      },
      now: { 0 })
  }

  #expect(result == .success(SecondaryCPUStartupDriveReport(
    enteredSecondaryCount: 2, probeCount: 2)))
  #expect(events == [
    .issue(22), .security(22), .entry(22),
    .issue(33), .security(33), .entry(33),
  ])
}

@Test func secondaryStartupDriveDoesNothingForASingleProcessorMachine() throws {
  var issued = false
  let result = try withDriveController([11]) { controller in
    driveSecondaryCPUStartup(
      controller: &controller,
      issue: { (_: CPUStartupRequest) -> Result<Void, DriveIssueFailure> in
        issued = true
        return .failure(.denied)
      },
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in false },
      now: { 0 })
  }

  #expect(result == .success(SecondaryCPUStartupDriveReport(
    enteredSecondaryCount: 0, probeCount: 0)))
  #expect(!issued)
}

@Test func secondaryStartupDriveNeverRetriesOrAdvancesAfterIssueFailure() throws {
  var events: [DriveEvent] = []
  let result = try withDriveController([11, 22, 33]) { controller in
    driveSecondaryCPUStartup(
      controller: &controller,
      issue: { request -> Result<Void, DriveIssueFailure> in
        events.append(.issue(request.hardwareID))
        return .failure(.denied)
      },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .x64) },
      kernelEntryEvidence: { _ in true },
      now: { 0 })
  }

  #expect(result == .failure(.startupIssueFailure(
    inventoryIndex: 1, hardwareID: 22, failure: .denied)))
  #expect(events == [.issue(22)])
}

@Test func secondaryStartupDriveRefusesEntryEvidenceBeforeSecurityEvidence() throws {
  let result = try withDriveController([11, 22]) { controller in
    driveSecondaryCPUStartup(
      controller: &controller,
      issue: { (_: CPUStartupRequest) -> Result<Void, DriveIssueFailure> in .success(()) },
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in true },
      now: { 0 })
  }

  #expect(result == .failure(.kernelEntryBeforeSecurityEvidence(
    inventoryIndex: 1, hardwareID: 22, polls: 1)))
}

@Test func secondaryStartupDriveBoundsSecurityEvidenceByTheOnlineBudget() throws {
  var clock: UInt64 = 0
  let result = try withDriveController([11, 22]) { controller in
    driveSecondaryCPUStartup(
      controller: &controller,
      issue: { (_: CPUStartupRequest) -> Result<Void, DriveIssueFailure> in .success(()) },
      securityEvidence: { _ in nil },
      kernelEntryEvidence: { _ in false },
      now: {
        defer { clock += 1_000_000_000 }
        return clock
      })
  }

  #expect(result == .failure(.securityEvidenceTimeout(
    inventoryIndex: 1, hardwareID: 22, polls: 10)))
}

@Test func secondaryStartupDriveBoundsKernelEntryByTheSameOnlineBudget() throws {
  var clock: UInt64 = 0
  let result = try withDriveController([11, 22]) { controller in
    driveSecondaryCPUStartup(
      controller: &controller,
      issue: { (_: CPUStartupRequest) -> Result<Void, DriveIssueFailure> in .success(()) },
      securityEvidence: { _ in CPUStartupSecurityFeatureSet.required(for: .x64) },
      kernelEntryEvidence: { _ in false },
      now: {
        defer { clock += 1_000_000_000 }
        return clock
      })
  }

  #expect(result == .failure(.kernelEntryTimeout(
    inventoryIndex: 1, hardwareID: 22, polls: 10)))
}

@Test func secondaryStartupDrivePreservesSecurityTransitionEvidence() throws {
  var incomplete = CPUStartupSecurityFeatureSet()
  incomplete.insert(.cet)
  let result = try withDriveController([11, 22]) { controller in
    driveSecondaryCPUStartup(
      controller: &controller,
      issue: { (_: CPUStartupRequest) -> Result<Void, DriveIssueFailure> in .success(()) },
      securityEvidence: { _ in incomplete },
      kernelEntryEvidence: { _ in false },
      now: { 0 })
  }

  guard case .failure(.securityEvidenceTransition(.securityEvidenceMismatch(
    missing: let missing, unexpected: let unexpected))) = result
  else {
    Issue.record("incomplete security evidence did not produce exact transition evidence")
    return
  }
  #expect(missing.contains(.smep) && missing.contains(.smap) && missing.contains(.umip))
  #expect(!missing.contains(.cet) && unexpected.rawValue == 0)
}
