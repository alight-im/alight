import Foundation
import TRFS
import TRFSBlock
import TarwinBlock
import TarwinBlockWire
import TarwinIPC
import XCTest

final class BlockVolumeTests: XCTestCase {
  private let fileName = Array("ledger-private".utf8)
  private let first = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 / 7 + 3) })
  private let second = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 / 5 + 9) })

  private func contains(_ haystack: Data, _ needle: Data) -> Bool {
    haystack.range(of: needle) != nil
  }

  func testEncryptedVolumeGivesTheDriverOnlyCiphertextInsideItsPartition() throws {
    let ram = Ram()
    let drive = Drive(limits: Kernel.limits(), ram: ram)
    let outside = drive.stable
    let kernel = Kernel(drive)
    let media = try XCTUnwrap(kernel.sealed())
    XCTAssertTrue(kernel.provision(media))
    var volume = TrfsVolume(media: media, scratch: kernel.scratch)!
    XCTAssertTrue(volume.formatBlank())
    let id = try XCTUnwrap(volume.create(1, name: fileName, kind: .file))
    XCTAssertTrue(first.withUnsafeBytes { volume.writePage(id, index: 0, bytes: $0) })
    let root = try XCTUnwrap(volume.snapshot)

    var reader = TrfsVolume(media: media, scratch: kernel.scratch)!
    XCTAssertTrue(reader.mount(expected: root.digest))
    XCTAssertEqual(reader.lookup(1, name: fileName, in: root), .file(id))
    XCTAssertEqual(reader.readPage(id, index: 0, in: root, into: kernel.spare), 4096)
    XCTAssertEqual(Data(kernel.spare), first)

    // Everything the driver was ever given: whole sectors of ciphertext.
    XCTAssertFalse(drive.seen.isEmpty)
    for buffer in drive.seen {
      XCTAssertEqual(buffer.count, 4096)
      XCTAssertFalse(contains(buffer, Data(fileName)))
      XCTAssertFalse(contains(buffer, Data("TRFS".utf8)))
      XCTAssertFalse(contains(buffer, first.prefix(64)))
      XCTAssertFalse(contains(buffer, Data(Kernel.dataKey)))
      XCTAssertFalse(contains(buffer, Data(Kernel.tweakKey)))
      XCTAssertNotEqual(buffer, Data(repeating: 0, count: 4096))
    }
    // The same holds for the pins themselves once each operation returned.
    XCTAssertTrue(kernel.cache.bytes.allSatisfy { $0 == 0 })
    XCTAssertTrue(drive.grants.isEmpty)
    XCTAssertEqual(drive.mostGrants, 2)
    XCTAssertEqual(drive.violations, 0)
    XCTAssertEqual(drive.faults, 0)

    // Confinement: whole sectors inside the partition, nothing outside it.
    let end = Kernel.firstLBA + (Kernel.lbaCount / 8) * 8
    for request in drive.served where request.op != .flush {
      XCTAssertEqual(request.blocks, 8)
      XCTAssertEqual((request.lba - Kernel.firstLBA) % 8, 0)
      XCTAssertGreaterThanOrEqual(request.lba, Kernel.firstLBA)
      XCTAssertLessThanOrEqual(request.lba + request.blocks, end)
    }
    XCTAssertTrue(drive.served.contains { $0.op == .flush })
    for lba in 0..<Int(drive.limits.capacity)
    where UInt64(lba) < Kernel.firstLBA || UInt64(lba) >= end {
      XCTAssertEqual(drive.cache[UInt64(lba)] ?? drive.stable[lba], outside[lba])
    }
    let io = try XCTUnwrap(kernel.io())
    XCTAssertNil(io.transfer(io.blocks, physical: kernel.stage.physical, count: 4096, read: true))
    XCTAssertNil(io.transfer(0, physical: kernel.stage.physical, count: 512, read: true))
    // A data span overlapping the vector list is refused before any grant.
    let grantsBefore = drive.grantCalls
    XCTAssertNil(io.transfer(0, physical: kernel.list.physical, count: 4096, read: true))
    XCTAssertEqual(drive.grantCalls, grantsBefore)
  }

  func testPlaintextVolumeIsVisibleToTheSameDriverModel() throws {
    // Control for the test above: this driver model does see plaintext when
    // the volume is not encrypted, so its ciphertext-only finding is real.
    let drive = Drive(limits: Kernel.limits(), ram: Ram())
    let kernel = Kernel(drive)
    let media = try XCTUnwrap(
      TrfsPlainBlockMedia(io: try XCTUnwrap(kernel.io()), staging: kernel.stage))
    XCTAssertTrue(kernel.provision(media))
    var volume = TrfsVolume(media: media, scratch: kernel.scratch)!
    XCTAssertTrue(volume.formatBlank())
    let id = try XCTUnwrap(volume.create(1, name: fileName, kind: .file))
    XCTAssertTrue(first.withUnsafeBytes { volume.writePage(id, index: 0, bytes: $0) })
    XCTAssertTrue(drive.seen.contains { contains($0, Data(fileName)) })
    XCTAssertTrue(drive.seen.contains { $0 == first })
    var reader = TrfsVolume(media: media, scratch: kernel.scratch)!
    XCTAssertTrue(reader.mount())
    let root = try XCTUnwrap(reader.snapshot)
    XCTAssertEqual(reader.readPage(id, index: 0, in: root, into: kernel.spare), 4096)
    XCTAssertEqual(Data(kernel.spare), first)
    XCTAssertFalse(media.read(0, into: kernel.stage.bytes))
    XCTAssertTrue(drive.grants.isEmpty)
  }

  func testRequestsCarryTheQosClassOfTheWorkTheyServe() throws {
    let drive = Drive(limits: Kernel.limits(), ram: Ram())
    let kernel = Kernel(drive)
    let io = try XCTUnwrap(kernel.io(.interactive))
    XCTAssertEqual(io.transfer(2, physical: kernel.stage.physical, count: 4096, read: true), 4096)
    XCTAssertEqual(
      io.at(.background).transfer(3, physical: kernel.stage.physical, count: 4096, read: false),
      4096)
    XCTAssertTrue(io.at(.utility).flush())
    XCTAssertEqual(drive.served.map(\.qos), [.interactive, .background, .utility])
    XCTAssertEqual(drive.served.map(\.op), [.read, .write, .flush])
    XCTAssertEqual(drive.served.map(\.lba), [Kernel.firstLBA + 16, Kernel.firstLBA + 24, 0])
    XCTAssertEqual(io.at(.background).blocks, io.blocks)
    XCTAssertEqual(io.at(.background).partition, io.partition)
  }

  func testDriverRestartReplaysTheCommandAndAForgedCompletionQuarantinesTheDriver() throws {
    let drive = Drive(limits: Kernel.limits(), ram: Ram())
    let kernel = Kernel(drive)
    let media = try XCTUnwrap(kernel.sealed())
    XCTAssertTrue(kernel.provision(media))
    var volume = TrfsVolume(media: media, scratch: kernel.scratch)!
    XCTAssertTrue(volume.formatBlank())
    let id = try XCTUnwrap(volume.create(1, name: fileName, kind: .file))

    // Every request that reached the driver so far was reported, followed
    // by its completion.
    XCTAssertEqual(drive.events.count, 2 * drive.received)
    for pair in stride(from: 0, to: drive.events.count, by: 2) {
      guard case .request(let asked, _, _) = drive.events[pair],
        case .completion(let done, _, _, .ok) = drive.events[pair + 1]
      else { return XCTFail("event \(pair)") }
      XCTAssertEqual(asked.id, done.id)
    }

    // The driver dies holding the next request; its successor gets it again.
    drive.crashAtRequest = drive.received + 1
    let before = drive.events.count
    XCTAssertTrue(first.withUnsafeBytes { volume.writePage(id, index: 0, bytes: $0) })
    guard case .request(let lost, _, epoch: 1) = drive.events[before],
      case .request(let again, _, epoch: 2) = drive.events[before + 1]
    else { return XCTFail("the lost request and its replay are both reported") }
    XCTAssertEqual(lost.id, again.id)
    XCTAssertFalse(lost.replay)
    XCTAssertTrue(again.replay)
    XCTAssertEqual(drive.epoch, 2)
    XCTAssertEqual(kernel.channel.pointee.scheduler.epoch, 2)
    XCTAssertEqual(drive.faults, 0)

    // A completion for a request that was never issued is a protocol fault:
    // it completes nothing, and the command is replayed to a new driver.
    drive.forgeAtRequest = drive.received + 1
    XCTAssertTrue(second.withUnsafeBytes { volume.writePage(id, index: 0, bytes: $0) })
    XCTAssertEqual(drive.faults, 1)
    XCTAssertEqual(drive.epoch, 3)
    XCTAssertEqual(drive.violations, 0)
    XCTAssertTrue(drive.grants.isEmpty)

    let root = try XCTUnwrap(volume.snapshot)
    var reader = TrfsVolume(media: media, scratch: kernel.scratch)!
    XCTAssertTrue(reader.mount(expected: root.digest))
    XCTAssertEqual(reader.readPage(id, index: 0, in: root, into: kernel.spare), 4096)
    XCTAssertEqual(Data(kernel.spare), second)
  }

  /// One scripted history; returns how far it got.
  private struct Progress {
    var formatted = false, created = false, wroteFirst = false, wroteSecond = false
    var other = false
  }
  private func script(_ kernel: Kernel) -> Progress {
    var progress = Progress()
    guard let media = kernel.sealed(), kernel.provision(media),
      var volume = TrfsVolume(media: media, scratch: kernel.scratch), volume.formatBlank()
    else { return progress }
    progress.formatted = true
    guard let id = volume.create(1, name: fileName, kind: .file) else { return progress }
    progress.created = true
    guard first.withUnsafeBytes({ volume.writePage(id, index: 0, bytes: $0) }) else {
      return progress
    }
    progress.wroteFirst = true
    guard second.withUnsafeBytes({ volume.writePage(id, index: 0, bytes: $0) }) else {
      return progress
    }
    progress.wroteSecond = true
    progress.other = volume.create(1, name: Array("other".utf8), kind: .directory) != nil
    return progress
  }

  func testPowerCutAtEveryDeviceWriteRemountsTheLastAcknowledgedState() throws {
    let whole = Drive(limits: Kernel.limits(), ram: Ram())
    let complete = script(Kernel(whole))
    XCTAssertTrue(complete.other)
    let writes = whole.deviceWrites
    XCTAssertGreaterThan(writes, 8)

    for cut in 0..<writes {
      let drive = Drive(limits: Kernel.limits(), ram: Ram())
      drive.cutAtWrite = cut
      let kernel = Kernel(drive)
      let progress = script(kernel)
      XCTAssertFalse(progress.other, "cut \(cut) did not interrupt the history")
      XCTAssertTrue(kernel.channel.pointee.removed)
      XCTAssertTrue(drive.grants.isEmpty)
      XCTAssertTrue(kernel.cache.bytes.allSatisfy { $0 == 0 })

      // Reboot on what reached stable media.
      let rebooted = Kernel(Drive(limits: Kernel.limits(), ram: Ram(), stable: drive.stable))
      let media = try XCTUnwrap(rebooted.sealed())
      var volume = TrfsVolume(media: media, scratch: rebooted.scratch)!
      guard volume.mount() else {
        XCTAssertFalse(progress.formatted, "cut \(cut) lost an acknowledged format")
        continue
      }
      let root = try XCTUnwrap(volume.snapshot)
      let found = volume.lookup(1, name: fileName, in: root)
      guard case .file(let id) = found else {
        XCTAssertFalse(progress.created, "cut \(cut) lost an acknowledged create")
        XCTAssertEqual(found, .absent)
        continue
      }
      let length = try XCTUnwrap(volume.length(id, in: root))
      if length == 0 {
        XCTAssertFalse(progress.wroteFirst, "cut \(cut) lost an acknowledged write")
        continue
      }
      XCTAssertEqual(length, 4096)
      XCTAssertEqual(volume.readPage(id, index: 0, in: root, into: rebooted.spare), 4096)
      let content = Data(rebooted.spare)
      if progress.wroteSecond {
        XCTAssertEqual(content, second, "cut \(cut) lost an acknowledged overwrite")
      } else {
        XCTAssertTrue(content == first || content == second, "cut \(cut) exposed mixed bytes")
      }
    }
  }

  func testMediaErrorsRemovalAndUnflushableDevicesFailClosed() throws {
    let drive = Drive(limits: Kernel.limits(), ram: Ram())
    let kernel = Kernel(drive)
    let media = try XCTUnwrap(kernel.sealed())
    XCTAssertTrue(kernel.provision(media))
    var volume = TrfsVolume(media: media, scratch: kernel.scratch)!
    XCTAssertTrue(volume.formatBlank())
    let id = try XCTUnwrap(volume.create(1, name: fileName, kind: .file))
    XCTAssertTrue(first.withUnsafeBytes { volume.writePage(id, index: 0, bytes: $0) })
    let root = try XCTUnwrap(volume.snapshot)

    // One unreadable device block somewhere under the file's sectors.
    for request in drive.served.reversed() where request.op == .write {
      drive.unreadable = request.lba + 5
      if volume.readPage(id, index: 0, in: root, into: kernel.spare) == nil { break }
    }
    kernel.spare.initializeMemory(as: UInt8.self, repeating: 0xce)
    XCTAssertNil(volume.readPage(id, index: 0, in: root, into: kernel.spare))
    XCTAssertTrue(kernel.spare.allSatisfy { $0 == 0xce })
    XCTAssertTrue(kernel.cache.bytes.allSatisfy { $0 == 0 })
    XCTAssertTrue(kernel.stage.bytes.allSatisfy { $0 == 0 })
    XCTAssertTrue(drive.grants.isEmpty)
    drive.unreadable = nil
    XCTAssertEqual(volume.readPage(id, index: 0, in: root, into: kernel.spare), 4096)

    // Surprise removal ends the outstanding command and every later one.
    drive.gone = true
    XCTAssertNil(volume.readPage(id, index: 0, in: root, into: kernel.spare))
    XCTAssertTrue(kernel.channel.pointee.removed)
    let io = try XCTUnwrap(kernel.io())
    let served = drive.served.count
    XCTAssertNil(io.transfer(0, physical: kernel.stage.physical, count: 4096, read: true))
    XCTAssertFalse(io.flush())
    XCTAssertEqual(drive.served.count, served)
    XCTAssertTrue(drive.grants.isEmpty)

    // No flush command and no statement that writes are already stable.
    let cacheless = Drive(limits: Kernel.limits(flush: false), ram: Ram())
    let bare = Kernel(cacheless)
    XCTAssertFalse(try XCTUnwrap(bare.io()).flush())
    XCTAssertTrue(try XCTUnwrap(bare.io(durableWrites: true)).flush())
    XCTAssertTrue(cacheless.served.isEmpty)

    // A read-only device refuses the write before the driver hears of it.
    let sealedDrive = Drive(limits: Kernel.limits(readOnly: true), ram: Ram())
    let readOnly = Kernel(sealedDrive)
    let view = try XCTUnwrap(readOnly.io())
    XCTAssertNil(view.transfer(0, physical: readOnly.stage.physical, count: 4096, read: false))
    XCTAssertEqual(view.transfer(0, physical: readOnly.stage.physical, count: 4096, read: true), 4096)
    XCTAssertEqual(sealedDrive.served.map(\.op), [.read])
    XCTAssertTrue(sealedDrive.grants.isEmpty)
  }

  func testPartitionsMustLieInsideTheDeviceAndHoldAWholeVolume() throws {
    let kernel = Kernel(Drive(limits: Kernel.limits(), ram: Ram()))
    func view(_ first: UInt64, _ count: UInt64, queue: UInt32 = 0) -> TrfsBlockIO<Drive>? {
      TrfsBlockIO(
        channel: kernel.channel, partition: Kernel.partition, firstLBA: first, lbaCount: count,
        qos: .standard, queue: queue)
    }
    XCTAssertEqual(view(0, 512)?.blocks, 64)
    XCTAssertEqual(view(480, 32)?.blocks, 4)
    XCTAssertNil(view(480, 33))
    XCTAssertNil(view(512, 0))
    XCTAssertNil(view(0, 31))
    XCTAssertNil(view(UInt64.max - 8, 64))
    XCTAssertNil(view(0, 512, queue: 1))
  }
}
