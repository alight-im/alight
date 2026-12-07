import TarwinArchHostedMachine
import TarwinTrace
import XCTest

@testable import TarwinArchHostedTrace

/// A shape-valid terminal panic record in the kernel log's wire format.
/// The panic package owns the 56-byte payload's semantics; trace evidence
/// validation requires only the correct category, level and length.
private func terminalLogRecord(monotonicNanos: UInt64 = 900) -> [UInt8] {
  let entry = KernelLogEntry(
    monotonicNanos: monotonicNanos, category: .panic, level: .fault,
    length: 56, truncated: false)
  var record = [UInt8](repeating: 0, count: Int(KernelLogWireLayout.recordBytes))
  encodeKernelLogRecord(entry) { record[Int($0)] = $1 }
  return record
}

private func terminalLogTail(records: Int) -> [UInt8] {
  (0..<records).flatMap { terminalLogRecord(monotonicNanos: 900 + UInt64($0)) }
}

/// What the panic path snapshots of a stopped machine.
private struct Snapshots: PanicSnapshots {
  var cpus: UInt32 = 2
  var log: [UInt8] = terminalLogRecord()
  var cpuCount: UInt32 { cpus }
  func registerByteCount(cpu: UInt32) -> UInt32 { 16 }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    // Byte zero is the capture-status byte required by the production
    // record format; the following bytes are this test's register content.
    offset == 0 ? PanicLayout.capturedStopSourceLowest : UInt8(truncatingIfNeeded: cpu &* 16 &+ offset)
  }
  func frameCount(cpu: UInt32) -> UInt16 { 2 }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 { 0xffff_8000_0010_0000 + UInt64(index) }
  var logBytes: UInt64 { UInt64(log.count) }
  var traceBytes: UInt64 { 0 }
  func logByte(_ offset: UInt64) -> UInt8 { log[Int(offset)] }
  func traceByte(_ offset: UInt64) -> UInt8 { 0 }
}

/// What the logger's archive holds after a boot's collection: each record
/// handed over whole, in order.
private final class Archive {
  var records: [[UInt8]] = []
  private var open: [UInt8]?

  func collect(_ stores: HostedPanicStores) -> HostedPanicCollection {
    stores.collect(
      beginArchive: {
        self.open = [UInt8](repeating: 0, count: Int($0))
        return true
      },
      archiveByte: {
        self.open?[Int($0)] = $1
        return true
      },
      finishArchive: {
        guard let record = self.open else { return false }
        self.records.append(record)
        self.open = nil
        return true
      })
  }
}

/// Section 28.4 rule 2 with tarwin-trace's own store over the hosted
/// firmware: the panic record in the reserved region and in the firmware's
/// persistent error store, collected at the next boot.
final class PanicStoresTests: XCTestCase {
  private func platform(
    reservedBytes: Int = 16_384,
    _ configuration: HostedErrorStoreConfiguration? = HostedErrorStoreConfiguration()
  ) throws -> (HostedResetDomain, HostedFirmwareErrorStore?) {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: reservedBytes))
    guard let configuration else { return (domain, nil) }
    return (domain, try XCTUnwrap(domain.installErrorStore(configuration)))
  }

  private func boot(
    _ domain: HostedResetDomain, limits: ErstLimits = ErstLimits()
  ) throws -> (HostedMachine, HostedPanicStores) {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 2, counter: .manual(start: 1_000), resetDomain: domain))
    return (machine, HostedPanicStores(machine: machine, limits: limits))
  }

  /// The record the reserved region holds, as `panicSize` bounds it.
  private func reserved(_ stores: HostedPanicStores) -> [UInt8] {
    let size = panicSize(stores.reservedCapacity, { stores.reservedByte($0) })
    return (0..<size).map { stores.reservedByte($0) }
  }

  private func end(_ machine: HostedMachine, _ stores: HostedPanicStores, _ kind: HostedResetKind) {
    XCTAssertTrue(stores.close())
    XCTAssertTrue(machine.reset(kind))
    machine.powerOff()
  }

  func testThePublishedTableIsAStoreToTheTraceLayer() throws {
    let (domain, firmware) = try platform()
    let (machine, stores) = try boot(domain)
    let store = try XCTUnwrap(stores.firmware)
    // The range the interpreter found by running the table's instructions
    // is the memory the platform exchanges records through.
    XCTAssertEqual(store.rangeBytes, UInt64(try XCTUnwrap(firmware).errorLogRange.count))
    XCTAssertNotNil(store.platform.loadByte(physical: store.rangeBase + store.rangeBytes - 1))
    XCTAssertNil(store.platform.loadByte(physical: store.rangeBase + store.rangeBytes))
    XCTAssertEqual(store.recordCount(), 0)
    XCTAssertNil(store.nextRecordIdentifier())
    end(machine, stores, .warm)

    // A platform without one.
    let (bare, _) = try platform(nil)
    let (_, none) = try boot(bare)
    XCTAssertNil(none.firmware)
    XCTAssertTrue(none.close())
  }

  func testAPanicIsKeptInBothPlacesAndAColdBootFindsItInTheFirmwareStore() throws {
    let (domain, firmware) = try platform()
    var (machine, stores) = try boot(domain)
    let before = machine.counter()
    let result = machine.run(cpu: 0) { stores.capture(.kernelAssertionFailed, Snapshots()) }
    XCTAssertEqual(result, .ramAndFirmware)
    XCTAssertGreaterThan(machine.counter(), before, "the firmware's write took the machine's time")
    let record = reserved(stores)
    XCTAssertFalse(record.isEmpty)
    XCTAssertEqual(try XCTUnwrap(firmware).recordCount, 1)
    XCTAssertEqual(panicRecordCause(UInt64(record.count), { record[Int($0)] }), .kernelAssertionFailed)

    // Power is lost: the reserved region with it, the store not.
    end(machine, stores, .cold)
    (machine, stores) = try boot(domain)
    XCTAssertTrue(reserved(stores).isEmpty)
    let archive = Archive()
    XCTAssertEqual(
      machine.run(cpu: 0) { archive.collect(stores) }, HostedPanicCollection(firmwareStore: true))
    XCTAssertEqual(archive.records, [record])
    XCTAssertEqual(try XCTUnwrap(firmware).recordCount, 0, "collected once")

    end(machine, stores, .warm)
    (machine, stores) = try boot(domain)
    XCTAssertFalse(archive.collect(stores).collected)
    XCTAssertEqual(archive.records.count, 1)
    end(machine, stores, .warm)
  }

  func testAWarmBootFindsTheSameRecordInBothPlaces() throws {
    let (domain, firmware) = try platform()
    var (machine, stores) = try boot(domain)
    XCTAssertEqual(stores.capture(.kernelAssertionFailed, Snapshots()), .ramAndFirmware)
    let record = reserved(stores)
    end(machine, stores, .warm)

    (machine, stores) = try boot(domain)
    let archive = Archive()
    XCTAssertEqual(
      archive.collect(stores), HostedPanicCollection(reservedRegion: true, firmwareStore: true))
    // The same bytes twice: an idempotent archive key makes them one.
    XCTAssertEqual(archive.records, [record, record])
    XCTAssertTrue(reserved(stores).isEmpty, "the region no longer holds a record")
    XCTAssertEqual(try XCTUnwrap(firmware).recordCount, 0)
    end(machine, stores, .warm)
  }

  func testAMachineWithoutAStoreKeepsThePanicInRAMOnly() throws {
    let (domain, _) = try platform(nil)
    var (machine, stores) = try boot(domain)
    XCTAssertEqual(stores.capture(.kernelAssertionFailed, Snapshots()), .ramOnly)
    let record = reserved(stores)
    end(machine, stores, .warm)
    (machine, stores) = try boot(domain)
    let archive = Archive()
    XCTAssertEqual(archive.collect(stores), HostedPanicCollection(reservedRegion: true))
    XCTAssertEqual(archive.records, [record])

    // Nowhere to put a record at all.
    let (empty, firmware) = try platform(reservedBytes: 0)
    let (_, nothing) = try boot(empty)
    XCTAssertEqual(nothing.capture(.kernelAssertionFailed, Snapshots()), .unavailable)
    XCTAssertEqual(try XCTUnwrap(firmware).recordCount, 0, "nothing committed, nothing mirrored")
  }

  func testAStoreThatCannotTakeTheRecordLeavesItInRAM() throws {
    // Full of what another system left.
    let (domain, firmware) = try platform(HostedErrorStoreConfiguration(capacityBytes: 600))
    let other = foreignRecord(0xF00D, bytes: 500)
    XCTAssertTrue(try XCTUnwrap(firmware).deposit(other))
    var (machine, stores) = try boot(domain)
    XCTAssertEqual(stores.capture(.kernelAssertionFailed, Snapshots()), .ramOnly)
    let record = reserved(stores)
    XCTAssertFalse(record.isEmpty)
    end(machine, stores, .warm)

    (machine, stores) = try boot(domain)
    let archive = Archive()
    XCTAssertEqual(archive.collect(stores), HostedPanicCollection(reservedRegion: true))
    XCTAssertEqual(archive.records, [record])
    // Another creator's record is not this kernel's to remove.
    XCTAssertEqual(try XCTUnwrap(firmware).record(identifier: 0xF00D), other)
    end(machine, stores, .warm)

    // Hardware that does not answer.
    let (silent, dead) = try platform()
    try XCTUnwrap(dead).setAvailable(false)
    let (_, unanswered) = try boot(silent)
    XCTAssertEqual(unanswered.capture(.kernelAssertionFailed, Snapshots()), .ramOnly)
    XCTAssertEqual(try XCTUnwrap(dead).recordCount, 0)
  }

  func testFirmwareSlowerThanTheKernelWaitsIsGivenUpOnWithinTheBound() throws {
    let (domain, firmware) = try platform(
      HostedErrorStoreConfiguration(operationMicroseconds: 3_000_000, advertisedMaximumMicroseconds: nil))
    let limits = ErstLimits(minimumWaitMicroseconds: 1_000, maximumWaitMicroseconds: 2_000)
    var (machine, stores) = try boot(domain, limits: limits)
    let before = machine.counter()
    XCTAssertEqual(stores.capture(.kernelAssertionFailed, Snapshots()), .ramOnly)
    let waited = machine.counter() - before
    XCTAssertGreaterThanOrEqual(waited, 1_000_000, "it waited as long as it said it would")
    XCTAssertLessThan(waited, 3_000_000_000, "and no longer than its own bound allows")
    let record = reserved(stores)

    // The panic resets the machine under the write: the firmware never
    // finished, so the store holds no part of the record.
    end(machine, stores, .warm)
    XCTAssertEqual(try XCTUnwrap(firmware).interruptedOperationCount, 1)
    (machine, stores) = try boot(domain, limits: limits)
    let archive = Archive()
    XCTAssertEqual(archive.collect(stores), HostedPanicCollection(reservedRegion: true))
    XCTAssertEqual(archive.records, [record])
    end(machine, stores, .warm)
  }

  func testANewerPanicReplacesTheOneNeverCollected() throws {
    let (domain, firmware) = try platform()
    var (machine, stores) = try boot(domain)
    XCTAssertEqual(stores.capture(.kernelAssertionFailed, Snapshots()), .ramAndFirmware)
    end(machine, stores, .cold)
    (machine, stores) = try boot(domain)
    XCTAssertEqual(
      stores.capture(.kernelAssertionFailed, Snapshots(log: terminalLogRecord(monotonicNanos: 901))),
      .ramAndFirmware)
    let second = reserved(stores)
    XCTAssertEqual(try XCTUnwrap(firmware).recordCount, 1)
    end(machine, stores, .cold)

    (machine, stores) = try boot(domain)
    let archive = Archive()
    XCTAssertEqual(archive.collect(stores), HostedPanicCollection(firmwareStore: true))
    XCTAssertEqual(archive.records, [second])
    end(machine, stores, .warm)
  }

  func testACollectionTheArchiveRefusesLeavesTheRecordWhereItIs() throws {
    let (domain, firmware) = try platform()
    var (machine, stores) = try boot(domain)
    XCTAssertEqual(stores.capture(.kernelAssertionFailed, Snapshots()), .ramAndFirmware)
    let record = reserved(stores)
    end(machine, stores, .warm)
    (machine, stores) = try boot(domain)
    let refused = stores.collect(
      beginArchive: { _ in true }, archiveByte: { _, _ in true }, finishArchive: { false })
    XCTAssertFalse(refused.collected)
    XCTAssertEqual(reserved(stores), record)
    XCTAssertEqual(try XCTUnwrap(firmware).recordCount, 1)
    let archive = Archive()
    XCTAssertEqual(
      archive.collect(stores), HostedPanicCollection(reservedRegion: true, firmwareStore: true))
    end(machine, stores, .warm)
  }

  /// Collection at boot costs what the store holds of this kernel's, one
  /// panic record, however large the record: measured per byte archived.
  func testBenchmarkCaptureAndCollection() throws {
    let (domain, _) = try platform(
      reservedBytes: 65_536, HostedErrorStoreConfiguration(operationMicroseconds: 1))
    let rounds = 200
    let log = terminalLogTail(records: 28)
    let archive = Archive()
    let clock = ContinuousClock()
    var capture = Duration.zero
    var collection = Duration.zero
    for _ in 0..<rounds {
      var (machine, stores) = try boot(domain)
      capture += clock.measure {
        XCTAssertEqual(stores.capture(.kernelAssertionFailed, Snapshots(log: log)), .ramAndFirmware)
      }
      end(machine, stores, .cold)
      (machine, stores) = try boot(domain)
      collection += clock.measure { XCTAssertTrue(archive.collect(stores).firmwareStore) }
      end(machine, stores, .warm)
    }
    XCTAssertEqual(archive.records.count, rounds)
    let bytes = archive.records.reduce(0) { $0 + $1.count }
    func nanoseconds(_ duration: Duration) -> Double {
      Double(duration.components.seconds) * 1e9 + Double(duration.components.attoseconds) / 1e9
    }
    print(
      "panic-stores: capture \(Int(nanoseconds(capture)) / rounds) ns, collection "
        + "\(Int(nanoseconds(collection)) / rounds) ns per panic of \(bytes / rounds) bytes")
  }
}

/// A common platform error record another creator left in the store.
private func foreignRecord(_ identifier: UInt64, bytes: Int) -> [UInt8] {
  var record = [UInt8](repeating: 0xA5, count: bytes)
  record.replaceSubrange(0..<4, with: Array("CPER".utf8))
  for index in 0..<4 { record[20 + index] = UInt8(truncatingIfNeeded: bytes >> (8 * index)) }
  for index in 0..<8 { record[96 + index] = UInt8(truncatingIfNeeded: identifier >> UInt64(8 * index)) }
  return record
}
