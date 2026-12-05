import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinDeviceKernel
import TarwinDeviceRestartPaths
import TarwinIPC
import TarwinIoCompletion
import TarwinNet
import TarwinNetWire
import XCTest

/// Transparent driver restart over the block layer's and the network
/// stack's own queues (Tarwin §19.6, decision TW-020).
final class RestartPathTests: XCTestCase {
  private func read(_ lba: UInt64) -> BlockCommand {
    BlockCommand(op: .read, lba: lba, blocks: 1, qos: .interactive, queue: 0)
  }

  /// Publish what the queue will give now; the ids in ring order and the
  /// epoch they were published under.
  private func publish(
    _ queue: UnsafeMutablePointer<PortBlockQueue>, ring: inout RingEndpoint
  ) -> (ids: [UInt64], epochs: Set<UInt64>) {
    var ids: [UInt64] = []
    var epochs: Set<UInt64> = []
    while true {
      let step = queue.pointee.publish(
        queue: 0,
        payload: { id, epoch in
          ids.append(id)
          epochs.insert(epoch)
          return BlockPayload(list: 0x1000, vectors: 1)
        }, ring: &ring)
      guard case .ring(.transferred) = step else { break }
    }
    return (ids, epochs)
  }

  private func packet(_ flow: UInt64) -> TxPacket {
    TxPacket(
      process: 1, flow: flow, memory: 5, offset: 0, bytes: 100, notBefore: 0, background: false)
  }

  func testRequestsAFailedDriverHeldAreReplayedInOrderToItsReplacementAndNoneFails() {
    let rig = Rig()
    let path = rig.blockQueue(40, group: 7)
    let queue = rig.machine.block[40]!
    var ports = rig.ports()
    var ring = rig.arena.ring(producer: true)
    XCTAssertEqual(rig.admit(7, epoch: 1), .tracked)
    let ids = (0..<4).map {
      queue.pointee.submit(read(UInt64($0)), object: 9, key: 100 + UInt64($0), port: 7, ports: &ports)
    }
    XCTAssertFalse(ids.contains(0))
    // The failed instance saw the first two and answered the first.
    for _ in 0..<2 {
      _ = queue.pointee.publish(
        queue: 0, payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring)
    }
    let before = queue.pointee.epoch
    XCTAssertEqual(
      queue.pointee.receive(
        queue: 0,
        record: BlockCompletion(id: ids[0], epoch: before, queue: 0, status: .ok).record()),
      ids[0])
    XCTAssertTrue(
      queue.pointee.release(id: ids[0], at: 1, ports: &ports, retireBuffers: { _ in true }))
    XCTAssertEqual(ports.port.take()?.key, 100)

    rig.machine.clock = 1_000
    rig.tearDown(7)
    // Kept before the device was fenced.
    XCTAssertEqual(rig.machine.events, ["mask-7", "maps-7", "dma-7", "reset-7"])
    XCTAssertEqual(rig.paths.pointee.phase(of: path), .kept)
    XCTAssertEqual(rig.restarts.pointee.phase(of: 7), .awaitingReplacement)
    // Nothing completes and nothing is published while no driver serves.
    XCTAssertNil(ports.port.take())
    var fresh = rig.arena.ring(producer: true)
    XCTAssertTrue(publish(queue, ring: &fresh).ids.isEmpty)
    // New requests are still accepted meanwhile, behind the kept ones.
    let late = queue.pointee.submit(read(9), object: 9, key: 109, port: 7, ports: &ports)
    XCTAssertNotEqual(late, 0)

    // The replacement has its lease but not yet its rings.
    rig.machine.clock = 1_200
    XCTAssertEqual(rig.admit(7, epoch: 2), .resuming)
    XCTAssertEqual(rig.paths.pointee.phase(of: path), .kept)
    XCTAssertTrue(publish(queue, ring: &fresh).ids.isEmpty)
    rig.machine.attached.insert(40)
    rig.poll()
    XCTAssertEqual(rig.paths.pointee.phase(of: path), .running)
    XCTAssertEqual(rig.restarts.pointee.phase(of: 7), .running)
    XCTAssertTrue(rig.machine.events.contains("block-resumed-40"))

    // Everything unanswered goes to the replacement, in acceptance order,
    // under a new epoch.
    let replayed = publish(queue, ring: &fresh)
    XCTAssertEqual(replayed.ids, [ids[1], ids[2], ids[3], late])
    XCTAssertEqual(replayed.epochs.count, 1)
    XCTAssertGreaterThan(queue.pointee.epoch, before)
    XCTAssertEqual(replayed.epochs.first, queue.pointee.epoch)
    // An answer of the failed instance is not taken for one.
    XCTAssertNil(
      queue.pointee.receive(
        queue: 0,
        record: BlockCompletion(id: ids[1], epoch: before, queue: 0, status: .ok).record()))
    for id in replayed.ids {
      XCTAssertEqual(
        queue.pointee.receive(
          queue: 0,
          record: BlockCompletion(id: id, epoch: queue.pointee.epoch, queue: 0, status: .ok)
            .record()), id)
      XCTAssertTrue(
        queue.pointee.release(id: id, at: 2, ports: &ports, retireBuffers: { _ in true }))
    }
    var answers: [PortPacket] = []
    while let packet = ports.port.take() { answers.append(packet) }
    XCTAssertEqual(answers.map(\.key), [101, 102, 103, 109])
    XCTAssertTrue(answers.allSatisfy { $0.error == 0 })

    XCTAssertEqual(rig.machine.reports.count, 1)
    XCTAssertEqual(rig.machine.reports[0].report.elapsedMilliseconds, 200)
    XCTAssertFalse(rig.machine.reports[0].report.missedBudget)
    XCTAssertEqual(rig.machine.diagnostics.map(\.code), [.driverRestart])
  }

  func testAnInterfaceResumesUnderOneNewEpochWithUnsentPacketsKeptAndSentOnesLost() {
    let rig = Rig()
    let path = rig.interface(3, group: 9)
    let tx = rig.machine.transmit[3]!
    let rx = rig.machine.receive[3]!
    let registration = rig.machine.interfaces[3]!
    XCTAssertEqual(rig.admit(9, epoch: 1), .tracked)
    let keys = (1...3).map { flow in
      tx.pointee.enqueue(packet(UInt64(flow)), allowed: { _, _ in true }) { _, _, _, _ in
        UInt64(500 + flow)
      }
    }
    XCTAssertFalse(keys.contains(0))
    var sent: [UInt64] = []
    XCTAssertTrue(
      tx.pointee.dispatch(now: 0, congested: false) { _, key, _, _ in
        sent.append(key)
        return true
      })
    var receiveRing = rig.arena.ring(producer: true)
    for pin in [UInt64(71), 72] {
      guard case .transferred = rx[0].pointee.post(pin: pin, iova: pin << 12, ring: &receiveRing)
      else { return XCTFail("the receive buffer was not posted") }
    }
    guard case .transferred = rx[1].pointee.post(pin: 73, iova: 73 << 12, ring: &receiveRing)
    else { return XCTFail("the receive buffer was not posted") }
    let before = (registration.pointee.epoch, tx.pointee.epoch, rx[0].pointee.epoch)

    rig.tearDown(9)
    XCTAssertEqual(rig.paths.pointee.phase(of: path), .kept)
    XCTAssertTrue(rig.machine.retired.isEmpty)
    XCTAssertFalse(tx.pointee.dispatch(now: 1, congested: false) { _, _, _, _ in true })

    // Asked while the replacement is not attached, then twice more: the
    // interface moves once.
    XCTAssertEqual(rig.admit(9, epoch: 2), .resuming)
    rig.poll()
    XCTAssertEqual(registration.pointee.epoch, before.0)
    rig.machine.attached.insert(3)
    rig.poll()
    rig.poll()
    XCTAssertEqual(rig.paths.pointee.phase(of: path), .running)
    XCTAssertEqual(registration.pointee.epoch, before.0 + 1)
    XCTAssertEqual(tx.pointee.epoch, before.1 + 1)
    XCTAssertEqual(rx[0].pointee.epoch, before.2 + 1)
    XCTAssertEqual(rx[1].pointee.epoch, before.2 + 1)
    XCTAssertEqual(rig.machine.events.filter { $0 == "net-resumed-3" }.count, 1)

    // The packet the failed instance held is lost in flight; its buffers
    // come back; the unsent packets leave through the replacement.
    XCTAssertEqual(rig.machine.retired.map(\.key), sent)
    XCTAssertTrue(rig.machine.retired.allSatisfy { $0.result == .inFlightLost })
    XCTAssertEqual(rig.machine.reclaimed.sorted(), [71, 72, 73])
    var after: [UInt64] = []
    while tx.pointee.dispatch(
      now: 2, congested: false,
      publish: { epoch, key, _, _ in
        XCTAssertEqual(epoch, tx.pointee.epoch)
        after.append(key)
        return true
      })
    {}
    XCTAssertEqual(after.sorted(), keys.filter { !sent.contains($0) }.sorted())
    XCTAssertEqual(after.count, 2)
    guard case .transferred = rx[0].pointee.post(pin: 74, iova: 74 << 12, ring: &receiveRing)
    else { return XCTFail("the resumed queue took no buffer") }
  }

  func testAReplacementThatFailsBeforeItAttachedLosesNothingAndTheNextOneReplaysOnce() {
    let rig = Rig()
    _ = rig.blockQueue(40, group: 7)
    let queue = rig.machine.block[40]!
    var ports = rig.ports()
    var ring = rig.arena.ring(producer: true)
    XCTAssertEqual(rig.admit(7, epoch: 1), .tracked)
    let ids = (0..<3).map {
      queue.pointee.submit(read(UInt64($0)), object: 9, key: 100 + UInt64($0), port: 7, ports: &ports)
    }
    let before = queue.pointee.epoch
    XCTAssertEqual(publish(queue, ring: &ring).ids, ids)
    rig.tearDown(7)
    XCTAssertEqual(rig.admit(7, epoch: 2), .resuming)
    // The replacement dies too.
    rig.tearDown(7)
    XCTAssertEqual(rig.restarts.pointee.phase(of: 7), .awaitingReplacement)
    XCTAssertNil(ports.port.take())
    rig.machine.attached.insert(40)
    guard case .resumed = rig.admit(7, epoch: 3) else {
      return XCTFail("the second replacement did not resume the device")
    }
    var fresh = rig.arena.ring(producer: true)
    XCTAssertEqual(publish(queue, ring: &fresh).ids, ids)
    XCTAssertEqual(queue.pointee.epoch, before + 1)
  }

  func testARemovedDeviceCompletesEveryRequestAndPacketAsRemoved() {
    let rig = Rig()
    let blockPath = rig.blockQueue(40, group: 7)
    let netPath = rig.interface(3, group: 7)
    let queue = rig.machine.block[40]!
    let tx = rig.machine.transmit[3]!
    var ports = rig.ports()
    var ring = rig.arena.ring(producer: true)
    XCTAssertEqual(rig.admit(7, epoch: 1), .tracked)
    let ids = (0..<3).map {
      queue.pointee.submit(read(UInt64($0)), object: 9, key: 100 + UInt64($0), port: 7, ports: &ports)
    }
    _ = queue.pointee.publish(
      queue: 0, payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring)
    let keys = (1...2).map {
      tx.pointee.enqueue(packet(UInt64($0)), allowed: { _, _ in true }) { _, _, _, _ in 9 }
    }
    var receiveRing = rig.arena.ring(producer: true)
    _ = rig.machine.receive[3]![1].pointee.post(pin: 81, iova: 0x1000, ring: &receiveRing)

    XCTAssertTrue(rig.restarts.pointee.removed(node: 107, hardware: &rig.hardware))
    XCTAssertNil(rig.restarts.pointee.phase(of: 7))
    XCTAssertEqual(rig.paths.pointee.phase(of: blockPath), .ended)
    XCTAssertEqual(rig.paths.pointee.phase(of: netPath), .ended)
    XCTAssertEqual(
      Set(rig.machine.events), ["block-ended-40", "net-ended-3"])

    // Every block operation has an error to deliver, sent or not.
    for id in ids {
      XCTAssertTrue(
        queue.pointee.release(id: id, at: 3, ports: &ports, retireBuffers: { _ in true }))
    }
    var answers: [PortPacket] = []
    while let packet = ports.port.take() { answers.append(packet) }
    XCTAssertEqual(Set(answers.map(\.key)), [100, 101, 102])
    XCTAssertTrue(answers.allSatisfy { $0.error != 0 })
    // Every packet and buffer was let go, and the queues take no more.
    XCTAssertEqual(rig.machine.retired.map(\.key).sorted(), keys)
    XCTAssertTrue(rig.machine.retired.allSatisfy { $0.result == .deviceRemoved })
    XCTAssertEqual(rig.machine.reclaimed, [81])
    XCTAssertEqual(
      tx.pointee.enqueue(packet(5), allowed: { _, _ in true }) { _, _, _, _ in 9 }, 0)
    XCTAssertEqual(queue.pointee.submit(read(7), object: 9, key: 200, port: 7, ports: &ports), 0)
    // The owner destroys what ended.
    XCTAssertTrue(rig.paths.pointee.detach(blockPath))
    XCTAssertTrue(rig.paths.pointee.detach(netPath))
    XCTAssertEqual(rig.paths.pointee.count, 0)
  }

  func testADeviceDeviceKitGaveUpCompletesItsKeptRequestsWithAnError() {
    let rig = Rig()
    let path = rig.blockQueue(40, group: 7)
    let queue = rig.machine.block[40]!
    var ports = rig.ports()
    XCTAssertEqual(rig.admit(7, epoch: 1), .tracked)
    let id = queue.pointee.submit(read(0), object: 9, key: 100, port: 7, ports: &ports)
    // Not while the instance is alive.
    XCTAssertFalse(rig.restarts.pointee.abandon(group: 7, hardware: &rig.hardware))
    XCTAssertEqual(rig.paths.pointee.phase(of: path), .running)
    rig.tearDown(7)
    XCTAssertNil(ports.port.take())
    XCTAssertTrue(rig.restarts.pointee.abandon(group: 7, hardware: &rig.hardware))
    XCTAssertEqual(rig.paths.pointee.phase(of: path), .ended)
    XCTAssertTrue(queue.pointee.release(id: id, at: 3, ports: &ports, retireBuffers: { _ in true }))
    let answer = ports.port.take()
    XCTAssertEqual(answer?.key, 100)
    XCTAssertNotEqual(answer?.error, 0)
  }

  func testOnlyThePathsOfTheFailedDeviceStopAndADetachedPathIsLeftAlone() {
    let rig = Rig()
    let failing = rig.blockQueue(40, group: 7)
    let bystander = rig.blockQueue(41, group: 8)
    let gone = rig.blockQueue(42, group: 7)
    XCTAssertEqual(rig.admit(7, epoch: 1), .tracked)
    XCTAssertEqual(rig.admit(8, epoch: 1), .tracked)
    XCTAssertTrue(rig.paths.pointee.detach(gone))
    XCTAssertFalse(rig.paths.pointee.detach(gone))
    XCTAssertNil(rig.paths.pointee.phase(of: gone))
    rig.tearDown(7)
    XCTAssertEqual(rig.paths.pointee.phase(of: failing), .kept)
    XCTAssertEqual(rig.paths.pointee.phase(of: bystander), .running)
    var ports = rig.ports()
    var ring = rig.arena.ring(producer: true)
    // The other device and the detached queue still serve.
    for name in [UInt64(41), 42] {
      let queue = rig.machine.block[name]!
      let id = queue.pointee.submit(read(0), object: 9, key: name, port: 7, ports: &ports)
      XCTAssertEqual(publish(queue, ring: &ring).ids, [id])
    }
    // A queue created while the device waits has nothing to replay and
    // does not hold the resume back.
    let born = rig.blockQueue(43, group: 7)
    XCTAssertEqual(rig.paths.pointee.phase(of: born), .running)
    rig.machine.attached.insert(40)
    guard case .resumed = rig.admit(7, epoch: 2) else {
      return XCTFail("the replacement did not resume the device")
    }
    XCTAssertEqual(
      rig.machine.events.filter { $0.hasPrefix("block-resumed") }, ["block-resumed-40"])
  }

  func testTheStreamGapIsAskedAgainUntilItIsSignalledAndTheDataPathsAreNotMovedTwice() {
    let rig = Rig()
    _ = rig.blockQueue(40, group: 7)
    let queue = rig.machine.block[40]!
    XCTAssertEqual(rig.admit(7, epoch: 1), .tracked)
    let before = queue.pointee.epoch
    rig.tearDown(7)
    rig.machine.attached.insert(40)
    rig.machine.gapReady = false
    XCTAssertEqual(rig.admit(7, epoch: 2), .resuming)
    rig.poll()
    XCTAssertTrue(rig.machine.reports.isEmpty)
    rig.machine.gapReady = true
    rig.poll()
    XCTAssertEqual(rig.machine.reports.count, 1)
    XCTAssertEqual(queue.pointee.epoch, before + 1)
    XCTAssertEqual(rig.machine.events.filter { $0 == "block-resumed-40" }.count, 1)
  }

  func testAStreamPathWaitsForTheGapAndRunsAgainWithoutARingAttachment() {
    let rig = Rig()
    guard let path = rig.paths.pointee.attachStream(group: 11, name: 66, kind: .audio) else {
      return XCTFail("the stream path was not attached")
    }
    XCTAssertEqual(rig.paths.pointee.budget(of: 11), .audio)
    XCTAssertNil(rig.paths.pointee.attachStream(group: 11, name: 67, kind: .block))
    XCTAssertEqual(rig.admit(11, epoch: 1), .tracked)
    rig.tearDown(11)
    XCTAssertEqual(rig.paths.pointee.phase(of: path), .kept)
    rig.machine.gapReady = false
    XCTAssertEqual(rig.admit(11, epoch: 2), .resuming)
    XCTAssertEqual(rig.paths.pointee.phase(of: path), .kept)
    XCTAssertTrue(rig.machine.reports.isEmpty)
    rig.machine.gapReady = true
    rig.poll()
    XCTAssertEqual(rig.paths.pointee.phase(of: path), .running)
    XCTAssertEqual(rig.machine.reports.count, 1)
    XCTAssertEqual(rig.machine.events.filter { $0 == "gap-11" }.count, 2)
  }

  func testAStreamPathHasTheShortestFamilyBudgetAndEndsWithItsDevice() {
    let rig = Rig()
    _ = rig.interface(3, group: 12)
    guard let display = rig.paths.pointee.attachStream(group: 12, name: 70, kind: .display),
      let audio = rig.paths.pointee.attachStream(group: 12, name: 71, kind: .audio),
      let input = rig.paths.pointee.attachStream(group: 12, name: 72, kind: .input)
    else { return XCTFail("a stream path was not attached") }
    XCTAssertEqual(rig.paths.pointee.budget(of: 12), .audio)
    XCTAssertNotNil(rig.paths.pointee.attachStream(group: 13, name: 73, kind: .display))
    XCTAssertNotNil(rig.paths.pointee.attachStream(group: 14, name: 74, kind: .input))
    XCTAssertEqual(rig.paths.pointee.budget(of: 13), .display)
    XCTAssertEqual(rig.paths.pointee.budget(of: 14), .input)
    XCTAssertEqual(rig.admit(12, epoch: 1), .tracked)
    XCTAssertTrue(rig.restarts.pointee.removed(node: 112, hardware: &rig.hardware))
    XCTAssertEqual(rig.paths.pointee.phase(of: display), .ended)
    XCTAssertEqual(rig.paths.pointee.phase(of: audio), .ended)
    XCTAssertEqual(rig.paths.pointee.phase(of: input), .ended)
    XCTAssertEqual(
      Set(rig.machine.events.filter { $0.hasPrefix("stream-ended") }),
      ["stream-ended-70-display", "stream-ended-71-audio", "stream-ended-72-input"])
  }

  func testADeviceWithStorageBehindItIsHeldToTheShorterBudget() {
    let rig = Rig()
    _ = rig.interface(3, group: 9)
    _ = rig.interface(4, group: 7)
    _ = rig.blockQueue(40, group: 7)
    let storage = rig.paths.pointee.budget(of: 7)
    let network = rig.paths.pointee.budget(of: 9)
    XCTAssertNil(rig.paths.pointee.budget(of: 5))
    guard let storage, let network else { return XCTFail("a device with paths has a budget") }
    XCTAssertLessThan(storage.milliseconds, network.milliseconds)
    // The same outage misses the storage budget and meets the network one.
    for group in [UInt64(7), 9] {
      XCTAssertEqual(rig.admit(group, epoch: 1), .tracked)
      rig.machine.clock = 0
      rig.tearDown(group)
      rig.machine.attached.formUnion([3, 4, 40])
      rig.machine.clock = storage.milliseconds + 1
      guard case .resumed = rig.admit(group, epoch: 2) else {
        return XCTFail("the replacement did not resume the device")
      }
    }
    XCTAssertEqual(rig.machine.reports.map(\.report.missedBudget), [true, false])
  }

  func testAFullTableRefusesAPathAndReusesADetachedRecord() {
    let rig = Rig(paths: 2)
    let first = rig.paths.pointee.attachBlock(group: 1, name: 1)
    XCTAssertNotNil(rig.paths.pointee.attachBlock(group: 2, name: 2))
    XCTAssertNil(rig.paths.pointee.attachBlock(group: 3, name: 3))
    XCTAssertNil(rig.paths.pointee.attachBlock(group: 0, name: 3))
    XCTAssertTrue(rig.paths.pointee.detach(first!))
    let again = rig.paths.pointee.attachBlock(group: 3, name: 3)
    XCTAssertNotNil(again)
    // The handle of the detached path does not name its successor.
    XCTAssertNil(rig.paths.pointee.phase(of: first!))
    XCTAssertEqual(rig.paths.pointee.phase(of: again!), .running)
  }
}
