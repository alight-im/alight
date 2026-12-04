// A platform policy manager as UCSI 1.2 defines one, in Swift: the far side
// of the mailbox, with ports that things are plugged into. It keeps to the
// specification unless a test tells it to misbehave.

import Synchronization
import TarwinDeviceKit
import UsbTypeC

/// What is plugged into a simulated port.
public struct SimulatedPartner: Sendable {
  /// UCSI's partner type: 1 a host or charger, 2 a device, 3 and 4 powered
  /// cables, 5 a debug and 6 an audio accessory.
  public var type: UInt8 = 1
  public var usb = true
  /// The power operation mode the port settles in (3 is Power Delivery).
  public var powerMode: UInt8 = 3
  /// The port is the source of the connection.
  public var portIsSource = false
  public var sourceCapabilities: [UInt32] = []
  /// The request the sink made of the source's capabilities.
  public var request: UInt32 = 0
  public var modes: [(svid: UInt16, description: UInt32)] = []
  /// GET_CABLE_PROPERTY's five bytes.
  public var cable: [UInt8] = [0, 0, 0, 0, 0]
  public var rejectsSwaps = false
  public var charging: UInt8 = 1
  public init() {}
}

public struct SimulatedPort: Sendable {
  /// GET_CONNECTOR_CAPABILITY's two bytes: by default a dual-role port
  /// with USB 2, USB 3 and alternate modes that gives and takes power.
  public var capability: [UInt8] = [0xe4, 0x03]
  public var sourceCapabilities: [UInt32] = []
  public var modes: [(svid: UInt16, description: UInt32)] = []
  public var partner: SimulatedPartner?
  public var currentMode: UInt8?
  var changes: UInt16 = 0
  public init() {}
}

public final class SimulatedPolicyManager: UCSIMailbox, @unchecked Sendable {
  public struct Behaviour: Sendable {
    /// Commands complete when `step()` is called, not when written.
    public var deferred = false
    /// Steps a deferred command reports busy for before it completes.
    public var busySteps = 0
    /// Nothing written is answered.
    public var silent = false
    /// Commands (by number) that complete with an error, and the error
    /// information GET_ERROR_STATUS then gives.
    public var failing: [UInt8: UInt16] = [:]
    public var unsupported: Set<UInt8> = []
    /// The reset never completes.
    public var resetHangs = false
    public init() {}
  }

  struct State {
    var mailbox = [UInt8](repeating: 0, count: 48)
    var ports: [SimulatedPort]
    var features: UInt32
    var enabled: UInt16 = 0
    var indicated = 0
    var error: UInt16 = 0
    var pending: UInt64?
    var busyLeft = 0
    var notify = false
    var behaviour = Behaviour()
    var counts: [UInt8: Int] = [:]
    var refreshes = 0
    var written = 0
  }
  private let state: Mutex<State>

  public init(ports: [SimulatedPort], features: UInt32 = 0x3c, version: UInt16 = 0x0120) {
    var initial = State(ports: ports, features: features)
    initial.mailbox[0] = UInt8(version & 0xff)
    initial.mailbox[1] = UInt8(version >> 8)
    state = Mutex(initial)
  }

  public var behaviour: Behaviour {
    get { state.withLock { $0.behaviour } }
    set { state.withLock { $0.behaviour = newValue } }
  }

  /// How often the command numbered `command` was written.
  public func count(_ command: UCSI.Command) -> Int {
    state.withLock { $0.counts[command.rawValue] ?? 0 }
  }
  /// Commands written, of any kind.
  public var commands: Int { state.withLock { $0.written } }
  public var refreshes: Int { state.withLock { $0.refreshes } }
  public var notificationsEnabled: UInt16 { state.withLock { $0.enabled } }

  /// Whether the manager has notified since this was last asked: the
  /// platform then runs `Notify (device, 0x80)`.
  public func takeNotification() -> Bool {
    state.withLock { state in
      let pending = state.notify
      state.notify = false
      return pending
    }
  }

  // MARK: The mailbox, as memory and as the driver's transport

  public func read(offset: Int, count: Int) -> [UInt8]? {
    state.withLock { state in
      guard offset >= 0, count >= 0, offset + count <= state.mailbox.count else { return nil }
      return Array(state.mailbox[offset..<offset + count])
    }
  }

  public func write(offset: Int, _ bytes: [UInt8]) -> Bool {
    state.withLock { state in
      guard offset >= 0, offset + bytes.count <= state.mailbox.count else { return false }
      state.mailbox.replaceSubrange(offset..<offset + bytes.count, with: bytes)
      return true
    }
  }

  public func refresh() -> Result<Void, DriverError> {
    state.withLock { $0.refreshes += 1 }
    return .success(())
  }
  public func load(offset: Int, count: Int) -> Result<[UInt8], DriverError> {
    read(offset: offset, count: count).map { .success($0) } ?? .failure(.hardware(0, "range"))
  }
  public func store(offset: Int, _ bytes: [UInt8]) -> Result<Void, DriverError> {
    write(offset: offset, bytes) ? .success(()) : .failure(.hardware(0, "range"))
  }
  /// A command was written to CONTROL.
  public func commit() -> Result<Void, DriverError> {
    state.withLock { state in
      var control: UInt64 = 0
      for index in 0..<8 { control |= UInt64(state.mailbox[8 + index]) << (8 * index) }
      let command = UInt8(control & 0xff)
      state.counts[command, default: 0] += 1
      state.written += 1
      guard !state.behaviour.silent else { return }
      // Acknowledgements, resets and cancellations are never put off.
      if state.behaviour.deferred, ![0x01, 0x02, 0x04].contains(command) {
        state.pending = control
        state.busyLeft = state.behaviour.busySteps
        return
      }
      Self.execute(&state, control)
    }
    return .success(())
  }

  /// Lets a deferred command make progress: busy first, then complete.
  public func step() {
    state.withLock { state in
      guard let control = state.pending else { return }
      if state.busyLeft > 0 {
        state.busyLeft -= 1
        Self.setCCI(&state, UCSI.CCI.busy, notify: true)
        return
      }
      state.pending = nil
      Self.execute(&state, control)
    }
  }

  // MARK: What happens to the ports

  public func port(_ index: Int) -> SimulatedPort { state.withLock { $0.ports[index] } }

  /// Changes a port and raises `changes` on it.
  public func change(_ index: Int, _ changes: UInt16, _ body: (inout SimulatedPort) -> Void) {
    state.withLock { state in
      body(&state.ports[index])
      Self.raise(&state, index, changes)
    }
  }

  public func attach(_ index: Int, _ partner: SimulatedPartner) {
    change(index, UCSI.Change.connection | UCSI.Change.partner | UCSI.Change.negotiatedPower) {
      $0.partner = partner
      $0.currentMode = nil
    }
  }

  public func detach(_ index: Int) {
    change(index, UCSI.Change.connection) {
      $0.partner = nil
      $0.currentMode = nil
    }
  }

  private static func raise(_ state: inout State, _ index: Int, _ changes: UInt16) {
    state.ports[index].changes |= changes
    guard changes & state.enabled != 0 else { return }
    if state.indicated == 0 {
      state.indicated = index + 1
      // Asynchronous: only the connector field of CCI changes.
      let cci = littleEndian(state.mailbox, 4) & ~UInt32(0xfe) | UInt32(state.indicated) << 1
      store(&state, cci)
      state.notify = true
    }
  }

  private static func littleEndian(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
      | UInt32(bytes[at + 3]) << 24
  }
  private static func store(_ state: inout State, _ cci: UInt32) {
    for index in 0..<4 { state.mailbox[4 + index] = UInt8(truncatingIfNeeded: cci >> (8 * index)) }
  }
  private static func setCCI(_ state: inout State, _ bits: UInt32, notify: Bool) {
    store(&state, bits | UInt32(state.indicated) << 1)
    if notify, state.enabled & UCSI.Change.commandCompleted != 0 { state.notify = true }
  }

  private static func complete(_ state: inout State, _ data: [UInt8]) {
    for index in 0..<16 { state.mailbox[16 + index] = index < data.count ? data[index] : 0 }
    setCCI(&state, UCSI.CCI.commandCompleted | UInt32(data.count) << 8, notify: true)
  }
  private static func refuse(_ state: inout State, _ error: UInt16) {
    state.error = error
    setCCI(&state, UCSI.CCI.commandCompleted | UCSI.CCI.error, notify: true)
  }

  private static func words(_ values: [UInt32]) -> [UInt8] {
    values.flatMap { value in (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
  }

  private static func execute(_ state: inout State, _ control: UInt64) {
    let command = UInt8(control & 0xff)
    func bits(_ low: UInt64, _ count: UInt64) -> Int { Int((control >> low) & ((1 << count) - 1)) }
    if state.behaviour.unsupported.contains(command) {
      setCCI(&state, UCSI.CCI.commandCompleted | UCSI.CCI.notSupported, notify: true)
      return
    }
    if let error = state.behaviour.failing[command] {
      refuse(&state, error)
      return
    }
    /// The port a command names, or nil after refusing the command.
    func named(_ low: UInt64 = 16) -> Int? {
      let connector = bits(low, 7)
      guard connector >= 1, connector <= state.ports.count else {
        refuse(&state, 1 << 1)
        return nil
      }
      return connector - 1
    }
    switch command {
    case 0x01:
      guard !state.behaviour.resetHangs else { return }
      state.enabled = 0
      state.indicated = 0
      state.pending = nil
      // Everything about each port is news to whoever asks next.
      store(&state, UCSI.CCI.resetCompleted)
    case 0x02:
      state.pending = nil
      setCCI(&state, UCSI.CCI.commandCompleted | UCSI.CCI.cancelCompleted, notify: true)
    case 0x04:
      if bits(16, 1) != 0, state.indicated != 0 {
        state.ports[state.indicated - 1].changes = 0
        state.indicated = 0
        // The next port with something to say is named in turn.
        if let next = state.ports.firstIndex(where: { $0.changes & state.enabled != 0 }) {
          state.indicated = next + 1
        }
      }
      setCCI(&state, UCSI.CCI.acknowledged, notify: true)
    case 0x05:
      state.enabled = UInt16(bits(16, 16))
      if state.indicated == 0,
        let next = state.ports.firstIndex(where: { $0.changes & state.enabled != 0 })
      {
        state.indicated = next + 1
      }
      complete(&state, [])
    case 0x06:
      // PD and Type-C current, fed from the wall.
      var data = words([0x0000_0144])
      data.append(UInt8(state.ports.count))
      data += [
        UInt8(state.features & 0xff), UInt8((state.features >> 8) & 0xff),
        UInt8((state.features >> 16) & 0xff),
      ]
      data.append(UInt8(state.ports.reduce(0) { max($0, $1.modes.count) }))
      data += [0, 0x20, 0x01, 0x00, 0x03, 0x20, 0x01]
      complete(&state, data)
    case 0x07:
      guard let port = named() else { return }
      complete(&state, state.ports[port].capability)
    case 0x09, 0x0b:
      guard let port = named() else { return }
      guard var partner = state.ports[port].partner else {
        refuse(&state, 1 << 3)
        return
      }
      guard !partner.rejectsSwaps else {
        refuse(&state, 1 << 9)
        return
      }
      let role = bits(23, 2)
      if command == 0x09 {
        // The port becomes the host exactly when the partner is the device.
        let type: UInt8 = role == 1 ? 2 : 1
        if partner.type != type {
          partner.type = type
          state.ports[port].partner = partner
          raise(&state, port, UCSI.Change.partner)
        }
      } else if partner.portIsSource != (role == 1) {
        partner.portIsSource = role == 1
        state.ports[port].partner = partner
        raise(&state, port, UCSI.Change.powerDirection | UCSI.Change.negotiatedPower)
      }
      complete(&state, [])
    case 0x0c:
      guard let port = named(24) else { return }
      let recipient = bits(16, 3)
      let offset = bits(32, 8)
      let wanted = bits(40, 2) + 1
      let modes = recipient == 0 ? state.ports[port].modes : state.ports[port].partner?.modes ?? []
      var data: [UInt8] = []
      for mode in modes.dropFirst(offset).prefix(min(wanted, 2)) {
        data += [UInt8(mode.svid & 0xff), UInt8(mode.svid >> 8)] + words([mode.description])
      }
      complete(&state, data)
    case 0x0e:
      guard let port = named() else { return }
      complete(&state, [state.ports[port].currentMode ?? 0xff])
    case 0x0f:
      guard let port = named() else { return }
      let index = bits(24, 8)
      guard state.ports[port].partner != nil, index < state.ports[port].modes.count else {
        refuse(&state, 1 << 2)
        return
      }
      state.ports[port].currentMode = bits(23, 1) != 0 ? UInt8(index) : nil
      raise(&state, port, UCSI.Change.alternateModes)
      complete(&state, [])
    case 0x10:
      guard let port = named() else { return }
      let ofPartner = bits(23, 1) != 0
      let offset = bits(24, 8)
      let wanted = bits(32, 2) + 1
      let objects =
        ofPartner
        ? state.ports[port].partner?.sourceCapabilities ?? []
        : state.ports[port].sourceCapabilities
      complete(&state, words(Array(objects.dropFirst(offset).prefix(wanted))))
    case 0x11:
      guard let port = named() else { return }
      guard let partner = state.ports[port].partner else {
        refuse(&state, 1 << 3)
        return
      }
      complete(&state, partner.cable)
    case 0x12:
      guard let port = named() else { return }
      let held = state.ports[port]
      var data = [UInt8(held.changes & 0xff), UInt8(held.changes >> 8)]
      var flags: UInt16 = 0
      var request: UInt32 = 0
      var last: UInt8 = 0
      if let partner = held.partner {
        flags = UInt16(partner.powerMode & 0x07) | 0x08 | (partner.portIsSource ? 0x10 : 0)
        flags |= (partner.usb ? 0x20 : 0) | (partner.modes.isEmpty ? 0 : 0x40)
        flags |= UInt16(partner.type & 0x07) << 13
        request = partner.request
        last = partner.portIsSource ? 0 : partner.charging & 0x03
      }
      data += [UInt8(flags & 0xff), UInt8(flags >> 8)] + words([request]) + [last]
      complete(&state, data)
    case 0x03:
      guard let port = named() else { return }
      state.ports[port].currentMode = nil
      raise(&state, port, UCSI.Change.resetCompleted)
      complete(&state, [])
    case 0x13:
      let error = state.error
      state.error = 0
      complete(&state, [UInt8(error & 0xff), UInt8(error >> 8)] + [UInt8](repeating: 0, count: 14))
    default:
      refuse(&state, 1 << 0)
    }
  }
}
