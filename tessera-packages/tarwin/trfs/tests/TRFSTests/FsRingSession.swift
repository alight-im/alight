import TRFS
import TarwinDevice
import TarwinFsWire
import TarwinIPC
import XCTest

final class FsRingSessionTests: XCTestCase {
  private let node = VolumeNode(volume: 11, node: 22), none = VolumeNode(volume: 0, node: 0)
  private func withChannel(
    _ run: (inout FsRingSession, inout RingEndpoint, inout RingEndpoint) -> Void
  ) {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let m = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 65)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var s = FsRingSession(
      volume: 11, epoch: 42, slots: slots, requests: m.endpoint(completion: false, producer: true)!,
      replies: m.endpoint(completion: true, producer: false)!)!
    var server = m.endpoint(completion: false, producer: false)!
    var returns = m.endpoint(completion: true, producer: true)!
    run(&s, &server, &returns)
  }
  func testFullRingDoesNotCommitAndOutputWaitsForRevocation() {
    withChannel { s, server, returns in
      func read(_ s: inout FsRingSession, _ share: UInt64) -> FsPublish {
        s.submit(
          .read, node: node, other: none, offset: 1024, input: 0, inputBytes: 0, output: share,
          outputBytes: 4096,
          resolveShare: { id in
            id == share
              ? FsShare(volume: 11, id: id, backing: id, offset: 0, length: 4096, writable: true)
              : nil
          })
      }
      for i: UInt64 in 1...64 {
        XCTAssertEqual(read(&s, i), .ring(.transferred(notifyPeer: false)))
      }
      XCTAssertEqual(read(&s, 65), .ring(.wait))
      XCTAssertEqual(s.live, 64)
      var r = RingRecord()
      for i: UInt64 in 1...64 {
        guard case .transferred = server.pop(into: &r), let req = TRFS.FsRecord(record: r) else {
          return XCTFail()
        }
        XCTAssertEqual(req.id, i)
        XCTAssertEqual(req.output, i)
        XCTAssertEqual(req.op, .read)
        XCTAssertEqual(
          returns.push(FsReply(epoch: 42, id: i, status: .ok, produced: 83)!.record()),
          .transferred(notifyPeer: false))
      }
      XCTAssertEqual(returns.push(RingRecord()), .wait)
      var wake = 0
      XCTAssertEqual(
        s.poll(signalSpace: { wake += 1 }, revoke: { _ in false }, deliver: { _, _ in XCTFail() }),
        .retiring)
      XCTAssertEqual(s.live, 64)
      XCTAssertEqual(wake, 1)
      XCTAssertEqual(read(&s, 1), .rejected)
      XCTAssertEqual(
        s.poll(
          signalSpace: { XCTFail() }, revoke: { $0.output == 1 },
          deliver: { p, c in
            XCTAssertEqual(p.output, c.id)
            XCTAssertEqual(c.produced, 83)
          }), .completed)
      XCTAssertEqual(read(&s, 65), .ring(.transferred(notifyPeer: false)))
      _ = server.pop(into: &r)
      XCTAssertEqual(TRFS.FsRecord(record: r)?.id, 65)
    }
  }
  func testFileRequestsAndCompletionsAreReportedWhenTheyReachAndLeaveTheServer() {
    withChannel { s, server, returns in
      var events: [FsEvent] = []
      func write(_ s: inout FsRingSession, resolves: Bool) -> FsPublish {
        s.submit(
          .write, node: node, other: none, offset: 64, input: 5, inputBytes: 12, output: 0,
          outputBytes: 0,
          resolveShare: { id in
            resolves
              ? FsShare(volume: 11, id: id, backing: 95, offset: 10, length: 12, writable: false)
              : nil
          }, events: { events.append($0) })
      }
      // A request refused before the ring reports nothing.
      XCTAssertEqual(write(&s, resolves: false), .rejected)
      XCTAssertTrue(events.isEmpty)
      XCTAssertEqual(write(&s, resolves: true), .ring(.transferred(notifyPeer: false)))
      var r = RingRecord()
      guard case .transferred = server.pop(into: &r), let sent = TRFS.FsRecord(record: r) else {
        return XCTFail()
      }
      XCTAssertEqual(events, [.request(volume: s.volume, epoch: s.epoch, sent)])
      _ = returns.push(FsReply(epoch: s.epoch, id: sent.id, status: .noSpace, produced: 0)!.record())
      // While revocation fails the request is not complete.
      XCTAssertEqual(
        s.poll(
          signalSpace: {}, revoke: { _ in false }, events: { events.append($0) },
          deliver: { _, _ in XCTFail() }), .retiring)
      XCTAssertEqual(events.count, 1)
      XCTAssertEqual(
        s.poll(
          signalSpace: {}, revoke: { _ in true }, events: { events.append($0) },
          deliver: { _, _ in }), .completed)
      XCTAssertEqual(
        events.last,
        .completion(volume: s.volume, epoch: s.epoch, sent, status: .noSpace, produced: 0))
      XCTAssertEqual(events.count, 2)
    }
  }

  func testStaleReplyPermanentlyStopsChannelAndDisconnectRetainsFailedGrant() {
    withChannel { s, server, returns in
      XCTAssertEqual(
        s.submit(
          .write, node: node, other: none, offset: 0, input: 5, inputBytes: 12, output: 0,
          outputBytes: 0,
          resolveShare: { id in
            id == 5
              ? FsShare(volume: 11, id: id, backing: 95, offset: 10, length: 12, writable: false)
              : nil
          }),
        .ring(.transferred(notifyPeer: false)))
      var r = RingRecord()
      _ = server.pop(into: &r)
      _ = returns.push(FsReply(epoch: 41, id: 1, status: .ok, produced: 0)!.record())
      XCTAssertEqual(
        s.poll(
          signalSpace: {},
          revoke: { _ in
            XCTFail()
            return true
          }, deliver: { _, _ in XCTFail() }), .invalidReply)
      XCTAssertEqual(
        s.poll(signalSpace: {}, revoke: { _ in false }, deliver: { _, _ in XCTFail() }),
        .disconnected)
      XCTAssertFalse(s.disconnect(revoke: { _ in false }, fail: { _ in XCTFail() }))
      XCTAssertEqual(s.live, 1)
      XCTAssertTrue(s.disconnect(revoke: { $0.input == 5 }, fail: { XCTAssertEqual($0, 1) }))
      XCTAssertEqual(s.live, 0)
    }
  }
  func testRecordCodecRejectsInvalidRangesAndReservedWords() {
    for raw: UInt16 in 1...22 {
      let op = TRFS.FsOp(rawValue: raw)!
      let shape = TarwinFsWire.fsOperationShape(op)
      let input: UInt64 = shape.input == .forbidden ? 0 : 4
      let output: UInt64 = shape.output == .forbidden ? 0 : 5
      let outputBytes: UInt32
      if output == 0 {
        outputBytes = 0
      } else {
        switch op {
        case .lookup, .create, .symbolicLink: outputBytes = 8
        case .watch: outputBytes = 24
        case .statFileSystem: outputBytes = 64
        default: outputBytes = 1
        }
      }
      let offset: UInt64 =
        op == .create ? 1 : op == .rename ? TarwinFsWire.FsRenameMode.noReplace.rawValue : 0
      let p = TRFS.FsRecord(
        op: op, id: 1, node: 2, other: op == .rename || op == .link || op == .clone ? 3 : 0,
        offset: offset,
        input: input, output: output,
        inputBytes: input == 0 ? 0 : op == .allocate ? 12 : 1,
        outputBytes: outputBytes)
      XCTAssertEqual(TRFS.FsRecord(record: p.record()), p)
      var r = p.record()
      r.words[1] = 1
      XCTAssertNil(TRFS.FsRecord(record: r))
    }
    let wrongDirection = TRFS.FsRecord(
      op: .flush, id: 1, node: 2, other: 0, offset: 0, input: 0, output: 5,
      inputBytes: 0, outputBytes: 1)
    XCTAssertNil(TRFS.FsRecord(record: wrongDirection.record()))
    let invalidRename = TRFS.FsRecord(
      op: .rename, id: 1, node: 2, other: 3, offset: 0, input: 4, output: 0,
      inputBytes: 1, outputBytes: 0)
    XCTAssertNil(TRFS.FsRecord(record: invalidRename.record()))
    let shortAllocate = TRFS.FsRecord(
      op: .allocate, id: 1, node: 2, other: 0, offset: 0, input: 4, output: 0,
      inputBytes: 11, outputBytes: 0)
    XCTAssertNil(TRFS.FsRecord(record: shortAllocate.record()))

    // Fixed-record operation facts are canonical: a clone has offset zero,
    // create carries only its two kinds, and operations without an offset
    // meaning cannot smuggle one through the ring validator. Output capacity
    // remains an operation answer rather than a codec fact.
    let nonzeroCloneOffset = TRFS.FsRecord(
      op: .clone, id: 1, node: 2, other: 3, offset: 1, input: 0, output: 0,
      inputBytes: 0, outputBytes: 0)
    XCTAssertNil(TRFS.FsRecord(record: nonzeroCloneOffset.record()))
    for kind: UInt64 in [0, 3, .max] {
      let invalidCreate = TRFS.FsRecord(
        op: .create, id: 1, node: 2, other: 0, offset: kind, input: 4, output: 5,
        inputBytes: 1, outputBytes: 8)
      XCTAssertNil(TRFS.FsRecord(record: invalidCreate.record()))
    }
    let shortWatch = TRFS.FsRecord(
      op: .watch, id: 1, node: 2, other: 0, offset: 0, input: 0, output: 5,
      inputBytes: 0, outputBytes: 23)
    XCTAssertEqual(TRFS.FsRecord(record: shortWatch.record()), shortWatch)
    let watchWithInput = TRFS.FsRecord(
      op: .watch, id: 1, node: 2, other: 0, offset: 0, input: 4, output: 5,
      inputBytes: 1, outputBytes: 24)
    XCTAssertNil(TRFS.FsRecord(record: watchWithInput.record()))
    let resizeWithInput = TRFS.FsRecord(
      op: .setAttributes, id: 1, node: 2, other: 0, offset: 4096, input: 4, output: 0,
      inputBytes: 1, outputBytes: 0)
    XCTAssertNil(TRFS.FsRecord(record: resizeWithInput.record()))
    for op: TRFS.FsOp in [
      .lookup, .getAttributes, .remove, .link, .symbolicLink, .readLink, .flush, .sync,
      .statFileSystem, .watch, .getXattr, .setXattr, .listXattr, .removeXattr,
    ] {
      let shape = TarwinFsWire.fsOperationShape(op)
      let input: UInt64 = shape.input == .forbidden ? 0 : 4
      let output: UInt64 = shape.output == .forbidden ? 0 : 5
      let outputBytes: UInt32 =
        output == 0 ? 0 : op == .lookup || op == .symbolicLink ? 8 : op == .watch ? 24 : op == .statFileSystem ? 64 : 1
      let other: UInt64 = op == .link ? 3 : 0
      let invalidOffset = TRFS.FsRecord(
        op: op, id: 1, node: 2, other: other, offset: 1, input: input, output: output,
        inputBytes: input == 0 ? 0 : 1, outputBytes: outputBytes)
      XCTAssertNil(TRFS.FsRecord(record: invalidOffset.record()))
    }
    let p = TRFS.FsRecord(
      op: .read, id: 1, node: 2, other: 0, offset: .max, input: 0, output: 1, inputBytes: 0,
      outputBytes: 2)
    XCTAssertNil(TRFS.FsRecord(record: p.record()))
    // Reads beyond EOF are ordinary short reads: their wire check is whether
    // every requested byte position is itself representable. One byte at
    // UInt64.max is therefore a valid EOF-position read, while two bytes
    // there would need a position outside u64. File length itself is stricter:
    // the final byte of a maximum-size file is at UInt64.max - 1, so two
    // bytes starting there would need length 2^64.
    let finalPositionRead = TRFS.FsRecord(
      op: .read, id: 1, node: 2, other: 0, offset: .max, input: 0, output: 1,
      inputBytes: 0, outputBytes: 1)
    XCTAssertEqual(TRFS.FsRecord(record: finalPositionRead.record()), finalPositionRead)
    let finalRead = TRFS.FsRecord(
      op: .read, id: 1, node: 2, other: 0, offset: .max - 1, input: 0, output: 1,
      inputBytes: 0, outputBytes: 1)
    XCTAssertEqual(TRFS.FsRecord(record: finalRead.record()), finalRead)
    let finalWrite = TRFS.FsRecord(
      op: .write, id: 1, node: 2, other: 0, offset: .max - 1, input: 1, output: 0,
      inputBytes: 1, outputBytes: 0)
    XCTAssertEqual(TRFS.FsRecord(record: finalWrite.record()), finalWrite)
    let crossingWrite = TRFS.FsRecord(
      op: .write, id: 1, node: 2, other: 0, offset: .max - 1, input: 1, output: 0,
      inputBytes: 2, outputBytes: 0)
    XCTAssertNil(TRFS.FsRecord(record: crossingWrite.record()))
    XCTAssertNil(FsReply(epoch: 1, id: 1, status: .io, produced: 1))
    var r = FsReply(epoch: .max, id: .max, status: .noSpace, produced: 0)!.record()
    XCTAssertEqual(FsReply(record: r)?.status, .noSpace)
    r.words[10] = 1
    XCTAssertNil(FsReply(record: r))
  }
}
