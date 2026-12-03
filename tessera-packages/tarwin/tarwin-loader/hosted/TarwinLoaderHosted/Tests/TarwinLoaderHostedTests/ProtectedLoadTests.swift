import Foundation
import TarwinArchHostedMachine
import TarwinLoader
import TarwinMMHosted
import TarwinSecurity
import TarwinSecurityHosted
import XCTest

@testable import TarwinLoaderHosted

private enum Failure: Error { case unexpectedRecord }

final class MappedTask: HostedTaskMappings {
  var mapped = [HostedMapCommand]()
  func map(_ command: HostedMapCommand) throws { mapped.append(command) }
  func unmap(address: UInt64, size: UInt64) throws {
    mapped.removeAll { $0.address == address }
  }
}

let loadWindow: Range<UInt64> = (1 << 36)..<(1 << 37)

func protectedRecords(cpus: Int = 1, images: Int = 4) throws -> HostedProtectedData {
  let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
  let layout = try XCTUnwrap(
    ResourceRightsDirectoryLayout(slotCount: 8, kindCount: 4, maximumRights: 0xff))
  return try XCTUnwrap(
    HostedProtectedData(
      machine: machine, imageCapacity: images, processCapacity: 1, resources: layout))
}

func admitted(_ file: Data) throws -> HostedVerifiedImage {
  try HostedVerifiedImage.admit(file, requiresEntry: true) { _, _ in }
}

func protectedLoader(
  _ task: MappedTask, _ cache: HostedImageCache, _ records: HostedProtectedData
) throws -> HostedImageLoader {
  HostedImageLoader(
    space: try HostedAddressSpace(window: loadWindow, task: task), cache: cache,
    codeSigning: HostedCodeSigning(records: records, train: 26))
}

extension HostedImageLoader {
  func loadPlain(_ image: HostedVerifiedImage) throws -> HostedLoadedImage {
    try load(image, resolve: { _, _, _, _ in throw Failure.unexpectedRecord }) {
      code, _, _, _ in (code, Data(), [:])
    }
  }
}

func contents(_ entry: HostedMemoryEntry) throws -> Data {
  let mapping = try entry.mapLocally(protection: .read)
  return withExtendedLifetime(mapping) {
    Data(bytes: UnsafeRawPointer(bitPattern: UInt(mapping.address))!, count: Int(mapping.size))
  }
}

/// Sections 7.2 and 25.3 for the hosted loader: the executable bytes a task
/// gets are the ones the kernel's protected code-signing records let in,
/// page by page, and an image instance is in those records for as long as a
/// loader maps it.
final class ProtectedLoadTests: XCTestCase {
  func testTasksShareOneInstanceWhoseCodeCameThroughPageIn() throws {
    let fixture = try SignedImageFixture()
    let image = try admitted(fixture.file)
    let records = try protectedRecords()
    let cache = HostedImageCache()
    try records.machine.run(cpu: 0) {
      let one = MappedTask(), two = MappedTask()
      let first = try protectedLoader(one, cache, records)
      let second = try protectedLoader(two, cache, records)
      let loaded = try first.loadPlain(image)
      let again = try second.loadPlain(image)

      let reference = try XCTUnwrap(loaded.codeSigning)
      XCTAssertEqual(again.codeSigning, reference)
      XCTAssertEqual(records.liveImageCount, 1)
      XCTAssertEqual(records.record(of: reference)?.state, .executable)
      XCTAssertEqual(records.record(of: reference)?.train, 26)

      XCTAssertEqual(one.mapped.count, 2)
      XCTAssertTrue(one.mapped[0].entry === two.mapped[0].entry)
      XCTAssertEqual(one.mapped[0].entry.protection, [.read, .execute])
      XCTAssertTrue(one.mapped[1].copy)
      // The segment's bytes, and nothing of the file beyond them.
      let code = try contents(one.mapped[0].entry)
      XCTAssertEqual(code.count, 2 * SignedImageFixture.page)
      XCTAssertEqual(code.prefix(SignedImageFixture.codeBytes), fixture.code)
      XCTAssertTrue(code.dropFirst(SignedImageFixture.codeBytes).allSatisfy { $0 == 0 })

      first.close()
      XCTAssertEqual(records.liveImageCount, 1)
      XCTAssertEqual(records.record(of: reference)?.state, .executable)
      second.close()
      XCTAssertEqual(records.liveImageCount, 0)
      XCTAssertNil(records.record(of: reference))
      XCTAssertEqual(cache.codeInstanceCount, 0)

      // A load after the last unload is another instance.
      let third = try protectedLoader(MappedTask(), cache, records)
      let reloaded = try XCTUnwrap(try third.loadPlain(image).codeSigning)
      XCTAssertNotEqual(reloaded, reference)
      XCTAssertEqual(records.record(of: reloaded)?.state, .executable)
    }
  }

  func testAPageChangedAfterAdmissionMapsNothing() throws {
    let fixture = try SignedImageFixture()
    let pristine = try admitted(fixture.file)
    let records = try protectedRecords()
    let cache = HostedImageCache()
    try records.machine.run(cpu: 0) {
      records.machine.restoreInterrupts(0)
      // Either code page, and a byte of the second page's file bytes that
      // lie outside the segment.
      for offset in [0, SignedImageFixture.page + 4, 2 * SignedImageFixture.page - 1] {
        var changed = pristine
        changed.file[SignedImageFixture.page + offset] ^= 1
        let task = MappedTask()
        let loader = try protectedLoader(task, cache, records)
        XCTAssertThrowsError(try loader.loadPlain(changed)) {
          XCTAssertEqual($0 as? HostedImageError, .codeSignatureInvalid)
        }
        XCTAssertTrue(task.mapped.isEmpty)
        XCTAssertEqual(records.liveImageCount, 0)
        XCTAssertEqual(cache.codeInstanceCount, 0)
        XCTAssertFalse(records.machine.interruptsMasked)
      }
      // The same image with its pages as signed loads.
      let task = MappedTask()
      let loader = try protectedLoader(task, cache, records)
      XCTAssertNotNil(try loader.loadPlain(pristine).codeSigning)
      XCTAssertEqual(try contents(task.mapped[0].entry).prefix(SignedImageFixture.codeBytes), fixture.code)
    }
  }

  func testAnImageWhoseBuildIdentifierIsNotItsDigestIsRefused() throws {
    var fixture = try SignedImageFixture()
    fixture.file[fixture.buildIdentifier.lowerBound] ^= 1
    let image = try admitted(fixture.file)
    let records = try protectedRecords()
    let cache = HostedImageCache()
    try records.machine.run(cpu: 0) {
      let task = MappedTask()
      let loader = try protectedLoader(task, cache, records)
      XCTAssertThrowsError(try loader.loadPlain(image)) {
        XCTAssertEqual($0 as? HostedImageError, .notSigned)
      }
      XCTAssertTrue(task.mapped.isEmpty)
      XCTAssertEqual(records.liveImageCount, 0)
    }
  }

  func testAnInstanceMarkedInvalidIsNotSharedAgain() throws {
    let fixture = try SignedImageFixture()
    let image = try admitted(fixture.file)
    let records = try protectedRecords()
    let cache = HostedImageCache()
    try records.machine.run(cpu: 0) {
      let first = try protectedLoader(MappedTask(), cache, records)
      let old = try XCTUnwrap(try first.loadPlain(image).codeSigning)
      XCTAssertEqual(records.invalidate(old), .written)

      let second = try protectedLoader(MappedTask(), cache, records)
      let new = try XCTUnwrap(try second.loadPlain(image).codeSigning)
      XCTAssertNotEqual(new, old)
      XCTAssertEqual(records.record(of: old)?.state, .invalid)
      XCTAssertEqual(records.record(of: new)?.state, .executable)
      XCTAssertEqual(records.liveImageCount, 2)

      // Closing the holder of the invalid instance leaves the new one.
      first.close()
      XCTAssertNil(records.record(of: old))
      XCTAssertEqual(records.record(of: new)?.state, .executable)
      XCTAssertEqual(cache.codeInstanceCount, 1)
      second.close()
      XCTAssertEqual(records.liveImageCount, 0)
    }
  }

  func testAFullTableRefusesAnotherImageAndHoldsTheLoaded() throws {
    let image = try admitted(try SignedImageFixture().file)
    let other = try admitted(try SignedImageFixture(variant: 1).file)
    let records = try protectedRecords(images: 1)
    let cache = HostedImageCache()
    try records.machine.run(cpu: 0) {
      let first = try protectedLoader(MappedTask(), cache, records)
      let reference = try XCTUnwrap(try first.loadPlain(image).codeSigning)
      let task = MappedTask()
      let second = try protectedLoader(task, cache, records)
      XCTAssertThrowsError(try second.loadPlain(other)) {
        XCTAssertEqual($0 as? HostedImageError, .codeSigningUnavailable)
      }
      XCTAssertTrue(task.mapped.isEmpty)
      XCTAssertEqual(records.record(of: reference)?.state, .executable)
      first.close()
      XCTAssertNotNil(try second.loadPlain(other).codeSigning)
    }
  }

  func testAFailedGroupGivesUpTheInstancesItNamed() throws {
    let image = try admitted(try SignedImageFixture().file)
    var changed = try admitted(try SignedImageFixture(variant: 1).file)
    changed.file[SignedImageFixture.page] ^= 1
    let records = try protectedRecords()
    let cache = HostedImageCache()
    try records.machine.run(cpu: 0) {
      let task = MappedTask()
      let loader = try protectedLoader(task, cache, records)
      XCTAssertThrowsError(
        try loader.loadGroup(
          [image, changed], resolve: { _, _, _, _, _ in throw Failure.unexpectedRecord },
          rewrite: { _, code, _, _, _ in (code, Data(), [:]) })
      ) {
        XCTAssertEqual($0 as? HostedImageError, .codeSignatureInvalid)
      }
      XCTAssertTrue(task.mapped.isEmpty)
      XCTAssertEqual(records.liveImageCount, 0)
      XCTAssertEqual(cache.codeInstanceCount, 0)
    }
  }

  func testOffTheMachinesCPUsNothingLoadsAndACloseIsFinishedLater() throws {
    let image = try admitted(try SignedImageFixture().file)
    let other = try admitted(try SignedImageFixture(variant: 1).file)
    let records = try protectedRecords()
    let cache = HostedImageCache()
    let stray = MappedTask()
    let strayLoader = try protectedLoader(stray, cache, records)
    XCTAssertThrowsError(try strayLoader.loadPlain(image)) {
      XCTAssertEqual($0 as? HostedImageError, .codeSigningUnavailable)
    }
    XCTAssertTrue(stray.mapped.isEmpty)

    var loader: HostedImageLoader?
    var reference: CodeSigningReference?
    try records.machine.run(cpu: 0) {
      loader = try protectedLoader(MappedTask(), cache, records)
      reference = try loader?.loadPlain(image).codeSigning
    }
    let named = try XCTUnwrap(reference)
    // No CPU: the gate has no alias to clear the record through.
    loader?.close()
    XCTAssertEqual(cache.codeInstanceCount, 0)
    XCTAssertEqual(cache.retiredCodeInstanceCount, 1)
    XCTAssertNotNil(records.record(of: named))
    try records.machine.run(cpu: 0) {
      let next = try protectedLoader(MappedTask(), cache, records)
      XCTAssertNotNil(try next.loadPlain(other).codeSigning)
      XCTAssertEqual(cache.retiredCodeInstanceCount, 0)
      XCTAssertNil(records.record(of: named))
      XCTAssertEqual(records.liveImageCount, 1)
    }
  }

  func testCPUsLoadingTheSameImageAgreeOnOneInstance() throws {
    let image = try admitted(try SignedImageFixture().file)
    let records = try protectedRecords(cpus: 4, images: 8)
    let lock = NSLock()
    nonisolated(unsafe) var references: [CodeSigningReference] = []
    nonisolated(unsafe) var loaders: [HostedImageLoader] = []
    nonisolated(unsafe) let shared = image
    nonisolated(unsafe) let cache = HostedImageCache()
    let threads = (0..<4).compactMap { cpu in
      records.machine.start(cpu: cpu) {
        records.machine.restoreInterrupts(0)
        guard let loader = try? protectedLoader(MappedTask(), cache, records),
          let reference = try? loader.loadPlain(shared).codeSigning
        else { return }
        lock.withLock {
          references.append(reference)
          loaders.append(loader)
        }
      }
    }
    XCTAssertEqual(threads.count, 4)
    for thread in threads { thread.join() }
    XCTAssertEqual(references.count, 4)
    XCTAssertEqual(Set(references.map(\.slot)).count, 1)
    XCTAssertEqual(Set(references.map(\.generation)).count, 1)
    try records.machine.run(cpu: 0) {
      XCTAssertEqual(records.liveImageCount, 1)
      XCTAssertEqual(cache.retiredCodeInstanceCount, 0)
      for loader in loaders { loader.close() }
      XCTAssertEqual(records.liveImageCount, 0)
    }
  }
}
