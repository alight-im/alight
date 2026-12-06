import TarwinDevice
import TarwinDeviceKernel

// Section 19.2's mediated firmware-service boundary on a hosted machine.
// Trusted enumeration chooses the service table and the firmware endpoint
// behind every row; the kernel chooses only a row index and scalar input
// words. This port keeps those two sides apart and makes invocation fail
// closed when the lease, row, input shape or answer shape is not exactly the
// contract enumeration published.

/// The synchronous operation behind one mediated service row.
///
/// The arguments are the registry node, the row index, the exact group lease
/// and the scalar input words. The words are valid only for the call. An
/// operation models one bounded ACPI method or SCMI message exchange: it
/// must return without sleeping, must not retain the input buffer and must
/// produce either one of the definite invocation outcomes or a completed
/// answer. The adapter validates the answer's shape before the kernel sees
/// it.
public typealias HostedFirmwareOperation = (
  UInt64, UInt32, GroupLease, UnsafeBufferPointer<UInt64>
) -> FirmwareInvocation

/// One row of a node's mediated firmware-service table.
///
/// `service` is the immutable scalar contract trusted enumeration publishes
/// to the kernel. `operation` is the private platform endpoint behind that
/// row; a driver cannot name or alter it because it is not part of the
/// service index wire format.
public struct HostedFirmwareServiceBinding {
  public let service: FirmwareService
  public let operation: HostedFirmwareOperation

  public init(service: FirmwareService, operation: @escaping HostedFirmwareOperation) {
    self.service = service
    self.operation = operation
  }
}

/// The immutable mediated-service table trusted enumeration bound to one
/// registry node. Row order is significant: it is the index order a driver
/// uses in `DeviceSlot.firmwareCall`.
public struct HostedFirmwareNodeServices {
  public let node: UInt64
  public let services: [HostedFirmwareServiceBinding]

  /// Build a table. Nil when it is empty or larger than the wire contract's
  /// one-byte service index space can name. Empty nodes simply have no
  /// `HostedFirmwareNodeServices` row at all.
  public init?(node: UInt64, services: [HostedFirmwareServiceBinding]) {
    guard !services.isEmpty, services.count <= 256 else { return nil }
    self.node = node
    self.services = services
  }
}

/// `DeviceFirmwareHardware` over fixed hosted firmware-service wiring.
///
/// The adapter owns one stable service-contract buffer per node for the
/// adapter's life, so `services(of:)` never returns memory that a copy of
/// the adapter can move or that invocation mutates. Lease publication is
/// explicit enumeration/registry wiring: `publishLease` records the one
/// epoch allowed to reach firmware and `withdrawLease` clears exactly that
/// epoch. Invocation checks the node, lease epoch, row index and input word
/// count before touching the operation. A completed answer with the wrong
/// output count, or an overflowing answer value, is platform damage and is
/// reported as `.fault` with the malformed-answer counter advanced.
///
/// Protocol invocation is direct indexing after a node lookup: its cost does
/// not scan unrelated nodes or service rows. No storage is allocated or
/// reallocated by `services(of:)`, `invoke`, lease publication or lease
/// withdrawal. The operations themselves are the composition's firmware
/// model and must uphold the same boundedness contract as the ACPI or SCMI
/// exchange they represent.
public final class HostedDeviceFirmware: DeviceFirmwareHardware, @unchecked Sendable {
  private final class NodeState {
    let table: UnsafeMutableBufferPointer<FirmwareService>
    let operations: [HostedFirmwareOperation]
    var leaseEpoch: UInt64 = 0
    var invocations: [Int]
    var malformedAnswers = 0

    init(services: [HostedFirmwareServiceBinding]) {
      table = UnsafeMutableBufferPointer<FirmwareService>.allocate(capacity: services.count)
      table.initialize(repeating: services[0].service)
      for index in services.indices { table[index] = services[index].service }
      operations = services.map(\.operation)
      invocations = [Int](repeating: 0, count: services.count)
    }

    deinit {
      table.deinitialize()
      table.deallocate()
    }
  }

  private let states: [UInt64: NodeState]
  private var rejectedInvocations = 0
  private var malformedAnswers = 0

  /// Build the fixed wiring. Duplicate node identities are malformed
  /// enumeration evidence and make construction fail rather than letting a
  /// later table silently replace the service indexes of an earlier one.
  public init?(nodes: [HostedFirmwareNodeServices]) {
    var states: [UInt64: NodeState] = [:]
    states.reserveCapacity(nodes.count)
    for node in nodes {
      guard states[node.node] == nil else { return nil }
      states[node.node] = NodeState(services: node.services)
    }
    self.states = states
  }

  /// Permit exactly one lease epoch to invoke this node's services. The
  /// composition calls this when the registry assignment is published, not
  /// from the firmware invocation path. False refuses an overlapping live
  /// epoch, an unknown node or epoch zero.
  @discardableResult
  public func publishLease(node: UInt64, epoch: UInt64) -> Bool {
    guard epoch != 0, let state = states[node], state.leaseEpoch == 0 else { return false }
    state.leaseEpoch = epoch
    return true
  }

  /// End exactly the published lease epoch. A stale withdrawal changes
  /// nothing, so an old epoch cannot close the permission of its replacement.
  @discardableResult
  public func withdrawLease(node: UInt64, epoch: UInt64) -> Bool {
    guard let state = states[node], state.leaseEpoch == epoch, epoch != 0 else { return false }
    state.leaseEpoch = 0
    return true
  }

  /// The lease epoch currently permitted for validation diagnostics, or nil
  /// when the node is unknown or has none.
  public func publishedEpoch(node: UInt64) -> UInt64? {
    guard let epoch = states[node]?.leaseEpoch, epoch != 0 else { return nil }
    return epoch
  }

  /// Invocations rejected before their firmware operation because the node,
  /// lease, service row or input shape was not the admitted contract.
  public var rejectedInvocationCount: Int { rejectedInvocations }

  /// Answers that reached an operation but did not have exactly the output
  /// shape its published service contract declares.
  public var malformedAnswerCount: Int { malformedAnswers }

  /// How often a service row's firmware operation was entered. Unknown rows
  /// and rows rejected before invocation are not counted.
  public func invocationCount(node: UInt64, service: UInt32) -> Int {
    guard let state = states[node], Int(service) < state.invocations.count else { return 0 }
    return state.invocations[Int(service)]
  }

  /// The immutable mediated-service table of a live registry node. Unknown
  /// nodes have an empty table, exactly like a machine that mediates no
  /// service for them.
  public func services(of node: RegistryNode) -> UnsafeBufferPointer<FirmwareService> {
    guard let table = states[node.id]?.table else {
      return UnsafeBufferPointer(start: nil, count: 0)
    }
    return UnsafeBufferPointer(start: table.baseAddress, count: table.count)
  }

  /// Invoke one row after validating the lease and scalar contract at the
  /// final firmware edge. No validation failure reaches the operation:
  /// unknown nodes and services are unsupported, a wrong lease is a closed
  /// endpoint, and a wrong input count is a kernel/platform contract fault.
  public func invoke(
    node: RegistryNode, lease: GroupLease, service: UInt32, input: UnsafeBufferPointer<UInt64>
  ) -> FirmwareInvocation {
    guard let state = states[node.id], Int(service) < state.operations.count else {
      rejectedInvocations += 1
      return .unsupported
    }
    guard lease.node == node.id, lease.epoch != 0, state.leaseEpoch == lease.epoch else {
      rejectedInvocations += 1
      return .unsupported
    }
    let index = Int(service)
    let operation = state.operations[index]
    let contract = state.table[index]
    guard input.count == Int(contract.inputs) else {
      rejectedInvocations += 1
      return .fault
    }

    state.invocations[index] += 1
    let answer = operation(node.id, service, lease, input)
    guard case .completed(let words) = answer else { return answer }
    guard !words.overflowed, words.count == Int(contract.outputs) else {
      state.malformedAnswers += 1
      malformedAnswers += 1
      return .fault
    }
    return .completed(words)
  }
}
