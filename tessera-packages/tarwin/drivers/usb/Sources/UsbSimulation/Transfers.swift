import TarwinDeviceKit
import UsbHost

// The simulated controller's command ring, device slots and transfer rings.

extension SimulatedXHCI {
  private func trb(_ address: UInt64) -> (parameter: UInt64, status: UInt32, control: UInt32) {
    let words = fetchWords(address, 4)
    return (UInt64(words[0]) | UInt64(words[1]) << 32, words[2], words[3])
  }

  // MARK: Commands

  func runCommands() {
    guard commandRing != 0 else { return }
    commandRunning = true
    var steps = 0
    while steps < 512 {
      steps += 1
      let address = commandRing
      let entry = trb(address)
      guard entry.control & 1 == commandCycle else { break }
      let type = entry.control >> 10 & 0x3f
      if type == 6 {
        commandRing = entry.parameter & ~0xf
        if entry.control & 2 != 0 { commandCycle ^= 1 }
        continue
      }
      commandRing += 16
      var slot = Int(entry.control >> 24)
      let code = execute(type, entry, &slot)
      post([
        UInt32(truncatingIfNeeded: address), UInt32(truncatingIfNeeded: address >> 32), code << 24,
        33 << 10 | UInt32(slot) << 24,
      ])
    }
    commandRunning = false
  }

  private func execute(
    _ type: UInt32, _ entry: (parameter: UInt64, status: UInt32, control: UInt32), _ id: inout Int
  ) -> UInt32 {
    if type == 9 {
      guard let next = (1...Int(configure & 0xff)).first(where: { slots[$0] == nil }) else {
        id = 0
        return 9
      }
      slots[next] = Slot()
      id = next
      return 1
    }
    if type == 23 { return 1 }
    guard let slot = slots[id] else { return 11 }
    let dci = Int(entry.control >> 16 & 0x1f)
    switch type {
    case 10:
      release(slot)
      slots[id] = nil
      return 1
    case 11: return address(id, slot, entry.parameter & ~0xf, blocked: entry.control & 1 << 9 != 0)
    case 12:
      return configureEndpoints(id, slot, entry.parameter & ~0xf, deconfigure: entry.control & 1 << 9 != 0)
    case 13:
      guard slot.state >= 1 else { return 19 }
      let input = fetchWords(entry.parameter & ~0xf, 2)
      let base = (entry.parameter & ~0xf) + UInt64(contextBytes)
      if input[1] & 1 != 0 {
        let words = fetchWords(base, 4)
        slot.words[1] = slot.words[1] & ~0xffff | words[1] & 0xffff
      }
      if input[1] & 2 != 0, let endpoint = slot.endpoints[1] {
        let words = fetchWords(base + UInt64(contextBytes), 2)
        endpoint.words[1] = endpoint.words[1] & 0xffff | words[1] & 0xffff_0000
      }
      output(slot)
      return 1
    case 14:
      guard let endpoint = slot.endpoints[dci], endpoint.state == 2 else { return 19 }
      endpoint.state = 3
      endpoint.rung = []
      endpoint.setup = nil
      output(slot)
      return 1
    case 15:
      guard let endpoint = slot.endpoints[dci], endpoint.state == 1 else { return 19 }
      endpoint.state = 3
      // What was in flight is reported where it stopped.
      for stream in endpoint.rung.sorted() {
        let at = position(endpoint, stream)
        var address = at.dequeue
        var entry = trb(address)
        if entry.control >> 10 & 0x3f == 6, entry.control & 1 == at.cycle {
          address = entry.parameter & ~0xf
          entry = trb(address)
        }
        let waiting = entry.control & 1 == (address == at.dequeue ? at.cycle : at.cycle ^ (trb(at.dequeue).control >> 1 & 1))
        if let setup = endpoint.setup {
          transferEvent(id, dci, setup.address, 26, 0)
        } else if waiting {
          transferEvent(id, dci, address, 26, Int(entry.status & 0x1_ffff))
        } else {
          transferEvent(id, dci, address, 27, 0)
        }
      }
      endpoint.rung = []
      endpoint.setup = nil
      endpoint.controlData = nil
      endpoint.nextService = nil
      output(slot)
      return 1
    case 16:
      guard let endpoint = slot.endpoints[dci], endpoint.state == 3 || endpoint.state == 4 else {
        return 19
      }
      let stream = UInt16(entry.status >> 16)
      if endpoint.streamEntries > 0 {
        guard stream >= 1, Int(stream) < endpoint.streamEntries else { return 17 }
        if entry.parameter >> 1 & 7 != 1 { find("stream dequeue pointer is not a transfer ring") }
        endpoint.streams[stream] = (entry.parameter & ~0xf, UInt32(entry.parameter & 1))
        depositWords(
          endpoint.streamArray + UInt64(stream) * 16,
          [UInt32(truncatingIfNeeded: entry.parameter), UInt32(truncatingIfNeeded: entry.parameter >> 32)])
      } else {
        guard stream == 0 else { return 17 }
        endpoint.dequeue = entry.parameter & ~0xf
        endpoint.cycle = UInt32(entry.parameter & 1)
      }
      endpoint.setup = nil
      endpoint.controlData = nil
      output(slot)
      return 1
    default: return 5
    }
  }

  private func release(_ slot: Slot) {
    for endpoint in slot.endpoints.values { endpoint.state = 0 }
    slot.endpoints = [:]
  }

  /// Writes the output device context: slot state and endpoint states.
  private func output(_ slot: Slot) {
    guard slot.context != 0 else { return }
    var words = slot.words
    words[3] = words[3] & 0x07ff_ff00 | slot.state << 27 | UInt32(slot.device?.address ?? 0)
    depositWords(slot.context, words)
    for (dci, endpoint) in slot.endpoints {
      var words = endpoint.words
      words[0] = words[0] & ~7 | endpoint.state
      if endpoint.streamEntries == 0 {
        words[2] = UInt32(truncatingIfNeeded: endpoint.dequeue) | endpoint.cycle
        words[3] = UInt32(truncatingIfNeeded: endpoint.dequeue >> 32)
      }
      depositWords(slot.context + UInt64(dci * contextBytes), words)
    }
  }

  /// Follows the slot context's root port and route string to a device,
  /// holding the driver to what a real bus would need to get there.
  private func resolve(_ id: Int, _ words: [UInt32]) -> SimulatedUsbDevice? {
    let root = Int(words[1] >> 16 & 0xff)
    guard root >= 1, root <= ports.count, ports[root - 1].enabled, var device = ports[root - 1].device,
      ports[root - 1].link != 3
    else { return nil }
    var route = words[0] & 0xf_ffff
    var translator: (hub: SimulatedUsbDevice, port: Int)?
    while route != 0 {
      let number = Int(route & 0xf)
      route >>= 4
      guard let hub = device as? SimulatedHub else { return nil }
      guard let hubSlot = slots.first(where: { $0.value.device === hub })?.value,
        hubSlot.words[0] & 1 << 26 != 0, Int(hubSlot.words[1] >> 24) >= number
      else {
        find("device addressed through a hub the controller was not told about")
        return nil
      }
      guard let below = hub.route(number) else { return nil }
      if hub.speed == .high, below.speed == .low || below.speed == .full { translator = (hub, number) }
      if below.speed == .high || below.speed.usesSuperSpeedEndpointCompanions { translator = nil }
      device = below
    }
    guard UInt32(device.speed.rawValue) == words[0] >> 20 & 0xf else {
      find("slot context names another speed than the device's")
      return nil
    }
    let named = (slot: Int(words[2] & 0xff), port: Int(words[2] >> 8 & 0xff))
    if let translator {
      guard let hubSlot = slots.first(where: { $0.value.device === translator.hub }),
        named.slot == hubSlot.key, named.port == translator.port
      else {
        find("slot context does not name the device's transaction translator")
        return nil
      }
    } else if named.slot != 0 || named.port != 0 {
      find("slot context names a transaction translator the device does not use")
    }
    _ = id
    return device
  }

  private func address(_ id: Int, _ slot: Slot, _ input: UInt64, blocked: Bool) -> UInt32 {
    guard slot.state == 0 || (slot.state == 1 && !blocked) else { return 19 }
    let flags = fetchWords(input, 2)
    guard flags[1] & 3 == 3 else { return 17 }
    let words = fetchWords(input + UInt64(contextBytes), 4)
    let control = fetchWords(input + UInt64(2 * contextBytes), 5)
    guard control[1] >> 3 & 7 == 4, control[2] & ~0xf != 0 || control[3] != 0 else { return 17 }
    guard let device = resolve(id, words) else { return 4 }
    if !blocked {
      guard device.address == 0 else {
        find("device addressed without a reset before it")
        return 4
      }
      let taken = device.control(
        SimulatedSetup(requestType: 0, request: 5, value: UInt16(id), index: 0, length: 0), [])
      guard taken == .ack else { return 4 }
    }
    let array = fetchWords(contextArray + UInt64(id * 8), 2)
    slot.context = UInt64(array[0]) | UInt64(array[1]) << 32
    guard slot.context != 0 else {
      find("device addressed with no output context in the context array")
      return 17
    }
    slot.words = words
    slot.device = device
    slot.state = blocked ? 1 : 2
    let endpoint = Endpoint()
    endpoint.words = Array(control[0..<5]) + [0, 0, 0]
    endpoint.state = 1
    endpoint.dequeue = (UInt64(control[2]) | UInt64(control[3]) << 32) & ~0xf
    endpoint.cycle = control[2] & 1
    slot.endpoints[1] = endpoint
    // Periodic bandwidth is shared by what hangs off one root port at one speed.
    let root = Int(words[1] >> 16 & 0xff)
    slot.bucket =
      device.speed.usesSuperSpeedEndpointCompanions
      ? "\(root)s" : device.speed == .high ? "\(root)h" : "\(root)f\(words[2] & 0xffff)"
    output(slot)
    return 1
  }

  /// The interval the specification derives from an endpoint descriptor
  /// (xHCI 1.2 section 6.2.3.6).
  private func expectedInterval(_ endpoint: SimulatedEndpoint, _ speed: UsbSpeed) -> UInt32 {
    let type = endpoint.attributes & 3
    let raw = UInt32(max(1, endpoint.interval))
    if type == 2 || type == 0 { return 0 }
    if speed == .low || speed == .full, type == 3 {
      var exponent: UInt32 = 0
      while 1 << (exponent + 1) <= raw * 8 { exponent += 1 }
      return min(max(exponent, 3), 10)
    }
    return speed == .full ? min(raw, 16) + 2 : min(raw, 16) - 1
  }

  private func configureEndpoints(_ id: Int, _ slot: Slot, _ input: UInt64, deconfigure: Bool) -> UInt32 {
    guard slot.state >= 2, let device = slot.device else { return 19 }
    if deconfigure {
      for dci in slot.endpoints.keys where dci != 1 { slot.endpoints[dci] = nil }
      slot.state = 2
      output(slot)
      return 1
    }
    let flags = fetchWords(input, 2)
    guard flags[0] & 3 == 0 else { return 17 }
    var added: [Int: Endpoint] = [:]
    let limit =
      device.speed.usesSuperSpeedEndpointCompanions
      ? configuration.highSpeedPeriodicBytes * 10
      : device.speed == .high ? configuration.highSpeedPeriodicBytes : configuration.fullSpeedPeriodicBytes
    var load = 0
    for (other, state) in slots where state.bucket == slot.bucket {
      for (dci, endpoint) in state.endpoints
      where !(other == id && flags[0] & 1 << UInt32(dci) != 0) { load += endpoint.load }
    }
    for dci in 2...31 where flags[1] & 1 << UInt32(dci) != 0 {
      if slot.endpoints[dci] != nil, flags[0] & 1 << UInt32(dci) == 0 { return 17 }
      let words = fetchWords(input + UInt64((dci + 1) * contextBytes), 5)
      let type = words[1] >> 3 & 7
      let packet = words[1] >> 16
      guard type != 0, type != 4, packet != 0, (type >= 4) == (dci % 2 == 1) else { return 17 }
      let endpoint = Endpoint()
      endpoint.words = Array(words) + [0, 0, 0]
      endpoint.state = 1
      let streams = words[0] >> 10 & 0x1f
      if streams != 0 {
        guard streams <= configuration.streamArrayExponent, type & 3 == 2,
          device.speed.usesSuperSpeedEndpointCompanions
        else { return 17 }
        if words[0] & 1 << 15 == 0 { find("secondary stream arrays are not modelled") }
        endpoint.streamEntries = 1 << Int(streams + 1)
        endpoint.streamArray = (UInt64(words[2]) | UInt64(words[3]) << 32) & ~0xf
      } else {
        endpoint.dequeue = (UInt64(words[2]) | UInt64(words[3]) << 32) & ~0xf
        endpoint.cycle = words[2] & 1
        guard endpoint.dequeue != 0 else { return 17 }
      }
      if type & 3 != 2 {
        // Bytes per microframe (per frame below high speed), rounded up.
        let payload = Int(words[4] >> 16)
        let shift = Int(endpoint.interval) - (device.speed == .high || device.speed.usesSuperSpeedEndpointCompanions ? 0 : 3)
        endpoint.load = max(1, payload >> max(0, shift))
        load += endpoint.load
      }
      added[dci] = endpoint
    }
    guard load <= limit else { return 8 }
    for dci in 2...31 where flags[0] & 1 << UInt32(dci) != 0 { slot.endpoints[dci] = nil }
    for (dci, endpoint) in added { slot.endpoints[dci] = endpoint }
    if flags[1] & 1 != 0 {
      let words = fetchWords(input + UInt64(contextBytes), 4)
      guard Int(words[0] >> 27) >= (slot.endpoints.keys.max() ?? 1) else { return 17 }
      slot.words = [words[0], words[1], words[2], slot.words[3]]
    }
    // What the driver told the controller has to be what the device says
    // of itself, in every setting the device has.
    let described = device.configurations.flatMap { $0.interfaces.flatMap(\.endpoints) }
    for (dci, endpoint) in added {
      let address = UInt8(dci / 2) | (dci % 2 == 1 ? 0x80 : 0)
      let type = endpoint.type & 3
      let matches = described.filter {
        $0.address == address && UInt32($0.attributes & 3) == (type == 3 ? 3 : type == 1 ? 1 : 2)
      }
      guard !matches.isEmpty else {
        find("endpoint context for an endpoint the device does not have")
        continue
      }
      if !matches.contains(where: { UInt32($0.maxPacket & 0x7ff) == endpoint.words[1] >> 16 }) {
        find("endpoint context has another packet size than the descriptor")
      }
      if !matches.contains(where: { expectedInterval($0, device.speed) == endpoint.interval }) {
        find("endpoint context has another interval than the descriptor gives")
      }
    }
    slot.state = slot.endpoints.count > 1 ? 3 : 2
    output(slot)
    return 1
  }

  // MARK: Transfers

  func doorbell(_ id: Int, _ dci: Int, _ stream: UInt16) {
    guard let slot = slots[id], let endpoint = slot.endpoints[dci], dci >= 1 else { return }
    guard endpoint.state == 1 || endpoint.state == 3 else { return }
    if endpoint.streamEntries > 0 {
      guard stream >= 1, Int(stream) < endpoint.streamEntries else {
        find("doorbell names a stream the endpoint does not have")
        return
      }
    } else if stream != 0 {
      find("doorbell names a stream on an endpoint without streams")
      return
    }
    endpoint.state = 1
    endpoint.rung.insert(stream)
    output(slot)
    run(id, slot, dci, endpoint, stream)
  }

  private func position(_ endpoint: Endpoint, _ stream: UInt16) -> (dequeue: UInt64, cycle: UInt32) {
    guard endpoint.streamEntries > 0 else { return (endpoint.dequeue, endpoint.cycle) }
    if let known = endpoint.streams[stream] { return known }
    let entry = fetchWords(endpoint.streamArray + UInt64(stream) * 16, 2)
    if entry[0] >> 1 & 7 != 1 { find("stream context is not a transfer ring") }
    let found = ((UInt64(entry[0]) | UInt64(entry[1]) << 32) & ~0xf, entry[0] & 1)
    endpoint.streams[stream] = found
    return found
  }
  private func move(_ endpoint: Endpoint, _ stream: UInt16, _ to: (dequeue: UInt64, cycle: UInt32)) {
    if endpoint.streamEntries > 0 { endpoint.streams[stream] = to } else {
      endpoint.dequeue = to.dequeue
      endpoint.cycle = to.cycle
    }
  }

  /// One transfer descriptor: the TRBs from the dequeue pointer through the
  /// first without the chain bit, and where the ring goes on after it.
  private func descriptor(_ start: (dequeue: UInt64, cycle: UInt32))
    -> (trbs: [(address: UInt64, parameter: UInt64, status: UInt32, control: UInt32)],
      next: (dequeue: UInt64, cycle: UInt32))?
  {
    var at = start
    var out: [(address: UInt64, parameter: UInt64, status: UInt32, control: UInt32)] = []
    for _ in 0..<600 {
      let entry = trb(at.dequeue)
      guard entry.control & 1 == at.cycle else { return nil }
      if entry.control >> 10 & 0x3f == 6 {
        at = (entry.parameter & ~0xf, entry.control & 2 != 0 ? at.cycle ^ 1 : at.cycle)
        continue
      }
      out.append((at.dequeue, entry.parameter, entry.status, entry.control))
      at.dequeue += 16
      if entry.control & 1 << 4 == 0 { return (out, at) }
    }
    find("transfer descriptor does not end")
    return nil
  }

  func run(_ id: Int, _ slot: Slot, _ dci: Int, _ endpoint: Endpoint, _ stream: UInt16) {
    let address = UInt8(dci / 2) | (dci % 2 == 1 ? 0x80 : 0)
    var steps = 0
    while endpoint.state == 1, steps < 1024 {
      steps += 1
      let start = position(endpoint, stream)
      guard let (trbs, next) = descriptor(start) else {
        if endpoint.type & 3 == 1, endpoint.nextService != nil {
          // Nothing to move in a service interval that came due.
          if clock.microseconds >= endpoint.nextService! {
            endpoint.nextService = nil
            transferEvent(id, dci, 0, endpoint.type == 5 ? 15 : 14, 0)
          }
          return
        }
        endpoint.rung.remove(stream)
        return
      }
      let root = ports[Int(slot.words[1] >> 16 & 0xff) - 1]
      let device = resolve(id, slot.words).flatMap { $0 === slot.device ? $0 : nil }
      func halt(_ code: UInt32, _ pointer: UInt64, _ residual: Int) {
        endpoint.state = 2
        endpoint.setup = nil
        endpoint.controlData = nil
        transferEvent(id, dci, pointer, code, residual)
        output(slot)
      }
      func touch() {
        if root.link == 1 || root.link == 2 { root.link = 0 }
        root.lastActivity = clock.microseconds
      }
      let first = trbs[0]
      let type = first.control >> 10 & 0x3f
      let total = trbs.reduce(0) { $0 + Int($1.status & 0x1_ffff) }
      switch type {
      case 2:
        guard dci == 1, first.control & 1 << 6 != 0, first.status & 0x1_ffff == 8 else {
          halt(5, first.address, 0)
          return
        }
        let p = first.parameter
        let packet = SimulatedSetup(
          requestType: UInt8(p & 0xff), request: UInt8(p >> 8 & 0xff), value: UInt16(p >> 16 & 0xffff),
          index: UInt16(p >> 32 & 0xffff), length: UInt16(p >> 48))
        let direction = first.control >> 16 & 3
        if (packet.length == 0) != (direction == 0) || (direction == 3) != (packet.length != 0 && packet.requestType & 0x80 != 0) {
          find("setup stage's transfer type does not match the request")
        }
        endpoint.setup = (packet, first.address)
        endpoint.controlData = nil
        move(endpoint, stream, next)
      case 3:
        guard endpoint.setup != nil else {
          halt(5, first.address, 0)
          return
        }
        endpoint.controlData = (first.address, first.parameter, total, first.control & 1 << 5 != 0)
        move(endpoint, stream, next)
      case 4:
        guard let setup = endpoint.setup else {
          halt(5, first.address, 0)
          return
        }
        guard let device, !device.suspended else {
          // Put back: the whole request is tried again from its setup stage.
          if slot.device == nil || device == nil, !(root.link == 3) {
            halt(4, setup.address, 0)
          }
          return
        }
        let data = endpoint.controlData
        let isInput = setup.packet.requestType & 0x80 != 0 && setup.packet.length != 0
        let sent = !isInput && data != nil ? fetch(data!.buffer, data!.length) : []
        let answer = device.answered(device.control(setup.packet, sent))
        touch()
        switch answer {
        case .nak: return
        case .stall, .silent:
          // The request is over; the ring stays at the stage that failed.
          endpoint.setup = nil
          endpoint.controlData = nil
          move(endpoint, stream, next)
          halt(answer == .stall ? 6 : 4, data?.address ?? first.address, data?.length ?? 0)
          return
        case .data(let bytes):
          if let data, isInput {
            let moved = min(bytes.count, data.length, Int(setup.packet.length))
            deposit(data.buffer, Array(bytes[0..<moved]))
            if moved < data.length {
              transferEvent(id, dci, data.address, 13, data.length - moved)
            } else if data.ioc {
              transferEvent(id, dci, data.address, 1, 0)
            }
          }
        case .ack: break
        }
        endpoint.setup = nil
        endpoint.controlData = nil
        move(endpoint, stream, next)
        if first.control & 1 << 5 != 0 { transferEvent(id, dci, first.address, 1, 0) }
      case 1:
        guard dci != 1, endpoint.type & 3 != 1 else {
          halt(5, first.address, 0)
          return
        }
        guard let device, !device.suspended else {
          if root.link != 3 { halt(4, first.address, Int(first.status & 0x1_ffff)) }
          return
        }
        guard device.endpoint(address) != nil else {
          find("transfer on an endpoint the device has not been told to use")
          halt(4, first.address, Int(first.status & 0x1_ffff))
          return
        }
        if device.halted.contains(address) {
          touch()
          move(endpoint, stream, next)
          halt(6, first.address, Int(first.status & 0x1_ffff))
          return
        }
        let answer: SimulatedResponse
        if dci % 2 == 1 {
          answer = device.answered(device.input(endpoint: address, length: total, stream: stream))
        } else {
          answer = device.answered(
            device.output(
              endpoint: address, data: trbs.flatMap { fetch($0.parameter, Int($0.status & 0x1_ffff)) },
              stream: stream))
        }
        touch()
        switch answer {
        case .nak: return
        case .stall, .silent:
          move(endpoint, stream, next)
          halt(answer == .stall ? 6 : 4, first.address, Int(first.status & 0x1_ffff))
          return
        case .ack:
          move(endpoint, stream, next)
          if let last = trbs.last, last.control & 1 << 5 != 0 { transferEvent(id, dci, last.address, 1, 0) }
        case .data(let bytes):
          move(endpoint, stream, next)
          guard bytes.count <= total else {
            halt(3, first.address, 0)
            return
          }
          var offset = 0
          for (index, entry) in trbs.enumerated() {
            let length = Int(entry.status & 0x1_ffff)
            let part = min(length, bytes.count - offset)
            deposit(entry.parameter, Array(bytes[offset..<offset + part]))
            offset += part
            let last = index == trbs.count - 1
            if part < length || (offset == bytes.count && !last && bytes.count < total) {
              // Short: reported where the data ended, if that TRB asks.
              let reporter = entry.control & (1 << 2 | 1 << 5) != 0 ? entry : trbs.last!
              transferEvent(id, dci, reporter.address, 13, reporter.address == entry.address ? length - part : 0)
              break
            }
            if last, entry.control & 1 << 5 != 0 { transferEvent(id, dci, entry.address, 1, 0) }
          }
        }
      case 5:
        guard endpoint.type & 3 == 1 else {
          halt(5, first.address, 0)
          return
        }
        // One descriptor per service interval, never early.
        let period = UInt64(125) << UInt64(min(endpoint.interval, 15))
        let due = endpoint.nextService ?? (clock.microseconds / period + 1) * period
        guard clock.microseconds >= due else {
          endpoint.nextService = due
          return
        }
        endpoint.nextService = due + period
        move(endpoint, stream, next)
        let key = id << 8 | dci
        if let skip = missedServices[key], skip > 0 {
          missedServices[key] = skip - 1
          transferEvent(id, dci, missedServiceNamesTransfer ? trbs.last!.address : 0, 23, 0)
          continue
        }
        guard let device, !device.suspended, device.endpoint(address) != nil else {
          if device != nil { find("isochronous transfer on an endpoint the device has not been told to use") }
          transferEvent(id, dci, trbs.last!.address, 4, total)
          continue
        }
        touch()
        if dci % 2 == 1 {
          let bytes = device.isochronousInput(endpoint: address, length: total) ?? []
          let moved = min(bytes.count, total)
          deposit(first.parameter, Array(bytes[0..<moved]))
          transferEvent(id, dci, trbs.last!.address, moved < total ? 13 : 1, total - moved)
        } else {
          device.isochronousOutput(endpoint: address, data: fetch(first.parameter, total))
          transferEvent(id, dci, trbs.last!.address, 1, 0)
        }
      default:
        halt(5, first.address, 0)
        return
      }
    }
  }
}
