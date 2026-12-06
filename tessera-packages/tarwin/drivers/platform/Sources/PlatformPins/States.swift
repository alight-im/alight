// Pin-control states in the registry-composed platform inventory. A
// consumer's `pinctrl-N` property lists state nodes by phandle; DeviceKit
// connects by registry node. This index joins each state to the registry
// node of the controller whose node is its nearest described ancestor once,
// then answers the exact states one controller implementation may be asked
// to select without scanning the machine.

import PlatformDevices
import PlatformServices
import Synchronization
import TarwinDeviceKit

/// One pin-control state as firmware assigns it to a consumer, joined to
/// the registry node of the controller below which the state is described.
public struct PlatformResolvedPinState: Equatable, Sendable {
  public let consumerNode: UInt64
  /// The registry node of the pin controller.
  public let controllerNode: UInt64
  /// The controller's firmware path.
  public let controllerPath: String
  /// The position of the `pinctrl-N` property that names the state.
  public let position: UInt32
  /// The entry of `pinctrl-names` at that position, where firmware gave one.
  public let name: String?
  /// The phandle the `PinControl` implementation resolves to a state number.
  public let firmwareHandle: UInt32
  /// The state node's firmware path.
  public let statePath: String

  public init(
    consumerNode: UInt64, controllerNode: UInt64, controllerPath: String, position: UInt32,
    name: String?, firmwareHandle: UInt32, statePath: String
  ) {
    self.consumerNode = consumerNode
    self.controllerNode = controllerNode
    self.controllerPath = controllerPath
    self.position = position
    self.name = name
    self.firmwareHandle = firmwareHandle
    self.statePath = statePath
  }
}

public enum PlatformPinControlRefusal: Error, Equatable, Sendable {
  /// The consumer registry node has no bound platform description.
  case unknownConsumer
  /// A state node has no bound controller ancestor, so its phandle cannot be
  /// joined to a registry node without guessing. The string is the state's
  /// firmware path.
  case unknownController(String)
  /// The registry node presented as the controller is not a bound platform
  /// node, so there is no firmware evidence that it is the controller.
  case controllerNotInRegistry(UInt64)
}

/// The indexed pin-control view of a platform binding. Construction costs
/// one entry per bound node; each lookup is by consumer node, controller
/// node or exact firmware path and never walks unrelated devices.
public struct PlatformPinControlRegistry: Sendable {
  private let nodes: [UInt64: PlatformNode]
  private let controllersByPath: [String: UInt64]
  private let controllerNodes: Set<UInt64>

  public init(binding: PlatformBinding) {
    nodes = binding.nodes
    var controllers: [String: UInt64] = [:]
    controllers.reserveCapacity(binding.nodes.count)
    for (node, description) in binding.nodes {
      controllers[description.path] = node
    }
    controllersByPath = controllers
    controllerNodes = Set(binding.nodes.keys)
  }

  /// The registry node of the controller firmware names at `path`, when the
  /// kernel registry and the firmware inventory both have it.
  public func controllerNode(forFirmwarePath path: String) -> UInt64? {
    controllersByPath[path]
  }

  private static func parentPath(of path: String) -> String? {
    guard path != "/", let slash = path.lastIndex(of: "/") else { return nil }
    if slash == path.startIndex { return "/" }
    return String(path[..<slash])
  }

  /// The nearest described proper ancestor of the state node. State nodes
  /// are data, not devices, so in a well-formed tree that ancestor is the
  /// pin controller; an intervening device would make the firmware shape one
  /// no pin-control binding defines.
  private func controller(ofStateAt statePath: String) -> (path: String, node: UInt64)? {
    var ancestor = Self.parentPath(of: statePath)
    while let path = ancestor, path != "/" {
      if let node = controllersByPath[path] { return (path, node) }
      ancestor = Self.parentPath(of: path)
    }
    return nil
  }

  private func resolved(
    _ state: PlatformPinControlState, position: UInt32, name: String?, consumer consumerNode: UInt64
  ) -> Result<PlatformResolvedPinState, PlatformPinControlRefusal> {
    guard let controller = controller(ofStateAt: state.path) else {
      return .failure(.unknownController(state.path))
    }
    return .success(
      PlatformResolvedPinState(
        consumerNode: consumerNode, controllerNode: controller.node,
        controllerPath: controller.path, position: position, name: name,
        firmwareHandle: state.handle, statePath: state.path))
  }

  /// Every pin-control state firmware assigns to `consumerNode`, in
  /// dependency order and in the order the states are listed inside each
  /// `pinctrl-N` property. A state whose controller cannot be joined to the
  /// registry refuses the list rather than silently dropping firmware
  /// evidence.
  public func states(
    of consumerNode: UInt64
  ) -> Result<[PlatformResolvedPinState], PlatformPinControlRefusal> {
    guard let consumer = nodes[consumerNode] else { return .failure(.unknownConsumer) }
    var states: [PlatformResolvedPinState] = []
    for dependency in consumer.dependencies {
      guard case .pinControl(let position, let name, let firmwareStates) = dependency else {
        continue
      }
      for state in firmwareStates {
        switch resolved(state, position: position, name: name, consumer: consumerNode) {
        case .success(let state): states.append(state)
        case .failure(let refusal): return .failure(refusal)
        }
      }
    }
    return .success(states)
  }

  /// The pin-control states of `consumerNode` that belong to
  /// `controllerNode`, in firmware order. A family connection carries no
  /// further discriminator, so this is how the manager learns which states
  /// the implementation it was handed answers for. States on other
  /// controllers are not evidence against the connection; a state whose
  /// controller joins to no bound node at all still refuses the answer,
  /// because firmware evidence is never silently dropped.
  public func states(
    of consumerNode: UInt64, on controllerNode: UInt64
  ) -> Result<[PlatformResolvedPinState], PlatformPinControlRefusal> {
    guard nodes[consumerNode] != nil else { return .failure(.unknownConsumer) }
    guard controllerNodes.contains(controllerNode) else {
      return .failure(.controllerNotInRegistry(controllerNode))
    }
    switch states(of: consumerNode) {
    case .failure(let refusal): return .failure(refusal)
    case .success(let all): return .success(all.filter { $0.controllerNode == controllerNode })
    }
  }

  /// Resolves the firmware handle of one joined state through the controller
  /// implementation the manager returned for `state.controllerNode`. The
  /// caller remains responsible for passing the implementation of that node.
  public func stateNumber(
    for state: PlatformResolvedPinState, controller implementation: any PinController
  ) -> Result<Int, DriverError> {
    implementation.state(firmwareHandle: state.firmwareHandle)
  }

  /// Builds the lease through which a consumer driver owns the pin-control
  /// states of one controller. Every firmware handle is resolved before the
  /// lease is created, so a later power transition never discovers lookup
  /// evidence after hardware writes have begun. Positions that have no state
  /// on this controller are retained: moving to one releases this
  /// controller's previous states rather than leaving pins held by omission.
  public func lease(
    of consumerNode: UInt64, on controllerNode: UInt64,
    controller implementation: any PinController
  ) -> Result<PlatformPinControlLease, PlatformPinControlLeaseFailure> {
    guard nodes[consumerNode] != nil else { return .failure(.inventory(.unknownConsumer)) }
    guard controllerNodes.contains(controllerNode) else {
      return .failure(.inventory(.controllerNotInRegistry(controllerNode)))
    }
    let all: [PlatformResolvedPinState]
    switch states(of: consumerNode) {
    case .failure(let refusal): return .failure(.inventory(refusal))
    case .success(let states): all = states
    }

    var order: [UInt32] = []
    var seen = Set<UInt32>()
    var names: [UInt32: String?] = [:]
    var resolved: [UInt32: [PlatformPinControlResolvedState]] = [:]
    for state in all {
      if seen.insert(state.position).inserted {
        order.append(state.position)
        names[state.position] = state.name
        resolved[state.position] = []
      } else if names[state.position]! != state.name {
        return .failure(
          .implementation(.firmwareRejected("one pinctrl position has two names")))
      }
      guard state.controllerNode == controllerNode else { continue }
      let number: Int
      switch implementation.state(firmwareHandle: state.firmwareHandle) {
      case .failure(let error): return .failure(.implementation(error))
      case .success(let stateNumber): number = stateNumber
      }
      resolved[state.position]?.append(
        PlatformPinControlResolvedState(evidence: state, stateNumber: number))
    }
    var positions: [UInt32: PlatformPinControlPosition] = [:]
    for position in order {
      positions[position] = PlatformPinControlPosition(
        position: position, name: names[position]!, states: resolved[position] ?? [])
    }
    return .success(
      PlatformPinControlLease(controller: implementation, positions: positions))
  }
}

/// One state of one firmware pin-control position after its firmware handle
/// has been resolved through the controller implementation.
public struct PlatformPinControlResolvedState: Equatable, Sendable {
  public let evidence: PlatformResolvedPinState
  public let stateNumber: Int

  public init(evidence: PlatformResolvedPinState, stateNumber: Int) {
    self.evidence = evidence
    self.stateNumber = stateNumber
  }
}

/// The states of one `pinctrl-N` position on one controller. `states` is
/// empty when the position uses only other controllers; that empty set is
/// meaningful because a transition to the position releases this
/// controller's current ownership.
public struct PlatformPinControlPosition: Equatable, Sendable {
  public let position: UInt32
  public let name: String?
  public let states: [PlatformPinControlResolvedState]

  public init(position: UInt32, name: String?, states: [PlatformPinControlResolvedState]) {
    self.position = position
    self.name = name
    self.states = states
  }
}

public enum PlatformPinControlLeaseFailure: Error, Equatable, Sendable {
  /// Joining the firmware inventory to the registry failed.
  case inventory(PlatformPinControlRefusal)
  /// The controller implementation refused lookup or the hardware transition.
  case implementation(DriverError)
  /// The consumer has no `pinctrl-N` position with this number.
  case unknownPosition(UInt32)
  /// No position carries this `pinctrl-names` entry.
  case unknownName(String)
  /// More than one position carries the name, so choosing by it would guess.
  case ambiguousName(String)
  /// The assignment has already been closed.
  case closed
}

/// The pin-control ownership of one consumer on one controller.
///
/// The lease's unit is firmware position, not an individual state node. This
/// matters because one `pinctrl-N` property may list several state nodes on
/// the same controller: those states are simultaneous and are passed to the
/// controller's batched ownership transition together. Moving between
/// positions uses the complete previous set as the replacement set, so pins
/// shared by firmware positions never pass through an unowned interval. A
/// position with no states on this controller is a real position whose
/// selection releases this controller.
///
/// Operations are serialized across copies of the lease object. `close` is
/// the explicit end of the consumer assignment and is the only release path
/// whose failure is reported. Dropping the last reference without closing
/// performs a best-effort release, preventing manager failure from leaving
/// pins owned forever while not pretending that an unreported hardware
/// failure was recovery.
public final class PlatformPinControlLease: Sendable {
  private struct LeaseState: Sendable {
    var position: UInt32?
    var stateNumbers: [Int] = []
    var closed = false
  }

  private let controller: any PinController
  private let positions: [UInt32: PlatformPinControlPosition]
  /// Names inverted once at construction. Lookup must not scan a consumer's
  /// pin-control history on every power transition.
  private let positionsByName: [String: [UInt32]]
  private let state: Mutex<LeaseState>

  init(controller: any PinController, positions: [UInt32: PlatformPinControlPosition]) {
    self.controller = controller
    self.positions = positions
    var names: [String: [UInt32]] = [:]
    for (position, description) in positions {
      guard let name = description.name else { continue }
      names[name, default: []].append(position)
    }
    for name in names.keys { names[name]?.sort() }
    positionsByName = names
    state = Mutex(LeaseState())
  }

  deinit {
    let shouldRelease = state.withLock { leaseState -> Bool in
      if leaseState.closed { return false }
      leaseState.closed = true
      return !leaseState.stateNumbers.isEmpty
    }
    if shouldRelease { _ = controller.select(states: [], replacing: selectedStateNumbersAtClose()) }
  }

  // `deinit` cannot mutate the lease through its normal scoped operation.
  // The numbers are immutable once `closed` has been set above because no
  // further public operation can begin after the object is being destroyed.
  private func selectedStateNumbersAtClose() -> [Int] {
    state.withLock { $0.stateNumbers }
  }

  /// The firmware position currently selected, nil before the first
  /// selection and after the lease has released everything.
  public var selectedPosition: UInt32? { state.withLock { $0.position } }

  /// The controller state numbers currently held in firmware order.
  public var selectedStateNumbers: [Int] { state.withLock { $0.stateNumbers } }

  /// Whether the assignment has been explicitly closed.
  public var isClosed: Bool { state.withLock { $0.closed } }

  private func transition(
    to position: UInt32?, in leaseState: inout LeaseState
  ) -> Result<Void, DriverError> {
    let target = position.flatMap { positions[$0] }?.states.map(\.stateNumber) ?? []
    guard target != leaseState.stateNumbers || position != leaseState.position else {
      return .success(())
    }
    switch controller.select(states: target, replacing: leaseState.stateNumbers) {
    case .failure(let error): return .failure(error)
    case .success:
      leaseState.position = position
      leaseState.stateNumbers = target
      return .success(())
    }
  }

  /// Selects one firmware `pinctrl-N` position by number. Position zero is
  /// the device-tree conventional default state but carries no special
  /// privilege here: the manager chooses when default, sleep or another
  /// numbered position is appropriate.
  public func select(position: UInt32) -> Result<Void, PlatformPinControlLeaseFailure> {
    guard positions[position] != nil else { return .failure(.unknownPosition(position)) }
    return state.withLock { leaseState in
      guard !leaseState.closed else { return .failure(.closed) }
      switch transition(to: position, in: &leaseState) {
      case .failure(let error): return .failure(.implementation(error))
      case .success: return .success(())
      }
    }
  }

  /// Selects one firmware position by its `pinctrl-names` entry. Names are
  /// conveniences over the numbered positions, not independent evidence: a
  /// missing or ambiguous name is refused rather than resolved by order.
  public func select(named name: String) -> Result<Void, PlatformPinControlLeaseFailure> {
    let matches = positionsByName[name] ?? []
    guard let only = matches.first, matches.count == 1 else {
      return .failure(matches.isEmpty ? .unknownName(name) : .ambiguousName(name))
    }
    return select(position: only)
  }

  /// Ends the assignment and releases every state it holds. A failed close
  /// remains open so the caller can retry or escalate with ownership still
  /// attributed; a successful close is terminal. Closing twice is refused
  /// rather than silently treating two assignment lifetimes as one.
  public func close() -> Result<Void, DriverError> {
    state.withLock { leaseState in
      guard !leaseState.closed else {
        return .failure(.invalidRequest("the pin-control lease is already closed"))
      }
      switch transition(to: nil, in: &leaseState) {
      case .failure(let error): return .failure(error)
      case .success:
        leaseState.closed = true
        return .success(())
      }
    }
  }
}
