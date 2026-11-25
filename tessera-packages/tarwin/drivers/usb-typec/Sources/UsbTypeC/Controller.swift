// The operating system's side of UCSI: one command at a time through the
// mailbox, each acknowledged, with the controller's notifications and the
// driver's own deadlines as the only things that move it.

import ACPIPowerDevices
import Synchronization
import TarwinDeviceKit

/// How long the controller is given, and how much is read from it.
public struct UCSILimits: Sendable {
  /// For a command to complete, to say it is busy, or to be acknowledged.
  public var commandNanoseconds: UInt64 = 1_000_000_000
  /// For a command the controller said it is busy with.
  public var busyNanoseconds: UInt64 = 5_000_000_000
  public var resetNanoseconds: UInt64 = 2_000_000_000
  /// A reset is not notified: this is how often its completion is looked
  /// for.
  public var resetPollNanoseconds: UInt64 = 20_000_000
  /// Resets in a row that may fail before the controller is given up on.
  public var resetAttempts = 3
  /// The most source capabilities and alternate modes read of one partner.
  public var powerObjects = 16
  public var alternateModes = 16
  /// Mailbox reads one notification or deadline may cause before the driver
  /// yields to its process.
  public var roundsPerEvent = 64
  public init() {}
}

/// What the driver's process gives the controller's driver.
public protocol UsbTypeCEnvironment: Sendable {
  /// The mailbox of the controller behind `slot`.
  func mailbox(_ slot: DeviceSlotHandle) -> Result<any UCSIMailbox, DriverError>
  /// The monotonic time.
  func timestampNanoseconds() -> UInt64
  /// A port's reading changed: wake the service that reads it.
  func signalChange(_ slot: DeviceSlotHandle)
  /// Has the driver's `deadlinePassed()` called at or after `nanoseconds`
  /// of the monotonic time, once, replacing any earlier deadline; nil
  /// cancels.
  func setDeadline(_ slot: DeviceSlotHandle, nanoseconds: UInt64?)
}

/// A first-in first-out list that does not move its elements to take one.
struct Line<Element> {
  private var elements: [Element] = []
  private var head = 0
  var isEmpty: Bool { head == elements.count }
  var count: Int { elements.count - head }
  mutating func append(_ element: Element) { elements.append(element) }
  mutating func take() -> Element? {
    guard head < elements.count else { return nil }
    let element = elements[head]
    head += 1
    if head == elements.count {
      elements.removeAll(keepingCapacity: true)
      head = 0
    } else if head >= 64, head * 2 >= elements.count {
      elements.removeFirst(head)
      head = 0
    }
    return element
  }
  mutating func removeAll() {
    elements.removeAll(keepingCapacity: true)
    head = 0
  }
}

/// One UCSI controller and its ports: the `UsbTypeC` family's endpoint.
public final class UCSIController: UsbTypeCEndpoint {
  enum Phase: Equatable { case starting, running, suspended, stopped, removed, failed }

  enum Kind: Equatable {
    case enable(final: Bool)
    case capability
    case connectorCapability(Int)
    case status(Int)
    case powerObjects(Int, serial: UInt64, offset: Int)
    case cable(Int, serial: UInt64)
    case modes(Int, serial: UInt64, recipient: UCSI.Recipient, offset: Int)
    case currentMode(Int, serial: UInt64)
    case request(Int, id: UInt64)
    case errorStatus
  }

  struct Operation {
    var control: UInt64
    var kind: Kind
  }

  struct Completion {
    var error: Bool
    var unsupported: Bool
    var cancelled: Bool
    var data: [UInt8]
  }

  enum Failure: Error { case unsupported, refused(UInt16), timedOut }

  enum Stage {
    case reset
    case sent
    case acknowledging(Completion)
  }

  struct Flight {
    var operation: Operation?
    var stage: Stage
    var deadline: UInt64
    var busy = false
    var cancelling = false
    /// The acknowledgement also acknowledges the connector's change.
    var acknowledgesChange = false
  }

  enum Step { case portModes, powerObjects, cable, partnerModes, currentMode }

  struct Port {
    var reading = UsbTypeCPort()
    var generation: UInt64 = 0
    var timestamp: UInt64 = 0
    /// The connection being read, and what is still to read of it.
    var draft: UsbTypeCConnection?
    var request: UInt32 = 0
    var steps: [Step] = []
    /// Tells the answers of this reading from those of one abandoned.
    var serial: UInt64 = 0
    var statusQueued = false
    var changeSeen = false
    var modesRead = false
    /// Something of the reading other than its connection changed.
    var dirty = false
  }

  struct State {
    var phase = Phase.starting
    var version: UInt16 = 0
    var features = UCSI.Features()
    var ports: [Port] = []
    var line = Line<Operation>()
    /// Goes before the line: the error status of a command that failed.
    var urgent: Operation?
    var failed: Operation?
    var flight: Flight?
    var wantsReset = false
    var resets = 0
    var nextRequest: UInt64 = 1
    var reason = ""

    var pumping = false
    var notified = false
    var poll = false
    var signal = false
    var armed: UInt64?

    var commands: UInt64 = 0
    var notifications: UInt64 = 0
    var recoveries: UInt64 = 0
  }

  private let mailbox: any UCSIMailbox
  private let environment: any UsbTypeCEnvironment
  private let slot: DeviceSlotHandle
  private let log: any DriverLog
  private let limits: UCSILimits
  private let state = Mutex(State())

  init(
    mailbox: any UCSIMailbox, environment: any UsbTypeCEnvironment, slot: DeviceSlotHandle,
    log: any DriverLog, limits: UCSILimits
  ) {
    self.mailbox = mailbox
    self.environment = environment
    self.slot = slot
    self.log = log
    self.limits = limits
  }

  // MARK: The family

  private static func refusal(_ phase: Phase) -> DriverError? {
    switch phase {
    case .stopped, .removed: .deviceRemoved
    default: nil
    }
  }

  public func portCount() -> Result<Int, DriverError> {
    state.withLock { state in
      Self.refusal(state.phase).map { .failure($0) } ?? .success(state.ports.count)
    }
  }

  public func reading(port: Int) -> Result<Sampled<UsbTypeCPort>, DriverError> {
    state.withLock { state in
      if let error = Self.refusal(state.phase) { return .failure(error) }
      guard state.ports.indices.contains(port) else {
        return .failure(.invalidRequest("the controller has no port \(port)"))
      }
      let held = state.ports[port]
      return .success(
        Sampled(
          reading: held.reading, generation: held.generation,
          timestampNanoseconds: held.timestamp))
    }
  }

  public func refresh(port: Int) -> Result<Void, DriverError> {
    let result = state.withLock { state -> Result<Void, DriverError> in
      switch state.phase {
      case .stopped, .removed: return .failure(.deviceRemoved)
      case .suspended: return .failure(.invalidRequest("the controller is suspended"))
      case .failed:
        // Asking is the way to try a controller again.
        state.phase = .starting
        state.resets = 0
        state.wantsReset = true
        state.poll = true
        return .success(())
      case .starting: return .success(())
      case .running:
        guard state.ports.indices.contains(port) else {
          return .failure(.invalidRequest("the controller has no port \(port)"))
        }
        Self.queueStatus(&state, port)
        state.poll = true
        return .success(())
      }
    }
    pump()
    return result
  }

  public func request(_ request: UsbTypeCRequest, port: Int) -> Result<UInt64, DriverError> {
    let result = state.withLock { state -> Result<UInt64, DriverError> in
      switch state.phase {
      case .stopped, .removed: return .failure(.deviceRemoved)
      case .suspended: return .failure(.invalidRequest("the controller is suspended"))
      case .starting, .failed: return .failure(.deviceNotResponding)
      case .running: break
      }
      guard state.ports.indices.contains(port) else {
        return .failure(.invalidRequest("the controller has no port \(port)"))
      }
      let held = state.ports[port].reading
      if held.lastRequest?.outcome == .pending {
        return .failure(.invalidRequest("the port's last request has not ended"))
      }
      guard let capabilities = held.capabilities, let connection = held.connection,
        connection.connected
      else { return .failure(.invalidRequest("nothing is connected to the port")) }
      let connector = port + 1
      let control: UInt64
      switch request {
      case .dataRole(let role):
        guard capabilities.dualRole else {
          return .failure(.unsupported("the port has one data role"))
        }
        control = UCSI.dataRole(connector, role)
      case .powerRole(let role):
        guard capabilities.providesPower, capabilities.consumesPower else {
          return .failure(.unsupported("the port has one power role"))
        }
        control = UCSI.powerRole(connector, role)
      case .enterMode(let index, let configuration):
        guard state.features.contains(.alternateModeOverride) else {
          return .failure(.unsupported("the controller chooses alternate modes itself"))
        }
        guard held.modes.indices.contains(index) else {
          return .failure(.invalidRequest("the port has no alternate mode \(index)"))
        }
        control = UCSI.newMode(connector, enter: true, index: index, configuration: configuration)
      case .exitMode(let index):
        guard state.features.contains(.alternateModeOverride) else {
          return .failure(.unsupported("the controller chooses alternate modes itself"))
        }
        guard held.modes.indices.contains(index) else {
          return .failure(.invalidRequest("the port has no alternate mode \(index)"))
        }
        control = UCSI.newMode(connector, enter: false, index: index, configuration: 0)
      case .reset(let hard):
        control = UCSI.connectorReset(connector, hard: hard)
      }
      let id = state.nextRequest
      state.nextRequest += 1
      state.ports[port].reading.lastRequest = UsbTypeCRequestRecord(
        id: id, request: request, outcome: .pending)
      state.ports[port].generation += 1
      state.signal = true
      state.line.append(Operation(control: control, kind: .request(port, id: id)))
      state.poll = true
      return .success(id)
    }
    pump()
    return result
  }

  // MARK: What moves the controller

  func start() {
    state.withLock { state in
      state.phase = .starting
      state.wantsReset = true
      state.poll = true
    }
    pump()
  }

  /// Firmware notified the device: CCI changed.
  func notified() {
    state.withLock { state in
      state.notifications += 1
      state.notified = true
    }
    pump()
  }

  func deadlinePassed() {
    // A deadline is called once: whatever is still waited for is set again.
    state.withLock {
      $0.poll = true
      $0.armed = nil
    }
    pump()
  }

  func suspend() -> Result<Void, DriverError> {
    let result = state.withLock { state -> Result<Void, DriverError> in
      switch state.phase {
      case .starting, .running, .failed:
        Self.abandon(&state)
        state.phase = .suspended
        return .success(())
      default: return .failure(.invalidRequest("the controller is not running"))
      }
    }
    pump()
    return result
  }

  /// Back from sleep, where the controller may have lost what it was told
  /// and anything may have been plugged in: it is brought up again.
  func resume() -> Result<Void, DriverError> {
    let result = state.withLock { state -> Result<Void, DriverError> in
      guard state.phase == .suspended else {
        return .failure(.invalidRequest("the controller is not suspended"))
      }
      state.phase = .starting
      state.resets = 0
      state.wantsReset = true
      state.poll = true
      return .success(())
    }
    pump()
    return result
  }

  func close(removed: Bool) {
    state.withLock { state in
      guard state.phase != .removed else { return }
      Self.abandon(&state)
      state.phase = removed ? .removed : .stopped
    }
    pump()
  }

  func summary() -> String {
    state.withLock { state in
      "UCSI \(state.version >> 8).\((state.version >> 4) & 0xf) phase \(state.phase)"
        + " ports \(state.ports.count) commands \(state.commands)"
        + " notifications \(state.notifications) recoveries \(state.recoveries)"
        + (state.reason.isEmpty ? "" : " (" + state.reason + ")")
    }
  }

  var commands: UInt64 { state.withLock { $0.commands } }

  /// Runs the controller until it waits for firmware or a deadline. One
  /// caller at a time does the mailbox's work; the others leave theirs to
  /// it. Nothing is asked of the mailbox or the environment under the lock.
  private func pump() {
    guard
      state.withLock({ state -> Bool in
        if state.pumping { return false }
        state.pumping = true
        return true
      })
    else { return }
    var rounds = 0
    while true {
      enum Turn { case read(notified: Bool), leave(signal: Bool, deadline: UInt64??) }
      let exhausted = rounds >= limits.roundsPerEvent
      let now = environment.timestampNanoseconds()
      let turn = state.withLock { state -> Turn in
        let active = state.phase == .starting || state.phase == .running
        if active, !exhausted, state.notified || state.poll {
          let notified = state.notified
          state.notified = false
          state.poll = false
          return .read(notified: notified)
        }
        if !active {
          state.notified = false
          state.poll = false
        }
        state.pumping = false
        let signal = state.signal
        state.signal = false
        var deadline: UInt64?
        if active {
          if exhausted {
            deadline = now
          } else if let flight = state.flight {
            deadline = flight.deadline
            if case .reset = flight.stage {
              deadline = min(flight.deadline, now &+ limits.resetPollNanoseconds)
            }
          }
        }
        if deadline == state.armed { return .leave(signal: signal, deadline: nil) }
        state.armed = deadline
        return .leave(signal: signal, deadline: .some(deadline))
      }
      guard case .read(let notified) = turn else {
        if case .leave(let signal, let deadline) = turn {
          if let deadline { environment.setDeadline(slot, nanoseconds: deadline) }
          if signal { environment.signalChange(slot) }
        }
        return
      }
      rounds += 1
      let snapshot = mailbox.refresh().flatMap {
        mailbox.load(offset: 0, count: UCSI.snapshotBytes)
      }
      let control = state.withLock { state in
        advance(&state, snapshot, notified: notified, now: now)
      }
      guard let control else { continue }
      var bytes = [UInt8](repeating: 0, count: 8)
      for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: control >> (8 * index)) }
      let written = mailbox.store(offset: UCSI.controlOffset, bytes).flatMap { mailbox.commit() }
      if case .failure(let error) = written {
        state.withLock { fail(&$0, "the mailbox refused a command: \(error)") }
      }
    }
  }

  // MARK: The protocol, under the lock

  /// Takes what the mailbox holds and answers the command to write, if any.
  private func advance(
    _ state: inout State, _ snapshot: Result<[UInt8], DriverError>, notified: Bool, now: UInt64
  ) -> UInt64? {
    guard state.phase == .starting || state.phase == .running else { return nil }
    guard case .success(let bytes) = snapshot, bytes.count >= UCSI.snapshotBytes else {
      fail(&state, "the mailbox cannot be read")
      return nil
    }
    if state.version == 0 {
      state.version = littleEndian16(bytes, UCSI.versionOffset)
      guard state.version != 0 else {
        fail(&state, "firmware has no UCSI version")
        return nil
      }
    }
    let cci = littleEndian32(bytes, UCSI.cciOffset)
    if notified { noteChange(&state, UCSI.CCI.connector(cci)) }

    if var flight = state.flight {
      switch flight.stage {
      case .reset:
        if cci & UCSI.CCI.resetCompleted != 0 {
          state.flight = nil
          state.line.append(
            Operation(
              control: UCSI.enable(UCSI.Change.commandCompleted), kind: .enable(final: false)))
        } else if now >= flight.deadline {
          recover(&state, "reset did not complete")
        } else {
          return nil
        }
      case .sent:
        let cancelled = flight.cancelling && cci & UCSI.CCI.cancelCompleted != 0
        if cci & UCSI.CCI.commandCompleted != 0 || cancelled {
          let length = min(UCSI.CCI.dataLength(cci), UCSI.snapshotBytes - UCSI.messageInOffset)
          flight.stage = .acknowledging(
            Completion(
              error: cci & UCSI.CCI.error != 0, unsupported: cci & UCSI.CCI.notSupported != 0,
              cancelled: cancelled,
              data: Array(bytes[UCSI.messageInOffset..<UCSI.messageInOffset + length])))
          flight.deadline = now &+ limits.commandNanoseconds
          state.flight = flight
          state.poll = true
          return UCSI.acknowledge(command: true, connectorChange: flight.acknowledgesChange)
        }
        if cci & UCSI.CCI.busy != 0, !flight.busy, !flight.cancelling {
          flight.busy = true
          flight.deadline = now &+ limits.busyNanoseconds
          state.flight = flight
          return nil
        }
        guard now >= flight.deadline else { return nil }
        if flight.cancelling {
          recover(&state, "a command neither completed nor was cancelled")
        } else {
          flight.cancelling = true
          flight.deadline = now &+ limits.commandNanoseconds
          state.flight = flight
          state.poll = true
          return UCSI.command(.cancel)
        }
      case .acknowledging(let completion):
        if cci & UCSI.CCI.acknowledged != 0 {
          state.flight = nil
          if let operation = flight.operation { completed(&state, operation, completion, now) }
        } else if now >= flight.deadline {
          recover(&state, "a completion was not acknowledged")
        } else {
          return nil
        }
      }
    }
    guard state.flight == nil, state.phase == .starting || state.phase == .running else {
      return nil
    }

    if state.wantsReset {
      state.wantsReset = false
      state.commands += 1
      // What the mailbox shows right after the command is written may be
      // left from before it: the reset's completion is looked for later.
      state.flight = Flight(
        operation: nil, stage: .reset, deadline: now &+ limits.resetNanoseconds)
      return UCSI.command(.reset)
    }
    let next: Operation
    if let urgent = state.urgent {
      state.urgent = nil
      next = urgent
    } else if let queued = state.line.take() {
      next = queued
    } else {
      return nil
    }
    var flight = Flight(
      operation: next, stage: .sent, deadline: now &+ limits.commandNanoseconds)
    if case .status(let port) = next.kind {
      flight.acknowledgesChange = state.ports[port].changeSeen
      state.ports[port].changeSeen = false
      state.ports[port].statusQueued = false
    }
    state.flight = flight
    state.commands += 1
    state.poll = true
    return next.control
  }

  private static func queueStatus(_ state: inout State, _ port: Int) {
    guard !state.ports[port].statusQueued else { return }
    state.ports[port].statusQueued = true
    state.line.append(
      Operation(control: UCSI.connector(.getConnectorStatus, port + 1), kind: .status(port)))
  }

  /// CCI names a connector that changed.
  private func noteChange(_ state: inout State, _ connector: Int) {
    guard connector >= 1, connector <= state.ports.count else { return }
    let port = connector - 1
    // The change being answered stays in CCI until it is acknowledged.
    if let flight = state.flight, flight.acknowledgesChange,
      case .status(port)? = flight.operation?.kind
    {
      return
    }
    state.ports[port].changeSeen = true
    Self.queueStatus(&state, port)
  }

  /// Drops everything asked of the controller. Ports read as unknown.
  private static func abandon(_ state: inout State) {
    state.flight = nil
    state.urgent = nil
    state.failed = nil
    state.wantsReset = false
    state.line.removeAll()
    for port in state.ports.indices {
      var held = state.ports[port]
      let before = held.reading
      held.reading.connection = nil
      if held.reading.lastRequest?.outcome == .pending {
        held.reading.lastRequest?.outcome = .cancelled
      }
      held.draft = nil
      held.steps = []
      held.serial += 1
      held.statusQueued = false
      held.changeSeen = false
      if held.reading != before {
        held.generation += 1
        state.signal = true
      }
      state.ports[port] = held
    }
  }

  /// The controller stopped answering: it is reset and brought up again.
  private func recover(_ state: inout State, _ reason: String) {
    Self.abandon(&state)
    state.recoveries += 1
    state.resets += 1
    log.write(level: .error, category: "controller", message: reason)
    if state.resets > limits.resetAttempts {
      fail(&state, reason)
    } else {
      state.phase = .starting
      state.wantsReset = true
      state.poll = true
    }
  }

  private func fail(_ state: inout State, _ reason: String) {
    Self.abandon(&state)
    state.phase = .failed
    state.reason = reason
    log.write(level: .error, category: "controller", message: "given up on: " + reason)
  }

  /// A command completed and the completion was acknowledged.
  private func completed(
    _ state: inout State, _ operation: Operation, _ completion: Completion, _ now: UInt64
  ) {
    if operation.kind == .errorStatus {
      guard let failed = state.failed else { return }
      state.failed = nil
      let information =
        !completion.error && !completion.unsupported && !completion.cancelled
          && completion.data.count >= 2 ? littleEndian16(completion.data, 0) : 0
      finish(&state, failed, .failure(.refused(information)), now)
    } else if completion.cancelled {
      finish(&state, operation, .failure(.timedOut), now)
    } else if completion.unsupported {
      finish(&state, operation, .failure(.unsupported), now)
    } else if completion.error {
      state.failed = operation
      state.urgent = Operation(control: UCSI.command(.getErrorStatus), kind: .errorStatus)
    } else {
      finish(&state, operation, .success(completion.data), now)
    }
  }

  private func finish(
    _ state: inout State, _ operation: Operation, _ result: Result<[UInt8], Failure>, _ now: UInt64
  ) {
    switch operation.kind {
    case .errorStatus: break

    case .enable(let final):
      guard case .success = result else {
        fail(&state, "the controller refused its notifications")
        return
      }
      if final {
        state.phase = .running
        state.resets = 0
        state.signal = true
      } else {
        state.line.append(Operation(control: UCSI.command(.getCapability), kind: .capability))
      }

    case .capability:
      guard case .success(let data) = result, let capability = UCSICapability(data) else {
        fail(&state, "the controller did not say what it is")
        return
      }
      state.features = capability.features
      if state.ports.count != capability.connectors {
        state.ports = Array(repeating: Port(), count: capability.connectors)
        state.signal = true
      }
      for port in state.ports.indices {
        state.line.append(
          Operation(
            control: UCSI.connector(.getConnectorCapability, port + 1),
            kind: .connectorCapability(port)))
      }
      // Notifications first, so that nothing changes unseen between a
      // port's first reading and the notification of its next change.
      state.line.append(
        Operation(control: UCSI.enable(UCSI.Change.all), kind: .enable(final: true)))
      for port in state.ports.indices { Self.queueStatus(&state, port) }

    case .connectorCapability(let port):
      var capabilities: UsbTypeCPortCapabilities?
      if case .success(let data) = result { capabilities = UsbTypeCPortCapabilities(ucsi: data) }
      if state.ports[port].reading.capabilities != capabilities {
        state.ports[port].reading.capabilities = capabilities
        state.ports[port].generation += 1
        state.signal = true
      }

    case .status(let port):
      state.ports[port].serial += 1
      state.ports[port].steps = []
      guard case .success(let data) = result, let status = UCSIConnectorStatus(data) else {
        state.ports[port].draft = nil
        commit(&state, port, now)
        return
      }
      state.ports[port].draft = status.connection
      state.ports[port].request = status.request
      let details = state.features.contains(.alternateModeDetails)
      var steps: [Step] = []
      if details, !state.ports[port].modesRead,
        state.ports[port].reading.capabilities?.alternateModes == true
      {
        steps.append(.portModes)
      }
      if status.connection.connected {
        if status.connection.powerMode == .powerDelivery,
          state.features.contains(.powerObjectDetails)
        {
          steps.append(.powerObjects)
        }
        if state.features.contains(.cableDetails) { steps.append(.cable) }
        if details, status.connection.partnerAlternateModes {
          steps.append(.partnerModes)
          steps.append(.currentMode)
        }
      }
      state.ports[port].steps = steps
      proceed(&state, port, now)

    case .powerObjects(let port, let serial, let offset):
      guard state.ports[port].serial == serial else { return }
      if case .success(let data) = result {
        var read = 0
        while read + 4 <= data.count {
          state.ports[port].draft?.sourceCapabilities.append(
            PowerDataObject(littleEndian32(data, read)))
          read += 4
        }
        // A full answer may not be the last.
        if read == 16, offset + 4 < limits.powerObjects {
          queuePowerObjects(&state, port, offset: offset + 4)
          return
        }
      }
      proceed(&state, port, now)

    case .cable(let port, let serial):
      guard state.ports[port].serial == serial else { return }
      if case .success(let data) = result {
        state.ports[port].draft?.cable = UsbTypeCCable(ucsi: data)
      }
      proceed(&state, port, now)

    case .modes(let port, let serial, let recipient, let offset):
      guard state.ports[port].serial == serial else { return }
      var more = false
      if case .success(let data) = result {
        let modes = ucsiAlternateModes(data)
        switch recipient {
        case .connector:
          if offset == 0 { state.ports[port].reading.modes = [] }
          state.ports[port].reading.modes.append(contentsOf: modes)
          state.ports[port].dirty = true
        case .partner: state.ports[port].draft?.partnerModes.append(contentsOf: modes)
        }
        more = modes.count == 2 && offset + 2 < limits.alternateModes
      }
      if more {
        queueModes(&state, port, recipient, offset: offset + 2)
        return
      }
      if recipient == .connector, case .success = result { state.ports[port].modesRead = true }
      proceed(&state, port, now)

    case .currentMode(let port, let serial):
      guard state.ports[port].serial == serial else { return }
      if case .success(let data) = result, let index = data.first,
        state.ports[port].reading.modes.indices.contains(Int(index))
      {
        let mode = state.ports[port].reading.modes[Int(index)]
        state.ports[port].draft?.activeMode = mode
      }
      proceed(&state, port, now)

    case .request(let port, let id):
      guard state.ports[port].reading.lastRequest?.id == id else { return }
      let outcome: UsbTypeCOutcome
      switch result {
      case .success: outcome = .completed
      case .failure(.unsupported): outcome = .unsupported
      case .failure(.timedOut): outcome = .timedOut
      case .failure(.refused(let information)):
        outcome = .refused(UsbTypeCRefusal(rawValue: information))
      }
      state.ports[port].reading.lastRequest?.outcome = outcome
      state.ports[port].generation += 1
      state.ports[port].timestamp = now
      state.signal = true
    }
  }

  private func queuePowerObjects(_ state: inout State, _ port: Int, offset: Int) {
    // The source's offers: the partner's when the port is the sink.
    let partner = state.ports[port].draft?.powerRole == .sink
    state.line.append(
      Operation(
        control: UCSI.powerObjects(port + 1, partner: partner, offset: offset),
        kind: .powerObjects(port, serial: state.ports[port].serial, offset: offset)))
  }

  private func queueModes(
    _ state: inout State, _ port: Int, _ recipient: UCSI.Recipient, offset: Int
  ) {
    state.line.append(
      Operation(
        control: UCSI.alternateModes(port + 1, recipient, offset: offset),
        kind: .modes(
          port, serial: state.ports[port].serial, recipient: recipient, offset: offset)))
  }

  /// Asks for the next part of the connection being read, or publishes it.
  private func proceed(_ state: inout State, _ port: Int, _ now: UInt64) {
    guard !state.ports[port].steps.isEmpty else {
      commit(&state, port, now)
      return
    }
    let serial = state.ports[port].serial
    switch state.ports[port].steps.removeFirst() {
    case .portModes: queueModes(&state, port, .connector, offset: 0)
    case .powerObjects: queuePowerObjects(&state, port, offset: 0)
    case .cable:
      state.line.append(
        Operation(
          control: UCSI.connector(.getCableProperty, port + 1),
          kind: .cable(port, serial: serial)))
    case .partnerModes: queueModes(&state, port, .partner, offset: 0)
    case .currentMode:
      state.line.append(
        Operation(
          control: UCSI.connector(.getCurrentMode, port + 1),
          kind: .currentMode(port, serial: serial)))
    }
  }

  /// The connection read becomes the port's reading: one change, however
  /// many commands it took.
  private func commit(_ state: inout State, _ port: Int, _ now: UInt64) {
    var held = state.ports[port]
    var connection = held.draft
    held.draft = nil
    if var read = connection, read.connected {
      switch read.powerMode {
      case .powerDelivery:
        read.contract = powerContract(request: held.request, offers: read.sourceCapabilities)
      case .typeC3000: read.contract = PowerContract(millivolts: 5000, milliamperes: 3000)
      case .typeC1500, .batteryCharging:
        read.contract = PowerContract(millivolts: 5000, milliamperes: 1500)
      case .usbDefault: read.contract = PowerContract(millivolts: 5000, milliamperes: 500)
      case .none: read.contract = nil
      }
      connection = read
    }
    held.timestamp = now
    if held.reading.connection != connection || held.dirty {
      held.dirty = false
      held.reading.connection = connection
      held.generation += 1
      state.signal = true
    }
    state.ports[port] = held
  }
}
