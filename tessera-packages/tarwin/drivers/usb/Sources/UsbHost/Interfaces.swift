import TarwinDeviceKit

// Alternate interface settings. An interface's alternates carry different
// endpoints (a streaming interface has none in its idle setting), so
// selecting one changes what the controller schedules: the old setting's
// endpoints are dropped, the new one's are added and their bandwidth is
// admitted by the controller, and only then is the device told.

extension XHCIController {
  /// The alternate setting `interface` currently uses.
  public func alternateSetting(slot: UInt8, interface: UInt8) -> UInt8? {
    guard let state = slots[slot],
      state.configuration?.interfaces.contains(where: { $0.number == interface }) == true
    else { return nil }
    return state.alternates[interface] ?? 0
  }

  /// Selects an alternate setting of an interface. Transfers queued on the
  /// endpoints of the setting being left complete as `cancelled`. When the
  /// controller cannot admit the new endpoints (no bandwidth, no resources)
  /// or the device refuses, the interface stays in the setting it had.
  public func setInterface(slot: UInt8, interface: UInt8, alternate: UInt8)
    -> Result<Void, DriverError>
  {
    guard let state = slots[slot] else { return .failure(.deviceRemoved) }
    guard state.hub == nil else {
      return .failure(.invalidRequest("a hub's interface belongs to the USB core"))
    }
    let settings = (state.configuration?.interfaces ?? []).filter { $0.number == interface }
    let current = state.alternates[interface] ?? 0
    guard let target = settings.first(where: { $0.alternateSetting == alternate }),
      let old = settings.first(where: { $0.alternateSetting == current })
    else { return .failure(.invalidRequest("no such interface setting")) }
    do throws(DriverError) {
      try reconfigure(state, from: old.endpoints, to: target.endpoints)
      let done = try perform(
        state, endpoint: 0,
        setup: UsbSetup(
          requestType: 0x01, request: 11, value: UInt16(alternate), index: UInt16(interface)),
        data: .output([]), timeout: UsbHostLimits.timeoutMicroseconds)
      guard done.status == .completed else {
        // The device is still in the old setting: put the controller back.
        try reconfigure(state, from: target.endpoints, to: old.endpoints)
        return .failure(.hardware(0, "device refused the interface setting"))
      }
      state.alternates[interface] = alternate
      replanLinkPower(state)
      return .success(())
    } catch { return .failure(error) }
  }

  /// Replaces one set of endpoints with another in a single Configure
  /// Endpoint command, so either all of it takes effect or none.
  private func reconfigure(
    _ slot: Slot, from old: [UsbEndpointDescription], to new: [UsbEndpointDescription]
  ) throws(DriverError) {
    for endpoint in old {
      let dci = Self.dci(endpoint.address)
      if slot.halted.contains(dci) {
        try recover(slot, dci: dci)
      } else if !(slot.pending[dci] ?? []).isEmpty {
        try stop(slot, dci: dci)
      }
    }
    var drop: UInt32 = 0
    var add: UInt32 = 1
    var contexts: [UInt8: [UInt32]] = [:]
    var rings: [UInt8: ProducerRing] = [:]
    func abandon() {
      for ring in rings.values { memory.release(ring.base, bytes: ProducerRing.bytes) }
    }
    for endpoint in old { drop |= 1 << UInt32(Self.dci(endpoint.address)) }
    for endpoint in new {
      let dci = Self.dci(endpoint.address)
      // An endpoint address belongs to one interface; a setting that names
      // one another interface is using is not something to configure.
      guard dci >= 2, dci <= 31, rings[dci] == nil,
        slot.rings[dci] == nil || drop & 1 << UInt32(dci) != 0
      else {
        abandon()
        throw .invalidRequest("interface setting names an impossible endpoint")
      }
      let base: UInt64
      switch memory.allocate(bytes: ProducerRing.bytes) {
      case .success(let address): base = address
      case .failure(let error):
        abandon()
        throw error
      }
      rings[dci] = ProducerRing(base: base)
      contexts[dci] = endpointContext(endpoint, speed: slot.speed, ring: base)
      add |= 1 << UInt32(dci)
    }
    // Context entries: the highest endpoint left once this takes effect.
    var live = Set(slot.rings.keys)
    for endpoint in old { live.remove(Self.dci(endpoint.address)) }
    live.formUnion(rings.keys)
    let words = slot.slotWords
    slot.slotWords[0] = words[0] & 0x07ff_ffff | UInt32(live.max() ?? 1) << 27
    do throws(DriverError) {
      try writeInput(slot, add: add, drop: drop, endpoints: contexts)
      try run(
        TRB(parameter: slot.input, type: TRBType.configureEndpoint, flags: UInt32(slot.id) << 24))
    } catch {
      slot.slotWords = words
      abandon()
      throw error
    }
    for endpoint in old {
      let dci = Self.dci(endpoint.address)
      if let ring = slot.rings.removeValue(forKey: dci) {
        memory.release(ring.base, bytes: ProducerRing.bytes)
      }
      if let set = slot.streams.removeValue(forKey: dci) { release(set) }
      slot.endpoints[endpoint.address] = nil
      slot.pending[dci] = nil
      slot.halted.remove(dci)
    }
    for endpoint in new {
      let dci = Self.dci(endpoint.address)
      slot.rings[dci] = rings[dci]
      slot.endpoints[endpoint.address] = endpoint
    }
  }
}
