import KCore
import TarwinArchHostedMachine
import XCTest

@testable import TarwinArchHostedBoot
@testable import TarwinBoot

/// tarwin-boot's runtime-services admission, serialized caller and argument
/// contract running against the hosted machine's real runtime firmware: the
/// tables are the port's checksummed bytes, the calling-convention
/// transition is the port's marshalling, and every service answer is the
/// firmware model's own state rather than a scripted status.
final class RuntimeServicesPortTests: XCTestCase {
  private struct BufferSource: ByteSource {
    let bytes: UnsafeRawBufferPointer
    func byteCount() -> UInt64 { UInt64(bytes.count) }
    func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  }

  private struct Platform {
    let domain: HostedResetDomain
    let services: HostedRuntimeServices
    let machine: HostedMachine
    let invoker: HostedRuntimeServiceInvoker
  }

  private func platform(
    _ configuration: HostedRuntimeServicesConfiguration = HostedRuntimeServicesConfiguration(
      nonVolatileWriteMicroseconds: 0)
  ) throws -> Platform {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let services = try XCTUnwrap(domain.installRuntimeServices(configuration))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: domain))
    let invoker = try XCTUnwrap(HostedRuntimeServiceInvoker(machine: machine))
    return Platform(domain: domain, services: services, machine: machine, invoker: invoker)
  }

  /// One admitted caller over freshly published tables, with the buffer
  /// pinned in a box for the life of the test.
  private final class TableMemory {
    let buffer = UnsafeMutableRawBufferPointer.allocate(
      byteCount: hostedUEFITableWindowBytes, alignment: 16)
    deinit { buffer.deallocate() }
  }

  private func admit(
    _ memory: TableMemory, offered: HostedRuntimeServiceSet = .all
  ) throws -> UEFIRuntimeServiceCaller {
    guard publishHostedUEFITables(
      into: memory.buffer, entryBase: HostedRuntimeServicesConfiguration().runtimeRegions[0].physicalBase,
      offered: offered) != nil
    else {
      throw NSError(domain: "publish", code: 1)
    }
    let source = BufferSource(bytes: UnsafeRawBufferPointer(memory.buffer))
    switch TarwinBoot.admitUEFIRuntimeServices(source, systemTable: 0) {
    case .failure(let failure):
      throw NSError(domain: "admission", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(failure)"])
    case .success(let table):
      return UEFIRuntimeServiceCaller(table: table)
    }
  }

  // MARK: Table publication and admission

  func testProductionAdmissionAcceptsThePublishedTables() throws {
    let memory = TableMemory()
    let caller = try admit(memory)
    XCTAssertEqual(caller.table.systemTableAddress, 0)
    XCTAssertEqual(caller.table.runtimeTableAddress, UInt64(hostedUEFIRuntimeTableOffset))
    // Every service the interface defines has its hosted entry point in
    // declaration order.
    let entryBase = HostedRuntimeServicesConfiguration().runtimeRegions[0].physicalBase
    var raw: UInt8 = 0
    while raw < 14 {
      if let service = UEFIRuntimeService(rawValue: raw),
        let entryPoint = caller.table.entryPoint(service)
      {
        XCTAssertEqual(entryPoint, hostedUEFIEntryPoint(service, entryBase: entryBase))
        XCTAssertEqual(entryPoint & 0xF, 0)
        XCTAssertGreaterThanOrEqual(entryPoint, entryBase)
        XCTAssertLessThan(entryPoint, entryBase + 14 * 16)
      }
      raw += 1
    }
  }

  func testPublicationRefusesAnEntryBaseThatCannotHoldAlignedSlots() throws {
    let memory = TableMemory()
    XCTAssertNil(
      publishHostedUEFITables(
        into: memory.buffer, entryBase: 7,
        offered: .all),
      "a byte-granular base cannot form the entry window")
    XCTAssertNil(
      publishHostedUEFITables(
        into: memory.buffer, entryBase: UInt64.max - 15,
        offered: .all),
      "an overflowing base cannot form every entry address")
  }

  func testTheTransitionRefusesAnAddressOutsideTheEntryWindowBeforeFirmwareEntry() throws {
    let rig = try platform()
    let before = rig.services.counts
    XCTAssertEqual(
      rig.invoker.invoke(0x10, 0, 0, 0, 0, 0), UEFIStatus.unsupported.rawValue,
      "a small foreign integer is not a service identity")
    XCTAssertEqual(
      rig.invoker.invoke(
        HostedRuntimeServicesConfiguration().runtimeRegions[0].physicalBase + 1,
        0, 0, 0, 0, 0),
      UEFIStatus.unsupported.rawValue,
      "an unaligned address in the window is no published slot")
    XCTAssertEqual(rig.services.counts, before, "no firmware service ran")
  }

  func testAdmissionRefusesTamperedAndIncompleteTables() throws {
    let memory = TableMemory()
    guard publishHostedUEFITables(
      into: memory.buffer,
      entryBase: HostedRuntimeServicesConfiguration().runtimeRegions[0].physicalBase) != nil
    else { return XCTFail() }
    memory.buffer[40] ^= 0xff
    let source = BufferSource(bytes: UnsafeRawBufferPointer(memory.buffer))
    guard case .failure(let failure) = TarwinBoot.admitUEFIRuntimeServices(source, systemTable: 0)
    else { return XCTFail("a corrupted system table must not admit") }
    XCTAssertEqual(failure, .systemTableChecksumMismatch)

    // A firmware that does not publish a required service is exact
    // evidence, not a machine the composition can boot with.
    let missing = TableMemory()
    guard publishHostedUEFITables(
      into: missing.buffer,
      entryBase: HostedRuntimeServicesConfiguration().runtimeRegions[0].physicalBase,
      offered: [.getTime]) != nil
    else { return XCTFail() }
    let incomplete = BufferSource(bytes: UnsafeRawBufferPointer(missing.buffer))
    guard case .failure(let second) = TarwinBoot.admitUEFIRuntimeServices(incomplete, systemTable: 0)
    else { return XCTFail("a table without required services must not admit") }
    guard case .absentRequiredService = second else {
      return XCTFail("the refusal names the missing service, got \(second)")
    }
  }

  // MARK: Time services over the production caller

  func testTheClockIsSetAndReadThroughTheProductionCaller() throws {
    let rig = try platform()
    let memory = TableMemory()
    let caller = try admit(memory)
    rig.machine.run(cpu: 0) {
      var timeStorage = [UInt8](repeating: 0, count: 16)
      var capabilitiesStorage = [UInt8](repeating: 0, count: 12)
      // A clock never set answers deviceError, as firmware does.
      timeStorage.withUnsafeMutableBytes { time in
        let unread = caller.getTime(
          time: UInt64(UInt(bitPattern: time.baseAddress!)), invoke: rig.invoker.invoke)
        guard case .success(let status) = unread else { return XCTFail() }
        XCTAssertEqual(status, .deviceError)
      }
      let set = HostedFirmwareTime(year: 2026, month: 3, day: 9, hour: 14, minute: 30, second: 45)
      writeTestTime(set, into: &timeStorage)
      timeStorage.withUnsafeMutableBytes { time in
        let written = caller.setTime(
          time: UInt64(UInt(bitPattern: time.baseAddress!)), invoke: rig.invoker.invoke)
        guard case .success(let status) = written else { return XCTFail() }
        XCTAssertEqual(status, .success)
      }
      timeStorage.withUnsafeMutableBytes { time in
        capabilitiesStorage.withUnsafeMutableBytes { capabilities in
          let read = caller.getTime(
            time: UInt64(UInt(bitPattern: time.baseAddress!)),
            capabilities: UInt64(UInt(bitPattern: capabilities.baseAddress!)),
            invoke: rig.invoker.invoke)
          guard case .success(let status) = read else { return XCTFail() }
          XCTAssertEqual(status, .success)
        }
      }
      let back = readTestTime(from: timeStorage)
      XCTAssertEqual(back.year, 2026)
      XCTAssertEqual(back.month, 3)
      XCTAssertEqual(back.day, 9)
      XCTAssertEqual(back.hour, 14)
      XCTAssertEqual(back.minute, 30)
    }
  }

  func testTheWakeAlarmArmsAndReportsThroughTheWire() throws {
    let rig = try platform()
    let memory = TableMemory()
    let caller = try admit(memory)
    rig.machine.run(cpu: 0) {
      var timeStorage = [UInt8](repeating: 0, count: 16)
      writeTestTime(
        HostedFirmwareTime(year: 2026, month: 1, day: 1), into: &timeStorage)
      timeStorage.withUnsafeMutableBytes { time in
        _ = caller.setTime(time: UInt64(UInt(bitPattern: time.baseAddress!)), invoke: rig.invoker.invoke)
      }
      var alarm = [UInt8](repeating: 0, count: 16)
      writeTestTime(
        HostedFirmwareTime(year: 2100, month: 1, day: 1), into: &alarm)
      alarm.withUnsafeMutableBytes { time in
        let armed = caller.setWakeupTime(
          enable: true, time: UInt64(UInt(bitPattern: time.baseAddress!)),
          invoke: rig.invoker.invoke)
        guard case .success(let status) = armed else { return XCTFail() }
        XCTAssertEqual(status, .success)
      }
      var flags = [UInt8](repeating: 0, count: 2)
      var when = [UInt8](repeating: 0, count: 16)
      flags.withUnsafeMutableBytes { pair in
        when.withUnsafeMutableBytes { time in
          let read = caller.getWakeupTime(
            enabled: UInt64(UInt(bitPattern: pair.baseAddress!)),
            pending: UInt64(UInt(bitPattern: pair.baseAddress! + 1)),
            time: UInt64(UInt(bitPattern: time.baseAddress!)),
            invoke: rig.invoker.invoke)
          guard case .success(let status) = read else { return XCTFail() }
          XCTAssertEqual(status, .success)
        }
      }
      XCTAssertEqual(flags[0], 1, "the alarm is armed")
      XCTAssertEqual(readTestTime(from: when).year, 2100)
      // Disarming needs no time pointer, exactly as the interface states.
      let disarmed = caller.setWakeupTime(enable: false, time: 0, invoke: rig.invoker.invoke)
      guard case .success(let status) = disarmed else { return XCTFail() }
      XCTAssertEqual(status, .success)
    }
  }

  // MARK: Variables over the production caller

  private final class VariableMemory {
    let name = UnsafeMutableRawBufferPointer.allocate(byteCount: 128, alignment: 2)
    let vendor = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 8)
    let attributes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4, alignment: 4)
    let dataSize = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
    let data = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
    deinit {
      name.deallocate()
      vendor.deallocate()
      attributes.deallocate()
      dataSize.deallocate()
      data.deallocate()
    }

    func writeName(_ text: String) {
      for index in 0..<64 {
        name.baseAddress!.advanced(by: index * 2).storeBytes(of: UInt16(0), as: UInt16.self)
      }
      for (index, unit) in Array(text.utf16).enumerated() {
        name.baseAddress!.advanced(by: index * 2).storeBytes(of: unit, as: UInt16.self)
      }
    }

    func readName() -> String {
      var units: [UInt16] = []
      for index in 0..<64 {
        let unit = name.load(fromByteOffset: index * 2, as: UInt16.self)
        if unit == 0 { break }
        units.append(unit)
      }
      return String(utf16CodeUnits: units, count: units.count)
    }

    func writeVendor(_ guid: HostedGUID) {
      for (index, byte) in guid.bytes.enumerated() { vendor[index] = byte }
    }

    func address(_ buffer: UnsafeMutableRawBufferPointer) -> UInt64 {
      UInt64(UInt(bitPattern: buffer.baseAddress!))
    }
  }

  private let variableVendor = HostedGUID(0x7465_7373, 0x6572, 0x6121, 0x0102_0304_0506_0708)
  private let durableAttributes: UInt32 = 0x01 | 0x02 | 0x04

  func testAVariableIsWrittenReadEnumeratedAndDeletedThroughTheWire() throws {
    let rig = try platform()
    let memory = TableMemory()
    let caller = try admit(memory)
    let wire = VariableMemory()
    rig.machine.run(cpu: 0) {
      wire.writeName("BootOrder")
      wire.writeVendor(variableVendor)
      wire.dataSize.baseAddress!.storeBytes(of: UInt64(4), as: UInt64.self)
      for (index, byte) in [UInt8(9), 8, 7, 6].enumerated() { wire.data[index] = byte }

      let written = caller.setVariable(
        name: wire.address(wire.name), vendor: wire.address(wire.vendor),
        attributes: durableAttributes, dataSize: 4, data: wire.address(wire.data),
        invoke: rig.invoker.invoke)
      guard case .success(let writtenStatus) = written else { return XCTFail() }
      XCTAssertEqual(writtenStatus, .success)

      // Read with the exact capacity: the attributes and bytes come back.
      wire.dataSize.baseAddress!.storeBytes(of: UInt64(16), as: UInt64.self)
      for index in 0..<16 { wire.data[index] = 0 }
      let read = caller.getVariable(
        name: wire.address(wire.name), vendor: wire.address(wire.vendor),
        attributes: wire.address(wire.attributes), dataSize: wire.address(wire.dataSize),
        data: wire.address(wire.data), invoke: rig.invoker.invoke)
      guard case .success(let readStatus) = read else { return XCTFail() }
      XCTAssertEqual(readStatus, .success)
      XCTAssertEqual(wire.attributes.load(as: UInt32.self), durableAttributes)
      XCTAssertEqual(wire.dataSize.load(as: UInt64.self), 4)
      XCTAssertEqual([wire.data[0], wire.data[1], wire.data[2], wire.data[3]], [9, 8, 7, 6])

      // The sizing protocol: a small buffer copies nothing and answers the
      // size the variable needs.
      wire.dataSize.baseAddress!.storeBytes(of: UInt64(2), as: UInt64.self)
      let small = caller.getVariable(
        name: wire.address(wire.name), vendor: wire.address(wire.vendor),
        attributes: wire.address(wire.attributes), dataSize: wire.address(wire.dataSize),
        data: wire.address(wire.data), invoke: rig.invoker.invoke)
      guard case .success(let smallStatus) = small else { return XCTFail() }
      XCTAssertEqual(smallStatus, .bufferTooSmall)
      XCTAssertEqual(wire.dataSize.load(as: UInt64.self), 4)

      // Enumeration from the empty name reaches the variable, then ends.
      wire.writeName("")
      wire.dataSize.baseAddress!.storeBytes(of: UInt64(128), as: UInt64.self)
      wire.attributes.baseAddress!.storeBytes(of: UInt32(0), as: UInt32.self)
      var found = false
      for _ in 0..<8 {
        let step = caller.getNextVariableName(
          nameSize: wire.address(wire.dataSize), name: wire.address(wire.name),
          vendor: wire.address(wire.vendor), invoke: rig.invoker.invoke)
        guard case .success(let stepStatus) = step else { return XCTFail() }
        if stepStatus == .notFound { break }
        XCTAssertEqual(stepStatus, .success)
        XCTAssertEqual(wire.readName(), "BootOrder")
        found = true
      }
      XCTAssertTrue(found, "enumeration reaches the variable")

      // Deletion is the interface's zero-data write; the read afterwards
      // is not-found evidence.
      let deleted = caller.setVariable(
        name: wire.address(wire.name), vendor: wire.address(wire.vendor),
        attributes: 0, dataSize: 0, data: 0, invoke: rig.invoker.invoke)
      guard case .success(let deletedStatus) = deleted else { return XCTFail() }
      XCTAssertEqual(deletedStatus, .success)
      wire.writeName("BootOrder")
      wire.dataSize.baseAddress!.storeBytes(of: UInt64(16), as: UInt64.self)
      let gone = caller.getVariable(
        name: wire.address(wire.name), vendor: wire.address(wire.vendor),
        attributes: wire.address(wire.attributes), dataSize: wire.address(wire.dataSize),
        data: wire.address(wire.data), invoke: rig.invoker.invoke)
      guard case .success(let goneStatus) = gone else { return XCTFail() }
      XCTAssertEqual(goneStatus, .notFound)
    }
  }

  func testVariableInfoAnswersTheStoreSizesThroughTheWire() throws {
    let storeBytes = 160 * 1024
    let variableBytes = 4096
    let rig = try platform(
      HostedRuntimeServicesConfiguration(
        nonVolatileBytes: storeBytes, maximumVariableBytes: variableBytes,
        nonVolatileWriteMicroseconds: 0))
    let memory = TableMemory()
    let caller = try admit(memory)
    rig.machine.run(cpu: 0) {
      var words = [UInt64](repeating: 0, count: 3)
      words.withUnsafeMutableBytes { storage in
        let answer = caller.queryVariableInfo(
          attributes: durableAttributes,
          maximumVariableStorageSize: UInt64(UInt(bitPattern: storage.baseAddress!)),
          remainingVariableStorageSize: UInt64(UInt(bitPattern: storage.baseAddress! + 8)),
          maximumVariableSize: UInt64(UInt(bitPattern: storage.baseAddress! + 16)),
          invoke: rig.invoker.invoke)
        guard case .success(let status) = answer else { return XCTFail() }
        XCTAssertEqual(status, .success)
      }
      XCTAssertEqual(words[0], UInt64(storeBytes), "the configured store size crosses the wire")
      XCTAssertEqual(words[1], UInt64(storeBytes), "nothing is stored yet")
      XCTAssertEqual(words[2], UInt64(variableBytes), "the configured variable limit crosses the wire")
    }
  }

  // MARK: Monotonic count, reset and capsules

  func testTheMonotonicCountNeverRepeatsAcrossAWarmReset() throws {
    let rig = try platform()
    let memory = TableMemory()
    let caller = try admit(memory)
    var first: UInt32 = 0
    var second: UInt32 = 0
    rig.machine.run(cpu: 0) {
      var storage = [UInt32](repeating: 0, count: 2)
      storage.withUnsafeMutableBytes { count in
        let one = caller.getNextHighMonotonicCount(
          count: UInt64(UInt(bitPattern: count.baseAddress!)), invoke: rig.invoker.invoke)
        guard case .success(let status) = one else { return XCTFail() }
        XCTAssertEqual(status, .success)
        first = count.baseAddress!.load(as: UInt32.self)
        let two = caller.getNextHighMonotonicCount(
          count: UInt64(UInt(bitPattern: count.baseAddress! + 4)), invoke: rig.invoker.invoke)
        guard case .success(let other) = two else { return XCTFail() }
        XCTAssertEqual(other, .success)
        second = count.baseAddress!.advanced(by: 4).load(as: UInt32.self)
      }
    }
    XCTAssertGreaterThan(second, first)
    // A warm reset runs the firmware again; the count does not restart.
    XCTAssertTrue(rig.machine.reset(.warm))
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: rig.domain))
    let invoker = try XCTUnwrap(HostedRuntimeServiceInvoker(machine: machine))
    machine.run(cpu: 0) {
      var storage = [UInt32](repeating: 0, count: 1)
      storage.withUnsafeMutableBytes { count in
        let read = caller.getNextHighMonotonicCount(
          count: UInt64(UInt(bitPattern: count.baseAddress!)), invoke: invoker.invoke)
        guard case .success(let status) = read else { return XCTFail() }
        XCTAssertEqual(status, .success)
        XCTAssertGreaterThan(count.baseAddress!.load(as: UInt32.self), second, "non-volatile across the reset")
      }
    }
  }

  func testResetSystemRecordsTheReasonAndResetsTheMachine() throws {
    let rig = try platform()
    let memory = TableMemory()
    let caller = try admit(memory)
    rig.machine.run(cpu: 0) {
      var reason: [UInt8] = [1, 2, 3]
      reason.withUnsafeMutableBytes { data in
        let answer = caller.resetSystem(
          type: .warm, status: .success, dataSize: 3,
          data: UInt64(UInt(bitPattern: data.baseAddress!)),
          invoke: rig.invoker.invoke)
        guard case .success(let status) = answer else { return XCTFail() }
        XCTAssertEqual(status, .success)
      }
    }
    let request = try XCTUnwrap(rig.services.lastResetRequest)
    XCTAssertEqual(request.reset, .warm)
    XCTAssertEqual(request.data, [1, 2, 3])
    XCTAssertEqual(rig.domain.resetCount, 1, "the machine really reset")
  }

  /// Pinned capsule memory in the interface's wire form: one header, its
  /// contiguous body, and the array of capsule pointers firmware receives.
  private final class CapsuleMemory {
    let capsule = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 8)
    let array = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)

    init(guid: HostedGUID, flags: UInt32, body: [UInt8]) {
      for index in 0..<capsule.count { capsule[index] = 0 }
      for (index, byte) in guid.bytes.enumerated() { capsule[index] = byte }
      let headerBytes = UInt32(28)
      let imageBytes = headerBytes + UInt32(body.count)
      for index in 0..<4 {
        capsule[16 + index] = UInt8(truncatingIfNeeded: headerBytes >> (8 * index))
        capsule[20 + index] = UInt8(truncatingIfNeeded: flags >> (8 * index))
        capsule[24 + index] = UInt8(truncatingIfNeeded: imageBytes >> (8 * index))
      }
      for (index, byte) in body.enumerated() { capsule[28 + index] = byte }
      array.baseAddress!.storeBytes(
        of: UInt64(UInt(bitPattern: capsule.baseAddress!)), as: UInt64.self)
    }

    deinit {
      capsule.deallocate()
      array.deallocate()
    }

    var arrayAddress: UInt64 { UInt64(UInt(bitPattern: array.baseAddress!)) }
  }

  func testCapsuleQueryAnswersThroughTheWire() throws {
    let accepted = HostedGUID(0x0123_4567, 0x89AB, 0xCDEF, 0x0011_2233_4455_6677)
    let configuration = HostedRuntimeServicesConfiguration(
      nonVolatileWriteMicroseconds: 0, capsuleGUIDs: [accepted], capsuleReset: .warm)
    let rig = try platform(configuration)
    let memory = TableMemory()
    let caller = try admit(memory)
    rig.machine.run(cpu: 0) {
      // One contiguous capsule: header and a short body.
      let guid = HostedGUID(0x0123_4567, 0x89AB, 0xCDEF, 0x0011_2233_4455_6677)
      let capsule = CapsuleMemory(guid: guid, flags: 0, body: Array(0..<12).map { UInt8(28 + $0) })

      var answers = [UInt64](repeating: 0, count: 2)
      answers.withUnsafeMutableBytes { output in
        let answer = caller.queryCapsuleCapabilities(
          capsuleHeaderArray: capsule.arrayAddress, capsuleCount: 1,
          maximumCapsuleSize: UInt64(UInt(bitPattern: output.baseAddress!)),
          resetType: UInt64(UInt(bitPattern: output.baseAddress! + 8)),
          invoke: rig.invoker.invoke)
        guard case .success(let status) = answer else { return XCTFail() }
        XCTAssertEqual(status, .success)
      }
      XCTAssertEqual(answers[0], UInt64(configuration.maximumCapsuleBytes))
      XCTAssertEqual(answers[1] & 0xffff_ffff, 1, "the firmware's capsule reset is warm")
    }
  }

  func testUpdateCapsuleKeepsTheCapsuleAndResetProcessesItsExactWireBytes() throws {
    let guid = HostedGUID(0xCA05_0001, 0x0002, 0x0003, 0xA0A1_A2A3_A4A5_A6A7)
    let configuration = HostedRuntimeServicesConfiguration(
      nonVolatileWriteMicroseconds: 0, capsuleGUIDs: [guid], capsuleReset: .warm)
    let rig = try platform(configuration)
    let memory = TableMemory()
    let caller = try admit(memory)
    let flags = HostedCapsule.persistAcrossReset | HostedCapsule.populateSystemTable
    let body: [UInt8] = [0xde, 0xad, 0xbe, 0xef, 1, 3, 3, 7]
    let capsule = CapsuleMemory(guid: guid, flags: flags, body: body)
    rig.machine.run(cpu: 0) {
      // A scatter-gather list is not a contiguous pinned capsule and this
      // firmware refuses that facility before accepting any state.
      let scattered = caller.updateCapsule(
        capsuleHeaderArray: capsule.arrayAddress, capsuleCount: 1, scatterGatherList: 1,
        invoke: rig.invoker.invoke)
      guard case .success(let scatteredStatus) = scattered else { return XCTFail() }
      XCTAssertEqual(scatteredStatus, .unsupported)

      let updated = caller.updateCapsule(
        capsuleHeaderArray: capsule.arrayAddress, capsuleCount: 1, scatterGatherList: 0,
        invoke: rig.invoker.invoke)
      guard case .success(let status) = updated else { return XCTFail() }
      XCTAssertEqual(status, .success)
    }
    XCTAssertEqual(rig.domain.resetCount, 0, "the capsule did not itself initiate a reset")
    XCTAssertTrue(rig.machine.reset(.warm))
    XCTAssertEqual(rig.services.counts.capsulesProcessed, 1)
    XCTAssertEqual(
      rig.services.systemTableCapsules,
      [HostedCapsule(guid: guid, flags: flags, body: body)],
      "the capsule that reached the next boot is exactly what the wire memory described")
  }

  func testAnAbsentOptionalCapsuleServiceIsRefusedBeforeFirmware() throws {
    let rig = try platform()
    let memory = TableMemory()
    let caller = try admit(memory, offered: HostedRuntimeServiceSet.all.subtracting(.updateCapsule))
    let capsule = CapsuleMemory(
      guid: HostedGUID(0x1111_2222, 0x3333, 0x4444, 0x5555_6666_7777_8888),
      flags: 0, body: [1])
    rig.machine.run(cpu: 0) {
      let answer = caller.updateCapsule(
        capsuleHeaderArray: capsule.arrayAddress, capsuleCount: 1, scatterGatherList: 0,
        invoke: rig.invoker.invoke)
      guard case .failure(let failure) = answer else {
        return XCTFail("a service absent from the checksum-valid table cannot be called")
      }
      XCTAssertEqual(failure, .absentService(.updateCapsule))
    }
    XCTAssertEqual(rig.services.counts.calls, 0, "the refusal happens before firmware is entered")
  }

  func testTheForbiddenServicesNeverReachFirmware() throws {
    let rig = try platform()
    let memory = TableMemory()
    let caller = try admit(memory)
    let forbidden = caller.setVirtualAddressMap(
      memoryMapSize: 0, descriptorSize: 0, descriptorVersion: 0, virtualMap: 0,
      invoke: rig.invoker.invoke)
    guard case .failure(let failure) = forbidden else {
      return XCTFail("setVirtualAddressMap is forbidden in every state")
    }
    XCTAssertEqual(failure, .forbiddenService(.setVirtualAddressMap))
    let counts = rig.services.counts
    XCTAssertEqual(counts.calls, 0, "the refusal happens before firmware is entered")
  }

  // MARK: Wire helpers

  private func writeTestTime(_ time: HostedFirmwareTime, into storage: inout [UInt8]) {
    for index in 0..<storage.count { storage[index] = 0 }
    storage[0] = UInt8(truncatingIfNeeded: time.year)
    storage[1] = UInt8(truncatingIfNeeded: time.year >> 8)
    storage[2] = time.month
    storage[3] = time.day
    storage[4] = time.hour
    storage[5] = time.minute
    storage[6] = time.second
  }

  private func readTestTime(from storage: [UInt8]) -> HostedFirmwareTime {
    HostedFirmwareTime(
      year: UInt16(storage[0]) | UInt16(storage[1]) << 8,
      month: storage[2], day: storage[3], hour: storage[4],
      minute: storage[5], second: storage[6])
  }
}
