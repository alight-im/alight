import TarwinABI
import TarwinIPCServices
import XCTest

/// Death attribution in the boot window: a dying process or a closing
/// kernel-held endpoint is named exactly, withdrawn once, and never
/// attributed twice; ordinary deaths are not the boot chain's.
final class BootDeathTests: XCTestCase {

  private func makeRegisteredTable() -> (
    TableStorage, BootServiceTable, BootServiceRegistration, UnsafeRawBufferPointer
  ) {
    let storage = TableStorage(count: 8)
    var table = storage.makeTable()
    let name = nameBytes("devicekit.manager")
    let outcome = table.register(name: name, process: 777, endpoint: 4242)
    guard case .registered(let registration) = outcome else {
      fatalError("registration failed")
    }
    return (storage, table, registration, name)
  }

  private func reportBuffer(_ capacity: Int) -> UnsafeMutableBufferPointer<UInt8> {
    let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: capacity)
    buffer.initialize(repeating: 0)
    return buffer
  }

  private func string(_ buffer: UnsafeMutableBufferPointer<UInt8>, _ count: Int) -> String {
    var bytes: [UInt8] = []
    for index in 0..<min(count, buffer.count) { bytes.append(buffer[index]) }
    return String(decoding: bytes, as: UTF8.self)
  }

  func testProcessDeathIsAttributedWithdrawnAndNeverTwice() {
    let (storage, initial, registration, _) = makeRegisteredTable()
    defer { storage.destroy() }
    var table = initial
    let report = reportBuffer(64)
    defer {
      report.deinitialize()
      report.deallocate()
    }

    let outcome = BootServiceDeath.processDied(777, registry: &table, report: report)
    guard case .bootService(let found, let nameLength) = outcome else {
      return XCTFail("expected attribution, got \(outcome)")
    }
    XCTAssertEqual(found, registration)
    XCTAssertEqual(nameLength, "devicekit.manager".utf8.count)
    XCTAssertEqual(string(report, nameLength), "devicekit.manager")

    // Withdrawn: no lookup of any shape returns the dead service again,
    // and a repeated death is not the boot chain's.
    XCTAssertNil(table.lookupProcess(777))
    XCTAssertNil(table.lookupEndpoint(4242))
    XCTAssertEqual(
      BootServiceDeath.processDied(777, registry: &table, report: report), .notBootService)
    XCTAssertEqual(table.count, 0)
  }

  func testOrdinaryProcessDeathIsNotAttributed() {
    let (storage, initial, _, _) = makeRegisteredTable()
    defer { storage.destroy() }
    var table = initial
    let report = reportBuffer(64)
    defer {
      report.deinitialize()
      report.deallocate()
    }
    XCTAssertEqual(
      BootServiceDeath.processDied(999, registry: &table, report: report), .notBootService)
    // The live registration is untouched by a stranger's death.
    XCTAssertNotNil(table.lookupProcess(777))
    XCTAssertEqual(table.count, 1)
  }

  func testKernelHeldEndpointCloseIsAttributed() {
    let (storage, initial, registration, _) = makeRegisteredTable()
    defer { storage.destroy() }
    var table = initial
    let report = reportBuffer(64)
    defer {
      report.deinitialize()
      report.deallocate()
    }
    let outcome = BootServiceDeath.endpointClosed(4242, registry: &table, report: report)
    guard case .bootService(let found, _) = outcome else {
      return XCTFail("expected attribution, got \(outcome)")
    }
    XCTAssertEqual(found, registration)
    XCTAssertEqual(table.count, 0)
  }

  func testConsumedEndpointCloseIsNotTheBootChains() {
    let (storage, initial, registration, _) = makeRegisteredTable()
    defer { storage.destroy() }
    var table = initial
    let report = reportBuffer(64)
    defer {
      report.deinitialize()
      report.deallocate()
    }
    // The wiring consumed the peer end into a startup message: its close
    // afterward is the consuming service's affair, never this table's.
    XCTAssertTrue(table.consumeEndpoint(token: registration.token))
    XCTAssertEqual(
      BootServiceDeath.endpointClosed(4242, registry: &table, report: report), .notBootService)
    // The process registration survives — the service itself is alive.
    XCTAssertNotNil(table.lookupProcess(777))
  }

  func testShortReportBufferIsExactAboutTruncation() {
    let (storage, initial, _, _) = makeRegisteredTable()
    defer { storage.destroy() }
    var table = initial
    let report = reportBuffer(5)
    defer {
      report.deinitialize()
      report.deallocate()
    }
    let outcome = BootServiceDeath.processDied(777, registry: &table, report: report)
    guard case .bootService(_, let nameLength) = outcome else {
      return XCTFail("expected attribution, got \(outcome)")
    }
    XCTAssertEqual(nameLength, "devicekit.manager".utf8.count)
    XCTAssertEqual(string(report, 5), "devic")
  }

  /// After the supervision handoff a death of the same process is init's
  /// service lifecycle, not a kernel-fatal boot death. Attribution becomes
  /// inert without withdrawing or rewriting the frozen registration census:
  /// the ordering edge is exactly the table's terminal handoff transition.
  func testDeathAfterSupervisionHandoffIsNotAttributed() {
    let (storage, initial, _, _) = makeRegisteredTable()
    defer { storage.destroy() }
    var table = initial
    let report = reportBuffer(64)
    defer {
      report.deinitialize()
      report.deallocate()
    }

    XCTAssertEqual(
      table.endBootWindow(),
      BootServiceHandoff(newlyEnded: true, registrations: 1, consumedEndpoints: 0))
    XCTAssertEqual(
      BootServiceDeath.processDied(777, registry: &table, report: report), .notBootService)
    XCTAssertEqual(
      BootServiceDeath.endpointClosed(4242, registry: &table, report: report), .notBootService)
    XCTAssertEqual(table.count, 1)
    XCTAssertEqual(table.consumedEndpointCount, 0)
    XCTAssertNil(table.lookupProcess(777))
    XCTAssertNil(table.lookupEndpoint(4242))
  }
}
