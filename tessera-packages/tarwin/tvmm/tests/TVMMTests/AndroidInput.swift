import AndroidAgent
import AndroidWire
import Testing

@testable import TVMM

@Test func androidInputBatchesAreCanonicalCompleteEvdevUpdates() throws {
  let key = try #require(AndroidInputMapping.key(30, pressed: true))
  let decodedKey = try #require(AndroidInputBatch(payload: key.payload))
  #expect(decodedKey == key)
  #expect(decodedKey.events.count == 2)
  #expect(decodedKey.events[0].type == AndroidInputEvdev.evKey)
  #expect(decodedKey.events[0].code == 30)
  #expect(decodedKey.events[0].value == 1)
  #expect(decodedKey.events[1].isReportBoundary)

  let motion = try #require(AndroidInputMapping.pointerMotion(dx: -2, dy: 3))
  #expect(motion.events[0].value == UInt32(bitPattern: -2))
  #expect(motion.events[1].value == 3)
  #expect(AndroidInputMapping.pointerMotion(dx: 0, dy: 0) == nil)

  let tablet = try #require(AndroidInputMapping.absoluteTablet(x: 10, y: 20, touching: true))
  #expect(tablet.events.map(\.code) == [
    AndroidInputEvdev.absX, AndroidInputEvdev.absY, AndroidInputEvdev.btnTouch,
    AndroidInputEvdev.synReport,
  ])

  let contacts = try #require(
    AndroidInputMapping.multitouch([
      AndroidTouchContact(slot: 0, trackingID: 7, x: 100, y: 200),
      AndroidTouchContact(slot: 1, trackingID: -1, x: nil, y: nil),
    ]))
  #expect(contacts.events.count == 7)
  #expect(contacts.events[1].code == AndroidInputEvdev.absMtTrackingId)
  #expect(contacts.events[1].value == 7)
  #expect(contacts.events[5].value == UInt32(bitPattern: -1))
  #expect(AndroidInputBatch(payload: contacts.payload) == contacts)
}

@Test func androidInputRejectsPartialMalformedOrAmbiguousUpdates() {
  #expect(AndroidInputBatch(payload: []) == nil)
  #expect(AndroidInputBatch(payload: [1, 2, 3]) == nil)

  let unterminated = AndroidInputEvent(
    type: AndroidInputEvdev.evKey, code: 30, value: 1).bytes
  #expect(AndroidInputBatch(payload: unterminated) == nil)
  #expect(AndroidInputBatch(payload: AndroidInputEvent.reportBoundary.bytes) == nil)

  var trailingGarbage = AndroidInputEvent.reportBoundary.bytes
  trailingGarbage[7] = 1
  #expect(AndroidInputBatch(payload: trailingGarbage) == nil)

  let twoReportsInOneMessage = AndroidInputEvent.reportBoundary.bytes
    + AndroidInputEvent.reportBoundary.bytes
  #expect(AndroidInputBatch(payload: twoReportsInOneMessage) == nil)

  #expect(
    AndroidInputMapping.multitouch([
      AndroidTouchContact(slot: 0, trackingID: 1, x: 0, y: 0),
      AndroidTouchContact(slot: 0, trackingID: 2, x: 1, y: 1),
    ]) == nil)
  let tooMany = (0..<65).map {
    AndroidTouchContact(slot: UInt32($0), trackingID: Int32($0), x: 0, y: 0)
  }
  #expect(AndroidInputMapping.multitouch(tooMany) == nil)
  #expect(
    AndroidInputMapping.multitouch([
      AndroidTouchContact(slot: UInt32(Int32.max) + 1, trackingID: 1, x: 0, y: 0)
    ]) == nil)
  #expect(
    AndroidInputMapping.multitouch([
      AndroidTouchContact(slot: 0, trackingID: -2, x: nil, y: nil)
    ]) == nil)
}

@Test func androidInputWireCodingCostStaysProportionalToOneBoundedMessage() throws {
  var events: [AndroidInputEvent] = []
  events.reserveCapacity(AndroidInputBatch.maximumEvents)
  for index in 0..<(AndroidInputBatch.maximumEvents - 1) {
    events.append(
      AndroidInputEvent(
        type: AndroidInputEvdev.evKey, code: 30, value: UInt32(index & 1)))
  }
  events.append(.reportBoundary)
  let batch = try #require(AndroidInputBatch(events: events))
  #expect(batch.payload.count == WindowMessage.maxPayload)

  var times: [Duration] = []
  for _ in 0..<20 {
    let start = ContinuousClock.now
    let payload = batch.payload
    let decoded = AndroidInputBatch(payload: payload)
    times.append(ContinuousClock.now - start)
    #expect(decoded == batch)
  }
  print("android input maximum-message encode/decode times: \(times)")
}

@Test func androidInputSendBackpressureDoesNotConsumeTheHostSequence() throws {
  var host = try #require(AgentChannel(app: 11, epoch: 9))
  var bridge = AndroidBridge(epoch: 9, windowLimit: 2, grantLimit: 2)
  let bound = bridge.bind(11, 7, 1107)
  #expect(bound)
  let issued = bridge.issue(HostGrant(token: 3, app: 11, epoch: 9, service: .input, handle: 300))
  #expect(issued)
  let update = try #require(AndroidInputMapping.key(30, pressed: true))

  var sent: [[UInt8]] = []
  var ready = false
  func send(_ record: [UInt8]) -> Bool {
    guard ready else { return false }
    sent.append(record)
    return true
  }
  let rejected = host.input(bridge: bridge, surface: 1107, grant: 3, update: update, send: send)
  #expect(!rejected)
  #expect(sent.isEmpty)
  ready = true
  let accepted = host.input(bridge: bridge, surface: 1107, grant: 3, update: update, send: send)
  #expect(accepted)
  #expect(sent.count == 1)
  let message = try #require(WindowMessage(record: sent[0]))
  #expect(message.sequence == 1)
}

@Test func androidGuestInputIsStrictlyOrderedAndAtomicAcrossDeliveryBackpressure() throws {
  var guest = try #require(GuestWindows(epoch: 9, limit: 1))
  let opened = guest.request(
    .open, window: 7, androidAllows: { true }, exchange: { _ in true })
  #expect(opened)
  let update = try #require(AndroidInputMapping.key(30, pressed: true))

  func inputMessage(_ sequence: UInt64, payload: [UInt8]) throws -> [UInt8] {
    try #require(
      WindowMessage(
        operation: .input, epoch: 9, sequence: sequence, window: 7, token: 3,
        payload: payload)).encode()
  }

  let first = try inputMessage(1, payload: update.payload)
  var deliveries = 0
  let firstRejected = guest.input(first) { _, _ in false }
  #expect(!firstRejected)
  #expect(deliveries == 0)
  let firstAccepted = guest.input(first) { window, payload in
    deliveries += 1
    return window == 7 && payload == update
  }
  #expect(firstAccepted)
  #expect(deliveries == 1)

  let third = try inputMessage(3, payload: update.payload)
  let earlyThird = guest.input(third) { _, _ in true }
  #expect(!earlyThird)
  let second = try inputMessage(2, payload: update.payload)
  let secondAccepted = guest.input(second) { _, _ in true }
  #expect(secondAccepted)
  let thirdAccepted = guest.input(third) { _, _ in true }
  #expect(thirdAccepted)
  let thirdReplay = guest.input(third) { _, _ in true }
  #expect(!thirdReplay)

  var malformed = update.payload
  malformed.removeLast(8)
  let malformedRecord = try inputMessage(4, payload: malformed)
  let malformedAccepted = guest.input(malformedRecord) { _, _ in true }
  #expect(!malformedAccepted)
}
