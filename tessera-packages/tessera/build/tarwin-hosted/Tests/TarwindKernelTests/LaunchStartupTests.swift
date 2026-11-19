import Foundation
import XCTest
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class LaunchStartupTests: XCTestCase {
  var directory: URL!
  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

  private func boot() throws -> Tarwind {
    try Tarwind.boot(.init(
      diskPath: directory.appendingPathComponent("disk").path,
      systemImagePath: directory.appendingPathComponent("system").path,
      panicRecordPath: "panic", taskExecutablePath: "task"), host: RecordingHost())
  }

  private func outcome(
    _ kernel: Tarwind, _ process: TarwindProcessID,
    _ number: UInt64, _ arguments: [UInt64] = []
  ) -> CallOutcome {
    var words = arguments
    words.append(contentsOf: repeatElement(0, count: max(0, 6 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5]))
    return kernel.gate.call(process: process, registers: &registers)
  }

  private func channel(_ kernel: Tarwind, _ process: TarwindProcessID) -> (UInt64, UInt64) {
    guard case .completed(let created) = outcome(kernel, process, TarwinCall.channelCreate)
    else { fatalError("channel.create blocked") }
    XCTAssertEqual(created.status, 0)
    return (created.first, created.second)
  }

  func testStartupEntryMovesOnceAndNarrowsAwayTransfer() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "startup")
    let (source, _) = channel(kernel, process)
    let narrowed = TarwinRights.read | TarwinRights.write
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      record.withHandlesWriter { parent in
        let result = withStartupEntryStaging(
          entries: [StartupEntryWire(tag: 9, rights: UInt32(narrowed), handle: source)],
          parent: &parent, salt: 7,
          invalidate: { _ in }, retire: { kernel.state.retired.append($0) }
        ) { tags, names, staging in
          XCTAssertEqual(Array(tags), [9])
          XCTAssertEqual(names.count, 1)
          XCTAssertNotEqual(names[0], 0)
          switch staging.reader.pinWithinEpoch(names[0], kind: TarwinKind.channel, need: narrowed) {
          case .found(let grant):
            XCTAssertEqual(grant.rights, narrowed)
            XCTAssertEqual(grant.rights & TarwinRights.transfer, 0)
            grant.drop { kernel.state.retired.append($0) }
          case .invalidHandle:
            XCTFail("staged handle must carry exactly narrowed rights")
          case .wrongType:
            XCTFail("staged handle must carry exactly narrowed rights")
          case .accessDenied:
            XCTFail("staged handle must carry exactly narrowed rights")
          }
          return true
        }
        switch result {
        case .success(let called): XCTAssertTrue(called)
        case .failure(let error): XCTFail("staging failed: \(error)")
        }
        switch parent.reader.pinWithinEpoch(source, kind: TarwinKind.channel, need: 0) {
        case .invalidHandle: break
        case .wrongType:
          XCTFail("submission must consume the parent handle exactly once")
        case .accessDenied:
          XCTFail("submission must consume the parent handle exactly once")
        case .found(let grant):
          grant.drop { kernel.state.retired.append($0) }
          XCTFail("submission must consume the parent handle exactly once")
        }
      }
    }
  }

  func testLauncherOwnedAndReservedTagsRejectWithoutConsuming() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "startup-tags")
    let (source, _) = channel(kernel, process)
    for tag: UInt32 in [1, 2, 3, 8, 12, 13, 14, 15, 4095] {
      kernel.state.lock.withLock {
        let record = kernel.state.processes[process]!
        record.withHandlesWriter { parent in
          let result = withStartupEntryStaging(
            entries: [StartupEntryWire(tag: tag, rights: 0, handle: source)],
            parent: &parent, salt: 7,
            invalidate: { _ in }, retire: { kernel.state.retired.append($0) }
          ) { _, _, _ in true }
          guard case .failure(.invalidArgument) = result else {
            return XCTFail("tag \(tag) must not be parent-suppliable")
          }
        }
      }
    }
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      switch record.handleReader.pinWithinEpoch(source, kind: TarwinKind.channel, need: TarwinRights.transfer) {
      case .found(let grant): grant.drop { kernel.state.retired.append($0) }
      case .invalidHandle:
        XCTFail("rejected entries must leave parent handles untouched")
      case .wrongType:
        XCTFail("rejected entries must leave parent handles untouched")
      case .accessDenied:
        XCTFail("rejected entries must leave parent handles untouched")
      }
    }
  }

  func testStartupEntryTypeAndRightsExpansionAreRejectedBeforeConsumption() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "startup-validation")
    let node = try XCTUnwrap(kernel.grant(process: process,
      .namespace(volume: .data, path: "/", rights: [.transfer, .read])))
    let (channelHandle, _) = channel(kernel, process)
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      record.withHandlesWriter { parent in
        let wrongType = withStartupEntryStaging(
          entries: [StartupEntryWire(tag: 9, rights: 0, handle: node)],
          parent: &parent, salt: 7,
          invalidate: { _ in }, retire: { kernel.state.retired.append($0) }
        ) { _, _, _ in true }
        guard case .failure(.wrongType) = wrongType else {
          return XCTFail("StdIn must require Channel or File")
        }
        let expansion = withStartupEntryStaging(
          entries: [StartupEntryWire(tag: 4096, rights: UInt32(TarwinRights.execute), handle: channelHandle)],
          parent: &parent, salt: 7,
          invalidate: { _ in }, retire: { kernel.state.retired.append($0) }
        ) { _, _, _ in true }
        guard case .failure(.accessDenied) = expansion else {
          return XCTFail("narrowing must never expand source rights")
        }
      }
      switch record.handleReader.pinWithinEpoch(channelHandle, kind: TarwinKind.channel, need: TarwinRights.transfer) {
      case .found(let grant): grant.drop { kernel.state.retired.append($0) }
      case .invalidHandle:
        XCTFail("validation failure consumed a handle")
      case .wrongType:
        XCTFail("validation failure consumed a handle")
      case .accessDenied:
        XCTFail("validation failure consumed a handle")
      }
    }
  }

  func testStartupEntryWireParsesExactLittleEndianLayout() {
    var bytes = [UInt8](repeating: 0, count: 32)
    bytes[0] = 9
    bytes[4] = 0x0c
    bytes[8] = 0x78
    bytes[9] = 0x56
    bytes[16] = 0x00
    bytes[20] = 0x00
    bytes[24] = 0x99
    let parsed = bytes.withUnsafeBytes {
      StartupEntryWire.parse($0, count: 2)
    }
    XCTAssertEqual(parsed, [
      StartupEntryWire(tag: 9, rights: 0x0c, handle: 0x5678),
      StartupEntryWire(tag: 0, rights: 0, handle: 0x99),
    ])
    XCTAssertNil(bytes.withUnsafeBytes { StartupEntryWire.parse($0, count: 3) })
  }
}
