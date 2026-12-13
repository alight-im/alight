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
    try powerCuts(Kernel.limits())
  }

  /// The same history on a device with forced unit access and discard: the
  /// anchor is then one command, and nothing acknowledged depends on a
  /// flush that follows it.
  func testPowerCutWithForcedUnitAccessAnchorsRemountsTheLastAcknowledgedState() throws {
    try powerCuts(Kernel.limits(fua: true, discard: true))
  }

  private func powerCuts(_ limits: BlockLimits) throws {
    let whole = Drive(limits: limits, ram: Ram())
    let complete = script(Kernel(whole))
    XCTAssertTrue(complete.other)
    let writes = whole.deviceWrites
    XCTAssertGreaterThan(writes, 8)

    for cut in 0..<writes {
      let drive = Drive(limits: limits, ram: Ram())
      drive.cutAtWrite = cut
      let kernel = Kernel(drive)
      let progress = script(kernel)
      XCTAssertFalse(progress.other, "cut \(cut) did not interrupt the history")
      XCTAssertTrue(kernel.channel.pointee.removed)
      XCTAssertTrue(drive.grants.isEmpty)
      XCTAssertTrue(kernel.cache.bytes.allSatisfy { $0 == 0 })

      // Reboot on what reached stable media.
      let rebooted = Kernel(Drive(limits: limits, ram: Ram(), stable: drive.stable))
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

  /// Section 20.1: where the device has forced unit access, a publication's
  /// anchor is one such write and no flush follows it; the sectors it names
  /// are flushed first. The same history on a device without the command
  /// ends in the same volume, with one more command per transaction.
  func testAnAnchorIsOneForcedUnitAccessWriteWhereTheDeviceHasOne() throws {
    func history(_ limits: BlockLimits) throws -> (Drive, TrfsSnapshot) {
      let drive = Drive(limits: limits, ram: Ram())
      let kernel = Kernel(drive)
      let media = try XCTUnwrap(kernel.sealed())
      XCTAssertTrue(kernel.provision(media))
      var volume = TrfsVolume(media: media, scratch: kernel.scratch)!
      XCTAssertTrue(volume.formatBlank())
      drive.served.removeAll()
      let id = try XCTUnwrap(volume.create(1, name: fileName, kind: .file))
      XCTAssertTrue(first.withUnsafeBytes { volume.writePage(id, index: 0, bytes: $0) })
      XCTAssertEqual(drive.violations, 0)
      XCTAssertTrue(drive.grants.isEmpty)
      return (drive, try XCTUnwrap(volume.snapshot))
    }
    let (forced, root) = try history(Kernel.limits(fua: true))
    let (plain, same) = try history(Kernel.limits())
    XCTAssertEqual(root.digest, same.digest)

    let changes = forced.served.filter { $0.op != .read }
    let anchors = changes.indices.filter { changes[$0].op == .fua }
    XCTAssertEqual(anchors.count, 2)  // two transactions
    let anchorEnd = Kernel.firstLBA + 16
    for at in anchors {
      XCTAssertLessThan(changes[at].lba, anchorEnd)
      XCTAssertEqual(changes[at].blocks, 8)
      // What the anchor names was flushed before it; nothing is flushed after.
      XCTAssertEqual(changes[at - 1].op, .flush)
      if at + 1 < changes.count { XCTAssertNotEqual(changes[at + 1].op, .flush) }
    }
    XCTAssertEqual(changes.last?.op, .fua)
    // No anchor is written any other way, and the driver saw only ciphertext.
    XCTAssertFalse(changes.contains { $0.op == .write && $0.lba < anchorEnd })
    XCTAssertFalse(forced.seen.contains { contains($0, Data("TRFS".utf8)) })
    // The device without the command is never sent it.
    XCTAssertFalse(plain.served.contains { $0.op == .fua })
    XCTAssertEqual(
      plain.served.filter { $0.op != .read }.count, changes.count + anchors.count)

    // What was acknowledged is on stable media with the cache lost.
    let rebooted = Kernel(Drive(limits: Kernel.limits(fua: true), ram: Ram(), stable: forced.stable))
    var volume = TrfsVolume(media: try XCTUnwrap(rebooted.sealed()), scratch: rebooted.scratch)!
    XCTAssertTrue(volume.mount())
    XCTAssertEqual(volume.snapshot?.digest, root.digest)
  }

  /// Section 20.1: the volume tells its device which sectors hold nothing —
  /// everything past the anchors when it is formatted, and the swap extent
  /// once per boot — as discards confined to the partition, and only when
  /// the device has the command.
  func testFormatAndTheSwapExtentTellTheDeviceWhatIsFree() throws {
    let limits = Kernel.limits(fua: true, discard: true)
    let drive = Drive(limits: limits, ram: Ram())
    let outside = drive.stable
    let kernel = Kernel(drive)
    let media = try XCTUnwrap(kernel.sealed())
    XCTAssertTrue(kernel.provision(media))
    var volume = TrfsVolume(media: media, scratch: kernel.scratch)!
    XCTAssertTrue(volume.formatBlank())
    let end = Kernel.firstLBA + (Kernel.lbaCount / 8) * 8
    var discards = drive.served.filter { $0.op == .discard }
    XCTAssertEqual(discards.count, 1)
    XCTAssertEqual(discards[0].lba, Kernel.firstLBA + 16)
    XCTAssertEqual(discards[0].lba + discards[0].blocks, end)
    XCTAssertEqual(discards[0].payload.vectors, 0)
    XCTAssertTrue(drive.grants.isEmpty)

    let name = Array("swap".utf8)
    let extent = try XCTUnwrap(
      name.withUnsafeBytes { volume.openExtent(in: 1, nameBytes: $0, sectors: 6) })
    let staging = kernel.ram.page()
    let store = try XCTUnwrap(TrfsSwapStore(extent: extent, slotBytes: 4096, staging: staging))
    let frame = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 / 3 + 1) })
    staging.copyBytes(from: frame)
    XCTAssertTrue(store.commit(2, bytes: 4096, to: volume))
    let id = try XCTUnwrap(volume.create(1, name: fileName, kind: .file))
    XCTAssertTrue(first.withUnsafeBytes { volume.writePage(id, index: 0, bytes: $0) })
    let root = try XCTUnwrap(volume.snapshot)

    // The next boot: the extent is the same one, and the device is told.
    drive.cache.removeAll()
    var boot = TrfsVolume(media: media, scratch: kernel.scratch)!
    XCTAssertTrue(boot.mount())
    let again = try XCTUnwrap(
      name.withUnsafeBytes { boot.openExtent(in: 1, nameBytes: $0, sectors: 6) })
    XCTAssertEqual(again.first, extent.first)
    let reopened = try XCTUnwrap(TrfsSwapStore(extent: again, slotBytes: 4096, staging: staging))
    drive.served.removeAll()
    XCTAssertTrue(reopened.discardAll(on: boot))
    discards = drive.served.filter { $0.op == .discard }
    XCTAssertEqual(drive.served.count, 1)
    XCTAssertEqual(discards.first?.lba, Kernel.firstLBA + extent.first * 8)
    XCTAssertEqual(discards.first?.blocks, extent.sectors * 8)
    // The last boot's frame is gone from the device; the volume is whole.
    XCTAssertTrue(reopened.load(2, into: staging, from: boot))
    XCTAssertNotEqual(Data(staging), frame)
    XCTAssertEqual(boot.readPage(id, index: 0, in: root, into: kernel.spare), 4096)
    XCTAssertEqual(Data(kernel.spare), first)
    staging.copyBytes(from: frame)
    XCTAssertTrue(reopened.commit(2, bytes: 4096, to: boot))
    XCTAssertTrue(reopened.load(2, into: staging, from: boot))
    XCTAssertEqual(Data(staging), frame)
    for lba in 0..<Int(limits.capacity)
    where UInt64(lba) < Kernel.firstLBA || UInt64(lba) >= end {
      XCTAssertEqual(drive.cache[UInt64(lba)] ?? drive.stable[lba], outside[lba])
    }

    // A mount that may not write describes the extent and does not discard
    // it.
    guard case .file(let swapFile) = boot.lookup(1, name: name, in: root) else {
      return XCTFail("the swap file is gone")
    }
    drive.served.removeAll()
    var pinned = TrfsVolume(media: media, scratch: kernel.scratch)!
    XCTAssertTrue(pinned.mount(expected: root.digest))
    guard case .extent(let seen) = pinned.extent(of: swapFile, in: root) else {
      return XCTFail("the pinned root does not describe the extent")
    }
    XCTAssertEqual(seen.first, extent.first)
    XCTAssertFalse(pinned.discardExtent(seen))
    XCTAssertTrue(drive.served.filter { $0.op == .discard }.isEmpty)

    // A failed discard changes nothing for the volume.
    drive.discardFails = true
    XCTAssertFalse(reopened.discardAll(on: boot))
    XCTAssertNotNil(boot.create(1, name: Array("after".utf8), kind: .file))
    XCTAssertFalse(kernel.channel.pointee.removed)

    // A device without the command is never sent it, and formats as before.
    let bare = Drive(limits: Kernel.limits(), ram: Ram())
    let other = Kernel(bare)
    let plain = try XCTUnwrap(other.sealed())
    XCTAssertTrue(other.provision(plain))
    var unaided = TrfsVolume(media: plain, scratch: other.scratch)!
    XCTAssertTrue(unaided.formatBlank())
    let swap = try XCTUnwrap(
      name.withUnsafeBytes { unaided.openExtent(in: 1, nameBytes: $0, sectors: 6) })
    XCTAssertFalse(unaided.discardExtent(swap))
    XCTAssertFalse(bare.served.contains { $0.op == .discard || $0.op == .fua })
    XCTAssertEqual(bare.violations, 0)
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

    // The registration's write-cache truth supplies the same evidence:
    // unknown and write-back caches do not, while no cache and a
    // write-through cache make a completed write stable without inventing a
    // flush command.
    let writeBack = Drive(
      limits: Kernel.limits(flush: false, writeCache: .writeBack), ram: Ram())
    let writeBackKernel = Kernel(writeBack)
    XCTAssertFalse(try XCTUnwrap(writeBackKernel.io()).flush())
    XCTAssertFalse(
      try XCTUnwrap(writeBackKernel.io(durableWrites: true)).flush(),
      "a composition claim cannot override affirmative write-back evidence")
    let noCache = Drive(
      limits: Kernel.limits(flush: false, writeCache: .none), ram: Ram())
    XCTAssertTrue(try XCTUnwrap(Kernel(noCache).io()).flush())
    let writeThrough = Drive(
      limits: Kernel.limits(flush: false, writeCache: .writeThrough), ram: Ram())
    XCTAssertTrue(try XCTUnwrap(Kernel(writeThrough).io()).flush())
    XCTAssertTrue(writeBack.served.isEmpty)
    XCTAssertTrue(noCache.served.isEmpty)
    XCTAssertTrue(writeThrough.served.isEmpty)

    // The same evidence makes flush a no-op even on a device that happens
    // to expose the command: durability is already true at completed-write
    // retirement, so the driver is not charged a meaningless round trip.
    let flushingNoCache = Drive(limits: Kernel.limits(writeCache: .none), ram: Ram())
    let flushingNoCacheKernel = Kernel(flushingNoCache)
    XCTAssertTrue(try XCTUnwrap(flushingNoCacheKernel.io()).flush())
    XCTAssertTrue(flushingNoCache.served.isEmpty)
    let flushingWriteThrough = Drive(limits: Kernel.limits(writeCache: .writeThrough), ram: Ram())
    let flushingWriteThroughKernel = Kernel(flushingWriteThrough)
    XCTAssertTrue(try XCTUnwrap(flushingWriteThroughKernel.io()).flush())
    XCTAssertTrue(flushingWriteThrough.served.isEmpty)

    // A durable write likewise uses no forced-unit-access command once the
    // registration proves command retirement stable; a write-back cache still
    // receives FUA where the device has it.
    let stableFua = Drive(
      limits: Kernel.limits(fua: true, writeCache: .writeThrough), ram: Ram())
    let stableFuaKernel = Kernel(stableFua)
    stableFuaKernel.stage.bytes.initializeMemory(as: UInt8.self, repeating: 0x33)
    XCTAssertEqual(
      try XCTUnwrap(stableFuaKernel.io()).transferDurable(
        0, physical: stableFuaKernel.stage.physical, count: 4096),
      4096)
    XCTAssertEqual(stableFua.served.map(\.op), [.write])
    let volatileFua = Drive(
      limits: Kernel.limits(fua: true, writeCache: .writeBack), ram: Ram())
    let volatileFuaKernel = Kernel(volatileFua)
    volatileFuaKernel.stage.bytes.initializeMemory(as: UInt8.self, repeating: 0x33)
    XCTAssertEqual(
      try XCTUnwrap(volatileFuaKernel.io()).transferDurable(
        0, physical: volatileFuaKernel.stage.physical, count: 4096),
      4096)
    XCTAssertEqual(volatileFua.served.map(\.op), [.fua])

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

  func testLogicalBlockGeometryMapsWholeTrfsSectorsExactly() throws {
    for blockBytes in [UInt32(512), 1024, 2048, 4096] {
      let drive = Drive(limits: Kernel.limits(blockBytes: blockBytes), ram: Ram())
      let kernel = Kernel(drive)
      let io = try XCTUnwrap(kernel.io(), "a \(blockBytes)-byte-block device is exact TRFS media")
      let ratio = UInt64(4096 / Int(blockBytes))

      for index in 0..<4096 { kernel.stage.bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }
      XCTAssertEqual(io.transfer(2, physical: kernel.stage.physical, count: 4096, read: false), 4096)
      XCTAssertTrue(io.flush())
      kernel.stage.bytes.initializeMemory(as: UInt8.self, repeating: 0)
      XCTAssertEqual(io.transfer(2, physical: kernel.stage.physical, count: 4096, read: true), 4096)
      for index in 0..<4096 {
        XCTAssertEqual(kernel.stage.bytes[index], UInt8(truncatingIfNeeded: index &* 31 &+ 7))
      }

      XCTAssertEqual(drive.served.map(\.op), [.write, .flush, .read])
      for request in [drive.served[0], drive.served[2]] {
        XCTAssertEqual(request.lba, Kernel.firstLBA + 2 * ratio)
        XCTAssertEqual(request.blocks, ratio)
      }
      XCTAssertEqual(drive.violations, 0)
      XCTAssertTrue(drive.grants.isEmpty)
    }
  }

  func testUnsupportedDeviceGeometriesAreRefusedBeforeUse() throws {
    let oversized = Drive(limits: Kernel.limits(blockBytes: 8192), ram: Ram())
    XCTAssertNil(Kernel(oversized).io())
    XCTAssertTrue(oversized.served.isEmpty)

    let zoned = Drive(limits: Kernel.limits(zoneBlocks: 8), ram: Ram())
    XCTAssertNil(Kernel(zoned).io(), "in-place anchors and extents cannot be host-managed zone writes")
    XCTAssertTrue(zoned.served.isEmpty)

    let hostManaged = Drive(
      limits: Kernel.limits(zoneBlocks: 8, zoneModel: .hostManaged), ram: Ram())
    XCTAssertNil(Kernel(hostManaged).io())
    XCTAssertTrue(hostManaged.served.isEmpty)

    let hostAware = Drive(
      limits: Kernel.limits(zoneBlocks: 8, zoneModel: .hostAware), ram: Ram())
    let hostAwareKernel = Kernel(hostAware)
    let io = try XCTUnwrap(
      hostAwareKernel.io(), "host-aware zones admit the conventional writes TRFS anchors need")
    hostAwareKernel.stage.bytes.initializeMemory(as: UInt8.self, repeating: 0x5a)
    XCTAssertEqual(
      io.transfer(0, physical: hostAwareKernel.stage.physical, count: 4096, read: false), 4096)
    XCTAssertEqual(hostAware.served.map(\.op), [.write])
    XCTAssertEqual(hostAware.served.first?.lba, Kernel.firstLBA)
    XCTAssertEqual(hostAware.violations, 0)

    let narrowZones = Drive(
      limits: Kernel.limits(zoneBlocks: 4, zoneModel: .hostAware), ram: Ram())
    XCTAssertNil(
      Kernel(narrowZones).io(), "a zone smaller than one TRFS sector cannot carry its writes")
    XCTAssertTrue(narrowZones.served.isEmpty)
    XCTAssertNil(
      TrfsBlockIO(
        channel: hostAwareKernel.channel, partition: Kernel.partition, firstLBA: 65,
        lbaCount: Kernel.lbaCount, qos: .standard, queue: 0),
      "an unaligned host-aware partition would cross a zone boundary within a sector")
  }
}
