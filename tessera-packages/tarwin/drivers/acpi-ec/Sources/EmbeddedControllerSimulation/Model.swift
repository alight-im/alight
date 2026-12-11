// A Swift model of an ACPI embedded controller at the level of its two
// ports (DeviceKit.md section 20.3): the status bits, the five commands, a
// 256-byte address space and an event queue, with the time the controller
// takes to pick a byte up. It is also the oracle: `findings` records what a
// real controller would have answered with silence or with a wrong byte (a
// byte written while the last one was still waiting, an answer read that
// was never given, a command it does not have).

import EmbeddedController
import Synchronization
import TarwinDeviceKit

/// One device behind a simulated EC-based SMBus host controller. The model
/// is deliberately at the protocol boundary rather than a wire model: what
/// the host would return for each command, whether the address acknowledges,
/// and whether packet error checking is accepted.
public struct SimulatedSMBusDevice: Sendable {
  public var present = true
  public var supportsPEC = false
  public var bytes: [UInt8: UInt8] = [:]
  public var words: [UInt8: UInt16] = [:]
  public var blocks: [UInt8: [UInt8]] = [:]
  /// Bytes the next Receive Byte transactions answer, oldest first.
  public var receive: [UInt8] = []
  /// Process-call answers by command. The input word or block is not part of
  /// the key: these model device registers whose process function is fixed.
  public var processWords: [UInt8: UInt16] = [:]
  public var processBlocks: [UInt8: [UInt8]] = [:]
  /// Bytes accepted by Send Byte and every block written, in order.
  public private(set) var sentBytes: [UInt8] = []
  public private(set) var writtenBlocks: [(command: UInt8, bytes: [UInt8])] = []

  public init() {}

  mutating func transact(
    protocol protocolValue: UInt8, command: UInt8, data: [UInt8]
  ) -> (status: UInt8, output: [UInt8]) {
    guard present else { return (ECSMBusStatus.addressNotAcknowledged, []) }
    if protocolValue & 0x80 != 0, !supportsPEC {
      return (ECSMBusStatus.unsupportedProtocol, [])
    }
    switch protocolValue & 0x7f {
    case 0x02, 0x03:
      return (ECSMBusStatus.ok, [])
    case 0x04:
      sentBytes.append(command)
      return (ECSMBusStatus.ok, [])
    case 0x05:
      guard !receive.isEmpty else { return (ECSMBusStatus.deviceError, []) }
      return (ECSMBusStatus.ok, [receive.removeFirst()])
    case 0x06:
      guard let byte = data.first else { return (ECSMBusStatus.deviceError, []) }
      bytes[command] = byte
      return (ECSMBusStatus.ok, [])
    case 0x07:
      guard let byte = bytes[command] else { return (ECSMBusStatus.deviceError, []) }
      return (ECSMBusStatus.ok, [byte])
    case 0x08:
      guard data.count >= 2 else { return (ECSMBusStatus.deviceError, []) }
      words[command] = UInt16(data[0]) | UInt16(data[1]) << 8
      return (ECSMBusStatus.ok, [])
    case 0x09:
      guard let word = words[command] else { return (ECSMBusStatus.deviceError, []) }
      return (ECSMBusStatus.ok, [UInt8(truncatingIfNeeded: word), UInt8(word >> 8)])
    case 0x0a:
      blocks[command] = data
      writtenBlocks.append((command, data))
      return (ECSMBusStatus.ok, [])
    case 0x0b:
      guard let block = blocks[command] else {
        return (ECSMBusStatus.deviceError, [])
      }
      return (ECSMBusStatus.ok, block)
    case 0x0c:
      guard let word = processWords[command] else { return (ECSMBusStatus.deviceError, []) }
      return (ECSMBusStatus.ok, [UInt8(truncatingIfNeeded: word), UInt8(word >> 8)])
    case 0x0d:
      guard let block = processBlocks[command], !block.isEmpty, block.count <= 31 else {
        return (ECSMBusStatus.deviceError, [])
      }
      return (ECSMBusStatus.ok, block)
    default:
      return (ECSMBusStatus.unsupportedProtocol, [])
    }
  }
}

struct PendingSMBusTransaction: Sendable {
  var protocolValue: UInt8
  var completeAt: UInt64
  var slave: UInt8
  var command: UInt8
  var input: [UInt8]
}

struct SimulatedSMBusHost: Sendable {
  var query: UInt8
  var latency: UInt64 = 0
  var devices: [UInt8: SimulatedSMBusDevice] = [:]
  var pending: PendingSMBusTransaction?
}

public final class SimulatedEmbeddedController: ECPortBackend, ECDelay, ECSMBusClock {
  /// Ways the model can stop telling the truth.
  public enum Tamper: Equatable, Sendable {
    /// Nothing answers at the ports: they read as all ones.
    case absent
    /// The input buffer never empties.
    case inputStuck
    /// Commands are taken and never answered.
    case mute
    /// Burst mode is not acknowledged.
    case noBurst
    /// An event is claimed for ever and none is ever named.
    case phantomEvent
    /// Every port access fails as on a revoked slot.
    case removed
  }

  enum Expecting { case nothing, readAddress, writeAddress, writeData(UInt8) }

  struct State {
    var memory = [UInt8](repeating: 0, count: 256)
    var output: UInt8?
    /// The byte the host wrote and the controller has not picked up yet.
    var input: (command: Bool, byte: UInt8)?
    var readyAt: UInt64 = 0
    var expecting = Expecting.nothing
    var burst = false
    var events: [UInt8] = []
    var now: UInt64 = 0
    var latency: UInt64 = 0
    var tamper: Tamper?
    var findings: [String] = []
    var accesses = 0
    var edges = 0
    var writes: [(offset: UInt8, value: UInt8)] = []
    /// Every byte the controller's answers were given garbage for.
    var garbage: UInt64?
    /// EC-based SMBus host controllers by the offset of their register
    /// block. The model's EC firmware runs a transaction as soon as the
    /// protocol register is written and clears the register on completion.
    var smbusHosts: [UInt8: SimulatedSMBusHost] = [:]

    /// Events claimed that will have gone by the time they are asked for.
    var withdrawn = 0

    var eventClaimed: Bool { tamper == .phantomEvent || !events.isEmpty || withdrawn > 0 }

    /// Lets the controller pick up what waits, when its time has come.
    mutating func settle() {
      guard let waiting = input, now >= readyAt, tamper != .inputStuck else { return }
      input = nil
      if waiting.command { command(waiting.byte) } else { data(waiting.byte) }
    }

    mutating func give(_ byte: UInt8) {
      guard tamper != .mute else { return }
      if output != nil { findings.append("an answer was overwritten before it was read") }
      if let seed = garbage {
        let next = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        garbage = next
        output = UInt8(truncatingIfNeeded: next >> 33)
      } else {
        output = byte
      }
    }

    mutating func command(_ code: UInt8) {
      if case .nothing = expecting {} else {
        findings.append("command \(code) sent in the middle of another")
      }
      expecting = .nothing
      switch code {
      case 0x80: expecting = .readAddress
      case 0x81: expecting = .writeAddress
      case 0x82:
        if tamper != .noBurst {
          burst = true
          give(0x90)
        }
      case 0x83:
        if !burst { findings.append("burst mode left without being entered") }
        burst = false
      case 0x84:
        if events.isEmpty, withdrawn > 0 { withdrawn -= 1 }
        give(events.isEmpty ? 0 : events.removeFirst())
      default: findings.append("command \(code) does not exist")
      }
    }

    /// Completes a pending SMBus transaction with the input captured when
    /// it started. Completion clears the protocol register, updates status
    /// and output registers, and raises the host's query.
    mutating func completeSMBus(base: UInt8, pending: PendingSMBusTransaction) {
      guard var host = smbusHosts[base] else { return }
      let start = Int(base)
      let statusAt = start + 1
      let dataAt = start + 4
      let countAt = start + 0x24
      let answer: (status: UInt8, output: [UInt8])
      if var device = host.devices[pending.slave] {
        answer = device.transact(
          protocol: pending.protocolValue, command: pending.command, data: pending.input)
        host.devices[pending.slave] = device
      } else {
        answer = (ECSMBusStatus.addressNotAcknowledged, [])
      }

      let alarms = memory[statusAt] & 0x40
      memory[statusAt] = alarms | answer.status | (answer.status == ECSMBusStatus.ok ? 0x80 : 0)
      if answer.status == ECSMBusStatus.ok {
        for (index, byte) in answer.output.prefix(32).enumerated() { memory[dataAt + index] = byte }
        let protocolNumber = pending.protocolValue & 0x7f
        if protocolNumber == 0x0b || protocolNumber == 0x0d {
          memory[countAt] = UInt8(min(answer.output.count, 32))
        }
      }
      memory[start] = 0
      host.pending = nil
      smbusHosts[base] = host
      events.append(host.query)
      edges += 1
    }

    /// Runs host transactions whose completion time virtual time has
    /// reached. Completion is caused by time, not by a host polling read.
    mutating func settleSMBus() {
      for base in smbusHosts.keys.sorted() {
        guard let pending = smbusHosts[base]?.pending, now >= pending.completeAt else { continue }
        completeSMBus(base: base, pending: pending)
      }
    }

    /// Starts the SMBus transaction a write of `protocolValue` to the host
    /// at `base` requested. The host model can complete it immediately or
    /// after its configured latency.
    mutating func startSMBus(base: UInt8, protocol protocolValue: UInt8) {
      guard var host = smbusHosts[base] else { return }
      if host.pending != nil {
        findings.append("SMBus command started while another was running")
        return
      }
      let start = Int(base)
      let statusAt = start + 1
      let addressAt = start + 2
      let commandAt = start + 3
      let dataAt = start + 4
      let countAt = start + 0x24
      // A new command clears completion and status state but never an
      // unserviced alarm.
      memory[statusAt] &= 0x40

      let protocolNumber = protocolValue & 0x7f
      var length = 0
      switch protocolNumber {
      case 0x06: length = 1
      case 0x08, 0x0c: length = 2
      case 0x0a, 0x0d: length = Int(memory[countAt] & 0x1f)
      default: break
      }
      let input = length > 0 ? Array(memory[dataAt..<dataAt + length]) : []
      let pending = PendingSMBusTransaction(
        protocolValue: protocolValue, completeAt: now + host.latency,
        slave: memory[addressAt] >> 1, command: memory[commandAt], input: input)
      if host.latency == 0 {
        completeSMBus(base: base, pending: pending)
      } else {
        host.pending = pending
        smbusHosts[base] = host
      }
    }

    mutating func data(_ byte: UInt8) {
      switch expecting {
      case .nothing: findings.append("data byte \(byte) sent with no command to take it")
      case .readAddress:
        expecting = .nothing
        give(memory[Int(byte)])
      case .writeAddress: expecting = .writeData(byte)
      case .writeData(let address):
        expecting = .nothing
        memory[Int(address)] = byte
        writes.append((address, byte))
        let index = Int(address)
        if let base = smbusHosts.keys.first(where: {
          let start = Int($0)
          return index >= start && index < start + 0x28
        }), index == Int(base), byte != 0 {
          startSMBus(base: base, protocol: byte)
        }
      }
    }
  }
  private let state: Mutex<State>

  public init(latencyMicroseconds: UInt64 = 0) {
    var initial = State()
    initial.latency = latencyMicroseconds
    state = Mutex(initial)
  }

  // MARK: The test's side

  /// What a real controller would not have forgiven, oldest first.
  public var findings: [String] { state.withLock { $0.findings } }
  /// Port accesses so far.
  public var accesses: Int { state.withLock { $0.accesses } }
  /// Virtual microseconds waited so far.
  public var now: UInt64 { state.withLock { $0.now } }
  /// Times the event line was pulled.
  public var edges: Int { state.withLock { $0.edges } }
  /// Whether the controller claims an event: the level of its line.
  public var lineAsserted: Bool { state.withLock { $0.eventClaimed } }
  public var inBurst: Bool { state.withLock { $0.burst } }
  /// Events raised and not yet asked for.
  public var pendingEvents: [UInt8] { state.withLock { $0.events } }
  /// Every byte the host stored, in order.
  public var writes: [(offset: UInt8, value: UInt8)] { state.withLock { $0.writes } }

  public subscript(offset: UInt8) -> UInt8 {
    get { state.withLock { $0.memory[Int(offset)] } }
    set { state.withLock { $0.memory[Int(offset)] = newValue } }
  }

  /// Gives the controller's firmware an SMBus host register block at
  /// `offset` whose completion and alarm events use `query`. The block is
  /// forty bytes (`SMB_PRTCL` through `SMB_ALRM_DATA[1]`).
  public func attachSMBusHost(offset: UInt8, query: UInt8, latencyMicroseconds: UInt64 = 0) {
    precondition(query != 0)
    precondition(Int(offset) + 0x27 < 256)
    state.withLock {
      $0.smbusHosts[offset] = SimulatedSMBusHost(query: query, latency: latencyMicroseconds)
    }
  }

  public func detachSMBusHost(offset: UInt8) {
    state.withLock { $0.smbusHosts[offset] = nil }
  }

  /// Installs or replaces the device answering at `address` behind the
  /// host whose registers begin at `offset`.
  public func setSMBusDevice(
    _ device: SimulatedSMBusDevice, address: UInt8, host offset: UInt8
  ) {
    precondition(address < 0x80)
    state.withLock { $0.smbusHosts[offset]?.devices[address] = device }
  }

  public func smbusDevice(address: UInt8, host offset: UInt8) -> SimulatedSMBusDevice? {
    state.withLock { $0.smbusHosts[offset]?.devices[address] }
  }

  /// Raises an SMBus alarm on the host at `offset`: the host claims the
  /// alarm bit, records the unshifted device address and the two data bytes
  /// in the order the alarm message carries them, and raises the host's query.
  public func raiseSMBusAlarm(host offset: UInt8, address: UInt8, data: ECSMBusAlarmData) {
    precondition(address < 0x80)
    state.withLock { state in
      guard let host = state.smbusHosts[offset] else { return }
      let start = Int(offset)
      state.memory[start + 1] |= 0x40
      state.memory[start + 0x25] = address << 1
      state.memory[start + 0x26] = data.first
      state.memory[start + 0x27] = data.second
      state.events.append(host.query)
      state.edges += 1
    }
  }

  /// The controller raises event `number` (1 to 255) and pulls its line.
  public func raise(_ number: UInt8) {
    precondition(number != 0)
    state.withLock {
      $0.events.append(number)
      $0.edges += 1
    }
  }

  /// The controller pulls its line for an event that will have gone by the
  /// time it is asked which.
  public func raiseAndWithdraw() {
    state.withLock {
      $0.withdrawn += 1
      $0.edges += 1
    }
  }

  public func tamper(_ tamper: Tamper?) { state.withLock { $0.tamper = tamper } }
  /// From now on every answer is an arbitrary byte.
  public func answerGarbage(seed: UInt64?) { state.withLock { $0.garbage = seed } }
  public func setLatency(microseconds: UInt64) { state.withLock { $0.latency = microseconds } }

  /// Firmware's doing before the driver: burst mode left on, an answer left
  /// unread.
  public func leave(burst: Bool, unread: UInt8?) {
    state.withLock {
      $0.burst = burst
      $0.output = unread
    }
  }

  // MARK: The driver's side

  public func wait(microseconds: UInt64) {
    state.withLock {
      $0.now += microseconds
      $0.settleSMBus()
    }
  }
  public func microseconds() -> UInt64 { now }

  public func load8(port: UInt16) -> Result<UInt8, DriverError> {
    state.withLock { state in
      state.accesses += 1
      switch state.tamper {
      case .removed: return .failure(.deviceRemoved)
      case .absent: return .success(0xff)
      default: break
      }
      state.settle()
      switch port {
      case 0x66:
        var status: UInt8 = 0
        if state.output != nil { status |= 0x01 }
        if state.input != nil { status |= 0x02 }
        if state.burst { status |= 0x10 }
        if state.eventClaimed { status |= 0x20 }
        return .success(status)
      case 0x62:
        guard let byte = state.output else {
          state.findings.append("an answer was read that was never given")
          return .success(0)
        }
        state.output = nil
        return .success(byte)
      default:
        state.findings.append("port \(port) is not the controller's")
        return .success(0xff)
      }
    }
  }

  public func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
    state.withLock { state in
      state.accesses += 1
      switch state.tamper {
      case .removed: return .failure(.deviceRemoved)
      case .absent: return .success(())
      default: break
      }
      state.settle()
      guard port == 0x62 || port == 0x66 else {
        state.findings.append("port \(port) is not the controller's")
        return .success(())
      }
      if state.input != nil {
        state.findings.append("byte \(value) written while the last one was still waiting")
        return .success(())
      }
      state.input = (port == 0x66, value)
      state.readyAt = state.now + state.latency
      state.settle()
      return .success(())
    }
  }
}
