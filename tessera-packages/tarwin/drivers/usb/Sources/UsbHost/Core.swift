import TarwinDeviceKit

// DeviceKit's USB core (DeviceKit.md section 10.2): root-port and hub-port
// state, enumeration, configuration selection within the port's power
// budget, and hubs. Descriptor validation and node formation are
// TarwinDeviceKit's; this file performs the transfers and owns the state.

struct HubState {
  static let statusTag: UInt64 = 0x4855_4253  // completions of the status-change endpoint
  let ports: UInt8
  let statusEndpoint: UInt8?
  let statusBytes: Int
  let selfPowered: Bool
  /// The hub controller electronics' own greatest draw, from the hub
  /// descriptor. It is a lower bound on the hub configuration's internal draw.
  let controllerMilliamps: UInt32
  /// Whether this hub's ports report USB 3 port status.
  let superSpeed: Bool
  var children: [UInt8: UInt8] = [:]
  var refused: Set<UInt8> = []
  /// Downstream ports whose over-current condition is active. Unlike an
  /// enumeration refusal, this is not latched until unplug: the condition's
  /// own change bit is the port's recovery report.
  var overcurrent: Set<UInt8> = []
  /// How long the hub says one port takes to be good after power is set.
  let powerOnMicroseconds: UInt64
}

extension XHCIController {
  // MARK: Service

  /// Takes pending events and brings the bus up to date: completions of
  /// submitted transfers, and devices that arrived or left. Call it when
  /// the controller's interrupt fires.
  public func service() -> Result<(events: [UsbBusEvent], completions: [UsbCompletion]), DriverError>
  {
    var events: [UsbBusEvent] = []
    do throws(DriverError) {
      guard !asleep else { throw .invalidRequest("host controller is suspended") }
      try takeEvents()
      // A controller that stopped on its own (a host system or controller
      // error, or a reset behind the driver's back) reports nothing more:
      // it is found here rather than never.
      let status = try read32(operational + 0x04)
      if !dead, status & (1 | 1 << 2 | 1 << 12) != 0 {
        dead = true
        throw .hardware(status, "host controller stopped running")
      }
      try settleBus(&events)
      try expireControls()
    } catch { return .failure(error) }
    let done = completions
    completions = []
    return .success((events, done))
  }

  /// Port work issues commands, which take more events; loops until quiet.
  func settleBus(_ events: inout [UsbBusEvent]) throws(DriverError) {
    var rounds = 0
    while !changedPorts.isEmpty || !hubsToScan.isEmpty || !resetsWanted.isEmpty, rounds < 64 {
      rounds += 1
      for id in resetsWanted.sorted() {
        resetsWanted.remove(id)
        try resetDevice(id, &events)
      }
      for port in changedPorts.sorted() {
        changedPorts.remove(port)
        try serviceRootPort(port, &events)
      }
      for hub in hubsToScan.sorted() {
        hubsToScan.remove(hub)
        guard slots[hub] != nil else { continue }
        try scanHub(hub, &events)
      }
    }
  }

  private func serviceRootPort(_ port: UInt8, _ events: inout [UsbBusEvent]) throws(DriverError) {
    try handleRootPort(port, &events)
    // The controller raises a port event only when the port's change bits
    // go from none to some (xHCI 1.2 section 4.19.2). A change that arrived
    // while this one was being handled, after the bits were read, raised
    // none, and would leave the port unheard for good: look again.
    if try read32(portRegister(port)) & Self.portChanges != 0 { changedPorts.insert(port) }
  }

  private func handleRootPort(_ port: UInt8, _ events: inout [UsbBusEvent]) throws(DriverError) {
    let register = portRegister(port)
    var value = try read32(register)
    if value & Self.portChanges != 0 {
      try write32(register, value & Self.portPreserve | value & Self.portChanges)
      // The port is judged by what it is once its changes are acknowledged:
      // whatever happens after this read sets a change bit again.
      value = try read32(register) | value & Self.portChanges
    }
    var connected = value & 1 != 0
    let overcurrent = value & 1 << 3 != 0
    let overcurrentChanged = value & 1 << 20 != 0
    if let existing = rootSlots[port],
      !connected || value & 1 << 17 != 0 || overcurrent || overcurrentChanged
    {
      try detach(existing, &events)
      rootSlots[port] = nil
    }
    if !connected { refusedRootPorts.remove(port) }
    if overcurrent {
      // Port power is off while the condition lasts. Do not reset or even
      // keep a configured device on it: the device that comes back when the
      // condition clears is a new electrical attachment.
      let first = !overcurrentRootPorts.contains(port)
      overcurrentRootPorts.insert(port)
      if connected, first || value & 1 << 17 != 0 {
        events.append(.refused(path: [port], .hardware(value, "root port is over-current")))
      }
      return
    }
    let overcurrentWasActive = overcurrentRootPorts.remove(port) != nil
    if (overcurrentWasActive || overcurrentChanged), value & 1 << 9 == 0 {
      // Recovery is the over-current change itself, not a detach/attach
      // pair. A pulse can be over before the driver services it, so the
      // latched change bit is enough evidence that power has to be restored.
      try write32(register, value & Self.portPreserve | 1 << 9)
      value = try read32(register) | value & Self.portChanges
      connected = value & 1 != 0
    }
    if connected, let id = rootSlots[port], let slot = slots[id], slot.suspended {
      // A suspended device signalling resume (USB 2), or one whose link
      // came back on its own (USB 3), woke itself.
      let link = value >> 5 & 0xf
      if link == 15 || link == 0 && value & 1 << 22 != 0 {
        try wakeRootLink(slot)
        try finishResume(slot)
        events.append(.wokeUp(slot: id))
      }
    }
    guard connected, rootSlots[port] == nil, !refusedRootPorts.contains(port) else { return }
    try enumerateRootPort(port, forceReset: false, &events)
  }

  /// Resets a connected root port and brings up what answers there.
  private func enumerateRootPort(
    _ port: UInt8, forceReset: Bool, _ events: inout [UsbBusEvent]
  ) throws(DriverError) {
    do throws(DriverError) {
      let speed = try resetRootPort(port, force: forceReset)
      let budget =
        speed.usesSuperSpeedEndpointCompanions
        ? UsbHostLimits.usb3PortMilliamps : UsbHostLimits.usb2PortMilliamps
      let info = try enumerate(
        rootPort: port, route: 0, path: [port], speed: speed, translator: nil, parent: nil,
        upstreamPower: budget, budget: budget, &events)
      rootSlots[port] = info.slot
    } catch {
      guard !dead else { throw error }
      refusedRootPorts.insert(port)
      events.append(.refused(path: [port], error))
    }
  }

  /// `force` resets a USB 3 port whose link is up as well (a hot reset):
  /// the device is to start over, not only to be reached.
  private func resetRootPort(_ port: UInt8, force: Bool) throws(DriverError) -> UsbSpeed {
    let register = portRegister(port)
    var value = try read32(register)
    let linkState = value >> 5 & 0xf
    let usb3 = portRevision[Int(port) - 1] == 3
    let trained = usb3 && value & 1 << 1 != 0 && linkState == 0
    if force || !trained {
      // USB 2 ports are enabled only by a reset; a USB 3 port that did not
      // train gets a warm reset.
      let warm = usb3 && !trained
      let reset: UInt32 = warm ? 1 << 31 : 1 << 4
      let completion: UInt32 = warm ? 1 << 19 : 1 << 21
      try write32(register, value & Self.portPreserve | reset | completion)
      try awaitRegister(register, mask: 1 << 4, equals: 0)
      try awaitRegister(register, mask: completion, equals: completion)
      value = try read32(register)
      try write32(register, value & Self.portPreserve | value & Self.portChanges)
      delay.wait(microseconds: 10_000)  // reset recovery, USB 2.0 section 7.1.7.5
      value = try read32(register)
    }
    changedPorts.remove(port)
    guard value & 1 != 0 else { throw .deviceRemoved }
    guard value & 1 << 1 != 0, let speed = UsbSpeed(rawValue: UInt8(value >> 10 & 0xf)) else {
      throw .hardware(value, "port did not enable after reset")
    }
    return speed
  }

  // MARK: Enumeration

  func endpointWords(
    type: UInt32, packet: UInt32, burst: UInt32 = 0, interval: UInt32 = 0, ring: UInt64,
    average: UInt32, payload: UInt32 = 0
  ) -> [UInt32] {
    [
      interval << 16, 3 << 1 | type << 3 | burst << 8 | packet << 16,
      UInt32(truncatingIfNeeded: ring) | 1, UInt32(truncatingIfNeeded: ring >> 32),
      average | payload << 16, 0, 0, 0,
    ]
  }

  /// Writes an input context: control flags, slot context, endpoint contexts.
  func writeInput(
    _ slot: Slot, add: UInt32, drop: UInt32 = 0, endpoints: [UInt8: [UInt32]]
  ) throws(DriverError) {
    var image = [UInt8](repeating: 0, count: 33 * contextBytes)
    func place(_ words32: [UInt32], at index: Int) {
      let encoded = words(words32)
      image.replaceSubrange(index * contextBytes..<index * contextBytes + encoded.count, with: encoded)
    }
    place([drop, add], at: 0)
    place(slot.slotWords, at: 1)
    for (dci, context) in endpoints { place(context, at: 1 + Int(dci)) }
    try memory.write(slot.input, image).get()
  }

  private func request(
    _ slot: Slot, _ setup: UsbSetup, input length: Int
  ) throws(DriverError) -> [UInt8] {
    let done = try control(slot: slot.id, setup, .input(length: length)).get()
    guard done.status == .completed else {
      throw .hardware(UInt32(setup.request), "device failed a standard request")
    }
    return done.data
  }
  func command(_ slot: Slot, _ setup: UsbSetup) throws(DriverError) {
    let done = try control(slot: slot.id, setup).get()
    guard done.status == .completed else {
      throw .hardware(UInt32(setup.request), "device failed a standard request")
    }
  }

  func enumerate(
    rootPort: UInt8, route: UInt32, path: [UInt8], speed: UsbSpeed,
    translator: (slot: UInt8, port: UInt8)?, parent: UInt8?, upstreamPower: UInt32,
    budget: UInt32, _ events: inout [UsbBusEvent]
  ) throws(DriverError) -> UsbDeviceInfo {
    guard let portPath = UsbPortPath(bytes: path) else {
      throw .unsupported("device is deeper than the USB topology allows")
    }
    let id = try run(TRB(type: TRBType.enableSlot))
    guard id >= 1, Int(id) <= slotCount, slots[id] == nil else {
      throw .hardware(UInt32(id), "controller returned an impossible slot")
    }
    let context = try memory.allocate(bytes: 4096).get()
    let input = try memory.allocate(bytes: 4096).get()
    let slot = Slot(
      id: id, rootPort: rootPort, route: route, path: path, speed: speed, translator: translator,
      parent: parent, context: context, input: input, upstreamPowerMilliamps: upstreamPower)
    slots[id] = slot
    do throws(DriverError) {
      try memory.write(
        dcbaa + 8 * UInt64(id), (0..<8).map { UInt8(truncatingIfNeeded: context >> UInt64($0 * 8)) }
      ).get()
      let ring = try memory.allocate(bytes: ProducerRing.bytes).get()
      slot.rings[1] = ProducerRing(base: ring)
      slot.slotWords = [
        route | UInt32(speed.rawValue) << 20 | 1 << 27, UInt32(rootPort) << 16,
        translator.map { UInt32($0.slot) | UInt32($0.port) << 8 } ?? 0, 0,
      ]
      var packet: UInt32
      switch speed {
      case .low, .full: packet = 8
      case .high: packet = 64
      case .superSpeed, .superSpeedPlus: packet = 512
      }
      try writeInput(
        slot, add: 0b11, endpoints: [1: endpointWords(type: 4, packet: packet, ring: ring, average: 8)])
      try run(TRB(parameter: input, type: TRBType.addressDevice, flags: UInt32(id) << 24))
      delay.wait(microseconds: 2000)  // SetAddress recovery

      if speed == .full {
        // A full-speed device's control packet size is in the first 8 bytes.
        let head = try request(
          slot, UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0), input: 8)
        guard head.count == 8, [8, 16, 32, 64].contains(head[7]) else {
          throw .hardware(0, "device descriptor is malformed")
        }
        if UInt32(head[7]) != packet {
          packet = UInt32(head[7])
          try writeInput(
            slot, add: 0b10,
            endpoints: [1: endpointWords(type: 4, packet: packet, ring: ring, average: 8)])
          try run(TRB(parameter: input, type: TRBType.evaluateContext, flags: UInt32(id) << 24))
        }
      }
      guard
        let descriptor = UsbDeviceDescriptor(
          bytes: try request(
            slot, UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0), input: 18),
          speed: speed)
      else { throw .hardware(0, "device descriptor is malformed") }

      var raw: [UInt8: [UInt8]] = [:]
      var parsed: [UsbConfigurationDescription] = []
      for index in 0..<descriptor.configurationCount {
        let setup = UsbSetup(requestType: 0x80, request: 6, value: 0x0200 | UInt16(index), index: 0)
        let head = try request(slot, setup, input: 9)
        guard head.count == 9 else { throw .hardware(0, "configuration descriptor is truncated") }
        let total = Int(head[2]) | Int(head[3]) << 8
        guard total >= 9 else { throw .hardware(0, "configuration descriptor is malformed") }
        let bytes = try request(slot, setup, input: total)
        switch parseUsbConfiguration(bytes: bytes, speed: speed) {
        case .success(let configuration):
          parsed.append(configuration)
          raw[configuration.configurationValue] = bytes
        case .failure:
          throw .hardware(0, "configuration descriptor is malformed")
        }
      }
      guard let set = UsbConfigurationSet(parsed, expectedCount: descriptor.configurationCount)
      else { throw .hardware(0, "device's configurations are inconsistent") }
      let candidates = set.configurations.filter {
        admitUsbConfigurationPower(
          encodedMaxPower: $0.encodedMaxPower, speed: speed, availableMilliamps: budget) == .admit
      }.sorted { $0.configurationValue < $1.configurationValue }
      guard !candidates.isEmpty else {
        throw .unsupported("no configuration fits the port's power budget")
      }

      // Power admission is descriptor arithmetic; periodic bandwidth is the
      // controller's admission decision. Ask for the lowest-valued powered
      // configuration first, and fall back only when the controller answers
      // that its bandwidth budget cannot take that configuration's endpoints.
      var configuration: UsbConfigurationDescription?
      var bandwidthError: DriverError?
      for candidate in candidates {
        do throws(DriverError) {
          try configureInitialEndpoints(slot, configuration: candidate)
          configuration = candidate
          break
        } catch {
          guard case .hardware(let code, _) = error, code == Completion.bandwidth else { throw error }
          bandwidthError = error
        }
      }
      guard let configuration else {
        if let bandwidthError { throw bandwidthError }
        throw .hardware(0, "no configuration could be admitted")
      }

      slot.configuration = configuration
      slot.powerMilliamps = usbConfigurationRequiredMilliamps(
        encodedMaxPower: configuration.encodedMaxPower, speed: speed)
      slot.functions = Self.functionInterfaces(
        raw[configuration.configurationValue]!, configuration)
      try command(
        slot,
        UsbSetup(
          requestType: 0, request: 9, value: UInt16(configuration.configurationValue), index: 0))

      let serial = serialNumber(slot, descriptor)
      guard
        let node = usbDeviceNodeDescription(
          device: descriptor, speed: speed, portPath: portPath, serial: serial)
      else { throw .hardware(0, "device identity cannot be published") }
      let isHub = descriptor.deviceClass == 9
      if isHub { try startHub(slot, configuration) }
      try startLinkPower(slot, descriptor)
      let info = UsbDeviceInfo(
        slot: id, portPath: portPath, speed: speed, descriptor: descriptor,
        configuration: configuration, configurationBytes: raw[configuration.configurationValue]!,
        isHub: isHub, linkPower: slot.link.enabled, node: node,
        interfaces: usbInterfaceNodeDescriptions(
          device: descriptor, speed: speed, configuration: configuration))
      chargeUpstreamPower(slot)
      slot.published = true
      events.append(.attached(info))
      if isHub { hubsToScan.insert(id) }
      return info
    } catch {
      if !dead { try? remove(slot) }
      throw error
    }
  }

  /// Admits the default alternate settings' endpoints of one configuration
  /// during enumeration. Nothing is committed to the slot when the command
  /// fails, so a bandwidth refusal can be followed by another configuration's
  /// attempt without first deconfiguring endpoints the controller never added.
  private func configureInitialEndpoints(
    _ slot: Slot, configuration: UsbConfigurationDescription
  ) throws(DriverError) {
    var contexts: [UInt8: [UInt32]] = [:]
    var rings: [UInt8: ProducerRing] = [:]
    var endpoints: [UInt8: UsbEndpointDescription] = [:]
    var add: UInt32 = 1
    var highest: UInt8 = 1
    func releaseRings() {
      for ring in rings.values { memory.release(ring.base, bytes: ProducerRing.bytes) }
    }
    for interface in configuration.interfaces where interface.alternateSetting == 0 {
      for endpoint in interface.endpoints {
        let dci = Self.dci(endpoint.address)
        let base: UInt64
        switch memory.allocate(bytes: ProducerRing.bytes) {
        case .success(let address): base = address
        case .failure(let error):
          releaseRings()
          throw error
        }
        rings[dci] = ProducerRing(base: base)
        endpoints[endpoint.address] = endpoint
        contexts[dci] = endpointContext(endpoint, speed: slot.speed, ring: base)
        add |= 1 << UInt32(dci)
        highest = max(highest, dci)
      }
    }
    let keptSlotWords = slot.slotWords
    slot.slotWords[0] = slot.slotWords[0] & 0x07ff_ffff | UInt32(highest) << 27
    do throws(DriverError) {
      try writeInput(slot, add: add, endpoints: contexts)
      try run(
        TRB(parameter: slot.input, type: TRBType.configureEndpoint, flags: UInt32(slot.id) << 24))
    } catch {
      slot.slotWords = keptSlotWords
      releaseRings()
      throw error
    }
    for (dci, ring) in rings { slot.rings[dci] = ring }
    for (address, endpoint) in endpoints { slot.endpoints[address] = endpoint }
  }

  func endpointContext(_ endpoint: UsbEndpointDescription, speed: UsbSpeed, ring: UInt64)
    -> [UInt32]
  {
    let kind: UInt32
    switch endpoint.transferType {
    case .isochronous: kind = 1
    case .bulk: kind = 2
    case .interrupt: kind = 3
    }
    var interval: UInt32 = 0
    if endpoint.transferType != .bulk {
      // The controller counts periods as 125 µs × 2^interval.
      let raw = UInt32(max(1, endpoint.interval))
      if speed == .low || speed == .full, endpoint.transferType == .interrupt {
        // Milliseconds: the largest power of two not above the period.
        var exponent: UInt32 = 3
        while exponent < 10, raw * 8 >= 1 << (exponent + 1) { exponent += 1 }
        interval = exponent
      } else if speed == .full {
        interval = min(raw - 1, 15) + 3
      } else {
        interval = min(raw - 1, 15)
      }
    }
    let (burst, payload) = Self.serviceShape(endpoint, speed: speed)
    return endpointWords(
      type: kind + (endpoint.isInput ? 4 : 0), packet: UInt32(endpoint.maxPacketBytes),
      burst: burst, interval: interval, ring: ring,
      average: endpoint.transferType == .bulk ? 3072 : max(1, payload),
      payload: endpoint.transferType == .bulk ? 0 : payload)
  }

  /// A periodic endpoint's burst count (packets per service opportunity,
  /// less one) and the most bytes it moves in one service interval.
  static func serviceShape(_ endpoint: UsbEndpointDescription, speed: UsbSpeed)
    -> (burst: UInt32, payload: UInt32)
  {
    var burst: UInt32 = 0
    var payload =
      UInt32(endpoint.maxPacketBytes) * UInt32(max(1, endpoint.transactionsPerMicroframe))
    if case .periodic(let maximumBurst, _, let bytes)? = endpoint.companion {
      burst = UInt32(maximumBurst)
      payload = UInt32(bytes)
    } else if speed == .high, endpoint.transferType != .bulk {
      burst = UInt32(max(1, endpoint.transactionsPerMicroframe)) - 1
    }
    return (burst, payload)
  }

  /// The serial number as UTF-8, or empty when the device has none or its
  /// string is not sound: a serial is identity evidence, so a doubtful one
  /// is left out rather than guessed at.
  private func serialNumber(_ slot: Slot, _ descriptor: UsbDeviceDescriptor) -> [UInt8] {
    guard descriptor.serialNumberIndex != 0,
      let languages = try? request(
        slot, UsbSetup(requestType: 0x80, request: 6, value: 0x0300, index: 0), input: 255),
      languages.count >= 4, languages[1] == 3, Int(languages[0]) <= languages.count
    else { return [] }
    let language = UInt16(languages[2]) | UInt16(languages[3]) << 8
    guard
      let string = try? request(
        slot,
        UsbSetup(
          requestType: 0x80, request: 6, value: 0x0300 | UInt16(descriptor.serialNumberIndex),
          index: language), input: 255),
      string.count >= 2, string[1] == 3, Int(string[0]) <= string.count, string[0] % 2 == 0
    else { return [] }
    var units: [UInt16] = []
    for offset in stride(from: 2, to: Int(string[0]), by: 2) {
      units.append(UInt16(string[offset]) | UInt16(string[offset + 1]) << 8)
    }
    var decoder = UTF16()
    var iterator = units.makeIterator()
    var text = ""
    while true {
      switch decoder.decode(&iterator) {
      case .scalarValue(let scalar):
        guard scalar.value >= 0x20, scalar.value != 0x7f else { return [] }
        text.unicodeScalars.append(scalar)
      case .emptyInput:
        let bytes = Array(text.utf8)
        return bytes.count <= StableNodeIdentityLimits.serialBytes ? bytes : []
      case .error: return []
      }
    }
  }

  // MARK: Reset

  /// Asks for the device's port to be reset and what answers there to be
  /// enumerated anew. The reset happens in the next `service()`, which
  /// reports the device detached and what came back attached (or refused):
  /// a device may answer a reset with other descriptors, so nothing of the
  /// old one is kept.
  public func requestReset(slot id: UInt8) -> Result<Void, DriverError> {
    guard !asleep, !dead else { return .failure(.invalidRequest("host controller is not running")) }
    guard slots[id] != nil else { return .failure(.deviceRemoved) }
    resetsWanted.insert(id)
    return .success(())
  }

  /// Whether `service()` has bus work to do that no interrupt announces.
  public var busWorkWaiting: Bool { !resetsWanted.isEmpty }

  private func resetDevice(_ id: UInt8, _ events: inout [UsbBusEvent]) throws(DriverError) {
    guard let slot = slots[id], let port = slot.path.last else { return }
    guard let parentID = slot.parent else {
      try detach(id, &events)
      rootSlots[port] = nil
      refusedRootPorts.remove(port)
      // A device that left meanwhile is its port's change to report.
      guard try read32(portRegister(port)) & 1 != 0 else { return }
      try enumerateRootPort(port, forceReset: true, &events)
      return
    }
    guard let parent = slots[parentID], var hub = parent.hub else { return }
    try detach(id, &events)
    hub.children[port] = nil
    hub.refused.remove(port)
    parent.hub = hub
    do throws(DriverError) {
      guard try hubPortStatus(parent, port).status & 1 != 0 else { return }
      let info = try enumerateHubPort(parent, hub, port, forceReset: true, &events)
      hub.children[port] = info.slot
    } catch {
      guard !dead, slots[parentID] != nil else { throw error }
      hub.refused.insert(port)
      events.append(.refused(path: parent.path + [port], error))
    }
    parent.hub = hub
  }

  // MARK: Removal

  func detach(_ id: UInt8, _ events: inout [UsbBusEvent]) throws(DriverError) {
    guard let slot = slots[id] else { return }
    // Children go first, so nothing is published under a missing parent.
    for child in (slot.hub?.children ?? [:]).values.sorted() { try detach(child, &events) }
    try remove(slot)
    if slot.published { events.append(.detached(slot: id)) }
  }

  func remove(_ slot: Slot) throws(DriverError) {
    if slot.powerChargedUpstream { releaseUpstreamPower(slot) }
    hubDownstreamPowerMilliamps[slot.id] = nil
    slots[slot.id] = nil
    hubsToScan.remove(slot.id)
    resetsWanted.remove(slot.id)
    forgetLinkPower(slot)
    for dci in slot.pending.keys.sorted() { try discard(slot, dci: dci, status: .deviceRemoved) }
    // The device may already be gone; the slot is disabled either way.
    try run(TRB(type: TRBType.disableSlot, flags: UInt32(slot.id) << 24))
    try memory.write(dcbaa + 8 * UInt64(slot.id), [UInt8](repeating: 0, count: 8)).get()
    for ring in slot.rings.values { memory.release(ring.base, bytes: ProducerRing.bytes) }
    releaseStreams(slot)
    memory.release(slot.context, bytes: 4096)
    memory.release(slot.input, bytes: 4096)
  }

  // MARK: Hubs

  private func startHub(_ slot: Slot, _ configuration: UsbConfigurationDescription)
    throws(DriverError)
  {
    let superSpeed = slot.speed.usesSuperSpeedEndpointCompanions
    let descriptor = try request(
      slot,
      UsbSetup(requestType: 0xa0, request: 6, value: superSpeed ? 0x2a00 : 0x2900, index: 0),
      input: superSpeed ? 12 : 9)
    guard descriptor.count >= 7, descriptor[2] >= 1, descriptor[2] <= (superSpeed ? 15 : 31) else {
      throw .hardware(0, "hub descriptor is malformed")
    }
    let ports = descriptor[2]
    let status = try request(
      slot, UsbSetup(requestType: 0x80, request: 0, value: 0, index: 0), input: 2)
    guard status.count == 2 else { throw .hardware(0, "hub status is malformed") }
    let endpoint = configuration.interfaces.first { $0.alternateSetting == 0 }?.endpoints.first {
      $0.isInput && $0.transferType == .interrupt
    }
    slot.hub = HubState(
      ports: ports, statusEndpoint: endpoint?.address, statusBytes: Int(ports) / 8 + 1,
      selfPowered: status[0] & 1 != 0, controllerMilliamps: UInt32(descriptor[6]),
      superSpeed: superSpeed, powerOnMicroseconds: UInt64(descriptor[5]) * 2000)

    // The controller routes through hubs by what the slot context says.
    let think = UInt32(descriptor[3] >> 5 & 3)
    slot.slotWords[0] |= 1 << 26
    slot.slotWords[1] = slot.slotWords[1] & 0x00ff_ffff | UInt32(ports) << 24
    if slot.speed == .high { slot.slotWords[2] |= think << 16 }
    try writeInput(slot, add: 1, endpoints: [:])
    try run(TRB(parameter: slot.input, type: TRBType.configureEndpoint, flags: UInt32(slot.id) << 24))
    if superSpeed {
      // SET_HUB_DEPTH: how many hubs lie between this one and the root.
      try command(
        slot, UsbSetup(requestType: 0x20, request: 12, value: UInt16(slot.path.count - 1), index: 0))
    }
    for port in 1...ports {
      try command(slot, UsbSetup(requestType: 0x23, request: 3, value: 8, index: UInt16(port)))
    }
    // bPwrOn2PwrGood is in 2 ms units.
    delay.wait(microseconds: UInt64(descriptor[5]) * 2000)
  }

  func hubPortStatus(_ slot: Slot, _ port: UInt8) throws(DriverError)
    -> (status: UInt16, change: UInt16)
  {
    let bytes = try request(
      slot, UsbSetup(requestType: 0xa3, request: 0, value: 0, index: UInt16(port)), input: 4)
    guard bytes.count == 4 else { throw .hardware(0, "hub port status is malformed") }
    return (UInt16(bytes[0]) | UInt16(bytes[1]) << 8, UInt16(bytes[2]) | UInt16(bytes[3]) << 8)
  }
  func clearHubFeature(_ slot: Slot, _ port: UInt8, _ feature: UInt16) throws(DriverError) {
    try command(slot, UsbSetup(requestType: 0x23, request: 1, value: feature, index: UInt16(port)))
  }

  /// Looks at every port of a hub: detaches what left, enumerates what came.
  private func scanHub(_ id: UInt8, _ events: inout [UsbBusEvent]) throws(DriverError) {
    guard let slot = slots[id], var hub = slot.hub else { return }
    do throws(DriverError) {
      for port in 1...hub.ports {
        var (status, change) = try hubPortStatus(slot, port)
        // Acknowledge every change the hub reports, or its status-change
        // endpoint keeps reporting it: change bits 0 to 4 are features 16
        // to 20; a USB 3 hub adds warm reset, link state and config error.
        for bit in 0..<5 where change & 1 << UInt16(bit) != 0 {
          try clearHubFeature(slot, port, 16 + UInt16(bit))
        }
        if hub.superSpeed {
          for (bit, feature) in [(5, 29), (6, 25), (7, 26)] as [(UInt16, UInt16)]
          where change & 1 << bit != 0 {
            try clearHubFeature(slot, port, feature)
          }
        }
        var connected = status & 1 != 0
        let overcurrent = status & 1 << 3 != 0
        let overcurrentChanged = change & 1 << 3 != 0
        if let child = hub.children[port],
          !connected || change & 1 != 0 || overcurrent || overcurrentChanged
        {
          slot.hub = hub
          try detach(child, &events)
          hub.children[port] = nil
        }
        if !connected { hub.refused.remove(port) }
        if overcurrent {
          // The hub has removed the port's power. As on a root port, the
          // device returning after the condition clears is electrically new;
          // the over-current change, not unplugging, is what lets us retry.
          let first = !hub.overcurrent.contains(port)
          hub.overcurrent.insert(port)
          if connected, first || change & 1 != 0 {
            events.append(
              .refused(
                path: slot.path + [port], .hardware(UInt32(status), "hub port is over-current")))
          }
          continue
        }
        let overcurrentWasActive = hub.overcurrent.remove(port) != nil
        if overcurrentWasActive || overcurrentChanged {
          let powerBit: UInt16 = hub.superSpeed ? 1 << 9 : 1 << 8
          if status & powerBit == 0 {
            try command(
              slot, UsbSetup(requestType: 0x23, request: 3, value: 8, index: UInt16(port)))
            delay.wait(microseconds: hub.powerOnMicroseconds)
            status = try hubPortStatus(slot, port).status
            connected = status & 1 != 0
          }
        }
        if connected, let id = hub.children[port], let child = slots[id], child.suspended {
          // The hub reports a resume it did not get from the host: the
          // device below signalled remote wakeup.
          let woke =
            hub.superSpeed
            ? change & 1 << 6 != 0 && [0, 15].contains(status >> 5 & 0xf) : change & 1 << 2 != 0
          if woke {
            if hub.superSpeed ? status >> 5 & 0xf != 0 : status & 1 << 2 != 0 {
              try wakeHubLink(slot, child)
            }
            try finishResume(child)
            events.append(.wokeUp(slot: id))
          }
        }
        guard connected, hub.children[port] == nil, !hub.refused.contains(port) else { continue }
        slot.hub = hub
        do throws(DriverError) {
          let info = try enumerateHubPort(slot, hub, port, forceReset: false, &events)
          hub.children[port] = info.slot
        } catch {
          guard !dead, slots[id] != nil else { throw error }
          hub.refused.insert(port)
          events.append(.refused(path: slot.path + [port], error))
        }
      }
      slot.hub = hub
      if let endpoint = hub.statusEndpoint,
        (slot.pending[Self.dci(endpoint)] ?? []).isEmpty
      {
        // Ask to be told about the next change.
        _ = submit(
          slot: id, endpoint: endpoint, .input(length: hub.statusBytes), tag: HubState.statusTag)
      }
    } catch {
      // A hub that stopped answering mid-scan has usually been unplugged;
      // its own port will say so. Anything else is the controller failing.
      guard !dead, error != .deviceNotResponding else { throw error }
      slot.hub = hub
    }
  }

  /// Charges this device's own configuration draw to every bus-powered hub
  /// it passes through. USB hub descriptors exclude power for external
  /// downstream ports, so each descendant's configuration is accounted
  /// individually; a self-powered hub is where upstream charging stops.
  private func chargeUpstreamPower(_ slot: Slot) {
    var ancestorID = slot.parent
    while let id = ancestorID, let ancestor = slots[id], let hub = ancestor.hub {
      guard !hub.selfPowered else { break }
      hubDownstreamPowerMilliamps[id, default: 0] += slot.powerMilliamps
      ancestorID = ancestor.parent
    }
    slot.powerChargedUpstream = true
  }

  private func releaseUpstreamPower(_ slot: Slot) {
    var ancestorID = slot.parent
    while let id = ancestorID, let ancestor = slots[id], let hub = ancestor.hub {
      guard !hub.selfPowered else { break }
      if let charged = hubDownstreamPowerMilliamps[id], charged >= slot.powerMilliamps {
        hubDownstreamPowerMilliamps[id] = charged - slot.powerMilliamps
      }
      ancestorID = ancestor.parent
    }
    slot.powerChargedUpstream = false
  }

  /// Milliamps available for a new device on one port of `slot`'s hub. A
  /// self-powered hub supplies every port itself. A bus-powered hub may pass
  /// no more through its upstream port than that port supplies: subtract the
  /// hub's internal draw (its configuration draw, with the hub-controller
  /// descriptor current as a lower bound) and the configurations already
  /// chosen below it. A downstream port still has its unit-load cap no matter
  /// how little the other ports draw. Removal releases the charge, so power
  /// becomes available again.
  private func downstreamPowerAllowance(_ slot: Slot, hub: HubState, portLimit: UInt32) -> UInt32 {
    guard !hub.selfPowered else { return portLimit }
    let internalDraw = max(slot.powerMilliamps, hub.controllerMilliamps)
    guard internalDraw < slot.upstreamPowerMilliamps else { return 0 }
    let pool = slot.upstreamPowerMilliamps - internalDraw
    let used = hubDownstreamPowerMilliamps[slot.id] ?? 0
    guard used < pool else { return 0 }
    return min(portLimit, pool - used)
  }

  private func enumerateHubPort(
    _ slot: Slot, _ hub: HubState, _ port: UInt8, forceReset: Bool,
    _ events: inout [UsbBusEvent]
  ) throws(DriverError) -> UsbDeviceInfo {
    guard slot.path.count < 6 else {
      throw .unsupported("device is deeper than the USB topology allows")
    }
    var status: UInt16 = 0
    if hub.superSpeed, !forceReset {
      status = try hubPortStatus(slot, port).status
    } else {
      // Reset the port and wait for the hub to report the reset complete.
      try command(slot, UsbSetup(requestType: 0x23, request: 3, value: 4, index: UInt16(port)))
      var waited = 0
      while true {
        delay.wait(microseconds: 10_000)
        waited += 10_000
        let (now, change) = try hubPortStatus(slot, port)
        if change & 1 << 4 != 0 {
          try clearHubFeature(slot, port, 20)
          status = now
          break
        }
        guard waited < 1_000_000 else { throw .deviceNotResponding }
      }
      delay.wait(microseconds: 10_000)
    }
    guard status & 1 != 0 else { throw .deviceRemoved }
    guard status & 1 << 1 != 0 else { throw .hardware(UInt32(status), "hub port did not enable") }
    let speed: UsbSpeed =
      hub.superSpeed
      ? .superSpeed : status & 1 << 9 != 0 ? .low : status & 1 << 10 != 0 ? .high : .full
    // A low- or full-speed device below a high-speed hub talks through that
    // hub's transaction translator; deeper down it keeps the same one.
    var translator = slot.translator
    if slot.speed == .high, speed == .low || speed == .full { translator = (slot.id, port) }
    if speed == .high || speed.usesSuperSpeedEndpointCompanions { translator = nil }
    let full: UInt32 = hub.superSpeed ? UsbHostLimits.usb3PortMilliamps : UsbHostLimits.usb2PortMilliamps
    let unit: UInt32 =
      hub.superSpeed ? UsbHostLimits.usb3BusPoweredHubPortMilliamps : UsbHostLimits.busPoweredHubPortMilliamps
    let upstream = hub.selfPowered ? full : unit
    let budget = downstreamPowerAllowance(slot, hub: hub, portLimit: upstream)
    // Route string: one nibble per hub tier, ports above 15 saturate.
    let route = slot.route | UInt32(min(port, 15)) << UInt32(4 * (slot.path.count - 1))
    return try enumerate(
      rootPort: slot.rootPort, route: route, path: slot.path + [port], speed: speed,
      translator: translator, parent: slot.id, upstreamPower: upstream, budget: budget, &events)
  }
}
