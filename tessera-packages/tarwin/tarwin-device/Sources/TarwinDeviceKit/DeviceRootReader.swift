// Canonical manager-side DeviceRoot inventory consumption. The reader assembles
// exactly one immutable revision at a time; the hot-plug consumer then carries
// that revision through the whole asynchronous removal/publish transaction
// before asking for the next one.

import TarwinDevice

/// Transport-independent failure of a DeviceRoot record operation. The native
/// proxy maps the kernel's exact call status into these cases; a manager shell
/// must not treat record bytes returned beside any of them as evidence.
public enum DeviceRootTransportFailure: Error, Equatable, Sendable {
  case denied
  case transitioning
  case badState
  case badIndex
  case truncatedOutput
  case transportFault
}

/// The validated shape of `DeviceRoot.change`. `count` is the node or event
/// count for snapshot/change answers and zero for unchanged.
public struct DeviceRootChangeSummary: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case unchanged
    case snapshot
    case changes
  }

  public let kind: Kind
  public let revision: UInt64
  public let count: UInt64

  public init(kind: Kind, revision: UInt64, count: UInt64) {
    self.kind = kind
    self.revision = revision
    self.count = count
  }
}

/// The record transport a DeviceKit manager shell implements over its
/// DeviceRoot resource. Every invocation is synchronous decision logic: the
/// transport copies one complete record into `output` or returns a failure and
/// writes no meaningful prefix. `output` may be larger than the fixed record;
/// only the required prefix is wire data.
public protocol DeviceRootInventoryTransport {
  mutating func change(after: UInt64?)
    -> Result<DeviceRootChangeSummary, DeviceRootTransportFailure>
  mutating func snapshotNode(
    revision: UInt64, index: UInt64, into output: UnsafeMutableRawBufferPointer
  ) -> Result<Void, DeviceRootTransportFailure>
  mutating func changeEvent(
    revision: UInt64, index: UInt64, into output: UnsafeMutableRawBufferPointer
  ) -> Result<Void, DeviceRootTransportFailure>
}

public enum DeviceRootInventoryBatchKind: Equatable, Sendable {
  case snapshot
  case changes
}

/// Why one read attempt could not produce a complete immutable batch. No
/// partial batch is returned in any case.
public enum DeviceRootInventoryReadRejection: Error, Equatable, Sendable {
  case transport(DeviceRootTransportFailure)
  case malformedSummary(DeviceRootChangeSummary)
  case countExceeded(kind: DeviceRootInventoryBatchKind, count: UInt64)
  case nodeRecord(index: Int, rejection: DeviceRootNodeRecordRejection)
  case eventRecord(index: Int, rejection: DeviceRootEventRecordRejection)
  case snapshotBatch(DeviceRootSnapshotBatchRejection)
  case eventBatch(DeviceRootEventBatchRejection)
  /// A complete batch has been handed out and not yet committed. Reading past
  /// it would reorder hardware generations.
  case outstandingBatch(revision: UInt64)
}

/// One complete DeviceRoot read. Snapshot nodes are parent-first; change
/// events are in kernel revision order (removals first, additions second).
public enum DeviceRootInventoryRead: Equatable {
  case unchanged(revision: UInt64)
  case snapshot(revision: UInt64, nodes: [RegistryNode])
  case changes(revision: UInt64, events: [RegistryEvent])
}

/// Serialized reader of the fixed DeviceRoot inventory surface.
///
/// The reader deliberately does not advance its consumed revision when bytes
/// are decoded. A snapshot or delta becomes consumed only through `commit`
/// after the caller has carried the batch through the reconciliation that can
/// make it visible. This closes the otherwise easy race in which a manager
/// acknowledges a revision, crashes or fails publication halfway, and then
/// asks only for later deltas it is not entitled to interpret.
///
/// The value is not thread-safe. Serialize it with the DeviceKit manager's
/// registry/runtime state and the record transport.
public struct DeviceRootInventoryReader {
  public let nodeLimit: Int
  public private(set) var consumedRevision: UInt64?
  public private(set) var outstandingRevision: UInt64?
  private var recordBytes: [UInt8]

  public init(nodeLimit: Int = HardwareRegistry.maximumLimit) {
    precondition((1...HardwareRegistry.maximumLimit).contains(nodeLimit))
    self.nodeLimit = nodeLimit
    self.recordBytes = [UInt8](repeating: 0, count: DeviceRootRecord.eventBytes)
  }

  private static func validSummary(
    _ summary: DeviceRootChangeSummary, consumed: UInt64?
  ) -> Bool {
    switch summary.kind {
    case .unchanged:
      return consumed != nil && summary.revision == consumed && summary.count == 0
    case .snapshot:
      // A resnapshot after a lapse must carry a revision the consumer has not
      // already consumed. Replaying an older or equal snapshot is transport
      // corruption, not evidence that history can be interpreted again.
      guard let consumed else { return true }
      return summary.revision > consumed
    case .changes:
      guard let consumed, summary.revision == consumed + 1, summary.count != 0 else {
        return false
      }
      return true
    }
  }

  /// Read and validate one complete immutable registry batch. A transport or
  /// decode failure starts no batch and consumes nothing; the caller may retry
  /// after the kernel finishes its transition or after correcting the
  /// transport fault. Success leaves `outstandingRevision` set until `commit`.
  public mutating func read<T: DeviceRootInventoryTransport>(
    transport: inout T
  ) -> Result<DeviceRootInventoryRead, DeviceRootInventoryReadRejection> {
    if let outstanding = outstandingRevision {
      return .failure(.outstandingBatch(revision: outstanding))
    }
    let summary: DeviceRootChangeSummary
    switch transport.change(after: consumedRevision) {
    case .success(let answer): summary = answer
    case .failure(let failure): return .failure(.transport(failure))
    }
    guard Self.validSummary(summary, consumed: consumedRevision) else {
      return .failure(.malformedSummary(summary))
    }

    switch summary.kind {
    case .unchanged:
      return .success(.unchanged(revision: summary.revision))
    case .snapshot:
      guard summary.count <= UInt64(nodeLimit) else {
        return .failure(.countExceeded(kind: .snapshot, count: summary.count))
      }
      var nodes: [RegistryNode] = []
      nodes.reserveCapacity(Int(summary.count))
      for index in 0..<Int(summary.count) {
        let copied = recordBytes.withUnsafeMutableBytes { bytes in
          transport.snapshotNode(revision: summary.revision, index: UInt64(index), into: bytes)
        }
        if case .failure(let failure) = copied { return .failure(.transport(failure)) }
        let decoded = recordBytes.withUnsafeBytes { DeviceRootWire.decodeNode($0) }
        switch decoded {
        case .success(let node): nodes.append(node)
        case .failure(let rejection):
          return .failure(.nodeRecord(index: index, rejection: rejection))
        }
      }
      if let rejection = DeviceRootWireBatch.validateSnapshot(nodes) {
        return .failure(.snapshotBatch(rejection))
      }
      outstandingRevision = summary.revision
      return .success(.snapshot(revision: summary.revision, nodes: nodes))
    case .changes:
      guard summary.count <= UInt64(nodeLimit * 2) else {
        return .failure(.countExceeded(kind: .changes, count: summary.count))
      }
      var events: [RegistryEvent] = []
      events.reserveCapacity(Int(summary.count))
      for index in 0..<Int(summary.count) {
        let copied = recordBytes.withUnsafeMutableBytes { bytes in
          transport.changeEvent(revision: summary.revision, index: UInt64(index), into: bytes)
        }
        if case .failure(let failure) = copied { return .failure(.transport(failure)) }
        let decoded = recordBytes.withUnsafeBytes { DeviceRootWire.decodeEvent($0) }
        switch decoded {
        case .success(let event): events.append(event)
        case .failure(let rejection):
          return .failure(.eventRecord(index: index, rejection: rejection))
        }
      }
      if let rejection = DeviceRootWireBatch.validateEvents(events) {
        return .failure(.eventBatch(rejection))
      }
      outstandingRevision = summary.revision
      return .success(.changes(revision: summary.revision, events: events))
    }
  }

  /// Mark the exact outstanding revision consumed. False means the caller is
  /// trying to acknowledge a different revision or no batch at all; doing so
  /// is shell bookkeeping corruption and changes nothing.
  @discardableResult
  public mutating func commit(revision: UInt64) -> Bool {
    guard outstandingRevision == revision else { return false }
    consumedRevision = revision
    outstandingRevision = nil
    return true
  }
}

/// Why a DeviceRoot batch cannot enter or advance the canonical hot-plug
/// consumer.
public enum DeviceRootHotplugRejection: Error, Equatable {
  case read(DeviceRootInventoryReadRejection)
  /// The wire batch decoded but is inconsistent with the mirror's exact
  /// machine history. No registry mutation or driver invocation occurred.
  case mirrorRejectedBatch
  /// The removal roots overlap and therefore cannot be one independent batch.
  case overlappingRemovalRoots
  case noActiveTransaction
}

/// The result of asking the consumer for more DeviceRoot work.
public enum DeviceRootHotplugSynchronization: Equatable {
  /// A transaction is active; hardware-change notifications are not lost
  /// because the unconsumed newer revision remains visible to the next read
  /// after this transaction commits.
  case active(revision: UInt64)
  case unchanged(revision: UInt64)
  case started(revision: UInt64, outcome: DeviceKitHotplugStart, finished: Bool)
}

/// Canonical serialized composition of DeviceRoot reading, mirror planning
/// and whole-batch hot-plug execution.
///
/// The consumer is intentionally generic over the shell capability
/// implementation, not over the manager state: registry, runtime and update
/// center remain shell-owned values passed under the manager's serialization.
/// At most one hardware generation is active. While its removal calls are
/// outstanding, later hardware notifications simply wait in the kernel
/// revision stream; when the generation commits, the shell calls
/// `synchronize` again until it receives `.unchanged`. This is the ordering
/// rule DeviceKit shells previously had to reconstruct by hand.
public struct DeviceRootHotplugConsumer<C: DeviceKitHotplugShellCapabilities> {
  private var reader: DeviceRootInventoryReader
  private var mirror = DeviceRootInventoryMirror()
  private var activeExecutor: DeviceKitHotplugShellExecutor<C>?
  private var activeRevision: UInt64?

  public let capabilities: C

  public init(capabilities: C, nodeLimit: Int = HardwareRegistry.maximumLimit) {
    self.capabilities = capabilities
    self.reader = DeviceRootInventoryReader(nodeLimit: nodeLimit)
  }

  public var consumedRevision: UInt64? { reader.consumedRevision }
  public var outstandingTransactionRevision: UInt64? { activeRevision }
  public var mirroredNodes: Set<UInt64> { mirror.nodes }

  private mutating func retireIfFinished() -> Bool {
    guard let revision = activeRevision, activeExecutor?.finished == true else { return false }
    activeRevision = nil
    activeExecutor = nil
    // The revision is exact by construction. A false answer would mean the
    // consumer's private state was corrupted through type misuse, so leaving
    // the reader outstanding is the fail-closed outcome.
    return reader.commit(revision: revision)
  }

  /// Read the next DeviceRoot revision and start its reconciliation. While a
  /// transaction is active this is explicitly inert apart from reporting that
  /// fact; no bytes are read and no newer generation can pass the older one.
  public mutating func synchronize<T: DeviceRootInventoryTransport>(
    transport: inout T,
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter,
    registry: inout DeviceKitRegistry,
    firmwareEvidence: [DeviceLocation: FirmwareMatchEvidence] = [:],
    discovery input: DeviceKitHotplugDiscoveryInput,
    at now: UInt64
  ) -> Result<DeviceRootHotplugSynchronization, DeviceRootHotplugRejection> {
    if let revision = activeRevision { return .success(.active(revision: revision)) }

    let read: DeviceRootInventoryRead
    switch reader.read(transport: &transport) {
    case .success(let value): read = value
    case .failure(let rejection): return .failure(.read(rejection))
    }

    let revision: UInt64
    let plan: HardwareReconciliationPlan?
    switch read {
    case .unchanged(let current):
      return .success(.unchanged(revision: current))
    case .snapshot(let current, let nodes):
      revision = current
      plan = mirror.planSnapshot(nodes, registry: registry, firmwareEvidence: firmwareEvidence)
    case .changes(let current, let events):
      revision = current
      plan = mirror.planEvents(events, registry: registry, firmwareEvidence: firmwareEvidence)
    }
    guard let plan else { return .failure(.mirrorRejectedBatch) }
    guard var executor = DeviceKitHotplugShellExecutor(plan: plan, capabilities: capabilities)
    else { return .failure(.overlappingRemovalRoots) }

    let outcome = executor.start(
      runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
      discovery: input, at: now)
    activeExecutor = executor
    activeRevision = revision
    let finished = retireIfFinished()
    return .success(.started(revision: revision, outcome: outcome, finished: finished))
  }

  /// Retry one outstanding removal invocation whose transport was lost. The
  /// exact retokened invocation has already reached capabilities when a value
  /// is returned.
  public mutating func retry(_ call: HardwareRemovalBatchCall) -> HardwareRemovalBatchCall? {
    activeExecutor?.retry(call)
  }

  /// Feed one driver answer into the active transaction. Completion effects
  /// are invoked by the embedded shell executor before this returns; when the
  /// batch-wide barrier finishes, the DeviceRoot revision is consumed in the
  /// same serialized edge.
  public mutating func complete(
    _ call: HardwareRemovalBatchCall, result: Result<Void, DriverError>,
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter,
    registry: inout DeviceKitRegistry,
    discovery input: DeviceKitHotplugDiscoveryInput,
    at now: UInt64
  ) -> Result<DeviceKitHotplugCompletion, DeviceRootHotplugRejection> {
    guard var executor = activeExecutor else { return .failure(.noActiveTransaction) }
    let outcome = executor.complete(
      call, result: result, runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: input, at: now)
    activeExecutor = executor
    _ = retireIfFinished()
    return .success(outcome)
  }

  /// Retry publication after policy or capacity evidence is repaired. A
  /// finished publication consumes the DeviceRoot revision atomically with
  /// the transaction's retirement.
  public mutating func publish(
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter,
    registry: inout DeviceKitRegistry,
    discovery input: DeviceKitHotplugDiscoveryInput,
    at now: UInt64
  ) -> Result<DeviceKitHotplugPublication, DeviceRootHotplugRejection> {
    guard var executor = activeExecutor else { return .failure(.noActiveTransaction) }
    let publication = executor.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
      discovery: input, at: now)
    activeExecutor = executor
    _ = retireIfFinished()
    return .success(publication)
  }
}
