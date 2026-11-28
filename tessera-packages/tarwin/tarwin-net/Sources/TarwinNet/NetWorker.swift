/// Serialized network worker (WORKER.md): the object a tarwind network task
/// instantiates per interface generation. Owns the pump, the transmit
/// bridge, the endpoint object table and the outstanding-operation queues;
/// `runPass` is the loop pass — ingress, timers, operations, egress,
/// loopback — in the order WORKER.md §4 fixes.
///
/// Serialization: the owning task is the only caller. Nothing here locks;
/// syscall handlers submit into queues, the loop completes operations
/// through port rings. Type-erased operations are closures because the
/// Endpoint* operation types are generic over the caller's port kind —
/// the submission seam erases that parameter, never the completion
/// semantics.
public final class NetWorker {
  /// Endpoint object binding states (WORKER.md §2.1). Keyed by object koid.
  public enum Binding {
    /// Fresh from endpointCreate; options settable, nothing else.
    case unbound
    /// Listening: the pump listener id.
    case listener(UInt64)
    /// A stream: the pump connection id, plus the MPTCP session id when
    /// the connection adopted or was created with one.
    case stream(connection: UInt64, session: UInt64?)
    /// A datagram endpoint: the mailbox koid is the key itself.
    case datagram
  }

  /// One outstanding asynchronous operation. `poll` returns true once the
  /// operation completed — the worker drops it then. Completion posting is
  /// inside the closure: the port ring types stay at the submission seam.
  public struct Operation {
    public var poll: (UInt64) -> Bool
    public init(poll: @escaping (UInt64) -> Bool) { self.poll = poll }
  }

  public let pump: NetPump
  /// nil until composition attaches one — loopback-only workers need none.
  public var bridge: NetTxBridge?
  /// Interface index and epoch this generation serves.
  public let interface: UInt32
  public let epoch: UInt64
  /// Endpoint object koid → binding.
  private(set) var endpoints: [UInt64: Binding] = [:]
  /// Outstanding operations in submission order. FIFO polling is fair
  /// across connections because every operation polls once per pass.
  private var operations: [Operation] = []
  /// Wire frames ingress hooks hand the loop, oldest first.
  private var ingressQueue: [[UInt8]] = []
  /// Entropy source for listener promotion (unpredictable ISS).
  private let entropy: () -> (UInt32, UInt32?)

  public init(
    capacity: Int, interface: UInt32, epoch: UInt64, bridge: NetTxBridge? = nil,
    entropy: @escaping () -> (UInt32, UInt32?)
  ) {
    pump = NetPump(capacity: capacity)
    self.interface = interface
    self.epoch = epoch
    self.bridge = bridge
    self.entropy = entropy
  }

  // MARK: - submission seam (syscall-handler side)

  /// Bind a freshly created endpoint object. False when the koid is
  /// already bound — object identity is unique by construction, so a
  /// collision means a kernel object-table bug, not user error.
  @discardableResult
  public func createEndpoint(koid: UInt64) -> Bool {
    guard endpoints[koid] == nil else { return false }
    endpoints[koid] = .unbound
    return true
  }

  /// Drop the binding when the endpoint object is destroyed.
  public func destroyEndpoint(koid: UInt64) {
    endpoints[koid] = nil
  }

  /// Current binding of one endpoint object.
  public func binding(of koid: UInt64) -> Binding? { endpoints[koid] }

  /// Rebind — state transitions are worker-internal; the seam exposes this
  /// for the syscall surface slices that implement them.
  func rebind(_ koid: UInt64, to binding: Binding) {
    endpoints[koid] = binding
  }

  /// Submit one asynchronous operation. Polled once per pass in FIFO
  /// order until its closure reports completion.
  public func submit(_ operation: Operation) {
    operations.append(operation)
  }

  /// Queue one ingress wire frame — RX-ring delivery or loopback
  /// reinjection both arrive here; the pass orders them.
  public func deliver(_ frame: [UInt8]) {
    ingressQueue.append(frame)
  }

  /// Promoted connection ids in completion order — the accept queue of
  /// WORKER.md §3: endpointAccept operations match against these. Filled
  /// by listener promotion inside inputWire/drainLoopback.
  private(set) var promotions: [UInt64] = []

  /// Take the oldest promoted connection id, if any.
  public func nextPromotion() -> UInt64? {
    promotions.isEmpty ? nil : promotions.removeFirst()
  }

  /// Frames the most recent pass published for the driver. Composition
  /// drains these onto TX rings after the pass; tests inspect them.
  /// NetEgress keeps pacing attribution so a real bridge drain honors
  /// departure times — when a bridge is attached, publish goes through it
  /// instead and this stays empty.
  private(set) var driverQueue: [NetEgress] = []

  /// Take the driver-bound frames published since the last drain.
  public func drainDriver() -> [NetEgress] {
    let out = driverQueue
    driverQueue = []
    return out
  }

  // MARK: - the loop pass

  /// One serialized pass (WORKER.md §4): ingress demux, timer expiry,
  /// operation polling, then loopback reinjection inside the same pass —
  /// the ≤ 8 µs loopback target forbids a cross-pass hop.
  ///
  /// `permit`/`datagramPermit` are the packet-filter probes of §21.3.2;
  /// the worker itself is policy-free.
  public func runPass(
    at now: UInt64,
    permit: (TcpSegment) -> Bool = { _ in true },
    datagramPermit: (UInt64, UInt32, [UInt8]) -> Bool = { _, _, _ in true }
  ) {
    let publish = publishEgress

    // 1. ingress: every queued frame through the wire chain.
    while !ingressQueue.isEmpty {
      let frame = ingressQueue.removeFirst()
      _ = pump.inputWire(
        frame, interface: interface, epoch: epoch, mtu: 1500, at: now,
        permit: permit, initial: entropy, canPromote: { true },
        accept: { self.promotions.append($0) }, datagramPermit: datagramPermit, publish: publish)
    }

    // 2. timers: retransmission, persist, TLP, keepalive, cork, sessions.
    pump.expire(at: now, publish: publish)

    // 3. operations: poll each once; drop the completed.
    var remaining: [Operation] = []
    for var operation in operations {
      if !operation.poll(now) { remaining.append(operation) }
    }
    operations = remaining

    // 4. loopback: reinject inside the same pass until empty. Egress a
    //    looped frame produces re-enters ingress immediately.
    while pump.loopbackPending {
      _ = pump.drainLoopback(
        interface: interface, epoch: epoch, mtu: 1500, at: now,
        permit: permit, initial: entropy, canPromote: { true },
        accept: { self.promotions.append($0) }, datagramPermit: datagramPermit, publish: publish)
    }
  }

  /// Egress publication seam: with a bridge attached, frames enter the
  /// fair queue; without one they accumulate for direct driver drain.
  private func publishEgress(_ egress: NetEgress) -> Bool {
    if let bridge { return bridge.publish(egress) }
    driverQueue.append(egress)
    return true
  }
}
