import Foundation
import TarwinDevice
import XCTest

/// An independent architectural model of the AMD-Vi command ring and PPR
/// log used to check behavior rather than the implementation's bit constants.
private final class PprMachine {
  var words: [UInt64: UInt64] = [:], owned: Set<UInt64> = [], next: UInt64 = 0x10_0000
  var features: UInt64 =
    1 << 1 | 1 << 6 | 1 << 4 | 1 << 37 | 1 << 48 | 1 << 50 | 1 << 14 | 19 << 32
  var reg: [UInt32: UInt64] = [:]
  var control: UInt64 = 0, status: UInt64 = 0
  var stuck = false
  var completions: [(device: UInt16, pasid: UInt32, tag: UInt16, status: UInt64)] = []

  func process() {
    guard !stuck, control & (1 << 12) != 0, status & 16 != 0 else { return }
    let queue = reg[0x08, default: 0] & 0x000f_ffff_ffff_f000
    while reg[0x2000, default: 0] != reg[0x2008, default: 0] {
      let head = reg[0x2000, default: 0]
      let low = words[queue + head, default: 0], high = words[queue + head + 8, default: 0]
      switch low >> 60 {
      case 1:
        if low & 1 != 0 { words[low & 0x000f_ffff_ffff_fff8] = high }
      case 7:
        completions.append((
          device: UInt16(truncatingIfNeeded: low),
          pasid: UInt32((low >> 32) & 0xf_ffff),
          tag: UInt16((high >> 32) & 0x1ff),
          status: (high >> 44) & 0xf))
      case 2, 3, 4, 8:
        break
      default:
        status &= ~16
        return
      }
      reg[0x2000] = (head + 16) % 4096
    }
  }

  func offer(_ entry: (UInt64, UInt64)) { offer(entry.0, entry.1) }

  func offer(_ low: UInt64, _ high: UInt64) {
    guard control & (1 << 13) != 0, status & 32 == 0 else { return }
    let base = reg[0x38, default: 0] & 0x000f_ffff_ffff_f000
    let tail = reg[0x2038, default: 0]
    let after = (tail + 16) % 8192
    guard after != reg[0x2030, default: 0] else {
      status |= 32 | 64
      status &= ~128
      return
    }
    words[base + tail] = low
    words[base + tail + 8] = high
    reg[0x2038] = after
    if control & (1 << 14) != 0 { status |= 64 }
  }
}

private struct PprMemory: AmdViMemory {
  let m: PprMachine
  func allocatePage() -> UInt64? { allocateContiguous(pages: 1) }
  func allocateContiguous(pages: UInt32) -> UInt64? {
    let base = m.next
    for page in 0..<UInt64(pages) { m.owned.insert(base + page * 4096) }
    m.next += UInt64(pages) * 4096
    return base
  }
  func word(_ p: UInt64) -> UInt64? { m.words[p, default: 0] }
  func publish(_ p: UInt64, _ v: UInt64) -> Bool {
    XCTAssertTrue(m.owned.contains(p & ~4095), "store outside structure memory")
    XCTAssertEqual(p & 7, 0)
    m.words[p] = v
    return true
  }
}

private struct PprRegisters: AmdViRegisters {
  let m: PprMachine
  func read64(_ o: UInt32) -> UInt64 {
    m.process()
    switch o {
    case 0x18: return m.control
    case 0x30: return m.features
    case 0x2020: return m.status
    default: return m.reg[o, default: 0]
    }
  }
  func write64(_ o: UInt32, _ v: UInt64) {
    switch o {
    case 0x18:
      m.control = v
      m.status = m.status & ~(8 | 16 | 128) | (v & 4 != 0 && m.status & 1 == 0 ? 8 : 0)
        | (v & (1 << 12) != 0 ? 16 : 0)
        | (v & (1 << 13) != 0 && m.status & 32 == 0 ? 128 : 0)
    case 0x2020: m.status &= ~(v & 0x67)
    default: m.reg[o] = v
    }
    m.process()
  }
  func expired() -> Bool { true }
}

final class AmdViPageRequestTests: XCTestCase {
  private let device: UInt16 = 0x2300

  private func started(_ change: (PprMachine) -> Void = { _ in })
    -> (PprMachine, AmdViUnit, PprMemory, PprRegisters)
  {
    let machine = PprMachine()
    change(machine)
    var memory = PprMemory(m: machine), registers = PprRegisters(m: machine)
    let unit = AmdViUnit(
      registerBytes: 0x4000, deviceBits: 16, ats: true, registers: &registers,
      memory: &memory)!
    XCTAssertTrue(unit.start(allDevicesBlocked: true, registers: &registers, memory: &memory))
    return (machine, unit, memory, registers)
  }

  private func record(
    device: UInt16? = nil, pasid: UInt32 = 7, tag: UInt16 = 0x13, last: Bool = true,
    type: UInt64 = 1, flags: UInt64 = 0x100 | 0x40 | 0x4 | 0x20 | 0x2, address: UInt64 = 0x6000
  ) -> (UInt64, UInt64) {
    let id = UInt64(device ?? self.device)
    let pasidLow = UInt64(pasid & 0xffff) << 16
    let pasidHigh = UInt64((pasid >> 16) & 0xf) << 42
    let low =
      type << 60 | flags << 48 | pasidHigh | UInt64(tag) << 32 | pasidLow | id
      | (last ? 1 << 41 : 0)
    return (low, address)
  }

  func testStartPublishesAKernelOwnedLogAndConsumesOneRequestExactlyOnce() {
    var (machine, unit, memory, registers) = started()
    XCTAssertTrue(unit.pageRequests)
    XCTAssertNotEqual(machine.control & (1 << 13 | 1 << 14 | 1 << 15), 0)
    XCTAssertNotEqual(machine.reg[0x38, default: 0] & 0x000f_ffff_ffff_f000, 0)

    machine.offer(record(device: device, pasid: 0x1_0007, tag: 0x155, last: false))
    XCTAssertNotEqual(machine.status & 64, 0)
    XCTAssertTrue(unit.acknowledgePageRequestInterrupt(registers: &registers))
    XCTAssertEqual(machine.status & 64, 0)
    guard case .request(let request, lost: false) = unit.nextPageRequest(
      page: 4096, registers: &registers, memory: &memory)
    else { return XCTFail("valid page request not reported") }
    XCTAssertEqual(request.device, device)
    XCTAssertEqual(request.pasid, 0x1_0007)
    XCTAssertEqual(request.address, 0x6000)
    XCTAssertEqual(request.access, [.read, .write, .execute])
    XCTAssertFalse(request.last)
    XCTAssertEqual(request.tag, 0x155)
    XCTAssertEqual(
      request.serviceRequest(page: 4096),
      SvaPageRequest(
        pasid: 0x1_0007, address: 0x6000, access: [.read, .write, .execute], last: false,
        page: 4096))
    XCTAssertEqual(
      unit.nextPageRequest(page: 4096, registers: &registers, memory: &memory), .empty,
      "the head advanced exactly once")

    XCTAssertFalse(
      unit.completePageRequest(
        device: device, pasid: 0, tag: 0x155, status: .success,
        registers: &registers, memory: &memory),
      "PASID zero can never be a successful shared-address response")
    XCTAssertTrue(
      unit.completePageRequest(
        device: device, pasid: 0x1_0007, tag: 0x155, status: .success,
        registers: &registers, memory: &memory))
    XCTAssertEqual(machine.completions.count, 1)
    XCTAssertEqual(machine.completions[0].device, device)
    XCTAssertEqual(machine.completions[0].pasid, 0x1_0007)
    XCTAssertEqual(machine.completions[0].tag, 0x155)
    XCTAssertEqual(machine.completions[0].status, 0)
  }

  func testZeroTypeSlotIsPendingUntilTheRecordArrivesAndIsNotConsumed() {
    var (machine, unit, memory, registers) = started()
    machine.offer(0, 0)
    XCTAssertEqual(unit.nextPageRequest(page: 4096, registers: &registers, memory: &memory), .pending)
    XCTAssertEqual(unit.nextPageRequest(page: 4096, registers: &registers, memory: &memory), .pending)
    XCTAssertEqual(machine.reg[0x2030, default: 0], 0, "an absent record must never be consumed")

    let base = machine.reg[0x38, default: 0] & 0x000f_ffff_ffff_f000
    let arrived = record(pasid: 9, tag: 4)
    machine.words[base] = arrived.0
    machine.words[base + 8] = arrived.1
    guard case .request(let request, lost: false) = unit.nextPageRequest(
      page: 4096, registers: &registers, memory: &memory)
    else { return XCTFail("late-arriving record was dropped") }
    XCTAssertEqual(request.pasid, 9)
    XCTAssertEqual(machine.reg[0x2030, default: 0], 16)
    XCTAssertEqual(machine.words[base, default: 1], 0)
    XCTAssertEqual(machine.words[base + 8, default: 1], 0)
  }

  func testMalformedAndUnserviceableRequestsAreExactAndFailAnswerable() {
    var (machine, unit, memory, registers) = started()
    let cases: [(UInt64, UInt64, AmdViPageRequestDefect, Bool)] = [
      (record(type: 2).0, record(type: 2).1, .unsupportedType, false),
      (record(flags: 0x100 | 0x40 | 0x4 | 0x80).0, 0x6000, .reservedFormat, true),
      (record(flags: 0x40 | 0x4).0, 0x6000, .missingGuestPasid, true),
      (record(pasid: 0).0, 0x6000, .pasidZero, true),
      (record(flags: 0x100 | 0x40).0, 0x6000, .noAccess, true),
      (record(flags: 0x100 | 0x4).0, 0x6000, .privilegedRequest, true),
      (record().0, 0x6123, .misalignedAddress, true),
    ]
    for (index, test) in cases.enumerated() {
      machine.offer(test.0, test.1)
      guard case .invalid(let invalid, lost: false) = unit.nextPageRequest(
        page: 4096, registers: &registers, memory: &memory)
      else { return XCTFail("defect \(index) not reported") }
      XCTAssertEqual(invalid.defect, test.2)
      XCTAssertEqual(invalid.answerable, test.3)
      if test.3 {
        XCTAssertTrue(unit.failPageRequest(invalid, registers: &registers, memory: &memory))
      } else {
        XCTAssertFalse(unit.failPageRequest(invalid, registers: &registers, memory: &memory))
      }
    }
    XCTAssertEqual(machine.completions.count, cases.filter { $0.3 }.count)
    XCTAssertTrue(machine.completions.allSatisfy { $0.status == 2 })
  }

  func testOverflowIsExplicitAndLoggingRestartsOnlyAfterDrain() {
    var (machine, unit, memory, registers) = started()
    for index: UInt32 in 0..<512 { machine.offer(record(pasid: 7, tag: UInt16(index & 0x1ff))) }
    XCTAssertNotEqual(machine.status & 32, 0)
    var present = 0
    var terminal: AmdViPageRequestPoll?
    while terminal == nil {
      let poll = unit.nextPageRequest(page: 4096, registers: &registers, memory: &memory)
      if case .request(_, lost: true) = poll {
        present += 1
      } else {
        terminal = poll
      }
    }
    XCTAssertEqual(present, 511)
    XCTAssertEqual(terminal, .lost)
    XCTAssertEqual(machine.status & 32, 0)
    machine.offer(record(pasid: 7, tag: 9))
    guard case .request(_, lost: false) = unit.nextPageRequest(
      page: 4096, registers: &registers, memory: &memory)
    else { return XCTFail("restarted log did not accept a fresh request") }
  }

  func testLegacyPageRequestFormatIsNotSharedAddressingEvidence() {
    var (machine, unit, memory, registers) = started { $0.features &= ~(1 << 50) }
    XCTAssertTrue(unit.pageRequests, "the hardware feature is still reported exactly")
    XCTAssertFalse(unit.servicesPageRequests)
    XCTAssertEqual(machine.control & (1 << 13 | 1 << 14 | 1 << 15), 0)
    machine.offer(record())
    XCTAssertEqual(
      unit.nextPageRequest(page: 4096, registers: &registers, memory: &memory), .invalidLog)
  }

  func testAUnitWithoutSharedPasidPageRequestSupportNeverEnablesTheLog() {
    var (machine, unit, memory, registers) = started { $0.features &= ~(1 << 1) }
    XCTAssertFalse(unit.pageRequests)
    XCTAssertEqual(machine.control & (1 << 13 | 1 << 14 | 1 << 15), 0)
    machine.offer(record())
    XCTAssertEqual(
      unit.nextPageRequest(page: 4096, registers: &registers, memory: &memory), .invalidLog)
    XCTAssertFalse(
      unit.completePageRequest(
        device: device, pasid: 7, tag: 1, status: .failure, registers: &registers,
        memory: &memory))
  }
}

final class AmdViPageRequestServiceTests: XCTestCase {
  private let device: UInt16 = 0x2300

  private func started() -> (PprMachine, AmdViUnit, PprMemory, PprRegisters) {
    let machine = PprMachine()
    var memory = PprMemory(m: machine), registers = PprRegisters(m: machine)
    let unit = AmdViUnit(
      registerBytes: 0x4000, deviceBits: 16, ats: true, registers: &registers,
      memory: &memory)!
    XCTAssertTrue(unit.start(allDevicesBlocked: true, registers: &registers, memory: &memory))
    return (machine, unit, memory, registers)
  }

  private func record(
    pasid: UInt32, tag: UInt16, last: Bool, type: UInt64 = 1,
    flags: UInt64 = 0x100 | 0x40 | 0x4 | 0x20, address: UInt64, device: UInt16? = nil
  ) -> (UInt64, UInt64) {
    let id = UInt64(device ?? self.device)
    let low =
      type << 60 | flags << 48 | UInt64((pasid >> 16) & 0xf) << 42 | UInt64(tag) << 32
      | UInt64(pasid & 0xffff) << 16 | id | (last ? 1 << 41 : 0)
    return (low, address)
  }

  private func domain(processes: [UInt64]) -> SvaDomain {
    guard var domain = SvaDomain(group: 9, capacity: 8) else { fatalError("domain construction") }
    for process in processes {
      guard case .success = bindTestProcess(&domain, process: process, attach: { _ in true })
      else { fatalError("test binding was not admitted") }
    }
    return domain
  }

  func testInterleavedGroupsAreServicedInRingOrderAndAnsweredAtEachLastRecord() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100, 200])
    machine.offer(record(pasid: 1, tag: 5, last: false, address: 0x4000))
    machine.offer(record(pasid: 2, tag: 7, last: true, address: 0x8000))
    machine.offer(record(pasid: 1, tag: 5, last: true, address: 0x5000))
    var service = AmdViPageRequestService()
    var faults: [SvaFaultServiceRequest] = []

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { fault in
      faults.append(fault)
      return true
    }

    XCTAssertEqual(batch.consumedRecords, 3)
    XCTAssertEqual(batch.servicedPages, 3)
    XCTAssertEqual(batch.answeredGroups, 2)
    XCTAssertFalse(batch.responsesPending)
    XCTAssertEqual(service.openGroupCount, 0)
    XCTAssertEqual(faults.map(\.process), [100, 200, 100])
    XCTAssertEqual(faults.map(\.address), [0x4000, 0x8000, 0x5000])
    // The evidence carries the binding's stable device-node identity rather
    // than the hardware requester, and the exact PASID that faulted.
    XCTAssertEqual(faults.map(\.device), [1, 1, 1])
    XCTAssertEqual(faults.map(\.requester), [UInt32(device), UInt32(device), UInt32(device)])
    XCTAssertEqual(faults.map(\.pasid), [1, 2, 1])
    XCTAssertEqual(machine.completions.map(\.tag), [7, 5])
    XCTAssertEqual(machine.completions.map(\.status), [0, 0])
  }

  func testForeignRequesterFaultCarriesTheBindingsStableDeviceIdentity() {
    // Two functions share the isolation group's PASID namespace: a fault
    // raised by another function's requester still belongs to the binding
    // the PASID names. The evidence must carry the lease's stable device
    // node for memory authentication and the exact hardware requester for
    // diagnostics, never one in place of the other.
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.offer(record(pasid: 1, tag: 5, last: true, address: 0x4000, device: 0x2301))
    var service = AmdViPageRequestService()
    var faults: [SvaFaultServiceRequest] = []

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { fault in
      faults.append(fault)
      return true
    }

    XCTAssertEqual(batch.servicedPages, 1)
    XCTAssertEqual(faults.count, 1)
    XCTAssertEqual(faults.first?.device, 1)
    XCTAssertEqual(faults.first?.requester, 0x2301)
    XCTAssertEqual(faults.first?.pasid, 1)
    XCTAssertEqual(faults.first?.process, 100)
    XCTAssertEqual(machine.completions.map(\.status), [0])
  }

  func testUnboundPasidIsNeverFaultServicedAndTheCompleteGroupIsInvalid() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.offer(record(pasid: 6, tag: 3, last: false, address: 0x4000))
    machine.offer(record(pasid: 6, tag: 3, last: true, address: 0x5000))
    var service = AmdViPageRequestService()
    var serviceCalls = 0

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      serviceCalls += 1
      return true
    }

    XCTAssertEqual(batch.consumedRecords, 2)
    XCTAssertEqual(batch.servicedPages, 0)
    XCTAssertEqual(batch.answeredGroups, 1)
    XCTAssertEqual(serviceCalls, 0)
    XCTAssertEqual(machine.completions.count, 1)
    XCTAssertEqual(machine.completions[0].tag, 3)
    XCTAssertEqual(machine.completions[0].status, 1)
  }

  func testFaultServiceFailureSkipsLaterPagesOfThatGroupAndAnswersFailureOnce() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.offer(record(pasid: 1, tag: 8, last: false, address: 0x4000))
    machine.offer(record(pasid: 1, tag: 8, last: false, address: 0x5000))
    machine.offer(record(pasid: 1, tag: 8, last: true, address: 0x6000))
    var service = AmdViPageRequestService()
    var serviceCalls = 0

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      serviceCalls += 1
      return false
    }

    XCTAssertEqual(batch.servicedPages, 1)
    XCTAssertEqual(serviceCalls, 1)
    XCTAssertEqual(batch.answeredGroups, 1)
    XCTAssertEqual(machine.completions.count, 1)
    XCTAssertEqual(machine.completions[0].status, 2)
  }

  func testOneTagInDistinctPasidsNamesIndependentGroups() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100, 200])
    machine.offer(record(pasid: 1, tag: 4, last: false, address: 0x4000))
    machine.offer(record(pasid: 2, tag: 4, last: true, address: 0x8000))
    machine.offer(record(pasid: 1, tag: 4, last: true, address: 0x5000))
    var service = AmdViPageRequestService()
    var pages: [(UInt64, UInt64)] = []

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { fault in
      pages.append((fault.process, fault.address))
      return true
    }

    XCTAssertEqual(batch.conflictingRecords, 0)
    XCTAssertEqual(batch.answeredGroups, 2)
    XCTAssertEqual(pages.map { $0.0 }, [100, 200, 100])
    XCTAssertEqual(pages.map { $0.1 }, [0x4000, 0x8000, 0x5000])
    XCTAssertEqual(machine.completions.count, 2)
    XCTAssertEqual(machine.completions.map(\.pasid), [2, 1])
    XCTAssertEqual(machine.completions.map(\.tag), [4, 4])
    XCTAssertEqual(machine.completions.map(\.status), [0, 0])
  }

  func testRetirementProbeTracksExactDeviceAndPasidWithoutScanningGroups() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100, 200])
    machine.offer(record(pasid: 1, tag: 4, last: false, address: 0x4000))
    machine.offer(record(pasid: 2, tag: 4, last: false, address: 0x8000))
    var service = AmdViPageRequestService()

    let opened = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertEqual(opened.consumedRecords, 2)
    XCTAssertEqual(service.openGroupCount, 2)
    XCTAssertTrue(service.unresolvedRequests(device: device, pasid: 1))
    XCTAssertTrue(service.unresolvedRequests(device: device, pasid: 2))
    XCTAssertFalse(service.unresolvedRequests(device: device, pasid: 3))
    XCTAssertFalse(service.unresolvedRequests(device: device &+ 1, pasid: 1))

    machine.offer(record(pasid: 1, tag: 4, last: true, address: 0x5000))
    let completed = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertEqual(completed.answeredGroups, 1)
    XCTAssertFalse(service.unresolvedRequests(device: device, pasid: 1))
    XCTAssertTrue(service.unresolvedRequests(device: device, pasid: 2))

    machine.offer(record(pasid: 2, tag: 4, last: true, address: 0x9000))
    let finished = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertEqual(finished.answeredGroups, 1)
    XCTAssertEqual(service.openGroupCount, 0)
    XCTAssertFalse(service.unresolvedRequests(device: device, pasid: 1))
    XCTAssertFalse(service.unresolvedRequests(device: device, pasid: 2))
  }

  func testFiveHundredTwelveOpenGroupsAreIndexedAndExistingKeysStillComplete() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100, 200])
    var service = AmdViPageRequestService()
    var serviced = 0
    for tag: UInt16 in 0..<511 {
      machine.offer(record(pasid: 1, tag: tag, last: false, address: 0x4000))
    }
    let first = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      serviced += 1
      return true
    }
    XCTAssertEqual(first.consumedRecords, 511)
    XCTAssertEqual(service.openGroupCount, 511)

    machine.offer(record(pasid: 1, tag: 511, last: false, address: 0x4000))
    let second = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      serviced += 1
      return true
    }
    XCTAssertEqual(second.consumedRecords, 1)
    XCTAssertEqual(service.openGroupCount, 512)

    machine.offer(record(pasid: 1, tag: 0, last: true, address: 0x5000))
    let completing = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      serviced += 1
      return true
    }
    XCTAssertFalse(completing.capacityLimited)
    XCTAssertEqual(completing.answeredGroups, 1)
    XCTAssertEqual(service.openGroupCount, 511)
    XCTAssertEqual(machine.completions.count, 1)
    XCTAssertEqual(machine.completions[0].tag, 0)

    machine.offer(record(pasid: 2, tag: 0, last: true, address: 0x8000))
    let replacement = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { fault in
      serviced += 1
      return fault.process == 200
    }
    XCTAssertFalse(replacement.capacityLimited)
    XCTAssertEqual(replacement.conflictingRecords, 0)
    XCTAssertEqual(replacement.answeredGroups, 1)
    XCTAssertEqual(service.openGroupCount, 511)
    XCTAssertEqual(machine.completions.count, 2)
    XCTAssertEqual(machine.completions[1].pasid, 2)
    XCTAssertEqual(machine.completions[1].status, 0)
    XCTAssertEqual(serviced, 514)
  }

  func testMalformedAnswerableRecordPoisonsItsExactGroupImmediately() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.offer(record(pasid: 1, tag: 12, last: false, address: 0x4000))
    machine.offer(
      record(pasid: 1, tag: 12, last: false, flags: 0x100 | 0x40 | 0x4 | 0x20 | 0x2 | 0x80,
        address: 0x5000))
    machine.offer(record(pasid: 1, tag: 12, last: true, address: 0x6000))
    var service = AmdViPageRequestService()
    var serviced = 0

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      serviced += 1
      return true
    }

    XCTAssertEqual(batch.consumedRecords, 3)
    XCTAssertEqual(batch.malformedRecords, 1)
    XCTAssertEqual(batch.answeredGroups, 1)
    XCTAssertEqual(serviced, 1)
    XCTAssertEqual(machine.completions.count, 1)
    XCTAssertEqual(machine.completions[0].tag, 12)
    XCTAssertEqual(machine.completions[0].status, 2)
  }

  func testUnsupportedRecordIsNotAnsweredAsIfItWereAPageGroup() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.offer(record(pasid: 1, tag: 13, last: true, type: 2, address: 0x4000))
    var service = AmdViPageRequestService()

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      XCTFail("a malformed record never reaches process faulting")
      return true
    }

    XCTAssertEqual(batch.consumedRecords, 1)
    XCTAssertEqual(batch.malformedRecords, 1)
    XCTAssertEqual(batch.answeredGroups, 0)
    XCTAssertTrue(machine.completions.isEmpty)
    XCTAssertEqual(service.openGroupCount, 0)
  }

  func testPreVisibleResponseBehindAnUnfinishedCommandIsRetriedWithoutDuplication() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.stuck = true
    XCTAssertFalse(
      unit.invalidateDeviceCache(
        device: device, address: 0, span: 0, registers: &registers, memory: &memory),
      "the stuck unit cannot complete the unrelated invalidation now")

    machine.offer(record(pasid: 1, tag: 6, last: true, address: 0x4000))
    var service = AmdViPageRequestService()
    let first = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertTrue(first.responsesPending)
    XCTAssertEqual(first.answeredGroups, 0)
    XCTAssertEqual(service.openGroupCount, 1)
    XCTAssertTrue(machine.completions.isEmpty)

    machine.stuck = false
    let second = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      XCTFail("the group was already serviced")
      return true
    }
    XCTAssertEqual(second.answeredGroups, 1)
    XCTAssertFalse(second.responsesPending)
    XCTAssertEqual(service.openGroupCount, 0)
    XCTAssertEqual(machine.completions.count, 1)
    XCTAssertEqual(machine.completions[0].tag, 6)
    XCTAssertEqual(machine.completions[0].pasid, 1)
    XCTAssertEqual(machine.completions[0].status, 0)
  }

  func testUncertainVisibleResponseIsPolledWithTheSameIdentityBeforeTheTagIsReusable() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.offer(record(pasid: 1, tag: 9, last: true, address: 0x4000))
    var service = AmdViPageRequestService()
    machine.stuck = true

    let first = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertTrue(first.responsesPending)
    XCTAssertEqual(first.answeredGroups, 0)
    XCTAssertEqual(service.openGroupCount, 1)
    XCTAssertTrue(machine.completions.isEmpty)

    machine.offer(record(pasid: 1, tag: 9, last: true, address: 0x5000))
    let conflict = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      XCTFail("an answering group must never service another page")
      return true
    }
    XCTAssertEqual(conflict.conflictingRecords, 1)
    XCTAssertTrue(conflict.responsesPending)
    XCTAssertEqual(service.openGroupCount, 1)

    machine.stuck = false
    let second = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      XCTFail("an answered group must never service another page")
      return true
    }
    XCTAssertEqual(second.answeredGroups, 1)
    XCTAssertFalse(second.responsesPending)
    XCTAssertEqual(service.openGroupCount, 0)
    XCTAssertEqual(machine.completions.count, 1)
    XCTAssertEqual(machine.completions[0].tag, 9)
    XCTAssertEqual(machine.completions[0].pasid, 1)
    XCTAssertEqual(machine.completions[0].status, 0)
  }

  func testUnrelatedInvalidationDoesNotEraseProofOfAnAlreadyVisibleResponse() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.offer(record(pasid: 1, tag: 12, last: true, address: 0x4000))
    var service = AmdViPageRequestService()
    machine.stuck = true

    let first = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertTrue(first.responsesPending)
    XCTAssertEqual(service.openGroupCount, 1)

    machine.stuck = false
    XCTAssertTrue(
      unit.invalidateDeviceCache(
        device: device, address: 0, span: 0, registers: &registers, memory: &memory),
      "the invalidation cannot pass the still-visible response until that response completes")
    let second = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      XCTFail("the group was already serviced")
      return true
    }
    XCTAssertEqual(second.answeredGroups, 1)
    XCTAssertFalse(second.responsesPending)
    XCTAssertEqual(service.openGroupCount, 0)
    XCTAssertEqual(machine.completions.count, 1)
    XCTAssertEqual(machine.completions[0].tag, 12)
  }

  func testCommandRingRecoveryNeverTurnsAnUncertainVisibleResponseIntoCompletion() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.offer(record(pasid: 1, tag: 11, last: true, address: 0x4000))
    var service = AmdViPageRequestService()
    machine.stuck = true
    let responseSlot = machine.reg[0x2008, default: 0]

    let first = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertTrue(first.responsesPending)
    XCTAssertEqual(service.openGroupCount, 1)
    XCTAssertTrue(machine.completions.isEmpty)

    // Let the response command execute, then make its following completion
    // wait illegal before it can store completion evidence. Software can no
    // longer know whether the response itself completed, even though this
    // particular model run did execute it. Ring recovery must not turn the
    // generation word into false completion evidence, and the group can never
    // be answered a second time.
    let commands = machine.reg[0x08, default: 0] & 0x000f_ffff_ffff_f000
    machine.words[commands + (responseSlot + 16) % 4096] = 9 << 60
    machine.stuck = false
    let recovered = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      XCTFail("an uncertain visible response must never be serviced again")
      return true
    }
    XCTAssertTrue(recovered.responsesPending)
    XCTAssertEqual(recovered.answeredGroups, 0)
    XCTAssertEqual(service.openGroupCount, 1)
    XCTAssertTrue(service.unresolvedRequests(device: device, pasid: 1))
    XCTAssertEqual(machine.completions.count, 1)
    XCTAssertEqual(machine.reg[0x2000, default: 1], 0, "ring recovery reset the head")
    XCTAssertEqual(machine.reg[0x2008, default: 1], 0, "ring recovery reset the tail")

    let afterRecovery = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      XCTFail("an uncertain visible response must never be serviced again")
      return true
    }
    XCTAssertTrue(afterRecovery.responsesPending)
    XCTAssertEqual(afterRecovery.answeredGroups, 0)
    XCTAssertEqual(service.openGroupCount, 1)
    XCTAssertEqual(machine.completions.count, 1, "no duplicate response was written")
  }

  func testOverflowFailsEveryStillCollectingGroupAfterTheRingDrains() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.offer(record(pasid: 1, tag: 10, last: false, address: 0x4000))
    // Fill the rest of the circular log. The final offer overflows rather
    // than becoming a present record, so the open group can never rely on a
    // later last-page mark arriving.
    for tag: UInt16 in 0..<512 where tag != 10 {
      machine.offer(record(pasid: 1, tag: tag, last: true, address: 0x8000))
    }
    var service = AmdViPageRequestService()

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }

    XCTAssertTrue(batch.lostRequests)
    XCTAssertEqual(batch.consumedRecords, 511)
    XCTAssertEqual(service.openGroupCount, 0)
    XCTAssertEqual(machine.completions.count, 511)
    guard let openGroupAnswer = machine.completions.first(where: { $0.tag == 10 })
    else { return XCTFail("the still-open group was not failed") }
    XCTAssertEqual(openGroupAnswer.status, 2)
  }

  /// Identity removal uses open-addressed deletion rather than tombstones:
  /// repeated completion and reuse cycles must not lose or resurrect exact
  /// `(device, PASID)` evidence as neighboring entries are shifted back.
  func testRetirementIdentityIndexSurvivesRemovalAndReuseAcrossCycles() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    var service = AmdViPageRequestService()
    let devices = (0..<64).map { UInt16(0x100 + $0) }

    for _ in 0..<6 {
      for id in devices {
        machine.offer(
          record(pasid: 1, tag: 21, last: false, address: 0x4000, device: id))
      }
      _ = service.drain(
        unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
      ) { _ in true }
      XCTAssertEqual(service.openGroupCount, 64)
      for id in devices {
        XCTAssertTrue(service.unresolvedRequests(device: id, pasid: 1))
      }

      for id in devices.reversed() where id & 1 == 0 {
        machine.offer(
          record(pasid: 1, tag: 21, last: true, address: 0x5000, device: id))
      }
      _ = service.drain(
        unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
      ) { _ in true }
      for id in devices {
        XCTAssertEqual(
          service.unresolvedRequests(device: id, pasid: 1), id & 1 != 0,
          "the exact completed identity was removed without disturbing its neighbors")
      }

      for id in devices where id & 1 != 0 {
        machine.offer(
          record(pasid: 1, tag: 21, last: true, address: 0x5000, device: id))
      }
      _ = service.drain(
        unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
      ) { _ in true }
      XCTAssertEqual(service.openGroupCount, 0)
      for id in devices {
        XCTAssertFalse(service.unresolvedRequests(device: id, pasid: 1))
      }
    }
  }

  /// PASID retirement probes are part of the removal path. Their cost is
  /// bounded by fixed service storage and must not become dependent on how
  /// many unrelated tags fill that storage.
  func testUnresolvedRequestProbeStaysFlatAtCapacity() {
    func measure(_ groups: Int) -> UInt64 {
      var (machine, unit, memory, registers) = started()
      let domain = domain(processes: [100, 101, 102, 103, 104, 105, 106, 107])
      var service = AmdViPageRequestService()
      var offered = 0
      while offered < groups {
        let batchCount = min(511, groups - offered)
        for index in 0..<batchCount {
          machine.offer(
            record(
              pasid: UInt32((offered + index) % 8 + 1), tag: UInt16(offered + index),
              last: false, address: UInt64(0x4000 + (offered + index) * 0x1000)))
        }
        _ = service.drain(
          unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
        ) { _ in true }
        offered += batchCount
      }
      guard service.openGroupCount == groups else {
        XCTFail("service did not retain the requested population")
        return .max
      }
      let clock = ContinuousClock()
      var best = UInt64.max
      for _ in 0..<3 {
        let start = clock.now
        for probe in 0..<4_000 {
          let pasid = UInt32(probe % 8 + 1)
          if !service.unresolvedRequests(device: device, pasid: pasid) {
            preconditionFailure("live group was not reported unresolved")
          }
          if service.unresolvedRequests(device: device, pasid: pasid + 8) {
            preconditionFailure("an inactive PASID aliased a live group")
          }
        }
        let elapsed = clock.now - start
        let nanos = UInt64(elapsed.components.seconds) * 1_000_000_000
          + UInt64(elapsed.components.attoseconds / 1_000_000_000)
        best = min(best, nanos)
      }
      return best
    }
    let eight = measure(8)
    let full = measure(512)
    print("amd-vi page-request unresolved probe benchmark: \(eight) ns at 8 groups, \(full) ns at 512")
    XCTAssertLessThan(full, eight * 4 + 1_000_000)
  }
}
