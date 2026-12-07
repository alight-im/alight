import TarwinTaskCore
import Testing

private func cpuAdmissionPolicy(ppb: UInt64 = 500_000_000, window: UInt64 = 1_000) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 6, qosCeiling: 5,
    cpuLimitPpb: ppb, cpuWindowNS: window,
    ioCeiling: 7, maximumProcesses: 1_000_000,
    maximumThreadsPerProcess: 65_536, maximumHandlesPerProcess: 1_048_576,
    entitlementCeiling: .max, killOnClose: false)!
}

private func withCPUJobTable<T>(_ body: (inout JobTable) throws -> T) rethrows -> T {
  var storage = [JobSlot](repeating: JobSlot(), count: 8)
  return try storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    return try body(&table)
  }
}

// `JobTable` is noncopyable, so every call against it is hoisted out of
// `#expect` into a copyable local; the expectation then compares only the
// copyable result.

@Test func cpuReservationExcludesSimultaneousOveradmissionAndSettlesOnlyConsumedTime() throws {
  withCPUJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: cpuAdmissionPolicy())
    #expect(rootCreated)
    let childCreated = table.createJob(parent: 1, id: 2, policy: cpuAdmissionPolicy())
    #expect(childCreated)

    switch table.admitCPU(in: 2, runtime: 400, now: 10) {
    case .admitted(let first):
      var refused = false
      switch table.admitCPU(in: 2, runtime: 101, now: 11) {
      case .admitted(let unexpected):
        _ = table.cancelCPUAdmission(unexpected)
      case .limitExceeded:
        refused = true
      default:
        break
      }
      #expect(refused)
      let timeBeforeSettle = table.cpuTime(of: 2)
      #expect(timeBeforeSettle == 0)
      let windowBeforeSettle = table.cpuUsedInCurrentWindow(of: 2, now: 11)
      #expect(windowBeforeSettle == 0)
      let settled = table.settleCPU(first, consumed: 275)
      #expect(settled == .settled)
    default:
      Issue.record("initial CPU reservation failed")
    }

    let childWindow = table.cpuUsedInCurrentWindow(of: 2, now: 12)
    #expect(childWindow == 275)
    let rootWindow = table.cpuUsedInCurrentWindow(of: 1, now: 12)
    #expect(rootWindow == 275)
    let childTime = table.cpuTime(of: 2)
    #expect(childTime == 275)
    let rootTime = table.cpuTime(of: 1)
    #expect(rootTime == 275)

    switch table.admitCPU(in: 2, runtime: 225, now: 13) {
    case .admitted(let second):
      let cancelled = table.cancelCPUAdmission(second)
      #expect(cancelled == .cancelled)
    default:
      Issue.record("remaining CPU capacity was not reservable")
    }
    let timeAfterCancel = table.cpuTime(of: 2)
    #expect(timeAfterCancel == 275)
    let windowAfterCancel = table.cpuUsedInCurrentWindow(of: 2, now: 14)
    #expect(windowAfterCancel == 275)

    switch table.admitCPU(in: 2, runtime: 225, now: 15) {
    case .admitted(let restored):
      let cancelledRestored = table.cancelCPUAdmission(restored)
      #expect(cancelledRestored == .cancelled)
    default:
      Issue.record("cancelled CPU capacity was not restored exactly")
    }

    switch table.admitCPU(in: 2, runtime: 226, now: 16) {
    case .admitted(let unexpected):
      _ = table.cancelCPUAdmission(unexpected)
      Issue.record("cancelled CPU capacity was not restored exactly")
    case .limitExceeded:
      break
    default:
      Issue.record("CPU admission failed for the wrong reason")
    }
  }
}

@Test func cpuAdmissionCarriesNearestWindowBoundaryAndBusyWindowClosesExactlyOnce() throws {
  withCPUJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: cpuAdmissionPolicy(window: 1_000))
    #expect(rootCreated)
    let childCreated = table.createJob(parent: 1, id: 2, policy: cpuAdmissionPolicy(window: 500))
    #expect(childCreated)

    switch table.admitCPU(in: 2, runtime: 100, now: 10) {
    case .admitted(let first):
      #expect(first.validUntil == 510)
      var busy = false
      switch table.admitCPU(in: 2, runtime: 1, now: 510) {
      case .admitted(let unexpected):
        _ = table.cancelCPUAdmission(unexpected)
      case .windowBusy:
        busy = true
      default:
        break
      }
      #expect(busy)
      let settled = table.settleCPU(first, consumed: 90)
      #expect(settled == .settled)
    default:
      Issue.record("initial CPU reservation failed")
    }

    switch table.admitCPU(in: 2, runtime: 100, now: 510) {
    case .admitted(let second):
      #expect(second.validUntil == 1_010)
      let settled = table.settleCPU(second, consumed: 100)
      #expect(settled == .settled)
    default:
      Issue.record("settled window did not roll for a later admission")
    }
    let childWindow = table.cpuUsedInCurrentWindow(of: 2, now: 511)
    #expect(childWindow == 100)
    let rootWindow = table.cpuUsedInCurrentWindow(of: 1, now: 511)
    #expect(rootWindow == 190)
    let childTime = table.cpuTime(of: 2)
    #expect(childTime == 190)
    let rootTime = table.cpuTime(of: 1)
    #expect(rootTime == 190)
  }
}

@Test func cpuAdmissionRefusalsAndInvalidSettlementMutateNoAccounting() throws {
  withCPUJobTable { table in
    let rootCreated = table.createRoot(id: 1, policy: cpuAdmissionPolicy())
    #expect(rootCreated)
    switch table.admitCPU(in: 1, runtime: 0, now: 1) {
    case .invalidRuntime: break
    case .admitted(let unexpected):
      _ = table.cancelCPUAdmission(unexpected)
      Issue.record("zero CPU budget was admitted")
    default:
      Issue.record("zero CPU budget failed for the wrong reason")
    }
    switch table.admitCPU(in: 99, runtime: 1, now: 1) {
    case .missingJob: break
    case .admitted(let unexpected):
      _ = table.cancelCPUAdmission(unexpected)
      Issue.record("a missing job admitted CPU")
    default:
      Issue.record("missing-job CPU admission failed for the wrong reason")
    }

    switch table.admitCPU(in: 1, runtime: 100, now: 1) {
    case .admitted(let admission):
      let settled = table.settleCPU(admission, consumed: 101)
      #expect(settled == .invalidRuntime)
    default:
      Issue.record("CPU reservation failed")
    }
    // The invalid settlement consumed its ticket, but the impossible charge
    // releases rather than leaks the reservation. Observable CPU accounting is
    // zero and the entire original window capacity is available again.
    let timeAfterInvalid = table.cpuTime(of: 1)
    #expect(timeAfterInvalid == 0)
    let windowAfterInvalid = table.cpuUsedInCurrentWindow(of: 1, now: 2)
    #expect(windowAfterInvalid == 0)
    switch table.admitCPU(in: 1, runtime: 500, now: 3) {
    case .admitted(let restored):
      let cancelled = table.cancelCPUAdmission(restored)
      #expect(cancelled == .cancelled)
    default:
      Issue.record("invalid settlement leaked CPU reservation capacity")
    }
  }
}

@Test func cpuReservationValidationAtDeepAncestryDoesNotScanCapacity() throws {
  var storage = [JobSlot](repeating: JobSlot(), count: 1_100)
  storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    let rootCreated = table.createRoot(id: 1, policy: cpuAdmissionPolicy())
    #expect(rootCreated)
    var allCreated = true
    for id in 2...1_024 {
      let created = table.createJob(
        parent: UInt64(id - 1), id: UInt64(id), policy: cpuAdmissionPolicy())
      allCreated = allCreated && created
    }
    #expect(allCreated)
    switch table.admitCPU(in: 1_024, runtime: 250, now: 10) {
    case .admitted(let admission):
      let settled = table.settleCPU(admission, consumed: 200)
      #expect(settled == .settled)
    default:
      Issue.record("deep CPU reservation failed")
    }
    let rootWindow = table.cpuUsedInCurrentWindow(of: 1, now: 11)
    #expect(rootWindow == 200)
    let leafWindow = table.cpuUsedInCurrentWindow(of: 1_024, now: 11)
    #expect(leafWindow == 200)
    let midTime = table.cpuTime(of: 512)
    #expect(midTime == 200)
  }
}
