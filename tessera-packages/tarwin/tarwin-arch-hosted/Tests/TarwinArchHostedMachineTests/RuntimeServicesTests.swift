import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A kernel's use of the variable services with byte arrays.
extension HostedRuntimeServicesAccess {
  func set(
    _ key: HostedVariableKey, _ attributes: HostedVariableAttributes, _ data: [UInt8],
    authentication: HostedVariableAuthentication? = nil
  ) -> HostedFirmwareStatus {
    data.withUnsafeBytes { setVariable(key, attributes: attributes, data: $0, authentication: authentication) }
  }

  /// Reads a variable as a caller without its size does: asks, then asks
  /// again with a buffer of the size the firmware named.
  func get(_ key: HostedVariableKey) -> (status: HostedFirmwareStatus, attributes: HostedVariableAttributes, data: [UInt8]) {
    var bytes = [UInt8](repeating: 0, count: 4)
    var read = bytes.withUnsafeMutableBytes { getVariable(key, into: $0) }
    if read.status == .bufferTooSmall {
      bytes = [UInt8](repeating: 0, count: read.byteCount)
      read = bytes.withUnsafeMutableBytes { getVariable(key, into: $0) }
    }
    return (read.status, read.attributes, read.status == .success ? Array(bytes[..<read.byteCount]) : [])
  }

  /// Every variable the firmware names, in its order.
  func names() -> [HostedVariableKey] {
    var found: [HostedVariableKey] = []
    var last: HostedVariableKey?
    while case (.success, let key?) = nextVariable(after: last) {
      found.append(key)
      last = key
    }
    return found
  }
}

final class RuntimeServicesTests: XCTestCase {
  private let boot: HostedVariableAttributes = [.bootServiceAccess]
  private let volatile: HostedVariableAttributes = [.bootServiceAccess, .runtimeAccess]
  private let durable: HostedVariableAttributes = [.nonVolatile, .bootServiceAccess, .runtimeAccess]
  private let vendor = HostedGUID(0x7465_7373, 0x6572, 0x6121, 0x0102_0304_0506_0708)

  private struct Platform {
    let domain: HostedResetDomain
    let services: HostedRuntimeServices
    /// The next boot of the platform: a new machine on its domain.
    func boot(cpus: Int = 1, start: UInt64 = 0) throws -> (HostedMachine, HostedRuntimeServicesAccess) {
      let machine = try XCTUnwrap(
        HostedMachine(cpuCount: cpus, counter: .manual(start: start), resetDomain: domain))
      return (machine, try XCTUnwrap(HostedRuntimeServicesAccess(machine: machine)))
    }
  }

  private func platform(
    _ configuration: HostedRuntimeServicesConfiguration = HostedRuntimeServicesConfiguration(
      nonVolatileWriteMicroseconds: 0)
  ) throws -> Platform {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let services = try XCTUnwrap(domain.installRuntimeServices(configuration))
    return Platform(domain: domain, services: services)
  }

  func testAPlatformHasRuntimeFirmwareOnlyOnceItIsInstalled() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    do {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
      XCTAssertNil(HostedRuntimeServicesAccess(machine: machine), "a SoC boot chain leaves none")
    }
    XCTAssertNil(
      domain.installRuntimeServices(HostedRuntimeServicesConfiguration(nonVolatileBytes: -1)))
    XCTAssertNil(
      domain.installRuntimeServices(
        HostedRuntimeServicesConfiguration(runtimeRegions: [
          HostedRuntimeRegion(physicalBase: 0x1000, pageCount: 2),
          HostedRuntimeRegion(physicalBase: 0x2000, pageCount: 1),
        ])), "runtime ranges do not overlap")
    let services = try XCTUnwrap(domain.installRuntimeServices())
    XCTAssertNil(domain.installRuntimeServices(), "a platform has one firmware")
    XCTAssertTrue(domain.runtimeServices === services)
  }

  func testAVariableIsCreatedReadReplacedAppendedToAndDeleted() throws {
    let platform = try platform()
    let (machine, firmware) = try platform.boot()
    let key = HostedVariableKey("Slot", vendor: vendor)
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.get(key).status, .notFound)
      XCTAssertEqual(firmware.set(key, durable, [1, 2, 3, 4, 5, 6]), .success)
      var small = [UInt8](repeating: 0xEE, count: 3)
      let short = small.withUnsafeMutableBytes { firmware.getVariable(key, into: $0) }
      XCTAssertEqual(short.status, .bufferTooSmall)
      XCTAssertEqual(short.byteCount, 6)
      XCTAssertEqual(small, [0xEE, 0xEE, 0xEE], "nothing is copied into a buffer too small")
      let read = firmware.get(key)
      XCTAssertEqual(read.status, .success)
      XCTAssertEqual(read.attributes, durable)
      XCTAssertEqual(read.data, [1, 2, 3, 4, 5, 6])

      XCTAssertEqual(firmware.set(key, durable, [9]), .success)
      XCTAssertEqual(firmware.get(key).data, [9])
      XCTAssertEqual(firmware.set(key, durable.union(.appendWrite), [8, 7]), .success)
      XCTAssertEqual(firmware.get(key).data, [9, 8, 7])
      XCTAssertEqual(firmware.set(key, durable.union(.appendWrite), []), .success)
      XCTAssertEqual(firmware.get(key).data, [9, 8, 7], "appending nothing changes nothing")
      XCTAssertEqual(firmware.get(key).attributes, durable, "append is not a stored attribute")
      XCTAssertEqual(
        firmware.set(key, volatile, [1]), .invalidParameter, "a variable keeps its attributes")

      XCTAssertEqual(firmware.set(key, durable, []), .success)
      XCTAssertEqual(firmware.get(key).status, .notFound)
      XCTAssertEqual(firmware.set(key, durable, []), .notFound)
      XCTAssertEqual(firmware.set(key, durable, [5]), .success)
      XCTAssertEqual(firmware.set(key, [], [5]), .success, "no attributes delete it too")
      XCTAssertEqual(firmware.get(key).status, .notFound)
      XCTAssertEqual(firmware.set(key, durable.union(.appendWrite), [4]), .success)
      XCTAssertEqual(firmware.get(key).data, [4], "an append to nothing creates")
    }
    XCTAssertEqual(platform.services.variableCount, 1)
  }

  func testAttributesAFirmwareCannotHonourAreRefused() throws {
    let platform = try platform()
    let (machine, firmware) = try platform.boot()
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.set(HostedVariableKey("", vendor: vendor), durable, [1]), .invalidParameter)
      let key = HostedVariableKey("A", vendor: vendor)
      XCTAssertEqual(firmware.set(key, [.runtimeAccess], [1]), .invalidParameter)
      XCTAssertEqual(firmware.set(key, [.nonVolatile, .runtimeAccess], [1]), .invalidParameter)
      XCTAssertEqual(
        firmware.set(key, [.bootServiceAccess, .hardwareErrorRecord], [1]), .invalidParameter)
      XCTAssertEqual(firmware.set(key, durable.union(.authenticatedWriteAccess), [1]), .unsupported)
      XCTAssertEqual(firmware.set(key, durable.union(.enhancedAuthenticatedAccess), [1]), .unsupported)
      XCTAssertEqual(
        firmware.set(key, HostedVariableAttributes(rawValue: 0x8000_0007), [1]), .invalidParameter)
      XCTAssertEqual(firmware.get(key).status, .notFound, "a refused write leaves nothing")
      XCTAssertEqual(firmware.get(HostedVariableKey("", vendor: vendor)).status, .invalidParameter)
    }
  }

  func testOnceBootServicesEndOnlyRuntimeVariablesAreSeenAndOnlyDurableOnesWritten() throws {
    let platform = try platform()
    let (machine, firmware) = try platform.boot()
    let loader = HostedVariableKey("LoaderOnly", vendor: vendor)
    let state = HostedVariableKey("State", vendor: vendor)
    let hint = HostedVariableKey("Hint", vendor: vendor)
    let secure = HostedVariableKey("SecureBoot")
    XCTAssertTrue(platform.services.publish(secure, attributes: volatile, data: [1]))
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.set(loader, boot.union(.nonVolatile), [1]), .success)
      XCTAssertEqual(firmware.set(state, durable, [2]), .success)
      XCTAssertEqual(firmware.set(hint, volatile, [3]), .success)
      XCTAssertEqual(firmware.names(), [secure, loader, state, hint])
      XCTAssertEqual(firmware.set(secure, volatile, [0]), .writeProtected, "firmware's own")

      XCTAssertFalse(platform.services.atRuntime)
      XCTAssertTrue(platform.services.exitBootServices())
      XCTAssertFalse(platform.services.exitBootServices())

      XCTAssertEqual(firmware.get(loader).status, .notFound)
      XCTAssertEqual(firmware.names(), [secure, state, hint])
      XCTAssertEqual(firmware.nextVariable(after: loader).status, .invalidParameter)
      XCTAssertEqual(firmware.set(loader, boot.union(.nonVolatile), [9]), .invalidParameter)
      XCTAssertEqual(firmware.set(loader, [], []), .notFound)

      XCTAssertEqual(firmware.get(hint).data, [3])
      XCTAssertEqual(firmware.set(hint, volatile, [4]), .writeProtected)
      XCTAssertEqual(firmware.set(hint, volatile, []), .writeProtected)
      XCTAssertEqual(
        firmware.set(HostedVariableKey("New", vendor: vendor), volatile, [1]), .invalidParameter,
        "no volatile variable is made at run time")
      XCTAssertEqual(firmware.set(state, durable, [5]), .success)
      XCTAssertEqual(firmware.set(HostedVariableKey("Later", vendor: vendor), durable, [6]), .success)
      XCTAssertEqual(firmware.get(secure).data, [1])
      XCTAssertTrue(firmware.resetSystem(.warm))
    }
    XCTAssertEqual(platform.services.storedVariable(loader)?.data, [1], "still in the store")

    // The firmware runs again: boot services are back, memory is not.
    let (next, again) = try platform.boot()
    XCTAssertFalse(platform.services.atRuntime)
    next.run(cpu: 0) {
      XCTAssertEqual(again.get(loader).data, [1])
      XCTAssertEqual(again.get(state).data, [5])
      XCTAssertEqual(again.get(hint).status, .notFound)
      XCTAssertEqual(again.get(secure).data, [1], "firmware publishes its variables each boot")
      XCTAssertEqual(
        Set(again.names()),
        [secure, loader, state, HostedVariableKey("Later", vendor: vendor)])
    }
  }

  func testEnumerationFollowsTheOrderVariablesWereMadeIn() throws {
    let platform = try platform()
    let (machine, firmware) = try platform.boot()
    let keys = (0..<6).map { HostedVariableKey("V\($0)", vendor: vendor) }
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.nextVariable(after: nil).status, .notFound, "an empty store")
      for (value, key) in keys.enumerated() {
        XCTAssertEqual(firmware.set(key, durable, [UInt8(value)]), .success)
      }
      XCTAssertEqual(firmware.names(), keys)
      // A replaced variable keeps its place; a deleted one leaves it.
      XCTAssertEqual(firmware.set(keys[2], durable, [9, 9]), .success)
      XCTAssertEqual(firmware.set(keys[4], durable, []), .success)
      XCTAssertEqual(firmware.names(), [keys[0], keys[1], keys[2], keys[3], keys[5]])
      XCTAssertEqual(firmware.nextVariable(after: keys[4]).status, .invalidParameter)
      XCTAssertEqual(firmware.nextVariable(after: keys[5]).status, .notFound)
      // The same name under another vendor is another variable.
      let other = HostedVariableKey("V0")
      XCTAssertEqual(firmware.set(other, durable, [7]), .success)
      XCTAssertEqual(firmware.get(keys[0]).data, [0])
      XCTAssertEqual(firmware.names().last, other)
    }
  }

  func testEachStoreHoldsWhatItSaysItHoldsAndNoMore() throws {
    let platform = try platform(
      HostedRuntimeServicesConfiguration(
        nonVolatileBytes: 4096, volatileBytes: 1024, hardwareErrorBytes: 512,
        maximumVariableBytes: 600, nonVolatileWriteMicroseconds: 0))
    let (machine, firmware) = try platform.boot()
    machine.run(cpu: 0) {
      let empty = firmware.queryVariableInfo(durable)
      XCTAssertEqual(empty.status, .success)
      XCTAssertEqual(empty.remainingStorageBytes, empty.maximumStorageBytes)
      XCTAssertEqual(firmware.queryVariableInfo([]).status, .invalidParameter)
      XCTAssertEqual(firmware.queryVariableInfo([.runtimeAccess]).status, .invalidParameter)

      let big = [UInt8](repeating: 3, count: Int(empty.maximumVariableBytes))
      XCTAssertEqual(
        firmware.set(HostedVariableKey("Big", vendor: vendor), durable, big + [0]),
        .invalidParameter, "larger than a variable may be")
      // Variables are written until the store says it is full, and what it
      // reported as remaining never went up meanwhile.
      var written = 0
      var remaining = empty.remainingStorageBytes
      while firmware.set(HostedVariableKey("N\(written)", vendor: vendor), durable, big) == .success {
        written += 1
        let now = firmware.queryVariableInfo(durable).remainingStorageBytes
        XCTAssertLessThan(now, remaining)
        remaining = now
      }
      XCTAssertGreaterThan(written, 1)
      XCTAssertEqual(
        firmware.set(HostedVariableKey("N\(written)", vendor: vendor), durable, big), .outOfResources)
      XCTAssertEqual(firmware.get(HostedVariableKey("N\(written)", vendor: vendor)).status, .notFound)
      XCTAssertLessThan(remaining, UInt64(big.count))
      // The other stores are untouched by a full one.
      XCTAssertEqual(firmware.set(HostedVariableKey("Vol", vendor: vendor), volatile, [1]), .success)
      let record = durable.union(.hardwareErrorRecord)
      XCTAssertEqual(
        firmware.queryVariableInfo(record).remainingStorageBytes,
        firmware.queryVariableInfo(record).maximumStorageBytes)
      XCTAssertEqual(firmware.set(HostedVariableKey("HwErrRec0000"), record, [1, 2]), .success)
      // Replacing in a full store works when the new contents fit in the
      // old one's room, and a deletion gives the room back.
      let first = HostedVariableKey("N0", vendor: vendor)
      XCTAssertEqual(firmware.set(first, durable, [1]), .success)
      XCTAssertEqual(firmware.set(first, durable, big), .success)
      XCTAssertEqual(firmware.set(first, durable.union(.appendWrite), big), .invalidParameter)
      XCTAssertEqual(firmware.set(first, durable, []), .success)
      XCTAssertEqual(
        firmware.set(HostedVariableKey("N\(written)", vendor: vendor), durable, big), .success)
      XCTAssertEqual(firmware.queryVariableInfo(durable).remainingStorageBytes, remaining)
    }
  }

  func testALockedVariableCannotBeWrittenOnceBootServicesEndUntilTheNextReset() throws {
    let platform = try platform()
    let (machine, firmware) = try platform.boot()
    let key = HostedVariableKey("SlotState", vendor: vendor)
    let absent = HostedVariableKey("NotYet", vendor: vendor)
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.set(key, durable, [1]), .success)
      XCTAssertTrue(platform.services.lockVariable(key))
      XCTAssertTrue(platform.services.lockVariable(absent))
      XCTAssertEqual(firmware.set(key, durable, [2]), .success, "the loader still writes it")
      platform.services.exitBootServices()
      XCTAssertFalse(platform.services.lockVariable(HostedVariableKey("Late", vendor: vendor)))
      XCTAssertEqual(firmware.set(key, durable, [3]), .writeProtected)
      XCTAssertEqual(firmware.set(key, durable, []), .writeProtected)
      XCTAssertEqual(firmware.set(absent, durable, [3]), .writeProtected)
      XCTAssertEqual(firmware.get(key).data, [2])
      firmware.resetSystem(.cold)
    }
    let (next, again) = try platform.boot()
    next.run(cpu: 0) {
      platform.services.exitBootServices()
      XCTAssertEqual(again.set(key, durable, [4]), .success, "a lock lasts one boot")
    }
  }

  func testAnAuthenticatedVariableTakesOnlyNewerWritesSignedByAnEnrolledKey() throws {
    let platform = try platform()
    let (machine, firmware) = try platform.boot()
    let secret: [UInt8] = Array(1...32)
    platform.services.enrollAuthenticationKey(secret)
    let key = HostedVariableKey("db", vendor: vendor)
    let attributes = durable.union(.timeBasedAuthenticatedWriteAccess)
    func signed(_ timestamp: UInt64, _ data: [UInt8], with secret: [UInt8], append: Bool = false)
      -> HostedVariableAuthentication
    {
      HostedVariableAuthentication(
        timestamp: timestamp,
        code: HostedRuntimeServices.authenticationCode(
          key: secret, variable: key, attributes: append ? attributes.union(.appendWrite) : attributes,
          timestamp: timestamp, data: data))
    }
    machine.run(cpu: 0) {
      platform.services.exitBootServices()
      XCTAssertEqual(firmware.set(key, attributes, [1]), .securityViolation)
      XCTAssertEqual(
        firmware.set(key, attributes, [1], authentication: signed(10, [1], with: [9, 9])),
        .securityViolation, "not an enrolled key")
      XCTAssertEqual(
        firmware.set(key, attributes, [2], authentication: signed(10, [1], with: secret)),
        .securityViolation, "signed over other data")
      XCTAssertEqual(firmware.get(key).status, .notFound)
      XCTAssertEqual(firmware.set(key, attributes, [1], authentication: signed(10, [1], with: secret)), .success)
      XCTAssertEqual(
        firmware.set(key, attributes, [1], authentication: signed(10, [1], with: secret)),
        .securityViolation, "a write replayed")
      XCTAssertEqual(
        firmware.set(key, attributes, [0], authentication: signed(9, [0], with: secret)),
        .securityViolation, "an older write")
      XCTAssertEqual(firmware.set(key, attributes, [3], authentication: signed(11, [3], with: secret)), .success)
      // An append may carry any time; a later one moves the variable's on.
      XCTAssertEqual(
        firmware.set(
          key, attributes.union(.appendWrite), [4],
          authentication: signed(5, [4], with: secret, append: true)), .success)
      XCTAssertEqual(firmware.get(key).data, [3, 4])
      XCTAssertEqual(
        firmware.set(key, attributes, [5], authentication: signed(11, [5], with: secret)),
        .securityViolation, "the append did not turn the time back")
      // Deleting is a write like any other.
      XCTAssertEqual(firmware.set(key, attributes, []), .securityViolation)
      XCTAssertEqual(firmware.get(key).data, [3, 4])
      XCTAssertEqual(firmware.set(key, attributes, [], authentication: signed(12, [], with: secret)), .success)
      XCTAssertEqual(firmware.get(key).status, .notFound)
    }
  }

  func testTheFirmwareIsNotReentrantExceptForAReset() throws {
    let platform = try platform()
    let (machine, firmware) = try platform.boot(cpus: 2)
    let key = HostedVariableKey("K", vendor: vendor)
    let inner = Recorder<HostedFirmwareStatus>()
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.set(key, durable, [1]), .success)
      // An interrupt handler that calls the firmware under a call.
      platform.services.duringCall = { inner.append(firmware.get(key).status) }
      XCTAssertEqual(firmware.set(key, durable, [2]), .success)
      platform.services.duringCall = nil
      XCTAssertEqual(inner.values, [.deviceError])
      XCTAssertEqual(platform.services.counts.reentries, 1)
      XCTAssertEqual(firmware.get(key).data, [2], "the outer call was carried out")

      // Another CPU calling meanwhile is the same.
      platform.services.duringCall = {
        let other = machine.start(cpu: 1) { inner.append(firmware.get(key).status) }
        other?.join()
      }
      XCTAssertEqual(firmware.get(key).status, .success)
      XCTAssertEqual(inner.values, [.deviceError, .deviceError])

      // A panic that resets from under a call is not held up by it, and
      // the call it interrupted returns an error.
      platform.services.duringCall = { XCTAssertTrue(firmware.resetSystem(.warm)) }
      XCTAssertEqual(firmware.set(key, durable, [3]), .deviceError)
      platform.services.duringCall = nil
    }
    XCTAssertTrue(machine.isReset)
    machine.powerOff()
    XCTAssertEqual(platform.services.storedVariable(key)?.data, [2])
    let (next, again) = try platform.boot()
    next.run(cpu: 0) { XCTAssertEqual(again.get(key).status, .success, "the next boot's calls enter") }
  }

  func testAServiceAnswersOnlyACPUOfARunningMachine() throws {
    let platform = try platform()
    let (machine, firmware) = try platform.boot()
    let key = HostedVariableKey("K", vendor: vendor)
    XCTAssertEqual(firmware.set(key, durable, [1]), .deviceError, "this thread is no CPU")
    XCTAssertEqual(firmware.getTime().status, .deviceError)
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.set(key, durable, [1]), .success)
      XCTAssertTrue(firmware.resetSystem(.shutdown, status: .deviceError, data: [7, 7]))
      XCTAssertFalse(firmware.resetSystem(.warm), "a machine resets once")
      XCTAssertEqual(firmware.get(key).status, .deviceError)
      XCTAssertEqual(firmware.setTime(HostedFirmwareTime(year: 2026, month: 1, day: 1)), .deviceError)
    }
    XCTAssertEqual(platform.domain.lastReset?.kind, .cold, "a shutdown removes power")
    let request = try XCTUnwrap(platform.services.lastResetRequest)
    XCTAssertEqual(request.reset, .shutdown)
    XCTAssertEqual(request.status, .deviceError)
    XCTAssertEqual(request.data, [7, 7])
  }

  func testAServiceThePropertiesTableLeavesOutIsUnsupportedAtRunTimeOnly() throws {
    let platform = try platform(
      HostedRuntimeServicesConfiguration(
        runtimeSupported: [.getVariable, .getNextVariableName, .setVirtualAddressMap, .resetSystem],
        nonVolatileWriteMicroseconds: 0))
    let (machine, firmware) = try platform.boot()
    let key = HostedVariableKey("K", vendor: vendor)
    machine.run(cpu: 0) {
      XCTAssertEqual(platform.services.supportedServices, .all)
      XCTAssertEqual(firmware.set(key, durable, [1]), .success)
      XCTAssertEqual(firmware.setTime(HostedFirmwareTime(year: 2026, month: 12, day: 3)), .success)
      platform.services.exitBootServices()
      XCTAssertFalse(platform.services.supportedServices.contains(.setVariable))
      XCTAssertEqual(firmware.set(key, durable, [2]), .unsupported)
      XCTAssertEqual(firmware.getTime().status, .unsupported)
      XCTAssertEqual(firmware.queryVariableInfo(durable).status, .unsupported)
      XCTAssertEqual(firmware.updateCapsule([]), .unsupported)
      XCTAssertEqual(firmware.get(key).data, [1])
      XCTAssertEqual(firmware.names(), [key])
    }
  }

  func testAWriteToTheNonVolatileStoreTakesFirmwareTimeAndFailsWhenTheStoreDoes() throws {
    let platform = try platform(HostedRuntimeServicesConfiguration(nonVolatileWriteMicroseconds: 300))
    let (machine, firmware) = try platform.boot(start: 1_000)
    let key = HostedVariableKey("K", vendor: vendor)
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.set(HostedVariableKey("V", vendor: vendor), volatile, [1]), .success)
      XCTAssertEqual(firmware.get(HostedVariableKey("V", vendor: vendor)).data, [1])
      XCTAssertEqual(machine.counter(), 1_000, "memory is written in no time")
      XCTAssertEqual(firmware.set(key, durable, [1]), .success)
      let wrote = machine.counter()
      XCTAssertGreaterThan(wrote, 1_000)
      XCTAssertEqual(firmware.set(key, volatile, [1]), .invalidParameter)
      XCTAssertEqual(machine.counter(), wrote, "a refused write wrote nothing")
      XCTAssertEqual(platform.services.counts.nonVolatileWrites, 1)

      platform.services.setNonVolatileWritesFail(true)
      XCTAssertEqual(firmware.set(key, durable, [2]), .deviceError)
      XCTAssertEqual(firmware.set(key, durable, []), .deviceError)
      XCTAssertEqual(firmware.set(HostedVariableKey("L", vendor: vendor), durable, [2]), .deviceError)
      XCTAssertEqual(firmware.get(key).data, [1], "a failed write changes nothing")
      XCTAssertEqual(firmware.set(HostedVariableKey("V", vendor: vendor), volatile, [5]), .success)
      platform.services.setNonVolatileWritesFail(false)
      XCTAssertEqual(firmware.set(key, durable, [2]), .success)
    }
  }

  func testTheClockIsSetAndReadAsACalendarTimeAndCountsThroughResets() throws {
    let platform = try platform()
    let (machine, firmware) = try platform.boot()
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.getTime().status, .deviceError, "a clock never set")
      for bad in [
        HostedFirmwareTime(year: 2026, month: 2, day: 29),
        HostedFirmwareTime(year: 2026, month: 13, day: 1),
        HostedFirmwareTime(year: 2026, month: 4, day: 31),
        HostedFirmwareTime(year: 2026, month: 1, day: 1, hour: 24),
        HostedFirmwareTime(year: 2026, month: 1, day: 1, nanosecond: 1_000_000_000),
        HostedFirmwareTime(year: 2026, month: 1, day: 1, timeZone: 1441),
        HostedFirmwareTime(year: 1969, month: 12, day: 31),
        HostedFirmwareTime(year: 10_000, month: 1, day: 1),
      ] {
        XCTAssertEqual(firmware.setTime(bad), .invalidParameter, "\(bad)")
      }
      let set = HostedFirmwareTime(
        year: 2028, month: 2, day: 28, hour: 23, minute: 59, second: 58, nanosecond: 250,
        timeZone: 60, daylight: 1)
      XCTAssertEqual(firmware.setTime(set), .success)
      XCTAssertEqual(firmware.getTime().time, set)
      // Two seconds on it is the leap day; a day later, March.
      machine.advanceCounter(by: 2_000_000_000)
      var expected = HostedFirmwareTime(
        year: 2028, month: 2, day: 29, nanosecond: 250, timeZone: 60, daylight: 1)
      XCTAssertEqual(firmware.getTime().time, expected)
      machine.advanceCounter(by: 86_400_000_000_000)
      expected.month = 3
      expected.day = 1
      XCTAssertEqual(firmware.getTime().time, expected)
      XCTAssertEqual(machine.readRealTimeClock().map { $0 % 86_400 }, 0, "one clock, two readers")
      firmware.resetSystem(.cold)
    }
    XCTAssertTrue(platform.domain.passTime(seconds: 366 * 86_400))
    let (next, again) = try platform.boot()
    next.run(cpu: 0) {
      let time = again.getTime()
      XCTAssertEqual(time.status, .success)
      XCTAssertEqual(
        time.time,
        HostedFirmwareTime(year: 2029, month: 3, day: 2, nanosecond: 250, timeZone: 60, daylight: 1),
        "the clock and its zone outlive the power")
      // The end of a century that is no leap year, and of one that is.
      XCTAssertEqual(again.setTime(HostedFirmwareTime(year: 2100, month: 2, day: 28, hour: 23, minute: 59, second: 59)), .success)
      next.advanceCounter(by: 1_000_000_000)
      XCTAssertEqual(again.getTime().time, HostedFirmwareTime(year: 2100, month: 3, day: 1))
      XCTAssertEqual(again.setTime(HostedFirmwareTime(year: 2400, month: 2, day: 29)), .success)
      XCTAssertEqual(
        again.setTime(HostedFirmwareTime(year: 9999, month: 12, day: 31, hour: 23, minute: 59, second: 59)),
        .invalidParameter, "past what the clock can count to")
      XCTAssertEqual(again.getTime().time, HostedFirmwareTime(year: 2400, month: 2, day: 29))
    }
  }

  func testTheWakeupTimeArmsTheWakeAlarmForWhenTheClockReachesIt() throws {
    let platform = try platform()
    let (machine, firmware) = try platform.boot(start: 5_000)
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.setWakeupTime(HostedFirmwareTime(year: 2027, month: 1, day: 1)), .deviceError)
      XCTAssertEqual(firmware.setTime(HostedFirmwareTime(year: 2027, month: 1, day: 1)), .success)
      XCTAssertEqual(firmware.getWakeupTime(), HostedWakeupTime(status: .success))
      XCTAssertEqual(
        firmware.setWakeupTime(HostedFirmwareTime(year: 2027, month: 1, day: 32)), .invalidParameter)
      let alarm = HostedFirmwareTime(year: 2027, month: 1, day: 1, minute: 1)
      XCTAssertEqual(firmware.setWakeupTime(alarm), .success)
      var wake = firmware.getWakeupTime()
      XCTAssertTrue(wake.enabled)
      XCTAssertFalse(wake.pending)
      XCTAssertEqual(wake.time, alarm)

      machine.restoreInterrupts(0)
      machine.advanceCounter(by: 59_999_999_999)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 0, "a nanosecond short")
      machine.advanceCounter(by: 1)
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.map(\.source), [.wakeAlarm])
      wake = firmware.getWakeupTime()
      XCTAssertTrue(wake.enabled)
      XCTAssertTrue(wake.pending)

      XCTAssertEqual(firmware.setWakeupTime(nil), .success)
      XCTAssertEqual(firmware.getWakeupTime(), HostedWakeupTime(status: .success))
      XCTAssertEqual(firmware.setWakeupTime(HostedFirmwareTime(year: 2027, month: 1, day: 1, minute: 5)), .success)
      XCTAssertEqual(firmware.setWakeupTime(nil), .success)
      machine.advanceCounter(by: 600_000_000_000)
      machine.pollInterrupts()
      XCTAssertEqual(seen.count, 1, "a disarmed alarm does not fire")
      XCTAssertEqual(firmware.setWakeupTime(HostedFirmwareTime(year: 2027, month: 1, day: 2)), .success)
      _ = machine.maskInterrupts()
      firmware.resetSystem(.warm)
    }
    let (next, again) = try platform.boot()
    next.run(cpu: 0) {
      XCTAssertFalse(again.getWakeupTime().enabled, "the alarm does not outlive the boot that set it")
    }
  }

  func testTheVirtualAddressMapIsSetOnceAtRunTimeAndCoversEveryRuntimeRange() throws {
    let regions = [
      HostedRuntimeRegion(physicalBase: 0x8000_0000, pageCount: 4),
      HostedRuntimeRegion(physicalBase: 0x9000_0000, pageCount: 2),
    ]
    let platform = try platform(
      HostedRuntimeServicesConfiguration(nonVolatileWriteMicroseconds: 0, runtimeRegions: regions))
    let (machine, firmware) = try platform.boot()
    let high: UInt64 = 0xFFFF_8000_0000_0000
    let good = [
      HostedVirtualMapEntry(physicalBase: 0x9000_0000, virtualBase: high, pageCount: 2),
      HostedVirtualMapEntry(physicalBase: 0x8000_0000, virtualBase: high + 0x2000, pageCount: 4),
    ]
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.setVirtualAddressMap(good), .unsupported, "boot services still run")
      XCTAssertEqual(platform.services.serviceEntryAddress, 0x8000_0000)
      platform.services.exitBootServices()
      XCTAssertEqual(firmware.convertPointer(0x8000_0010).status, .notFound)
      var bad = good
      bad[1].virtualBase = high + 0x1000
      XCTAssertEqual(firmware.setVirtualAddressMap(bad), .invalidParameter, "two ranges in one place")
      bad[1].virtualBase = high + 0x2010
      XCTAssertEqual(firmware.setVirtualAddressMap(bad), .invalidParameter, "not on a page")
      bad = good
      bad[1].pageCount = 3
      XCTAssertEqual(firmware.setVirtualAddressMap(bad), .invalidParameter, "part of a range")
      XCTAssertEqual(firmware.setVirtualAddressMap([good[0]]), .invalidParameter, "a range left out")
      XCTAssertEqual(firmware.setVirtualAddressMap([good[0], good[0]]), .invalidParameter)
      XCTAssertNil(platform.services.virtualAddressMap)

      XCTAssertEqual(firmware.setVirtualAddressMap(good), .success)
      XCTAssertEqual(firmware.setVirtualAddressMap(good), .unsupported, "only once")
      XCTAssertEqual(platform.services.serviceEntryAddress, high + 0x2000)
      XCTAssertEqual(firmware.convertPointer(0x8000_3FFF).address, high + 0x5FFF)
      XCTAssertEqual(firmware.convertPointer(0x9000_0000).address, high)
      XCTAssertEqual(firmware.convertPointer(0x8000_4000).status, .notFound)
      XCTAssertEqual(firmware.set(HostedVariableKey("K", vendor: vendor), durable, [1]), .success)

      // A kernel entered without a reset inherits the map: the firmware
      // did not run, and takes no second one.
      _ = machine.maskInterrupts()
      XCTAssertNil(machine.enterKernel(blockAddress: 0x1000, quiesceStarted: 0))
    }
    let (soft, carried) = try platform.boot()
    soft.run(cpu: 0) {
      XCTAssertTrue(platform.services.atRuntime)
      XCTAssertEqual(carried.setVirtualAddressMap(good), .unsupported)
      XCTAssertEqual(platform.services.serviceEntryAddress, high + 0x2000)
      XCTAssertEqual(carried.get(HostedVariableKey("K", vendor: vendor)).data, [1])
      carried.resetSystem(.warm)
    }
    XCTAssertNil(platform.services.virtualAddressMap, "firmware starts again on physical addresses")
    XCTAssertEqual(platform.services.serviceEntryAddress, 0x8000_0000)
  }

  func testACapsuleKeptForAResetIsProcessedByThatResetAndItsResultReported() throws {
    let update = HostedGUID(0x6DCB_D5ED, 0xE82D, 0x4C44, 0xBDA1_7194_199A_D92A)
    let platform = try platform(
      HostedRuntimeServicesConfiguration(
        nonVolatileWriteMicroseconds: 0, capsuleGUIDs: [update], maximumCapsuleBytes: 1000))
    let keep = HostedCapsule.persistAcrossReset
    let (machine, firmware) = try platform.boot()
    let kept = HostedCapsule(guid: update, flags: keep, body: [1, 2, 3])
    let tabled = HostedCapsule(guid: update, flags: keep | HostedCapsule.populateSystemTable, body: [4])
    let bad = HostedCapsule(guid: update, flags: keep, body: [0xBA, 0xD0])
    platform.services.setCapsuleCheck { $0.body.first == 0xBA ? .securityViolation : .success }
    machine.run(cpu: 0) {
      XCTAssertEqual(firmware.setTime(HostedFirmwareTime(year: 2026, month: 12, day: 3, hour: 9)), .success)
      platform.services.exitBootServices()
      XCTAssertEqual(firmware.updateCapsule([]), .invalidParameter)
      XCTAssertEqual(
        firmware.updateCapsule([HostedCapsule(guid: vendor, flags: keep, body: [1])]), .unsupported)
      XCTAssertEqual(
        firmware.updateCapsule([HostedCapsule(guid: update, flags: HostedCapsule.initiateReset, body: [1])]),
        .invalidParameter, "a reset without keeping the capsule for it")
      XCTAssertEqual(
        firmware.updateCapsule([HostedCapsule(guid: update, flags: 0, body: [1])]), .outOfResources,
        "nothing is processed at once at run time")
      XCTAssertEqual(
        firmware.updateCapsule([HostedCapsule(guid: update, flags: keep, body: [UInt8](repeating: 0, count: 1001))]),
        .invalidParameter)
      let query = firmware.queryCapsuleCapabilities([kept, tabled])
      XCTAssertEqual(query.status, .success)
      XCTAssertEqual(query.reset, .warm)
      XCTAssertEqual(firmware.updateCapsule([kept, tabled, bad]), .success)
      XCTAssertEqual(
        firmware.updateCapsule([HostedCapsule(guid: update, flags: keep, body: [UInt8](repeating: 0, count: 999))]),
        .outOfResources, "more than the firmware keeps")
      XCTAssertFalse(machine.isReset)
      XCTAssertEqual(firmware.get(HostedVariableKey("CapsuleLast", vendor: .capsuleReport)).status, .notFound)
      firmware.resetSystem(query.reset == .warm ? .warm : .cold)
    }
    XCTAssertEqual(platform.services.counts.capsulesProcessed, 3)
    XCTAssertEqual(platform.services.systemTableCapsules, [tabled])

    let (next, again) = try platform.boot()
    var results: [HostedVariableKey] = []
    next.run(cpu: 0) {
      // The kernel finds the results as UEFI has them: `CapsuleLast` names
      // the newest, each result names its capsule and carries a status.
      let last = again.get(HostedVariableKey("CapsuleLast", vendor: .capsuleReport)).data
      let name = stride(from: 0, to: last.count, by: 2).map { UInt16(last[$0]) | UInt16(last[$0 + 1]) << 8 }
      results = again.names().filter { $0.vendor == .capsuleReport && $0.name != Array("CapsuleLast".utf16) }
      XCTAssertEqual(results.count, 3)
      XCTAssertEqual(results.last?.name, name)
      let statuses = results.map { key -> UInt64 in
        let data = again.get(key).data
        XCTAssertEqual(data.count, 48)
        XCTAssertEqual(Array(data[8..<24]), update.bytes)
        XCTAssertEqual(UInt16(data[24]) | UInt16(data[25]) << 8, 2026, "when it was processed")
        return (0..<8).reduce(0) { $0 | UInt64(data[40 + $1]) << (8 * $1) }
      }
      XCTAssertEqual(
        statuses,
        [HostedFirmwareStatus.success.code, HostedFirmwareStatus.success.code, HostedFirmwareStatus.securityViolation.code])

      // A capsule that asks for the reset gets it from the firmware.
      platform.services.exitBootServices()
      XCTAssertEqual(
        again.updateCapsule([HostedCapsule(guid: update, flags: keep | HostedCapsule.initiateReset, body: [7])]),
        .success)
      XCTAssertTrue(next.isReset)
    }
    XCTAssertEqual(platform.domain.lastReset?.kind, .warm)
    XCTAssertEqual(platform.services.counts.capsulesProcessed, 4)
    XCTAssertEqual(platform.services.systemTableCapsules, [], "the table is this boot's")

    // Power lost before the reset that delivers it: the capsule is gone.
    let (third, firmwareAgain) = try platform.boot()
    third.run(cpu: 0) {
      XCTAssertEqual(firmwareAgain.updateCapsule([HostedCapsule(guid: update, flags: 0, body: [9])]), .success)
      XCTAssertEqual(platform.services.counts.capsulesProcessed, 5, "processed at once during boot services")
      XCTAssertEqual(firmwareAgain.updateCapsule([kept]), .success)
      firmwareAgain.resetSystem(.cold)
    }
    XCTAssertEqual(platform.services.counts.capsulesLost, 1)
    XCTAssertEqual(platform.services.counts.capsulesProcessed, 5)
  }
}
