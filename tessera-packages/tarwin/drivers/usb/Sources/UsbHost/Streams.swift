import TarwinDeviceKit

// Bulk streams (USB 3.2 section 8.12.1.4, xHCI 1.2 section 4.12): a
// SuperSpeed bulk endpoint that carries several independent transfers at
// once, each on a stream the device picks between by its number. A class
// driver that wants them (USB Attached SCSI) asks per endpoint; from then
// on every transfer on the endpoint names its stream.
//
// Each stream has a transfer ring of its own, found by the controller
// through a stream context array the endpoint context points at. The array
// is linear (one level), which is what a one-page array of 255 streams
// needs.

/// One endpoint's streams.
struct StreamSet {
  /// The stream context array: entry zero is reserved, entry `n` is stream
  /// `n`.
  let array: UInt64
  let arrayBytes: Int
  /// The ring of stream `n` at `n - 1`.
  private(set) var rings: [ProducerRing]
  /// Streams whose ring the controller has to be pointed at afresh: a
  /// transfer on them failed or was taken back.
  var dirty: Set<UInt16> = []

  init(array: UInt64, arrayBytes: Int, rings: [ProducerRing]) {
    self.array = array
    self.arrayBytes = arrayBytes
    self.rings = rings
  }
  var count: Int { rings.count }
  func ring(_ stream: UInt16) -> ProducerRing? {
    stream >= 1 && Int(stream) <= rings.count ? rings[Int(stream) - 1] : nil
  }
  mutating func store(_ stream: UInt16, _ ring: ProducerRing) {
    guard stream >= 1, Int(stream) <= rings.count else { return }
    rings[Int(stream) - 1] = ring
  }
  mutating func retire(_ stream: UInt16, _ trbs: Int) {
    guard stream >= 1, Int(stream) <= rings.count else { return }
    rings[Int(stream) - 1].outstanding -= trbs
  }
  /// Nothing is left on the stream's ring.
  mutating func reset(_ stream: UInt16) {
    guard stream >= 1, Int(stream) <= rings.count else { return }
    rings[Int(stream) - 1].outstanding = 0
  }
}

extension XHCIController {
  /// How many streams an endpoint runs; zero when it runs none.
  public func streamCount(slot: UInt8, endpoint: UInt8) -> Int {
    slots[slot]?.streams[Self.dci(endpoint)]?.count ?? 0
  }

  /// The most streams `enableStreams` would give an endpoint: what the
  /// device, the controller and the host each take. Zero when the endpoint
  /// cannot run streams.
  public func streamLimit(slot: UInt8, endpoint: UInt8) -> Int {
    guard let slot = slots[slot], let description = slot.endpoints[endpoint & 0x8f],
      description.transferType == .bulk, slot.speed.usesSuperSpeedEndpointCompanions,
      case .bulk(let most)? = description.companion, most > 0, streamArrayEntries >= 4
    else { return 0 }
    return min(Int(min(most, 65535)), streamArrayEntries - 1, UsbHostLimits.streams)
  }

  /// Switches a bulk endpoint to streams. Returns how many it has: streams
  /// 1 to that number, `count` or as many fewer as the device, the
  /// controller and the host take. What was queued on the endpoint is
  /// cancelled. When the controller cannot admit the change the endpoint
  /// stays as it was.
  public func enableStreams(slot id: UInt8, endpoint: UInt8, count: Int)
    -> Result<Int, DriverError>
  {
    guard let slot = slots[id] else { return .failure(.deviceRemoved) }
    guard !asleep, !slot.suspended else {
      return .failure(.invalidRequest("device is suspended"))
    }
    let dci = Self.dci(endpoint)
    guard let description = slot.endpoints[endpoint & 0x8f], slot.rings[dci] != nil else {
      return .failure(.invalidRequest("no such endpoint"))
    }
    let limit = streamLimit(slot: id, endpoint: endpoint)
    guard limit > 0 else { return .failure(.unsupported("endpoint cannot run streams")) }
    guard count >= 1 else { return .failure(.invalidRequest("no streams asked for")) }
    guard slot.streams[dci] == nil else {
      return .failure(.invalidRequest("endpoint already runs streams"))
    }
    let granted = min(count, limit)
    // A power of two with room for the reserved entry; the smallest array
    // the controller accepts has four.
    var entries = 4
    while entries < granted + 1 { entries <<= 1 }
    let arrayBytes = max(4096, (entries * 16 + 4095) & ~4095)

    var rings: [ProducerRing] = []
    rings.reserveCapacity(granted)
    var array: UInt64?
    func abandon() {
      for ring in rings { memory.release(ring.base, bytes: ProducerRing.bytes) }
      if let array { memory.release(array, bytes: arrayBytes) }
    }
    do throws(DriverError) {
      try idle(slot, dci: dci)
      let base = try memory.allocate(bytes: arrayBytes).get()
      array = base
      var image = [UInt8](repeating: 0, count: entries * 16)
      for stream in 1...granted {
        let ring = ProducerRing(base: try memory.allocate(bytes: ProducerRing.bytes).get())
        rings.append(ring)
        // Type 1 (a transfer ring), dequeue cycle state 1.
        let entry = words([
          UInt32(truncatingIfNeeded: ring.base) | 1 << 1 | 1,
          UInt32(truncatingIfNeeded: ring.base >> 32), 0, 0,
        ])
        image.replaceSubrange(stream * 16..<stream * 16 + 16, with: entry)
      }
      try memory.write(base, image).get()
      var context = endpointContext(description, speed: slot.speed, ring: base)
      var size: UInt32 = 0
      while 1 << (size + 1) < entries { size += 1 }
      // MaxPStreams and a linear stream array; the pointer is the array's
      // and carries no cycle state.
      context[0] |= size << 10 | 1 << 15
      context[2] = UInt32(truncatingIfNeeded: base)
      try replace(slot, dci: dci, context)
      slot.streams[dci] = StreamSet(array: base, arrayBytes: arrayBytes, rings: rings)
      return .success(granted)
    } catch {
      abandon()
      return .failure(error)
    }
  }

  /// Switches an endpoint back to one transfer at a time. What was queued
  /// on its streams is cancelled.
  public func disableStreams(slot id: UInt8, endpoint: UInt8) -> Result<Void, DriverError> {
    guard let slot = slots[id] else { return .failure(.deviceRemoved) }
    guard !asleep, !slot.suspended else {
      return .failure(.invalidRequest("device is suspended"))
    }
    let dci = Self.dci(endpoint)
    guard let description = slot.endpoints[endpoint & 0x8f], let ring = slot.rings[dci],
      let set = slot.streams[dci]
    else { return .failure(.invalidRequest("endpoint runs no streams")) }
    do throws(DriverError) {
      try idle(slot, dci: dci)
      // The endpoint's own ring carries on from where it was left.
      var context = endpointContext(description, speed: slot.speed, ring: ring.enqueueAddress)
      context[2] = UInt32(truncatingIfNeeded: ring.enqueueAddress) | ring.cycle
      try replace(slot, dci: dci, context)
      slot.streams[dci] = nil
      release(set)
      return .success(())
    } catch { return .failure(error) }
  }

  /// Leaves nothing queued on an endpoint about to be configured anew.
  private func idle(_ slot: Slot, dci: UInt8) throws(DriverError) {
    if slot.halted.contains(dci) {
      try recover(slot, dci: dci)
    } else if !(slot.pending[dci] ?? []).isEmpty {
      try stop(slot, dci: dci)
    }
  }

  /// Drops an endpoint and adds it again with another context, in one
  /// command: the controller takes the whole change or none of it.
  private func replace(_ slot: Slot, dci: UInt8, _ context: [UInt32]) throws(DriverError) {
    try writeInput(
      slot, add: 1 | 1 << UInt32(dci), drop: 1 << UInt32(dci), endpoints: [dci: context])
    try run(
      TRB(parameter: slot.input, type: TRBType.configureEndpoint, flags: UInt32(slot.id) << 24))
    slot.halted.remove(dci)
  }

  func release(_ set: StreamSet) {
    for ring in set.rings { memory.release(ring.base, bytes: ProducerRing.bytes) }
    memory.release(set.array, bytes: set.arrayBytes)
  }
  /// The slot is going: its stream arrays and rings go back.
  func releaseStreams(_ slot: Slot) {
    for set in slot.streams.values { release(set) }
    slot.streams = [:]
  }
}
