#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
import Testing

@testable import TVMM

private typealias Code = TvmmInputCode

private func timerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func event(_ type: UInt16, _ code: UInt16, _ value: Int32) -> VirtioInputEvent {
  VirtioInputEvent(type: type, code: code, value: UInt32(bitPattern: value))
}

/// §24.3 virtio-input (VM-062): each kind of device takes the updates of
/// its kind and refuses what it did not say it has, an update that does
/// not end, and one that ends twice.
@Test func inputDevicesAdmitOnlyUpdatesOfWhatTheyHave() throws {
  let key = [event(Code.key, 30, 1), Code.report]
  let move = [event(Code.relative, Code.relativeX, -3), event(Code.relative, Code.relativeY, 4), Code.report]
  let place = [event(Code.absolute, Code.absoluteX, 100), event(Code.absolute, Code.absoluteY, 200), Code.report]
  let contact = [
    event(Code.absolute, Code.touchSlot, 1), event(Code.absolute, Code.touchContact, 7),
    event(Code.absolute, Code.touchX, 5), event(Code.absolute, Code.touchY, 6),
    event(Code.key, Code.buttonTouch, 1), Code.report,
  ]
  let updates: [TvmmInputKind: [VirtioInputEvent]] = [
    .keyboard: key, .pointer: move, .tablet: place, .touch: contact,
  ]
  for kind in TvmmInputKind.allCases {
    let queue = try #require(TvmmInputQueue(description: kind.description))
    for (other, update) in updates {
      #expect(queue.admits(update) == (other == kind), "\(kind) \(other)")
    }
    let own = try #require(updates[kind])
    #expect(!queue.admits(Array(own.dropLast())))
    #expect(!queue.admits(own + [Code.report]))
    #expect(!queue.admits([Code.report]))
    #expect(!queue.admits([]))
    // What a driver sets on a device is not something a router sends.
    #expect(!queue.admits([event(Code.led, 1, 1), Code.report]))
    #expect(TvmmInputKind(name: kind.name) == kind)
  }
  #expect(TvmmInputKind(name: "joystick") == nil)
}

/// Updates leave in the order they came, however the driver's buffers cut
/// them; a full queue refuses a whole update and keeps what it has.
@Test func inputQueueKeepsOrderAcrossBuffersAndRefusesWholeUpdatesWhenFull() throws {
  var queue = try #require(TvmmInputQueue(description: TvmmInputKind.keyboard.description))
  var sent: [VirtioInputEvent] = []
  var code: UInt16 = 1
  while true {
    let update = [event(Code.key, code, 1), event(Code.key, code, 0), Code.report]
    let admission = queue.admit(update)
    if admission == .full { break }
    #expect(admission == .queued)
    sent += update
    code = code % 248 + 1
  }
  #expect(queue.count == sent.count && !queue.hasRoom)
  let unknown = queue.admit([event(Code.key, 999, 1), Code.report])
  #expect(unknown == .refused)
  var taken: [VirtioInputEvent] = []
  var limit = 1
  while queue.count > 0 {
    let part = queue.drain(limit: limit)
    #expect(part.count <= limit && !part.isEmpty)
    taken += part
    limit = limit % 5 + 1
  }
  let rest = queue.drain(limit: 4)
  #expect(taken == sent && rest.isEmpty && queue.hasRoom)
  let next = queue.admit([event(Code.key, 30, 1), Code.report])
  #expect(next == .queued)
}

/// A stopped machine's queue is restored as it was, mid-update included,
/// and a state no queue of the device could hold is refused whole.
@Test func inputQueueStateRestoresWhatWasNotTakenAndRefusesWhatItCouldNotHold() throws {
  let description = TvmmInputKind.pointer.description
  var queue = try #require(TvmmInputQueue(description: description))
  let update = [
    event(Code.relative, Code.relativeX, 9), event(Code.relative, Code.relativeY, -9), Code.report,
  ]
  let admissions = [queue.admit(update), queue.admit(update)]
  #expect(admissions == [.queued, .queued])
  let head = queue.drain(limit: 1)
  #expect(head == [update[0]])
  let state = queue.encodeState()

  var restored = try #require(TvmmInputQueue(description: description))
  let installed = restored.restoreState(state)
  let held = restored.drain(limit: 16)
  let emptied = restored.restoreState([])
  #expect(installed && emptied)
  #expect(held == Array(update.dropFirst()) + update)

  var other = try #require(TvmmInputQueue(description: TvmmInputKind.keyboard.description))
  let foreign = other.restoreState(state)  // not this device's events
  #expect(!foreign && other.count == 0)
  var fresh = try #require(TvmmInputQueue(description: description))
  let torn = fresh.restoreState(Array(state.dropLast()))
  let unended = fresh.restoreState(Array(state.dropLast(8)))  // ends inside an update
  #expect(!torn && !unended && fresh.count == 0)
  let whole = fresh.restoreState(state)
  let twice = fresh.restoreState(state)  // only into an empty queue
  #expect(whole && !twice && fresh.count == 5)
}

/// A router's message names one device and holds whole events; anything
/// else is not a message.
@Test func inputMessagesRoundTripAndRefuseMalformedBytes() throws {
  let update = [event(Code.absolute, Code.absoluteX, 1), event(Code.absolute, Code.absoluteY, -1), Code.report]
  for kind in TvmmInputKind.allCases {
    let bytes = TvmmInputMessage.encode(kind, update)
    let decoded = try #require(TvmmInputMessage.decode(bytes))
    #expect(decoded.kind == kind && decoded.events == update)
    #expect(TvmmInputMessage.decode(Array(bytes.dropLast())) == nil)
    var named = bytes
    named[0] = 0
    #expect(TvmmInputMessage.decode(named) == nil)
    var padded = bytes
    padded[5] = 1
    #expect(TvmmInputMessage.decode(padded) == nil)
  }
  #expect(TvmmInputMessage.decode(TvmmInputMessage.encode(.keyboard, [])) == nil)
  let long = [VirtioInputEvent](repeating: Code.report, count: TvmmInputQueue.updateLimit + 1)
  #expect(TvmmInputMessage.decode(TvmmInputMessage.encode(.keyboard, long)) == nil)
}

/// §1.3/workspace scale rule: admitting an update and handing it to the
/// driver costs what the update holds, however many passed before.
@Test func inputQueueCostDoesNotGrowWithEventsPassed() throws {
  var queue = try #require(TvmmInputQueue(description: TvmmInputKind.touch.description))
  let update = [
    event(Code.absolute, Code.touchSlot, 1), event(Code.absolute, Code.touchX, 5),
    event(Code.absolute, Code.touchY, 6), Code.report,
  ]
  var times: [UInt64] = []
  var passed = 0
  var start = timerNanoseconds()
  for iteration in 0..<400_000 {
    if queue.admit(update) == .queued { passed += queue.drain(limit: 1).count }
    // The driver runs behind, then catches up: the queue is used at
    // every fill.
    if iteration % 64 == 63 { passed += queue.drain(limit: 1024).count }
    if (iteration + 1) % 20_000 == 0 {
      let end = timerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  passed += queue.drain(limit: 1024).count
  #expect(passed == 1_600_000)
  print("input queue batch times (ns per 20000 updates): \(times)")
  let early = times.prefix(5).min()!
  let late = times.suffix(5).min()!
  #expect(late <= max(early * 2, 2_000_000))
}
