import TarwinDeviceKit

// USB power management (DeviceKit.md sections 10.2 and 16): suspending and
// resuming one device (selective suspend) with remote wakeup, and putting
// the whole controller to sleep and back for system sleep.
//
// Suspending a device ends its transfers: each one queued completes as
// `cancelled`, and the class driver submits again once the device is back.
// A hub is suspended only after everything below it, and resumed before
// anything below it (DeviceKit.md 16.2).

struct SavedRegisters {
  let command: UInt32
  let notification: UInt32
  let configure: UInt32
  let moderation: UInt32
  /// The controller could not save its state; resume starts it afresh.
  let lost: Bool
}

/// What may wake the system while the controller sleeps.
public struct UsbWakePolicy: Equatable, Sendable {
  /// Devices that support remote wakeup are armed to wake the system.
  public var remoteWakeup: Bool
  /// Plugging or unplugging a device wakes the system.
  public var connection: Bool
  public init(remoteWakeup: Bool, connection: Bool) {
    self.remoteWakeup = remoteWakeup
    self.connection = connection
  }
}

extension XHCIController {
  /// The first interface of each function of a configuration: every
  /// interface an association descriptor starts, and every interface no
  /// association covers.
  static func functionInterfaces(_ bytes: [UInt8], _ configuration: UsbConfigurationDescription)
    -> [UInt8]
  {
    var covered: Set<UInt8> = []
    var first: Set<UInt8> = []
    var offset = 0
    while offset + 2 <= bytes.count, bytes[offset] >= 2, offset + Int(bytes[offset]) <= bytes.count {
      if bytes[offset + 1] == 0x0b, bytes[offset] >= 8 {
        let start = bytes[offset + 2]
        first.insert(start)
        for index in 0..<bytes[offset + 3] where UInt16(start) + UInt16(index) <= 255 {
          covered.insert(start + index)
        }
      }
      offset += Int(bytes[offset])
    }
    for interface in configuration.interfaces where !covered.contains(interface.number) {
      first.insert(interface.number)
    }
    return first.sorted()
  }

  // MARK: One device

  /// Whether the device is suspended; nil when there is no such device.
  public func isSuspended(slot: UInt8) -> Bool? { slots[slot]?.suspended }

  /// Suspends a device: its queued transfers complete as `cancelled`, its
  /// endpoints stop and its link goes to U3 (USB 2: the port suspends).
  /// With `remoteWakeup`, a device that supports it is armed to resume
  /// itself, which `service()` reports as `wokeUp`. Returns whether the
  /// device was armed. A hub can be suspended once everything below it is,
  /// and is armed whenever a device below it is.
  public func suspend(slot id: UInt8, remoteWakeup: Bool) -> Result<Bool, DriverError> {
    guard let slot = slots[id] else { return .failure(.deviceRemoved) }
    guard !asleep else { return .failure(.invalidRequest("host controller is suspended")) }
    if slot.suspended { return .success(slot.remoteWake) }
    var wanted = remoteWakeup
    if let hub = slot.hub {
      for child in hub.children.values {
        guard let below = slots[child] else { continue }
        guard below.suspended else {
          return .failure(.invalidRequest("a device below the hub is still running"))
        }
        if below.remoteWake { wanted = true }
      }
    }
    do throws(DriverError) {
      let arm = wanted && slot.configuration?.remoteWakeup == true
      if arm { try setRemoteWake(slot, true) }
      do throws(DriverError) {
        // The link is taken out of its light sleep states first: it goes
        // to U3 from U0, and nothing may move it while it is suspended.
        try pauseLinkPower(slot)
        for dci in slot.rings.keys.sorted() where !slot.halted.contains(dci) {
          try quiesce(slot, dci: dci)
        }
        try suspendLink(slot)
      } catch {
        // The device stays awake: take back what it was told.
        if arm, !dead, slots[id] != nil { try? setRemoteWake(slot, false) }
        if !dead, slots[id] != nil { resumeLinkPower(slot) }
        throw error
      }
      slot.suspended = true
      slot.remoteWake = arm
      return .success(arm)
    } catch { return .failure(error) }
  }

  /// Resumes a suspended device. Its hub, if any, must be running.
  public func resume(slot id: UInt8) -> Result<Void, DriverError> {
    guard let slot = slots[id] else { return .failure(.deviceRemoved) }
    guard !asleep else { return .failure(.invalidRequest("host controller is suspended")) }
    guard slot.suspended else { return .success(()) }
    do throws(DriverError) {
      if let parent = slot.parent {
        guard let hub = slots[parent] else { throw .deviceRemoved }
        guard !hub.suspended else {
          throw .invalidRequest("the hub above the device is suspended")
        }
        try wakeHubLink(hub, slot)
      } else {
        try wakeRootLink(slot)
      }
      try finishResume(slot)
      return .success(())
    } catch { return .failure(error) }
  }

  /// Stops an endpoint for suspend and cancels what was queued on it.
  private func quiesce(_ slot: Slot, dci: UInt8) throws(DriverError) {
    guard let ring = slot.rings[dci] else { return }
    // Asked before the endpoint stops: the controller reports the transfer
    // it stopped in, which takes that one off the queue, yet its dequeue
    // pointer stays on it and it would run again when the device wakes.
    let queued = !(slot.pending[dci] ?? []).isEmpty
    do throws(DriverError) {
      try run(
        TRB(
          type: TRBType.stopEndpoint,
          flags: UInt32(slot.id) << 24 | UInt32(dci) << 16 | 1 << 23))
    } catch {
      // Context State Error: the endpoint was not running, so there is
      // nothing to stop.
      guard case .hardware(19, _) = error else { throw error }
    }
    guard queued || slot.streams[dci]?.dirty.isEmpty == false else { return }
    try rewind(slot, dci: dci, ring)
  }

  /// Tells the device whether it may signal remote wakeup.
  private func setRemoteWake(_ slot: Slot, _ enabled: Bool) throws(DriverError) {
    if slot.speed.usesSuperSpeedEndpointCompanions {
      // USB 3.2 section 9.4.9: function suspend, per function, with the
      // remote-wake and low-power options in the high byte of wIndex.
      let options: UInt16 = enabled ? 0x0300 : 0
      for interface in slot.functions {
        let done = try control(
          slot: slot.id,
          UsbSetup(requestType: 0x01, request: 3, value: 0, index: options | UInt16(interface))
        ).get()
        // A function without remote wake refuses; the others still count.
        guard done.status == .completed || done.status == .stalled else {
          throw .hardware(0, "device failed a function suspend request")
        }
      }
    } else {
      // DEVICE_REMOTE_WAKEUP, set or cleared.
      try command(slot, UsbSetup(requestType: 0, request: enabled ? 3 : 1, value: 1, index: 0))
    }
  }

  private func suspendLink(_ slot: Slot) throws(DriverError) {
    guard let parent = slot.parent else {
      let register = portRegister(slot.rootPort)
      let value = try read32(register)
      guard value & 1 != 0 else { throw .deviceRemoved }
      try write32(register, value & Self.portPreserve | 1 << 16 | 3 << 5)
      try awaitRegister(register, mask: 0xf << 5, equals: 3 << 5, timeout: 100_000)
      return
    }
    guard let hub = slots[parent], let state = hub.hub, let port = slot.path.last else {
      throw .deviceRemoved
    }
    if state.superSpeed {
      // PORT_LINK_STATE, U3.
      try command(
        hub, UsbSetup(requestType: 0x23, request: 3, value: 5, index: 3 << 8 | UInt16(port)))
    } else {
      // PORT_SUSPEND.
      try command(hub, UsbSetup(requestType: 0x23, request: 3, value: 2, index: UInt16(port)))
    }
  }

  /// Brings a root port's link back to U0, whether the host or the device
  /// began the resume.
  func wakeRootLink(_ slot: Slot) throws(DriverError) {
    let register = portRegister(slot.rootPort)
    var value = try read32(register)
    guard value & 1 != 0 else { throw .deviceRemoved }
    let usb3 = slot.speed.usesSuperSpeedEndpointCompanions
    if value >> 5 & 0xf != 0 {
      if !usb3 {
        // USB 2: resume signalling lasts at least 20 ms (USB 2.0 section
        // 7.1.7.7), driven by the port from the Resume state.
        if value >> 5 & 0xf != 15 {
          try write32(register, value & Self.portPreserve | 1 << 16 | 15 << 5)
        }
        delay.wait(microseconds: 20_000)
        value = try read32(register)
      }
      try write32(register, value & Self.portPreserve | 1 << 16)
      try awaitRegister(register, mask: 0xf << 5, equals: 0, timeout: 100_000)
    }
    value = try read32(register)
    if value & 1 << 22 != 0 { try write32(register, value & Self.portPreserve | 1 << 22) }
  }

  /// Has the hub resume one of its ports, or finish a resume the device began.
  func wakeHubLink(_ hub: Slot, _ slot: Slot) throws(DriverError) {
    guard let state = hub.hub, let port = slot.path.last else { throw .deviceRemoved }
    if state.superSpeed {
      try command(hub, UsbSetup(requestType: 0x23, request: 3, value: 5, index: UInt16(port)))
    } else {
      try clearHubFeature(hub, port, 2)
    }
    var waited = 0
    while true {
      let (status, change) = try hubPortStatus(hub, port)
      guard status & 1 != 0 else { throw .deviceRemoved }
      if state.superSpeed ? status >> 5 & 0xf == 0 : status & 1 << 2 == 0 {
        // Acknowledge the completed resume, so it is not taken for a wakeup.
        if state.superSpeed {
          if change & 1 << 6 != 0 { try clearHubFeature(hub, port, 25) }
        } else if change & 1 << 2 != 0 {
          try clearHubFeature(hub, port, 18)
        }
        return
      }
      guard waited < 200_000 else { throw .deviceNotResponding }
      delay.wait(microseconds: 10_000)
      waited += 10_000
    }
  }

  /// The link is back: lets the device recover, then makes it an ordinary
  /// running device again.
  func finishResume(_ slot: Slot) throws(DriverError) {
    delay.wait(microseconds: 10_000)  // resume recovery, USB 2.0 section 7.1.7.7
    slot.suspended = false
    if slot.remoteWake {
      slot.remoteWake = false
      do throws(DriverError) {
        try setRemoteWake(slot, false)
      } catch {
        // A device that will not answer here is on its way out; its port
        // reports that. Only a failing controller is this call's failure.
        guard !dead else { throw error }
      }
    }
    if !dead { resumeLinkPower(slot) }
    // A hub's ports may have changed while nothing was listening.
    if slot.hub != nil { hubsToScan.insert(slot.id) }
  }

  // MARK: The controller

  /// Whether the controller is suspended.
  public var isAsleep: Bool { asleep }

  /// Puts the controller to sleep for system sleep (xHCI 1.2 section
  /// 4.23.2): suspends every device still running, deepest first, arms the
  /// wake sources `wake` allows, stops the controller and has it save its
  /// state. Until `resumeController`, every other operation is refused.
  public func suspendController(wake: UsbWakePolicy) -> Result<Void, DriverError> {
    guard !asleep else { return .success(()) }
    do throws(DriverError) {
      try takeEvents()
      var mine: [UInt8] = []
      // Deepest first: a hub is suspended after everything below it.
      let order = slots.values.sorted {
        $0.path.count != $1.path.count ? $0.path.count > $1.path.count : $0.id < $1.id
      }
      do throws(DriverError) {
        for slot in order where !slot.suspended {
          _ = try suspend(slot: slot.id, remoteWakeup: wake.remoteWakeup).get()
          mine.append(slot.id)
        }
      } catch {
        // Nothing sleeps half-way: wake what was suspended here.
        if !dead { for id in mine.reversed() { _ = resume(slot: id) } }
        throw error
      }
      for port in 1...UInt8(portCount) {
        let register = portRegister(port)
        let value = try read32(register)
        var armed: UInt32 = 0
        if wake.connection {
          // Wake on what can still happen to the port, and on over-current.
          armed = (value & 1 != 0 ? 1 << 26 : 1 << 25) | 1 << 27
        }
        try write32(register, value & (1 << 9 | 3 << 14) | armed)
      }
      let command = try read32(operational)
      try write32(operational, command & ~1)
      try awaitRegister(operational + 0x04, mask: 1, equals: 1)
      // What the controller reported up to the moment it stopped.
      try takeEvents()
      let interrupter = runtime + 0x20
      let notification = try read32(operational + 0x14)
      let configure = try read32(operational + 0x38)
      let moderation = try read32(interrupter + 0x04)
      try write32(operational, command & ~1 | 1 << 8)
      try awaitRegister(operational + 0x04, mask: 1 << 8, equals: 0)
      let lost = try read32(operational + 0x04) & 1 << 10 != 0
      saved = SavedRegisters(
        command: command, notification: notification, configure: configure,
        moderation: moderation, lost: lost)
      systemSuspended = mine
      asleep = true
      return .success(())
    } catch { return .failure(error) }
  }

  /// Stops the controller for good, for a driver that is leaving: it runs
  /// no schedule, raises no interrupt and masters no memory afterwards.
  /// Every later operation is refused; the next driver resets it.
  public func halt() -> Result<Void, DriverError> {
    guard !dead else { return .success(()) }
    do throws(DriverError) {
      let command = try read32(operational)
      try write32(operational, command & ~(1 | 1 << 2))
      try awaitRegister(operational + 0x04, mask: 1, equals: 1)
      dead = true
      return .success(())
    } catch {
      dead = true
      return .failure(error)
    }
  }

  /// Wakes the controller. When it kept its state, devices are where they
  /// were: the ones `suspendController` suspended are resumed, a device
  /// that woke the system is reported as `wokeUp`, and what was unplugged
  /// or plugged meanwhile is reported as usual. When the controller lost
  /// its state (it was powered down, or reports a restore error) every
  /// device is reported `detached` and the bus is enumerated again.
  public func resumeController() -> Result<[UsbBusEvent], DriverError> {
    guard asleep, let saved else { return .success([]) }
    var events: [UsbBusEvent] = []
    do throws(DriverError) {
      let status = operational + 0x04
      try awaitRegister(status, mask: 1 << 11, equals: 0)
      var kept = !saved.lost
      if kept {
        // Give back what the controller does not save for itself, then
        // have it restore the rest.
        try write32(operational, saved.command & ~1)
        try write32(operational + 0x14, saved.notification)
        try write32(operational + 0x38, saved.configure)
        try write64(operational + 0x30, dcbaa)
        try write32(runtime + 0x24, saved.moderation)
        try programInterrupter()
        try write32(operational, saved.command & ~1 | 1 << 9)
        try awaitRegister(status, mask: 1 << 9, equals: 0)
        if try read32(status) & 1 << 10 != 0 {
          try write32(status, 1 << 10)
          kept = false
        }
      }
      asleep = false
      self.saved = nil
      let mine = systemSuspended
      systemSuspended = []
      guard kept else {
        try restart(&events)
        return .success(events)
      }
      // The command ring is not part of the saved state.
      try startCommandRing()
      try write32(operational, saved.command | 1)
      try awaitRegister(status, mask: 1, equals: 0)
      for port in 1...UInt8(portCount) {
        let register = portRegister(port)
        let value = try read32(register)
        if value & 7 << 25 != 0 { try write32(register, value & (1 << 9 | 3 << 14)) }
        changedPorts.insert(port)
      }
      try takeEvents()
      // Ports first: what left is detached and what woke the system is
      // named before anything else is resumed.
      try settleBus(&events)
      // Shallowest first: a hub runs before anything below it.
      let order = mine.compactMap { slots[$0] }.sorted {
        $0.path.count != $1.path.count ? $0.path.count < $1.path.count : $0.id < $1.id
      }
      for slot in order where slot.suspended {
        if case .failure(let error) = resume(slot: slot.id) {
          // One device that will not come back does not keep the bus
          // down; its port reports what became of it.
          guard !dead, error == .deviceRemoved || error == .deviceNotResponding else {
            throw error
          }
        }
      }
      try settleBus(&events)
      return .success(events)
    } catch { return .failure(error) }
  }

  /// Starts the controller from nothing after it lost its state. Every
  /// device it had is reported gone; the next service finds them again.
  private func restart(_ events: inout [UsbBusEvent]) throws(DriverError) {
    let order = slots.values.sorted {
      $0.path.count != $1.path.count ? $0.path.count > $1.path.count : $0.id < $1.id
    }
    for slot in order {
      slots[slot.id] = nil
      for dci in slot.pending.keys.sorted() { try discard(slot, dci: dci, status: .deviceRemoved) }
      for ring in slot.rings.values { memory.release(ring.base, bytes: ProducerRing.bytes) }
      releaseStreams(slot)
      memory.release(slot.context, bytes: 4096)
      memory.release(slot.input, bytes: 4096)
      if slot.published { events.append(.detached(slot: slot.id)) }
    }
    rootSlots = [:]
    hubDownstreamPowerMilliamps = [:]
    refusedRootPorts = []
    hubsToScan = []
    resetsWanted = []
    controlRestarts = []
    changedPorts = []
    try start()
  }
}
