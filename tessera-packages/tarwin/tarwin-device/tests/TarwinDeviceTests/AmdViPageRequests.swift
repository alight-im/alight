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
