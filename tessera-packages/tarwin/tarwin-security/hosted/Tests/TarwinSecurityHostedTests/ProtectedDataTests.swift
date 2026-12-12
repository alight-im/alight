import Foundation
import TarwinArchHostedMachine
import TarwinSecurity
import XCTest

@testable import TarwinSecurityHosted

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Asks the host whether one byte at an address can be written, without
/// touching it from this process: the host's own copy routine refuses an
/// address the mapping does not allow.
private struct HostWriteProbe {
  private var ends: [Int32] = [0, 0]
  init?() { guard pipe(&ends) == 0 else { return nil } }
  func finish() {
    _ = close(ends[0])
    _ = close(ends[1])
  }
  /// Writes the byte already there, so a writable page is left unchanged.
  func writable(_ address: UnsafeRawPointer) -> Bool {
    var source = address.load(as: UInt8.self)
    guard write(ends[1], &source, 1) == 1 else { return false }
    if read(ends[0], UnsafeMutableRawPointer(mutating: address), 1) == 1 { return true }
    var sink: UInt8 = 0
    _ = read(ends[0], &sink, 1)
    return false
  }
}

private final class Collected<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [Value] = []
  func add(_ value: Value) {
    lock.lock()
    values.append(value)
    lock.unlock()
  }
  var all: [Value] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}

private func identity(_ n: UInt64) -> CodeSigningIdentity { CodeSigningIdentity(n, 2, 3, 4) }

private let resourceLayout = ResourceRightsDirectoryLayout(
  slotCount: 8, kindCount: 4, maximumRights: 0xff)!

private func x64Entry(
  address: UInt64, writable: Bool = false, user: Bool = false, executable: Bool = false
) -> UInt64 {
  var word = address | 1
  if writable { word |= 2 }
  if user { word |= 4 }
  if !executable { word |= UInt64(1) << 63 }
  // An untracked writable user leaf publishes in the conservative
  // already-dirty form: publication is the last certain write observation,
  // so the constructor carries the accessed and dirty bits.
  if user, writable, !executable { word |= 0x60 }
  return word
}

/// Section 25.2 and 25.2.1 on the hosted machine: code-signing state,
/// entitlement records and the rights of resources live in pages the kernel
/// cannot write, and change only through the gated writer.
final class ProtectedDataTests: XCTestCase {
  private func data(
    cpus: Int = 1, images: Int = 4, processes: Int = 4, tables: Int = 0
  ) throws -> HostedProtectedData {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
    return try XCTUnwrap(
      HostedProtectedData(
        machine: machine, imageCapacity: images, processCapacity: processes,
        resources: resourceLayout, pageTablePageCount: tables))
  }

  private func named(_ naming: CodeSigningNaming) throws -> CodeSigningReference {
    guard case .named(let reference) = naming else {
      XCTFail("\(naming)")
      throw CancellationError()
    }
    return reference
  }

  private func name(_ data: HostedProtectedData, _ n: UInt64) -> CodeSigningNaming {
    data.nameImage(
      source: .verifiedImage, identity: identity(n), canonicalByteCount: 0x4000, train: 26)
  }

  /// The capacities passed to the hosted composition are exact usable
  /// capacities; sacrificial slot zero is backing metadata, not one of them.
  func testDeclaredCapacitiesAreExact() throws {
    let data = try data(images: 3, processes: 2)
    XCTAssertEqual(data.imageCapacity, 3)
    XCTAssertEqual(data.processCapacity, 2)
    try data.machine.run(cpu: 0) {
      for n in 1...3 {
        XCTAssertNoThrow(try named(name(data, UInt64(n))))
      }
      XCTAssertEqual(name(data, 4), .full)
      for n in 1...2 {
        guard case .installed = data.installEntitlements(
          owner: UInt64(n), signed: KernelEntitlements(mask: 1), jobCeiling: ~0)
        else { return XCTFail("process \(n) not installed") }
      }
      XCTAssertEqual(
        data.installEntitlements(
          owner: 3, signed: KernelEntitlements(mask: 1), jobCeiling: ~0),
        .full)
    }
  }

  func testAliasCompositionProtectsWholeTranslationTablePages() throws {
    let data = try data(tables: 2)
    let pageWords = data.memory.pageBytes / MemoryLayout<UInt64>.size
    XCTAssertEqual(data.pageTablePages.wordCount, 2 * pageWords)

    try data.machine.run(cpu: 0) {
      data.machine.restoreInterrupts(0)
      let entry = x64Entry(address: 0x4000_0000, writable: true, user: true)
      XCTAssertEqual(
        data.kernel.writeProtectedPageTableEntry(
          3, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.kernel.readPageTableEntry(3), entry)

      let writableExecutable = x64Entry(
        address: 0x4000_0000, writable: true, user: true, executable: true)
      XCTAssertEqual(
        data.kernel.writeProtectedPageTableEntry(
          3, value: writableExecutable, architecture: .x64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(data.kernel.readPageTableEntry(3), entry)

      XCTAssertEqual(data.kernel.clearProtectedPageTablePage(1), .written)
      XCTAssertEqual(data.kernel.readPageTableEntry(pageWords), 0)
      XCTAssertEqual(data.kernel.clearProtectedPageTablePage(2), .invalid)
      XCTAssertFalse(data.machine.protectedAliasOpen)
      XCTAssertFalse(data.machine.interruptsMasked)
    }
  }

  func testAnImageIsExecutableOnlyBetweenMarkingAndInvalidation() throws {
    let data = try data()
    try data.machine.run(cpu: 0) {
      data.machine.restoreInterrupts(0)
      let image = try named(name(data, 1))
      XCTAssertFalse(data.permitsExecution(image, identity: identity(1)))
      XCTAssertEqual(data.markExecutable(image), .written)
      XCTAssertTrue(data.permitsExecution(image, identity: identity(1)))
      XCTAssertFalse(data.permitsExecution(image, identity: identity(2)))
      XCTAssertEqual(data.invalidate(image), .written)
      XCTAssertFalse(data.permitsExecution(image, identity: identity(1)))
      // Invalid is permanent for the instance.
      XCTAssertEqual(data.markExecutable(image), .invalid)
      XCTAssertFalse(data.permitsExecution(image, identity: identity(1)))
      XCTAssertEqual(data.unload(image), .written)
      XCTAssertNil(data.record(of: image))

      // The slot's next image is another instance: the old reference says
      // nothing about it.
      let next = try named(name(data, 1))
      XCTAssertEqual(data.markExecutable(next), .written)
      XCTAssertFalse(data.permitsExecution(image, identity: identity(1)))
      XCTAssertTrue(data.permitsExecution(next, identity: identity(1)))
      XCTAssertEqual(data.liveImageCount, 1)

      // Every store left the CPU as it found it.
      XCTAssertFalse(data.machine.protectedAliasOpen)
      XCTAssertFalse(data.machine.interruptsMasked)
    }
  }

  func testTheKernelCannotWriteARecordExceptThroughTheGate() throws {
    let data = try data()
    let probe = try XCTUnwrap(HostWriteProbe())
    defer { probe.finish() }
    try data.machine.run(cpu: 0) {
      let image = try named(name(data, 7))
      guard case .installed(let slot) = data.installEntitlements(
        owner: 9, signed: KernelEntitlements(mask: 0b11), jobCeiling: ~0)
      else { return XCTFail("not installed") }
      XCTAssertEqual(data.createResource(kind: 1, object: 40, rights: 0x0f), .written)

      for pages in [data.codeSigningPages, data.entitlementPages, data.resourcePages] {
        XCTAssertFalse(probe.writable(data.memory.base + pages.firstWord * MemoryLayout<UInt64>.size))
        // No alias is open, so the pages' own store path is shut as well.
        XCTAssertFalse(pages.store(0, ~0))
      }
      XCTAssertFalse(data.permitsExecution(image, identity: identity(7)))
      XCTAssertEqual(data.entitlements(slot: slot, owner: 9).mask, 0b11)
      XCTAssertEqual(data.resourceRights(kind: 1, object: 40), 0x0f)
    }
  }

  func testAStoreNeedsACPUOfTheMachine() throws {
    let data = try data()
    XCTAssertEqual(name(data, 1), .refused(.aliasOpenFailed))
    XCTAssertEqual(
      data.installEntitlements(owner: 1, signed: KernelEntitlements(mask: 1), jobCeiling: 1),
      .refused(.aliasOpenFailed))
    XCTAssertEqual(data.createResource(kind: 0, object: 1, rights: 1), .aliasOpenFailed)
    XCTAssertEqual(data.sealResources(), .aliasOpenFailed)
    XCTAssertEqual(data.liveImageCount, 0)
    XCTAssertEqual(data.liveProcessCount, 0)
    XCTAssertFalse(data.resourcesSealed)
    XCTAssertEqual(data.codeSigningPages.load(0), 0)
  }

  func testEntitlementsOnlyNarrowAndBelongToOneProcess() throws {
    let data = try data()
    data.machine.run(cpu: 0) {
      let signed = KernelEntitlements(
        mask: 1 << KernelEntitlement.hypervisor.rawValue
          | 1 << KernelEntitlement.networkClient.rawValue
          | 1 << KernelEntitlement.driver.rawValue)
      let ceiling: UInt64 =
        1 << KernelEntitlement.hypervisor.rawValue | 1 << KernelEntitlement.networkClient.rawValue
      guard case .installed(let slot) = data.installEntitlements(
        owner: 11, signed: signed, jobCeiling: ceiling)
      else { return XCTFail("not installed") }
      XCTAssertTrue(data.granted(.hypervisor, slot: slot, owner: 11))
      XCTAssertTrue(data.granted(.networkClient, slot: slot, owner: 11))
      // Signed, but outside the job's ceiling.
      XCTAssertFalse(data.granted(.driver, slot: slot, owner: 11))
      // Another process asking through the same slot is granted nothing.
      XCTAssertFalse(data.granted(.hypervisor, slot: slot, owner: 12))

      XCTAssertEqual(
        data.narrowEntitlements(
          slot: slot, owner: 11, jobCeiling: 1 << KernelEntitlement.networkClient.rawValue),
        .written)
      XCTAssertFalse(data.granted(.hypervisor, slot: slot, owner: 11))
      XCTAssertTrue(data.granted(.networkClient, slot: slot, owner: 11))
      // A wider ceiling afterwards gives nothing back.
      XCTAssertEqual(data.narrowEntitlements(slot: slot, owner: 11, jobCeiling: ~0), .written)
      XCTAssertFalse(data.granted(.hypervisor, slot: slot, owner: 11))

      XCTAssertEqual(data.removeEntitlements(slot: slot, owner: 12), .invalid)
      XCTAssertEqual(data.removeEntitlements(slot: slot, owner: 11), .written)
      XCTAssertEqual(data.entitlements(slot: slot, owner: 11).mask, 0)
      XCTAssertEqual(data.liveProcessCount, 0)
    }
  }

  func testNoResourceIsMadeAfterTheDirectoryIsSealed() throws {
    let data = try data()
    data.machine.run(cpu: 0) {
      XCTAssertEqual(data.createResource(kind: 2, object: 50, rights: 0x3), .written)
      // One resource per kind.
      XCTAssertEqual(data.createResource(kind: 2, object: 51, rights: 0x3), .invalid)
      XCTAssertEqual(data.sealResources(), .written)
      XCTAssertTrue(data.resourcesSealed)
      XCTAssertEqual(data.createResource(kind: 3, object: 60, rights: 0x1), .invalid)

      XCTAssertTrue(data.resourcePermits(kind: 2, object: 50, handleRights: 0x3, required: 0x1))
      // A handle that claims more than the directory grants authorizes
      // nothing, and neither does one naming another object.
      XCTAssertFalse(data.resourcePermits(kind: 2, object: 50, handleRights: 0x7, required: 0x1))
      XCTAssertFalse(data.resourcePermits(kind: 2, object: 51, handleRights: 0x3, required: 0x1))

      XCTAssertEqual(data.narrowResource(kind: 2, object: 50, to: 0x1), .written)
      XCTAssertFalse(data.resourcePermits(kind: 2, object: 50, handleRights: 0x3, required: 0x1))
      XCTAssertTrue(data.resourcePermits(kind: 2, object: 50, handleRights: 0x1, required: 0x1))
      XCTAssertEqual(data.destroyResource(kind: 2, object: 50), .written)
      XCTAssertFalse(data.resourcePermits(kind: 2, object: 50, handleRights: 0x1, required: 0x1))
    }
  }

  /// Several CPUs load and unload images and start and end processes at
  /// once: no slot ever names two things, and nothing is lost.
  func testStoresFromSeveralCPUsAreOrdered() throws {
    let cpus = 4
    let rounds = 400
    let data = try data(cpus: cpus, images: 6, processes: 6)
    let failures = Collected<String>()
    let kept = Collected<CodeSigningReference>()
    var threads: [HostedCPUThread] = []
    for cpu in 0..<cpus {
      let thread = data.machine.start(cpu: cpu) {
        for round in 0..<rounds {
          let n = UInt64(cpu * rounds + round + 1)
          let naming = data.nameImage(
            source: .verifiedImage, identity: identity(n), canonicalByteCount: 0x4000, train: 26)
          guard case .named(let image) = naming else {
            failures.add("image \(n): \(naming)")
            continue
          }
          if data.markExecutable(image) != .written
            || !data.permitsExecution(image, identity: identity(n))
          {
            failures.add("image \(n) is not executable")
          }
          let installation = data.installEntitlements(
            owner: n, signed: KernelEntitlements(mask: n), jobCeiling: ~0)
          guard case .installed(let slot) = installation else {
            failures.add("process \(n): \(installation)")
            continue
          }
          if data.entitlements(slot: slot, owner: n).mask != n {
            failures.add("process \(n) reads another record")
          }
          if data.removeEntitlements(slot: slot, owner: n) != .written {
            failures.add("process \(n) not removed")
          }
          if round == rounds - 1 {
            kept.add(image)
          } else if data.unload(image) != .written {
            failures.add("image \(n) not unloaded")
          }
        }
      }
      threads.append(try XCTUnwrap(thread))
    }
    for thread in threads { thread.join() }
    XCTAssertEqual(failures.all, [])
    XCTAssertEqual(data.liveImageCount, cpus)
    XCTAssertEqual(data.liveProcessCount, 0)
    XCTAssertEqual(Set(kept.all.map(\.slot)).count, cpus)
    for image in kept.all { XCTAssertNotNil(data.record(of: image)) }
  }

  func testAFullTableRefusesWithoutDisturbingLiveRecords() throws {
    let data = try data(images: 2, processes: 1)
    try data.machine.run(cpu: 0) {
      let a = try named(name(data, 1))
      let b = try named(name(data, 2))
      XCTAssertEqual(name(data, 3), .full)
      XCTAssertEqual(data.record(of: a)?.identity, identity(1))
      XCTAssertEqual(data.record(of: b)?.identity, identity(2))
      XCTAssertEqual(data.unload(a), .written)
      let c = try named(name(data, 3))
      XCTAssertEqual(c.slot, a.slot)
      XCTAssertNotEqual(c.generation, a.generation)
    }
  }
}
