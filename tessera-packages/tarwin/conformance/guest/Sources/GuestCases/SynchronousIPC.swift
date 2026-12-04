import GuestSuite
import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import TarwinSched

// On-target cases of the §34.1 Objects and IPC suite for synchronous calls
// (§16.4), cancellation and peer death (§16.5). Each runs the kernel's own
// call path — the receivers parked in `Service.receive`, the table of calls
// in progress and the channel pair — on the kernel's run queue for one
// processor, with a clock the case advances. What is observed is what the
// kernel decided: who runs, on whose scheduling context, what reached which
// message area and handle table, and which outcome each call got, once.
//
// Threads here are the run queue's, not machine contexts: there is no user
// mode in this image, so the §16.4.4 round-trip time has no case.

private typealias CPU = BootstrapCPU

private let serverThread: UInt64 = 1
private let clientThread: UInt64 = 2
private let bystanderThread: UInt64 = 3
private let untouched: UInt8 = 0xcc

/// Everything one case works on. The client is the process at end `a`; the
/// server is the process at end `b`, where the Service object is bound.
private struct Stage {
  let endA: UnsafeMutablePointer<ObjectHeader>
  let endB: UnsafeMutablePointer<ObjectHeader>
  let serviceObject: UnsafeMutablePointer<ObjectHeader>
  let carried: UnsafeMutablePointer<ObjectHeader>
  let lengths: UnsafeMutableBufferPointer<ChannelSize>
  let payload: UnsafeMutableRawBufferPointer
  let grants: UnsafeMutableBufferPointer<ObjectGrant>
  let areaBytes: UnsafeMutableRawBufferPointer
  let areaNames: UnsafeMutableBufferPointer<UInt64>
  let areaSizes: UnsafeMutableBufferPointer<ChannelSize>
  let request: UnsafeMutableRawBufferPointer
  let reply: UnsafeMutableRawBufferPointer
  let names: UnsafeMutableBufferPointer<UInt64>
  let out: UnsafeMutableRawBufferPointer
  let outNames: UnsafeMutableBufferPointer<UInt64>

  static let queueMessages = 4
  static let queueBytes = 1024

  init?(_ ids: borrowing KoidSource) {
    let rights = TarwinRights.genericMask
    guard
      let a = ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: rights),
      let b = ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: rights),
      let s = ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.service, maximumRights: 0),
      let c = ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.event, maximumRights: rights)
    else { return nil }
    endA = .allocate(capacity: 1)
    endA.initialize(to: a)
    endB = .allocate(capacity: 1)
    endB.initialize(to: b)
    serviceObject = .allocate(capacity: 1)
    serviceObject.initialize(to: s)
    carried = .allocate(capacity: 1)
    carried.initialize(to: c)
    lengths = .allocate(capacity: 2 &* Stage.queueMessages)
    lengths.initialize(repeating: ChannelSize())
    payload = .allocate(byteCount: 2 &* Stage.queueBytes, alignment: 16)
    grants = .allocate(capacity: 2 &* Stage.queueMessages &* 64)
    areaBytes = .allocate(byteCount: 256, alignment: 8)
    areaNames = .allocate(capacity: 8)
    areaNames.initialize(repeating: 0)
    areaSizes = .allocate(capacity: 2)
    areaSizes.initialize(repeating: ChannelSize())
    request = .allocate(byteCount: 256, alignment: 8)
    reply = .allocate(byteCount: 256, alignment: 8)
    names = .allocate(capacity: 8)
    names.initialize(repeating: 0)
    out = .allocate(byteCount: 256, alignment: 8)
    outNames = .allocate(capacity: 8)
    outNames.initialize(repeating: 0)
    clearAreas()
  }

  func queue(_ index: Int) -> ChannelQueue? {
    let messages = Stage.queueMessages
    return ChannelQueue(
      lengths: .init(rebasing: lengths[(index &* messages)..<((index &+ 1) &* messages)]),
      bytes: .init(
        rebasing: payload[(index &* Stage.queueBytes)..<((index &+ 1) &* Stage.queueBytes)]),
      grants: UnsafeMutableBufferPointer(
        start: grants.baseAddress.map { $0 + (index &* messages &* 64) },
        count: messages &* 64))
  }

  /// True when every object was down to its creator's reference.
  func free() -> Bool {
    var last = true
    for object in [endA, endB, serviceObject, carried] {
      if object.pointee.release() != .destroy { last = false }
      object.deinitialize(count: 1)
      object.deallocate()
    }
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    grants.deallocate()
    areaBytes.deallocate()
    areaNames.deinitialize()
    areaNames.deallocate()
    areaSizes.deinitialize()
    areaSizes.deallocate()
    request.deallocate()
    reply.deallocate()
    names.deinitialize()
    names.deallocate()
    out.deallocate()
    outNames.deinitialize()
    outNames.deallocate()
    return last
  }

  /// The per-thread message areas: 0 is the client thread's, 1 the server's.
  func area(_ index: Int, _ table: borrowing HandleTable) -> ServiceArea {
    ServiceArea(
      bytes: .init(rebasing: areaBytes[(index &* 128)..<((index &+ 1) &* 128)]),
      names: .init(rebasing: areaNames[(index &* 4)..<((index &+ 1) &* 4)]),
      size: areaSizes.baseAddress! + index, table: table)
  }

  func clearAreas() {
    areaBytes.initializeMemory(as: UInt8.self, repeating: untouched)
    areaNames.update(repeating: 0)
    areaSizes.update(repeating: ChannelSize())
  }

  /// True when nothing was written to a thread's message area.
  func areaUntouched(_ index: Int) -> Bool {
    var offset = index &* 128
    let end = offset &+ 128
    while offset < end {
      if areaBytes[offset] != untouched { return false }
      offset &+= 1
    }
    return areaSizes[index] == ChannelSize()
  }

  /// True when a thread's message area holds exactly these bytes.
  func area(_ index: Int, holds bytes: UnsafeMutableRawBufferPointer, count: Int, handles: Int)
    -> Bool
  {
    guard areaSizes[index].bytes == count, areaSizes[index].handles == handles else { return false }
    var offset = 0
    while offset < count {
      if areaBytes[index &* 128 &+ offset] != bytes[offset] { return false }
      offset &+= 1
    }
    return true
  }
}

/// Write a service message in LibTessera's IPC wire format: the transaction
/// in the first eight bytes, the RESPONSE flag at byte 16, a 24-byte header
/// and a body that differs at every offset.
private func wire(
  _ buffer: UnsafeMutableRawBufferPointer, transaction: UInt64, response: Bool, count: Int,
  seed: UInt8, names: UnsafeMutableBufferPointer<UInt64>, handles: Int = 0
) -> ServiceMessage {
  var offset = 0
  while offset < count {
    buffer[offset] = offset < 24 ? 0 : seed &+ UInt8(truncatingIfNeeded: offset)
    offset &+= 1
  }
  offset = 0
  while offset < 8 {
    buffer[offset] = UInt8(truncatingIfNeeded: transaction >> UInt64(offset &* 8))
    offset &+= 1
  }
  if response { buffer[16] = 1 }
  return ServiceMessage(
    bytes: UnsafeRawBufferPointer(rebasing: buffer[0..<count]),
    names: UnsafeBufferPointer(rebasing: names[0..<handles]))
}

private func name(_ result: HandleMutation) -> UInt64 {
  if case .installed(let name) = result { return name }
  return 0
}

private func resolves(_ table: borrowing HandleTable, _ name: UInt64, rights: UInt64) -> Bool {
  if case .found(let pin) = table.reader.pinWithinEpoch(name, kind: TarwinKind.event, need: rights) {
    pin.drop { _ in }
    return true
  }
  return false
}

private typealias Body = (
  inout Observations, Stage, ServiceEnd, inout ChannelPair, inout HandleTable,
  inout HandleTable, inout CPU, inout ServiceWaiters<CPU>, inout ActiveServiceCalls<CPU>
) -> Void

/// Build a channel with a Service bound to end `b`, the two processes' handle
/// tables, the registry of parked receivers, the table of calls in progress
/// and a run queue holding a background server, a user-interactive client and
/// a default-class bystander; run the body; tear everything down and check
/// that nothing was left behind.
private func staged(_ checks: inout Observations, _ body: Body) {
  let ids = KoidSource()
  guard let stage = Stage(ids) else {
    checks.fail("the kernel created the channel, service and event objects")
    return
  }
  let clientCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let serverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let waiterSlots = UnsafeMutableBufferPointer<ServiceWaiterSlot<CPU>>.allocate(capacity: 4)
  waiterSlots.initialize(repeating: ServiceWaiterSlot())
  let callSlots = UnsafeMutableBufferPointer<ActiveServiceCallSlot<CPU>>.allocate(capacity: 2)
  (callSlots.baseAddress!).initialize(to: ActiveServiceCallSlot())
  (callSlots.baseAddress! + 1).initialize(to: ActiveServiceCallSlot())

  var ran = false
  if let toA = stage.queue(0), let toB = stage.queue(1),
    var pair = ChannelPair(
      a: UnsafePointer(stage.endA), b: UnsafePointer(stage.endB), toA: toA, toB: toB),
    var client = HandleTable(storage: clientCells, salt: 0x31),
    var server = HandleTable(storage: serverCells, salt: 0x32),
    var waiters = ServiceWaiters<CPU>(slots: waiterSlots),
    var active = ActiveServiceCalls<CPU>(slots: callSlots)
  {
    if let service = ServiceEnd(object: UnsafePointer(stage.serviceObject), pair: pair, end: .b) {
      var cpu = CPU(now: 0, identity: 1)
      if cpu.create(id: serverThread, qos: SchedClass.background)
        && cpu.create(id: clientThread, qos: SchedClass.interactive)
        && cpu.create(id: bystanderThread, qos: SchedClass.normal)
      {
        ran = true
        body(&checks, stage, service, &pair, &client, &server, &cpu, &waiters, &active)
        checks.expect(
          active.count == 0 && waiters.count == 0,
          "no call and no parked receiver outlived the case")
      }
    }
    pair.close(.a, retire: { _ in }, notify: { _ in })
    pair.close(.b, retire: { _ in }, notify: { _ in })
    client.drain { _ in }
    server.drain { _ in }
  }
  checks.expect(ran, "the channel, its service, both processes and the run queue were set up")
  clientCells.deinitialize()
  clientCells.deallocate()
  serverCells.deinitialize()
  serverCells.deallocate()
  waiterSlots.deinitialize()
  waiterSlots.deallocate()
  callSlots.deinitialize()
  callSlots.deallocate()
  checks.expect(stage.free(), "every object was down to its creator's reference")
}

/// The server thread takes the processor and waits in `Service.receive`;
/// the client then runs. True when each step went as a kernel expects.
private func park(
  _ stage: Stage, _ service: ServiceEnd, _ pair: borrowing ChannelPair,
  _ server: borrowing HandleTable, _ cpu: inout CPU, _ waiters: inout ServiceWaiters<CPU>,
  now: UInt64
) -> Bool {
  // The client and the bystander block so that the background server runs.
  _ = cpu.sleep(clientThread, now: now)
  _ = cpu.sleep(bystanderThread, now: now)
  _ = cpu.wake(serverThread, now: now)
  guard cpu.select(now: now) == serverThread,
    waiters.receive(service: service, pair: pair, into: stage.area(1, server), cpu: &cpu, now: now),
    waiters.waiting(for: service), cpu.wake(bystanderThread, now: now),
    cpu.wake(clientThread, now: now)
  else { return false }
  return cpu.select(now: now) == clientThread
}

// MARK: ipc.call

private func call(_ checks: inout Observations) {
  staged(&checks) { checks, stage, service, pair, client, server, cpu, waiters, active in
    let rights = TarwinRights.genericMask
    var now: UInt64 = 1_000
    let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
    let noNotify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }

    // §16.4.1: a server thread waits in Service.receive.
    checks.expect(
      park(stage, service, pair, server, &cpu, &waiters, now: now),
      "a server thread waits in Service.receive and the client runs")

    // §16.4.2 and .3: a 64-byte call with one handle switches directly to
    // the waiting server on the caller's scheduling context.
    stage.names[0] = name(client.install(UnsafePointer(stage.carried), rights: rights))
    let sent = stage.names[0]
    var invalidated: UInt64 = 0
    let request = wire(
      stage.request, transaction: 7, response: false, count: 64, seed: 0x40, names: stage.names,
      handles: 1)
    now &+= 100
    let serverBefore = cpu.serviceTime(serverThread, now: now) ?? .max
    let clientBefore = cpu.serviceTime(clientThread, now: now) ?? .max
    let submitted = active.submitTracked(
      service: service, pair: &pair, from: .a, transaction: 7, deadline: .max, now: now,
      cpu: &cpu, waiters: &waiters, message: request, replyTo: stage.area(0, client),
      sender: &client, receiver: &server, invalidate: { invalidated = $0 }, retire: noRetire,
      notify: noNotify)
    checks.expect(submitted == .direct, "a call to a waiting server is a direct switch")
    checks.expect(cpu.running == serverThread, "the server runs at once on the caller's processor")
    checks.expect(
      cpu.charging == clientThread, "the server runs on the caller's scheduling context")
    checks.expect(
      cpu.runningEffectiveClass(now: now) == SchedClass.interactive,
      "the background server runs in the user-interactive caller's class")
    checks.expect(!waiters.waiting(for: service), "the call consumed the waiting receiver")
    checks.expect(
      stage.area(1, holds: stage.request, count: 64, handles: 1),
      "the server's message area holds the request, byte for byte")
    checks.expect(
      pair.peek(at: .b) == nil && stage.endB.pointee.signals & TarwinSignal.readable == 0,
      "the request did not pass through the channel's kernel queue")
    checks.expect(
      invalidated == sent && !resolves(client, sent, rights: 0) && client.count == 0,
      "the handle left the caller's table")
    checks.expect(
      server.count == 1 && resolves(server, stage.areaNames[4], rights: rights),
      "the handle arrived in the server's table with its rights")
    checks.expect(stage.areaUntouched(0), "nothing reached the caller's message area yet")

    // The bystander is runnable in a class above the server's own and below
    // the caller's; it does not take the processor from the call.
    now &+= 2_000_000
    checks.expect(
      cpu.select(now: now) == serverThread, "a default-class thread does not preempt the call")
    let serverDuring = cpu.serviceTime(serverThread, now: now) ?? 0
    let clientDuring = cpu.serviceTime(clientThread, now: now) ?? 0
    checks.expect(
      serverDuring == serverBefore && clientDuring &- clientBefore == 2_000_000,
      "the time the server spent on the call was charged to the caller")

    // A reply for another transaction, or shaped as a request, is refused and
    // the call stays in progress.
    let wrong = wire(
      stage.reply, transaction: 8, response: true, count: 64, seed: 0x80, names: stage.outNames)
    checks.expect(
      active.reply(
        service: service, transaction: 8, channel: &pair, now: now, cpu: &cpu, message: wrong,
        sender: &server, receiver: &client, invalidate: { _ in }) == .notFound,
      "a reply to a transaction that is not in progress finds no call")
    let unshaped = wire(
      stage.reply, transaction: 7, response: false, count: 64, seed: 0x80, names: stage.outNames)
    checks.expect(
      active.reply(
        service: service, transaction: 7, channel: &pair, now: now, cpu: &cpu, message: unshaped,
        sender: &server, receiver: &client, invalidate: { _ in }) == .rejected
        && cpu.running == serverThread && stage.areaUntouched(0),
      "a reply that is not a response is refused and the call stays in progress")

    // Service.reply switches directly back, carrying the handle home.
    stage.outNames[0] = stage.areaNames[4]
    let reply = wire(
      stage.reply, transaction: 7, response: true, count: 64, seed: 0x80, names: stage.outNames,
      handles: 1)
    let replied = active.reply(
      service: service, transaction: 7, channel: &pair, now: now, cpu: &cpu, message: reply,
      sender: &server, receiver: &client, invalidate: { _ in })
    checks.expect(replied == .replied, "the server replies")
    checks.expect(
      cpu.running == clientThread && cpu.charging == clientThread,
      "the reply switched directly back to the caller, on its own context")
    checks.expect(
      stage.area(0, holds: stage.reply, count: 64, handles: 1),
      "the caller's message area holds the reply, byte for byte")
    checks.expect(
      server.count == 0 && client.count == 1 && resolves(client, stage.areaNames[0], rights: rights),
      "the reply's handle moved from the server to the caller")
    checks.expect(
      pair.peek(at: .a) == nil, "the reply did not pass through the channel's kernel queue")
    checks.expect(
      active.reply(
        service: service, transaction: 7, channel: &pair, now: now, cpu: &cpu, message: reply,
        sender: &server, receiver: &client, invalidate: { _ in }) == .notFound,
      "a call is replied to once")
    checks.expect(
      cpu.runningEffectiveClass(now: now) == SchedClass.interactive
        && cpu.select(now: now) == clientThread,
      "the caller keeps the processor after the reply")
    _ = client.close(stage.areaNames[0], retire: { _ in })

    // §16.4.3: 128 bytes and 4 handles is the largest message the register
    // path carries.
    stage.clearAreas()
    now &+= 100
    checks.expect(
      park(stage, service, pair, server, &cpu, &waiters, now: now), "the server waits again")
    var index = 0
    while index < 4 {
      stage.names[index] = name(client.install(UnsafePointer(stage.carried), rights: rights))
      index &+= 1
    }
    let largest = wire(
      stage.request, transaction: 9, response: false, count: 128, seed: 0x11, names: stage.names,
      handles: 4)
    now &+= 100
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 9, deadline: .max, now: now,
        cpu: &cpu, waiters: &waiters, message: largest, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .direct
        && stage.area(1, holds: stage.request, count: 128, handles: 4)
        && client.count == 0 && server.count == 4 && pair.peek(at: .b) == nil,
      "a call of 128 bytes and 4 handles travels the register path")
    // A second call with the first one's transaction is refused while it is
    // in progress.
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 9, deadline: .max, now: now,
        cpu: &cpu, waiters: &waiters, message: largest, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .duplicate,
      "a transaction in progress cannot be submitted again")
    index = 0
    while index < 4 {
      stage.outNames[index] = stage.areaNames[4 &+ index]
      index &+= 1
    }
    let largestReply = wire(
      stage.reply, transaction: 9, response: true, count: 128, seed: 0x22, names: stage.outNames,
      handles: 4)
    checks.expect(
      active.reply(
        service: service, transaction: 9, channel: &pair, now: now, cpu: &cpu,
        message: largestReply, sender: &server, receiver: &client, invalidate: { _ in })
        == .replied
        && stage.area(0, holds: stage.reply, count: 128, handles: 4)
        && client.count == 4 && server.count == 0 && cpu.running == clientThread,
      "a reply of 128 bytes and 4 handles travels the register path")
    client.drain { _ in }

    // One byte more uses the channel path: the request is queued in order and
    // the waiting server is woken to read it.
    stage.clearAreas()
    now &+= 100
    checks.expect(
      park(stage, service, pair, server, &cpu, &waiters, now: now), "the server waits a third time")
    let larger = wire(
      stage.request, transaction: 11, response: false, count: 129, seed: 0x33, names: stage.names)
    now &+= 100
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 11, deadline: .max, now: now,
        cpu: &cpu, waiters: &waiters, message: larger, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .queued,
      "a call of 129 bytes uses the channel path")
    checks.expect(
      cpu.running == clientThread && cpu.charging == clientThread && stage.areaUntouched(1)
        && active.count == 0,
      "a queued call lends no scheduling context and writes no message area")
    checks.expect(
      !waiters.waiting(for: service) && stage.endB.pointee.signals & TarwinSignal.readable != 0,
      "the queued request woke the waiting server and made its end readable")
    var size = ChannelSize()
    let received = ServiceQueuedReceiver.receive(
      service: service, pair: &pair, into: stage.out, names: stage.outNames, table: &server,
      size: &size, notify: noNotify)
    var same = size.bytes == 129
    index = 0
    while index < 129 {
      if stage.out[index] != stage.request[index] { same = false }
      index &+= 1
    }
    checks.expect(
      received == .received(transaction: 11) && same,
      "Service.receive reads the queued request whole, with its transaction")
    // Its reply returns by the same channel.
    let queuedReply = wire(
      stage.reply, transaction: 11, response: true, count: 129, seed: 0x44, names: stage.outNames)
    let wrote = pair.send(
      from: .b, queuedReply.bytes, names: queuedReply.names, table: &server,
      invalidate: { _ in }, retire: noRetire, notify: noNotify)
    let read = pair.receive(
      at: .a, into: stage.out, names: UnsafeMutableBufferPointer(rebasing: stage.outNames[0..<0]),
      table: &client, size: &size, notify: noNotify)
    checks.expect(
      wrote == .ok && read == .ok && size.bytes == 129
        && serviceResponseTransaction(UnsafeRawBufferPointer(stage.out)) == 11,
      "the reply to a queued call returns through the channel")

    // With no server waiting, a small call is queued too, behind nothing.
    let unattended = wire(
      stage.request, transaction: 13, response: false, count: 64, seed: 0x55, names: stage.names)
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 13, deadline: .max, now: now,
        cpu: &cpu, waiters: &waiters, message: unattended, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .queued && cpu.running == clientThread,
      "a call with no server waiting is queued and the caller keeps the processor")
    // A server arriving later reads the older queued request first.
    checks.expect(
      ServiceQueuedReceiver.receive(
        service: service, pair: &pair, into: stage.out, names: stage.outNames, table: &server,
        size: &size, notify: noNotify) == .received(transaction: 13) && size.bytes == 64,
      "a server that arrives later receives the queued call")

    // A call submitted at the server's own end, or one that is not a request,
    // is refused before anything moves.
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .b, transaction: 15, deadline: .max, now: now,
        cpu: &cpu, waiters: &waiters, message: unattended, replyTo: stage.area(1, server),
        sender: &server, receiver: &client, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .failed(.invalidArgument),
      "a call from the service's own end is refused")
    let notRequest = wire(
      stage.request, transaction: 15, response: true, count: 64, seed: 0x66, names: stage.names)
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 15, deadline: .max, now: now,
        cpu: &cpu, waiters: &waiters, message: notRequest, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .failed(.invalidArgument) && pair.peek(at: .b) == nil,
      "a call whose message is not a request is refused and nothing is queued")
  }
  checks.completeSegment(0)
}

// MARK: ipc.cancel

private func cancel(_ checks: inout Observations) {
  staged(&checks) { checks, stage, service, pair, client, server, cpu, waiters, active in
    let rights = TarwinRights.genericMask
    var now: UInt64 = 1_000
    let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
    let noNotify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }

    // §16.5: a caller's deadline expiring cancels its call.
    checks.expect(
      park(stage, service, pair, server, &cpu, &waiters, now: now),
      "a server thread waits in Service.receive and the client runs")
    let deadline = now &+ 5_000_000
    let request = wire(
      stage.request, transaction: 21, response: false, count: 64, seed: 0x40, names: stage.names)
    now &+= 100
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 21, deadline: deadline, now: now,
        cpu: &cpu, waiters: &waiters, message: request, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .direct && cpu.running == serverThread,
      "a call with a deadline switches to the server")
    checks.expect(active.nextDeadline == deadline, "the kernel's next deadline is the call's")
    checks.expect(
      active.expireNext(now: deadline &- 1, cpu: &cpu) == .none && cpu.running == serverThread,
      "the call is not cancelled before its deadline")
    now = deadline
    checks.expect(
      active.expireNext(now: now, cpu: &cpu) == .cancelled(transaction: 21),
      "the call is cancelled at its deadline")
    checks.expect(
      cpu.charging == clientThread && cpu.running != serverThread,
      "cancellation took the caller's scheduling context back from the server")
    checks.expect(
      cpu.select(now: now) == clientThread
        && cpu.runningEffectiveClass(now: now) == SchedClass.interactive,
      "the caller runs again in its own class")
    checks.expect(
      active.expireNext(now: now, cpu: &cpu) == .none && active.nextDeadline == nil
        && active.count == 0,
      "a call is cancelled once")

    // The server's reply to a cancelled call is discarded: nothing reaches
    // the caller and the reply's handle stays with the server.
    stage.outNames[0] = name(server.install(UnsafePointer(stage.carried), rights: rights))
    let late = wire(
      stage.reply, transaction: 21, response: true, count: 64, seed: 0x80, names: stage.outNames,
      handles: 1)
    now &+= 100
    checks.expect(
      active.reply(
        service: service, transaction: 21, channel: &pair, now: now, cpu: &cpu, message: late,
        sender: &server, receiver: &client, invalidate: { _ in }) == .notFound,
      "the server's reply to a cancelled call finds no call")
    checks.expect(
      stage.areaUntouched(0) && pair.peek(at: .a) == nil && client.count == 0
        && server.count == 1 && resolves(server, stage.outNames[0], rights: rights),
      "the discarded reply delivered no byte and moved no handle")
    checks.expect(cpu.running == clientThread, "the discarded reply switched to no one")
    server.drain { _ in }

    // A reply that arrives exactly at the deadline is late: the deadline, not
    // the reply, decides the call.
    stage.clearAreas()
    now &+= 100
    checks.expect(
      park(stage, service, pair, server, &cpu, &waiters, now: now), "the server waits again")
    let second = now &+ 1_000_000
    let again = wire(
      stage.request, transaction: 23, response: false, count: 64, seed: 0x41, names: stage.names)
    now &+= 100
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 23, deadline: second, now: now,
        cpu: &cpu, waiters: &waiters, message: again, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .direct, "a second call with a deadline is in progress")
    let atDeadline = wire(
      stage.reply, transaction: 23, response: true, count: 64, seed: 0x81, names: stage.outNames)
    checks.expect(
      active.reply(
        service: service, transaction: 23, channel: &pair, now: second, cpu: &cpu,
        message: atDeadline, sender: &server, receiver: &client, invalidate: { _ in })
        != .replied && stage.areaUntouched(0),
      "a reply at the deadline is not delivered")
    checks.expect(
      active.expireNext(now: second, cpu: &cpu) == .cancelled(transaction: 23)
        && cpu.charging == clientThread && cpu.running != serverThread,
      "the deadline then cancels the call, once")
    checks.expect(active.expireNext(now: second, cpu: &cpu) == .none, "and only once")

    // A call whose deadline has already passed never reaches the server.
    stage.clearAreas()
    now = second &+ 100
    checks.expect(
      park(stage, service, pair, server, &cpu, &waiters, now: now), "the server waits a third time")
    let stale = wire(
      stage.request, transaction: 25, response: false, count: 64, seed: 0x42, names: stage.names)
    now &+= 100
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 25, deadline: now, now: now,
        cpu: &cpu, waiters: &waiters, message: stale, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .expired,
      "a call submitted at its deadline has already timed out")
    checks.expect(
      waiters.waiting(for: service) && stage.areaUntouched(1) && pair.peek(at: .b) == nil
        && cpu.running == clientThread && active.count == 0,
      "the timed-out call left the server waiting and delivered nothing")

    // A server thread that exits without replying cancels the call it was
    // serving; the channel stays open for other server threads.
    let dropped = wire(
      stage.request, transaction: 27, response: false, count: 64, seed: 0x43, names: stage.names)
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 27, deadline: .max, now: now,
        cpu: &cpu, waiters: &waiters, message: dropped, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .direct, "a call without a deadline is in progress")
    stage.clearAreas()
    checks.expect(
      active.cancelNextForServer(serverThread, now: now, cpu: &cpu) == .cancelled(transaction: 27)
        && active.cancelNextForServer(serverThread, now: now, cpu: &cpu) == .none
        && cpu.charging == clientThread && cpu.running != serverThread,
      "a server thread leaving cancels the call it was serving, once")
    checks.expect(
      stage.endA.pointee.signals & TarwinSignal.peerClosed == 0
        && stage.endA.pointee.signals & TarwinSignal.writable != 0,
      "the channel stays open after that cancellation")

    // Asynchronous calls (Channel.call completing on a port) follow the same
    // rule through the endpoint's transaction table.
    let slots = UnsafeMutableBufferPointer<ServiceTransactionSlot>.allocate(capacity: 4)
    slots.initialize(repeating: ServiceTransactionSlot())
    if var pending = ServiceTransactionTable(slots: slots) {
      let opened = pending.open(
        transaction: 31, deadline: 2_000, port: 5, key: 0xa, context: 1, now: 1_000)
      let other = pending.open(
        transaction: 33, deadline: 3_000, port: 5, key: 0xb, context: 2, now: 1_000)
      let unbounded = pending.open(
        transaction: 35, deadline: .max, port: 5, key: 0xc, context: 3, now: 1_000)
      var tokens = true
      if case .opened = opened {} else { tokens = false }
      if case .opened = other {} else { tokens = false }
      checks.expect(
        tokens && pending.count == 3 && pending.nextDeadline == 2_000,
        "three calls are pending and the earliest deadline is the kernel's next")
      checks.expect(
        pending.open(transaction: 31, deadline: .max, port: 5, key: 0xd, context: 4, now: 1_000)
          == .duplicate
          && pending.open(transaction: 0, deadline: .max, port: 5, key: 0xd, context: 4, now: 1_000)
            == .invalidTransaction
          && pending.open(transaction: 37, deadline: 1_000, port: 5, key: 0xd, context: 4, now: 1_000)
            == .expired,
        "a duplicate, a zero or an already expired transaction is not opened")
      checks.expect(pending.takeExpired(now: 1_999) == nil, "nothing expires before its deadline")
      let expired = pending.takeExpired(now: 2_000)
      checks.expect(
        expired?.transaction == 31 && expired?.key == 0xa && pending.takeExpired(now: 2_000) == nil,
        "the call whose deadline passed is cancelled, alone and once")
      checks.expect(
        pending.match(transaction: 31, now: 2_100) == .none,
        "the reply to that cancelled call matches nothing")
      // A reply racing the timer: it arrives after the deadline but before
      // the timer ran. It is consumed with the call and not delivered.
      var late = false
      if case .expired(let call) = pending.match(transaction: 33, now: 3_000) {
        late = call.key == 0xb
      }
      checks.expect(
        late && pending.takeExpired(now: 3_000) == nil,
        "a reply after the deadline is discarded with its call")
      // Port.cancel of the operation's key.
      let cancelled = pending.takeCancelled(port: 5, key: 0xc)
      checks.expect(
        cancelled?.transaction == 35 && pending.takeCancelled(port: 5, key: 0xc) == nil
          && pending.match(transaction: 35, now: 3_100) == .none && pending.count == 0,
        "cancelling a pending call removes it once and its reply matches nothing")
      // A token outlives neither its call nor a reuse of its slot.
      if case .opened(let token) = pending.open(
        transaction: 39, deadline: .max, port: 5, key: 0xe, context: 5, now: 3_200)
      {
        let first = pending.cancel(token: token)
        let reopened = pending.open(
          transaction: 41, deadline: .max, port: 5, key: 0xf, context: 6, now: 3_300)
        var live = false
        if case .opened = reopened { live = true }
        checks.expect(
          first?.transaction == 39 && live && pending.cancel(token: token) == nil
            && pending.contains(transaction: 41),
          "a stale cancellation cannot cancel a later call")
        _ = pending.takePeerClosed()
      } else {
        checks.fail("a call opens after the table drained")
      }
    } else {
      checks.fail("the endpoint's transaction table was set up")
    }
    slots.deinitialize()
    slots.deallocate()
    _ = waiters.withdrawAll(service: service, pair: pair, cpu: &cpu, now: now)
  }
  checks.completeSegment(0)
}

// MARK: ipc.peer-death

private func peerDeath(_ checks: inout Observations) {
  // The server's end closes while a call is in progress.
  staged(&checks) { checks, stage, service, pair, client, server, cpu, waiters, active in
    let rights = TarwinRights.genericMask
    var now: UInt64 = 1_000
    var notified = 0
    let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
    let notify: (UnsafePointer<ObjectHeader>) -> Void = { _ in notified &+= 1 }

    checks.expect(
      park(stage, service, pair, server, &cpu, &waiters, now: now),
      "a server thread waits in Service.receive and the client runs")
    stage.names[0] = name(client.install(UnsafePointer(stage.carried), rights: rights))
    let request = wire(
      stage.request, transaction: 51, response: false, count: 64, seed: 0x40, names: stage.names,
      handles: 1)
    now &+= 100
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 51, deadline: .max, now: now,
        cpu: &cpu, waiters: &waiters, message: request, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire, notify: notify)
        == .direct && cpu.running == serverThread,
      "a call is in progress on the server")
    // A message queued toward the client before the close stays readable.
    let event = wire(
      stage.reply, transaction: 0, response: false, count: 32, seed: 0x70, names: stage.outNames)
    checks.expect(
      pair.send(
        from: .b, event.bytes, names: event.names, table: &server, invalidate: { _ in },
        retire: noRetire, notify: notify) == .ok, "the server queued a message before it died")

    // The server process dies: its handle table drains and its end closes.
    notified = 0
    now &+= 100
    server.drain { _ in }
    pair.close(.b, retire: noRetire, notify: notify)
    checks.expect(
      stage.endA.pointee.signals & TarwinSignal.peerClosed != 0 && notified != 0,
      "closing an end asserts PEER_CLOSED on the other end and notifies its observers")
    checks.expect(
      stage.endA.pointee.signals & TarwinSignal.writable == 0,
      "the surviving end is no longer writable")
    checks.expect(
      active.cancelNextOnPeerClose(endpoint: service.endpoint, now: now, cpu: &cpu)
        == .cancelled(transaction: 51),
      "the pending call fails with PeerClosed")
    checks.expect(
      active.cancelNextOnPeerClose(endpoint: service.endpoint, now: now, cpu: &cpu) == .none
        && active.count == 0, "the call fails once")
    checks.expect(
      cpu.charging == clientThread && cpu.running != serverThread
        && cpu.select(now: now) == clientThread,
      "the caller has its scheduling context back and runs")
    checks.expect(stage.areaUntouched(0), "no reply reached the caller")
    checks.expect(
      stage.carried.pointee.handleReferenceCount == 0,
      "the handle the dead server received was closed with its table")

    // The message written before the close is still read, then the end
    // reports the closure.
    var size = ChannelSize()
    let none = UnsafeMutableBufferPointer(rebasing: stage.outNames[0..<0])
    checks.expect(
      pair.receive(at: .a, into: stage.out, names: none, table: &client, size: &size, notify: notify)
        == .ok && size.bytes == 32,
      "a message queued before the close is still readable")
    checks.expect(
      pair.receive(at: .a, into: stage.out, names: none, table: &client, size: &size, notify: notify)
        == .peerClosed, "then reading reports PeerClosed")

    // New calls on the dead channel fail: the handle left the caller's table
    // as on every channel write, and is closed instead of delivered.
    stage.names[0] = name(client.install(UnsafePointer(stage.carried), rights: rights))
    let after = wire(
      stage.request, transaction: 53, response: false, count: 64, seed: 0x41, names: stage.names,
      handles: 1)
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 53, deadline: .max, now: now,
        cpu: &cpu, waiters: &waiters, message: after, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire, notify: notify)
        == .failed(.peerClosed),
      "a call to a closed peer fails with PeerClosed")
    checks.expect(
      client.count == 0 && server.count == 0 && stage.carried.pointee.handleReferenceCount == 0
        && active.count == 0 && stage.areaUntouched(0),
      "the failed call's handle reached nobody and no call was left behind")
    client.drain { _ in }
  }

  // The client's end closes: server threads waiting in Service.receive are
  // released, and a call in progress is cancelled so its reply goes nowhere.
  staged(&checks) { checks, stage, service, pair, client, server, cpu, waiters, active in
    var now: UInt64 = 1_000
    let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in }
    let noNotify: (UnsafePointer<ObjectHeader>) -> Void = { _ in }

    checks.expect(
      park(stage, service, pair, server, &cpu, &waiters, now: now),
      "a server thread waits for the second channel's calls")
    let request = wire(
      stage.request, transaction: 61, response: false, count: 64, seed: 0x40, names: stage.names)
    now &+= 100
    checks.expect(
      active.submitTracked(
        service: service, pair: &pair, from: .a, transaction: 61, deadline: .max, now: now,
        cpu: &cpu, waiters: &waiters, message: request, replyTo: stage.area(0, client),
        sender: &client, receiver: &server, invalidate: { _ in }, retire: noRetire,
        notify: noNotify) == .direct, "a call is in progress when the client dies")
    now &+= 100
    pair.close(.a, retire: noRetire, notify: noNotify)
    checks.expect(
      stage.endB.pointee.signals & TarwinSignal.peerClosed != 0,
      "the server's end is PEER_CLOSED")
    checks.expect(
      active.cancelNextOnPeerClose(endpoint: service.endpoint, now: now, cpu: &cpu)
        == .cancelled(transaction: 61)
        && active.cancelNextOnPeerClose(endpoint: service.endpoint, now: now, cpu: &cpu) == .none,
      "the dead client's call is cancelled once")
    checks.expect(
      cpu.running != serverThread,
      "the server no longer runs on the dead client's scheduling context")
    stage.clearAreas()
    let reply = wire(
      stage.reply, transaction: 61, response: true, count: 64, seed: 0x80, names: stage.outNames)
    checks.expect(
      active.reply(
        service: service, transaction: 61, channel: &pair, now: now, cpu: &cpu, message: reply,
        sender: &server, receiver: &client, invalidate: { _ in }) == .notFound
        && stage.areaUntouched(0) && pair.peek(at: .a) == nil,
      "the server's reply to the dead client's call is discarded")

    // The server thread cannot wait for calls that can no longer arrive.
    _ = cpu.sleep(clientThread, now: now)
    _ = cpu.sleep(bystanderThread, now: now)
    _ = cpu.wake(serverThread, now: now)
    checks.expect(cpu.select(now: now) == serverThread, "the server thread runs")
    checks.expect(
      !waiters.receive(
        service: service, pair: pair, into: stage.area(1, server), cpu: &cpu, now: now)
        && cpu.running == serverThread && waiters.count == 0,
      "Service.receive does not wait on a channel whose peer closed")
    var size = ChannelSize()
    checks.expect(
      ServiceQueuedReceiver.receive(
        service: service, pair: &pair, into: stage.out, names: stage.outNames, table: &server,
        size: &size, notify: noNotify) == .unavailable(.peerClosed),
      "Service.receive reports PeerClosed")
  }

  // Server threads already waiting when the client's end closes are woken.
  staged(&checks) { checks, stage, service, pair, client, server, cpu, waiters, active in
    let now: UInt64 = 1_000
    checks.expect(
      park(stage, service, pair, server, &cpu, &waiters, now: now),
      "a server thread waits for the third channel's calls")
    pair.close(.a, retire: { _ in }, notify: { _ in })
    checks.expect(
      waiters.withdrawAll(service: service, pair: pair, cpu: &cpu, now: now) == 1
        && !waiters.waiting(for: service),
      "the close released the one waiting server thread")
    _ = cpu.sleep(clientThread, now: now)
    _ = cpu.sleep(bystanderThread, now: now)
    checks.expect(
      cpu.select(now: now) == serverThread, "the released server thread is runnable again")
  }

  // Asynchronous calls pending on the closed end each fail once.
  let slots = UnsafeMutableBufferPointer<ServiceTransactionSlot>.allocate(capacity: 8)
  slots.initialize(repeating: ServiceTransactionSlot())
  if var pending = ServiceTransactionTable(slots: slots) {
    var opened = 0
    var transaction: UInt64 = 71
    while opened < 8 {
      if case .opened = pending.open(
        transaction: transaction, deadline: opened & 1 == 0 ? .max : 9_000, port: 5,
        key: UInt64(opened), context: transaction, now: 1_000)
      {
        opened &+= 1
      } else {
        break
      }
      transaction &+= 2
    }
    var seen: UInt64 = 0
    var failed = 0
    var once = true
    while let call = pending.takePeerClosed() {
      let bit = UInt64(1) << call.key
      if seen & bit != 0 || call.context != call.transaction { once = false }
      seen |= bit
      failed &+= 1
      if failed > 8 { break }
    }
    checks.expect(
      opened == 8 && failed == 8 && once && seen == 0xff,
      "every pending asynchronous call fails with PeerClosed exactly once")
    checks.expect(
      pending.count == 0 && pending.nextDeadline == nil && pending.takeExpired(now: 10_000) == nil
        && pending.match(transaction: 71, now: 1_100) == .none,
      "nothing of the failed calls remains to time out or to match a reply")
  } else {
    checks.fail("the endpoint's transaction table was set up")
  }
  slots.deinitialize()
  slots.deallocate()
  checks.completeSegment(0)
}

func synchronousIPCCases() -> [GuestCase] {
  [
    GuestCase("ipc.call") { context in
      measuredBehavior(
        &context, rowKind: "object-ipc-behavior", health: "tarwin-object-ipc-health",
        behavior: "synchronous-call-semantics", call)
    },
    GuestCase("ipc.cancel") { context in
      measuredBehavior(
        &context, rowKind: "object-ipc-behavior", health: "tarwin-object-ipc-health",
        behavior: "cancellation", cancel)
    },
    GuestCase("ipc.peer-death") { context in
      measuredBehavior(
        &context, rowKind: "object-ipc-behavior", health: "tarwin-object-ipc-health",
        behavior: "peer-death", peerDeath)
    },
  ]
}
