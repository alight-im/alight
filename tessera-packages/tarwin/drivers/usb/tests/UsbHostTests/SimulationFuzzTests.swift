import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbSimulation
import XCTest

/// Two-sided fuzzing of the USB host driver (DeviceKit.md section 20.4)
/// against the simulated controller: device responses (register values,
/// events, what devices answer, when things are plugged) on one side,
/// `UsbDevice` family ring records from class drivers on the other.
final class SimulationFuzzTests: XCTestCase {
  /// Fuzz input read as a stream; once it is spent everything behaves.
  private final class Feed {
    let bytes: [UInt8]
    var at = 0
    init(_ bytes: [UInt8]) { self.bytes = bytes }
    var spent: Bool { at >= bytes.count }
    func next() -> UInt8 {
      guard at < bytes.count else { return 0 }
      at += 1
      return bytes[at - 1]
    }
  }
  /// Fires once in a while: how often and what then both come from the feed.
  private final class Trigger {
    let feed: Feed
    var countdown = 0
    var armed = true
    private(set) var fired = false
    init(_ feed: Feed, scale: Int) {
      self.feed = feed
      self.scale = scale
      countdown = Int(feed.next()) * scale
    }
    let scale: Int
    func fire() -> UInt8? {
      guard armed, !feed.spent else { return nil }
      guard countdown == 0 else {
        countdown -= 1
        return nil
      }
      let action = feed.next()
      countdown = Int(feed.next()) * scale
      fired = true
      return action
    }
  }
  private func edge(_ group: UInt64, _ text: String) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325 ^ group
    for byte in text.utf8.prefix(while: { $0 != UInt8(ascii: "(") }) { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
    return hash
  }

  // MARK: Device responses

  private func deviceResponses(_ input: [UInt8], budget: inout DeviceKitFuzzBudget) -> DeviceKitFuzzOutcome {
    let feed = Feed(input)
    let shape = feed.next()
    let model = SimulatedXHCI()
    var coverage = Set<UInt64>()
    var everything: [SimulatedUsbDevice] = []
    let keyboard = SimulatedKeyboard()
    let slow = SimulatedLoopback(speed: .full)
    let fast = SimulatedLoopback(speed: shape & 4 != 0 ? .superSpeed : .high, lpm: true)
    let hub2 = SimulatedHub(speed: .high, ports: 3)
    let hub3 = SimulatedHub(speed: .superSpeed, ports: 3)
    everything = [keyboard, slow, fast, hub2, hub3]
    func plug() {
      if shape & 1 != 0 {
        hub2.attach(keyboard, port: 1)
        hub2.attach(slow, port: 3)
        model.attach(hub2, port: 1)
      } else {
        model.attach(keyboard, port: 1)
        model.attach(slow, port: 2)
      }
      if fast.speed == .superSpeed {
        if shape & 2 != 0 {
          hub3.attach(fast, port: 2)
          model.attach(hub3, port: 3)
        } else {
          model.attach(fast, port: 4)
        }
      } else if shape & 1 != 0 {
        hub2.attach(fast, port: 2)
      }
    }
    plug()

    let registers = Trigger(feed, scale: 16)
    let events = Trigger(feed, scale: 1)
    let answers = Trigger(feed, scale: 1)
    // Half the inputs leave the controller truthful and only have devices
    // misbehave and come and go: those are held to more at the end.
    if shape & 8 != 0 {
      registers.armed = false
      events.armed = false
    }
    model.tamperRegister = { _, value in
      guard let action = registers.fire() else { return value }
      return action & 0x80 != 0 ? value ^ 1 << UInt32(action & 0x1f) : action & 0x40 != 0 ? 0xffff_ffff : 0
    }
    model.tamperEvent = { event in
      guard let action = events.fire() else { return }
      if action & 0x80 != 0 {
        event[Int(action >> 5 & 3)] ^= 1 << UInt32(action & 0x1f)
      } else {
        // Another completion code.
        event[2] = event[2] & 0xff_ffff | UInt32(action & 0x3f) << 24
      }
    }
    for device in everything {
      device.tamper = { answer in
        guard let action = answers.fire() else { return answer }
        switch action % 6 {
        case 0: return .stall
        case 1: return .silent
        case 2: return .nak
        case 3:
          guard case .data(let bytes) = answer else { return .ack }
          return .data(Array(bytes.prefix(Int(action >> 3))))
        case 4:
          guard case .data(var bytes) = answer, !bytes.isEmpty else { return .data([action]) }
          bytes[Int(action >> 3) % bytes.count] ^= action
          return .data(bytes)
        default:
          guard case .data(let bytes) = answer else { return answer }
          return .data(bytes + [UInt8](repeating: action, count: Int(action)))
        }
      }
    }

    var violation: DeviceKitFuzzViolation?
    var waiting: [UInt64: UInt8] = [:]
    var finished = Set<UInt64>()
    var devices: [UInt8: UsbDeviceInfo] = [:]
    var nextTag: UInt64 = 1
    var limit = 0
    func bounded() -> Bool {
      // No single call may spin: what it may wait for is bounded.
      if model.accesses > limit { violation = .hang }
      limit = model.accesses + 4_000_000
      if model.findings.contains(where: { $0.contains("does not hold") || $0.contains("released") }) {
        violation = .memoryCorruption(canary: 1)
      }
      return violation == nil
    }
    limit = 4_000_000
    let controller: XHCIController
    do {
      controller = try XHCIController(registers: model, memory: model, delay: model)
    } catch {
      coverage.insert(edge(1, "\(error)"))
      _ = budget.consume()
      return bounded() ? .completed(coverage: coverage.sorted()) : .violation(violation!)
    }
    var alive = true
    func service() {
      switch controller.service() {
      case .failure(let error):
        coverage.insert(edge(2, "\(error)"))
        alive = false
      case .success(let (happened, done)):
        for event in happened {
          switch event {
          case .attached(let info):
            devices[info.slot] = info
            coverage.insert(10 + UInt64(info.portPath.bytes.count))
          case .detached(let slot):
            if devices.removeValue(forKey: slot) == nil { violation = .invariant(1) }
            coverage.insert(20)
          case .wokeUp: coverage.insert(21)
          case .refused(_, let error): coverage.insert(edge(3, "\(error)"))
          }
        }
        for completion in done {
          coverage.insert(edge(4, "\(completion.status)"))
          guard let slot = waiting.removeValue(forKey: completion.tag) else {
            violation =
              finished.contains(completion.tag)
              ? .duplicatedDelivery(sequence: completion.tag)
              : .wrongClientDelivery(expected: 0, actual: completion.tag)
            return
          }
          finished.insert(completion.tag)
          if slot != completion.slot {
            violation = .wrongClientDelivery(expected: UInt64(slot), actual: UInt64(completion.slot))
          }
          if completion.data.count > 4096 { violation = .memoryCorruption(canary: 2) }
        }
      }
    }
    func note(_ group: UInt64, _ result: Result<Void, DriverError>) {
      if case .failure(let error) = result { coverage.insert(edge(group, "\(error)")) } else {
        coverage.insert(group << 8)
      }
    }
    func pick(_ selector: UInt8) -> UsbDeviceInfo? {
      let sorted = devices.values.sorted { $0.slot < $1.slot }
      return sorted.isEmpty ? nil : sorted[Int(selector) % sorted.count]
    }
    func tagged(_ slot: UInt8) -> UInt64 {
      nextTag += 1
      return nextTag
    }
    func queue(_ slot: UInt8, _ result: Result<Void, DriverError>, _ tag: UInt64, _ group: UInt64) {
      if case .success = result { waiting[tag] = slot }
      note(group, result)
    }
    guard budget.consume() else { return .incomplete }
    service()
    var steps = 0
    while alive, violation == nil, !feed.spent, steps < 96 {
      steps += 1
      guard budget.consume() else { return .incomplete }
      let operation = feed.next()
      let argument = feed.next()
      let target = pick(argument)
      switch operation % 14 {
      case 0: service()
      case 1: model.advance(microseconds: UInt64(argument) * 500)
      case 2:
        guard let target else { break }
        let tag = tagged(target.slot)
        queue(target.slot, controller.submit(slot: target.slot, endpoint: 0x81, .input(length: 64), tag: tag), tag, 30)
      case 3:
        guard let target else { break }
        let tag = tagged(target.slot)
        queue(
          target.slot,
          controller.submit(
            slot: target.slot, endpoint: 0x01, .output([UInt8](repeating: argument, count: Int(argument) + 1)),
            tag: tag), tag, 31)
      case 4:
        guard let target else { break }
        let done = controller.control(
          slot: target.slot, UsbSetup(requestType: 0x80, request: argument & 1 == 0 ? 0 : 6, value: 0x0200, index: 0),
          .input(length: Int(argument)), timeoutMicroseconds: 20_000)
        if case .success(let completion) = done { coverage.insert(edge(32, "\(completion.status)")) }
        note(33, done.map { _ in })
      case 5: keyboard.press(argument)
      case 6:
        let port = Int(argument % 4) + 1
        if argument & 0x80 != 0 { model.detach(port: port) } else {
          model.detach(port: 1)
          model.detach(port: 2)
          model.detach(port: 3)
          model.detach(port: 4)
          plug()
        }
      case 7:
        guard let target else { break }
        if argument & 0x80 != 0 {
          note(34, controller.suspend(slot: target.slot, remoteWakeup: argument & 1 != 0).map { _ in })
        } else {
          note(35, controller.resume(slot: target.slot))
        }
      case 8:
        guard let target else { break }
        note(36, controller.setInterface(slot: target.slot, interface: 1, alternate: argument & 1))
        let tag = tagged(target.slot)
        queue(
          target.slot,
          controller.submitIsochronous(
            slot: target.slot, endpoint: 0x82, .input(length: 4 * 64), packetBytes: [64, 64, 64, 64], tag: tag),
          tag, 37)
      case 9:
        guard let target else { break }
        note(38, controller.cancel(slot: target.slot, endpoint: argument & 0x40 != 0 ? 0x81 : 0x01))
      case 10:
        guard let target else { break }
        note(39, controller.clearHalt(slot: target.slot, endpoint: 0x81))
      case 11:
        note(
          40,
          controller.suspendController(
            wake: UsbWakePolicy(remoteWakeup: argument & 1 != 0, connection: argument & 2 != 0)))
        if argument & 4 != 0 { model.losePower() }
        if argument & 8 != 0 { keyboard.press(4) }
        switch controller.resumeController() {
        case .failure(let error):
          coverage.insert(edge(41, "\(error)"))
          alive = false
        case .success(let happened):
          for case .detached(let slot) in happened { devices[slot] = nil }
          for case .attached(let info) in happened { devices[info.slot] = info }
        }
      case 12:
        guard let target else { break }
        note(42, controller.setLinkPowerManagement(slot: target.slot, enabled: argument & 1 != 0).map { _ in })
      default:
        guard let target else { break }
        let granted = controller.enableStreams(slot: target.slot, endpoint: 0x81, count: Int(argument & 7) + 1)
        note(43, granted.map { _ in })
        let tag = tagged(target.slot)
        queue(
          target.slot,
          controller.submit(slot: target.slot, endpoint: 0x81, .input(length: 16), stream: UInt16(argument & 3), tag: tag),
          tag, 44)
      }
      guard bounded() else { break }
    }
    if let violation { return .violation(violation) }
    // The hardware behaves from here on and everything is unplugged: a
    // driver whose controller told the truth owes every transfer its
    // completion and every device its retraction.
    registers.armed = false
    events.armed = false
    answers.armed = false
    for port in 1...4 { model.detach(port: port) }
    var rounds = 0
    while alive, violation == nil, rounds < 12 {
      rounds += 1
      guard budget.consume() else { return .incomplete }
      service()
      model.advance(microseconds: 2000)
      _ = bounded()
    }
    if let violation { return .violation(violation) }
    // A controller whose registers or events lied may have hidden a device
    // or a completion for good; one that only had misbehaving devices and
    // plugs may not.
    if alive, !registers.fired, !events.fired {
      if let lost = waiting.keys.min() { return .violation(.dataLost(sequence: lost)) }
      if !devices.isEmpty { return .violation(.invariant(2)) }
      coverage.insert(50)
    }
    return .completed(coverage: coverage.sorted())
  }

  func testDeviceResponseFuzzingNeverBreaksTheDriver() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 0x7573_6231, iterations: 600, maximumInputBytes: 256,
      maximumCorpusEntries: 128, operationBudget: 256)!
    let quiet: [UInt8] = [15, 255, 255, 255]
    let seeds: [[UInt8]] = [
      quiet + [0, 0, 2, 0, 3, 9, 1, 40, 0, 0, 4, 18, 5, 4, 2, 1, 0, 0],
      [11, 255, 255, 40] + [8, 1, 1, 200, 0, 0, 7, 0x81, 5, 9, 0, 0, 7, 1, 0, 0],
      [13, 255, 255, 9] + [11, 1, 0, 0, 11, 5, 0, 0, 6, 0x81, 0, 0, 6, 0, 0, 0, 13, 3, 12, 0, 12, 1],
      [1, 2, 9, 4, 0x85, 3, 7, 1, 0, 0, 2, 0, 0, 0, 3, 3, 0, 0],
      [6, 0, 0, 0, 0x90, 0, 0x33, 0, 0, 0, 2, 1, 0, 0, 10, 1, 9, 0x40, 0, 0],
    ]
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: seeds) { input, budget in
      deviceResponses(input, budget: &budget)
    }
    if let failure = result.failure {
      XCTFail("iteration \(failure.iteration): \(failure.violation), input \(failure.input)")
    }
    XCTAssertEqual(result.executions, 600)
    // Ordinary operation and misbehaviour were both reached.
    XCTAssertGreaterThanOrEqual(result.coverageEdges, 24)
  }

  // MARK: Family protocol messages

  /// A class driver that writes whatever it likes into its ring.
  private final class Client {
    let ring = RingMemory()
    let whole: UnsafeMutableRawBufferPointer
    let region: UsbTransferRegion
    var requests: RingEndpoint
    var completions: RingEndpoint
    var session: UsbDeviceRingSession?
    var sent = Set<UInt64>()
    var answered = Set<UInt64>()
    var broken = false
    static let guardBytes = 4096
    static let regionBytes = 1 << 16

    init(fill: UInt8) {
      whole = .allocate(byteCount: Self.regionBytes + 2 * Self.guardBytes, alignment: 4096)
      whole.initializeMemory(as: UInt8.self, repeating: 0xc7)
      let middle = UnsafeMutableRawBufferPointer(
        rebasing: whole[Self.guardBytes..<Self.guardBytes + Self.regionBytes])
      middle.initializeMemory(as: UInt8.self, repeating: fill)
      region = UsbTransferRegion(middle)
      requests = RingEndpoint(fresh: ring.view, completion: false, producer: true)!
      completions = RingEndpoint(fresh: ring.view, completion: true, producer: false)!
    }
    deinit { whole.deallocate() }
    var guardsIntact: Bool {
      whole[..<Self.guardBytes].allSatisfy { $0 == 0xc7 }
        && whole[(Self.guardBytes + Self.regionBytes)...].allSatisfy { $0 == 0xc7 }
    }
  }

  private func familyMessages(_ input: [UInt8], budget: inout DeviceKitFuzzBudget) -> DeviceKitFuzzOutcome {
    let feed = Feed(input)
    let model = SimulatedXHCI()
    let keyboard = SimulatedKeyboard()
    let first = SimulatedLoopback(speed: .high)
    let second = SimulatedLoopback(speed: .superSpeed)
    model.attach(keyboard, port: 1)
    model.attach(first, port: 2)
    model.attach(second, port: 3)
    guard let controller = try? XHCIController(registers: model, memory: model, delay: model),
      let (arrived, _) = try? controller.service().get()
    else { return .violation(.invariant(10)) }
    var infos: [[UInt8]: UsbDeviceInfo] = [:]
    for case .attached(let info) in arrived { infos[info.portPath.bytes] = info }
    guard let one = infos[[2]], let two = infos[[3]], infos[[1]] != nil else { return .violation(.invariant(11)) }
    let host = UsbDeviceRingHost(controller: controller)
    // The whole of one device, and two halves of the other.
    let clients = [Client(fill: 0x11), Client(fill: 0x22), Client(fill: 0x33)]
    let scopes: [(UsbDeviceInfo, UsbRingScope)] = [(one, .device), (two, .interfaces([0])), (two, .interfaces([1]))]
    for (client, scope) in zip(clients, scopes) {
      guard case .success(let session) = host.open(device: scope.0, scope: scope.1, ring: client.ring.view, region: client.region)
      else { return .violation(.invariant(12)) }
      client.session = session
    }
    let quiet = (keyboard.configuration, keyboard.suspended, keyboard.halted, keyboard.resets, keyboard.lights)
    let resets = (first.resets, second.resets)
    var coverage = Set<UInt64>()
    var violation: DeviceKitFuzzViolation?
    var alive = true
    var sequence: UInt64 = 0
    var limit = model.accesses + 4_000_000

    func drain() {
      for (index, client) in clients.enumerated() {
        var record = RingRecord()
        while case .transferred = client.completions.pop(into: &record) {
          let status = record.words[0] & 0xff
          let operation = record.words[0] >> 16 & 0xff
          let tag = UInt64(record.words[1]) | UInt64(record.words[2]) << 32
          coverage.insert(UInt64(status) << 8 | UInt64(operation) | 1 << 20)
          // The host's own word that the device woke up carries no tag.
          if tag == 0, operation == UInt32(UsbRingOperation.wokeUp.rawValue) { continue }
          if tag & 0xff != UInt64(index) || !client.sent.contains(tag) {
            violation = .wrongClientDelivery(expected: UInt64(index), actual: tag & 0xff)
          } else if !client.answered.insert(tag).inserted {
            violation = .duplicatedDelivery(sequence: tag)
          }
        }
      }
    }
    func turn() {
      switch controller.service() {
      case .failure: alive = false
      case .success(let (_, done)):
        // Nothing here asks the controller directly: every completion is a session's.
        if !host.deliver(done).isEmpty { violation = .wrongClientDelivery(expected: 1, actual: 0) }
        for client in clients {
          guard let session = client.session else { continue }
          if host.pump(session).failed {
            client.broken = true
            coverage.insert(2 << 20)
          }
        }
      }
      drain()
      if model.accesses > limit { violation = .hang }
      limit = model.accesses + 4_000_000
      if !model.findings.isEmpty { violation = .invariant(13) }
      // No session is open on the keyboard, and resetting a device is
      // nothing a class driver can ask for.
      if quiet != (keyboard.configuration, keyboard.suspended, keyboard.halted, keyboard.resets, keyboard.lights)
        || resets != (first.resets, second.resets)
      {
        violation = .wrongClientDelivery(expected: 2, actual: 0)
      }
      // Only the session that holds the whole device may put it to sleep.
      if second.suspended { violation = .wrongClientDelivery(expected: 3, actual: 0) }
    }

    let endpoints: [UInt32] = [0, 0x01, 0x81, 0x02, 0x82, 0x83, 0x8f, 0xff]
    let setups: [(UInt32, UInt32)] = [
      (0x0100_0680, 0x0012_0000),  // GET_DESCRIPTOR device
      (0x0200_0680, 0x0040_0000),  // GET_DESCRIPTOR configuration
      (0x0000_0082, 0x0002_0081),  // GET_STATUS endpoint
      (0x0000_0302, 0x0000_0081),  // SET_FEATURE endpoint halt
      (0x0001_0900, 0x0000_0000),  // SET_CONFIGURATION
      (0x0000_0500, 0x0000_0000),  // SET_ADDRESS
      (0x0001_0b01, 0x0000_0001),  // SET_INTERFACE
      (0x0001_0300, 0x0000_0000),  // SET_FEATURE remote wakeup
    ]
    var steps = 0
    while alive, violation == nil, !feed.spent, steps < 96 {
      steps += 1
      guard budget.consume() else { return .incomplete }
      let head = feed.next()
      let index = Int(head & 3)
      guard index < clients.count else {
        if head & 4 != 0 { model.advance(microseconds: UInt64(head) * 100) }
        if head & 8 != 0 { keyboard.press(4) }
        turn()
        continue
      }
      let client = clients[index]
      if head >> 2 == 0x3f {
        // The ring's own words: indices, flags, geometry.
        client.ring.cells[Int(feed.next() % 24)].store(
          UInt32(feed.next()) << 24 | UInt32(feed.next()), ordering: .sequentiallyConsistent)
        client.broken = true
        coverage.insert(3 << 20)
        turn()
        continue
      }
      let operation = feed.next()
      let shape = feed.next()
      let offset = feed.next()
      let length = feed.next()
      sequence += 1
      let tag = sequence << 8 | UInt64(index)
      var record = RingRecord()
      record.words[0] = UInt32(operation % 14) | endpoints[Int(shape & 7)] << 8 | UInt32(operation & 0x80) << 17
      record.words[1] = UInt32(truncatingIfNeeded: tag)
      record.words[2] = UInt32(truncatingIfNeeded: tag >> 32)
      record.words[3] = offset == 0xff ? 0xffff_fff0 : UInt32(offset) << 8
      record.words[4] = shape & 0x40 != 0 ? UInt32(length) << 9 : shape & 0x80 != 0 ? 0xffff_ffff : UInt32(length)
      let setup = setups[Int(shape >> 3 & 7)]
      record.words[5] = setup.0 ^ (operation & 0x40 != 0 ? UInt32(offset) << 8 : 0)
      record.words[6] = setup.1
      record.words[7] = UInt32(length & 0x1f) | (operation & 0x20 != 0 ? 0xffff_0000 : 0)
      record.words[8] = UInt32(offset) << 4
      // A packet table the class driver may also have filled with nonsense.
      let table = Int(offset) << 4
      for packet in 0..<8 {
        client.region.setWord(UInt32(length) << UInt32((packet & 3) * 4), at: UInt32(table + packet * 4))
      }
      switch client.requests.push(record) {
      case .transferred: client.sent.insert(tag)
      case let step: coverage.insert(edge(4, "\(step)"))
      }
      if shape & 0x20 != 0 || client.sent.count - client.answered.count > 24 { turn() }
    }
    // Everything is unplugged: each request a well-behaved ring took is
    // answered, whatever it asked for.
    for port in 1...4 { model.detach(port: port) }
    var rounds = 0
    while alive, violation == nil, rounds < 16 {
      rounds += 1
      guard budget.consume() else { return .incomplete }
      turn()
      model.advance(microseconds: 2000)
    }
    if let violation { return .violation(violation) }
    // Nothing was written outside a transfer region.
    if !clients.allSatisfy(\.guardsIntact) { return .violation(.memoryCorruption(canary: 0xc7)) }
    if alive {
      for client in clients where !client.broken {
        if let lost = client.sent.subtracting(client.answered).min() { return .violation(.dataLost(sequence: lost)) }
      }
    } else {
      // No class driver's requests may take the controller down.
      return .violation(.invariant(14))
    }
    return .completed(coverage: coverage.sorted())
  }

  func testFamilyMessageFuzzingKeepsClassDriversApart() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x7573_6232, iterations: 600, maximumInputBytes: 256,
      maximumCorpusEntries: 128, operationBudget: 256)!
    let seeds: [[UInt8]] = [
      // Descriptors, an echo, and a turn in between.
      [0, 1, 0x00, 0, 18, 3, 0, 1, 2, 0x21, 0, 32, 0, 2, 0x22, 1, 32, 7, 7],
      [1, 2, 0x21, 0, 64, 1, 2, 0x22, 2, 64, 2, 6, 0x08, 0, 1, 2, 3, 0x04, 0, 4, 7, 2, 3, 0x04, 0, 4, 7],
      [0, 7, 0, 0, 1, 3, 0, 8, 0, 0, 0, 3, 1, 7, 0, 0, 0, 3, 2, 7, 0, 0, 0, 15],
      [1, 10, 0x22, 0, 4, 1, 2, 0x22, 0, 16, 1, 11, 0x22, 0, 0, 3, 0, 4, 0x22, 0, 0, 0, 5, 0x22, 0, 0, 3],
      [0xfc, 3, 9, 9, 0, 1, 0x80, 0xff, 200, 2, 0x4d, 0xc3, 0xff, 0xff, 7],
    ]
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: seeds) { input, budget in
      familyMessages(input, budget: &budget)
    }
    if let failure = result.failure {
      XCTFail("iteration \(failure.iteration): \(failure.violation), input \(failure.input)")
    }
    XCTAssertEqual(result.executions, 600)
    XCTAssertGreaterThanOrEqual(result.coverageEdges, 24)
  }
}
