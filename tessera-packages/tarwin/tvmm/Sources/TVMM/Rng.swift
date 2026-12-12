// Virtio 1.3 §5.4 entropy device: one request queue whose descriptors are
// entirely device-writable. The host entropy service is grant-scoped to this
// VM; empty means not ready, never a reason to synthesize or reuse bytes.
public struct VirtioRNG {
  public let function: VirtioPCIFunction
  public let quota: UInt64
  private let backend: RngBackend

  public init?(queueSize: UInt16, vectors: UInt16, quota: UInt64, host: any EntropyHost) {
    guard quota > 0 else { return nil }
    let backend = RngBackend(host, quota: min(quota, DeviceIoLimit.bytes))
    guard
      let function = VirtioPCIFunction(
        device: 4, classCode: 0xff0000,
        features: (1 << 32) | VirtioPCITransportFeature.indirectAndEventIndex,
        queues: [queueSize],
        vectors: vectors, configLength: 0, backend: backend)
    else { return nil }
    self.quota = min(quota, DeviceIoLimit.bytes)
    self.backend = backend
    self.function = function
    backend.function = function
  }

  // Called on the serialized VM device loop after entropy becomes ready or a
  // continuation was scheduled. A second guest kick is never required.
  @discardableResult public func resume() -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(0)
    else { return false }
    return backend.kick(queue: 0, layout: function.common.queues[0])
  }

  static func transfer(segments: [Segment], quota: UInt64, host: any EntropyHost) -> QueueTransfer {
    var size: UInt64 = 0
    for span in segments {
      guard span.writable, span.length <= DeviceIoLimit.bytes - size,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address
      else { return .invalid }
      size += span.length
    }
    guard size != 0 else { return .complete(0) }
    return host.withPinnedPayload(segments) {
      let capacity = min(size, quota)
      let bytes = host.entropy(Int(capacity))
      guard !bytes.isEmpty else { return .waitForHost }
      guard UInt64(bytes.count) <= capacity else { return .invalid }
      guard scatterDeviceReply(segments, bytes, host.writeByte) else { return .invalid }
      return .complete(UInt64(bytes.count))
    }
  }
}

// One VM's pinned RAM and bounded secure-entropy service. reset drains I/O
// and drops ring pins and watchers. schedule enqueues (never reenters); when
// waiting, arm a level-triggered readiness event so existing entropy is not
// missed. entropy returns at most capacity bytes and is nonblocking.
public protocol EntropyHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func writeByte(_ address: UInt64, _ value: UInt8)
  func entropy(_ capacity: Int) -> [UInt8]
  func schedule(waitingForEntropy: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

private final class RngBackend: VirtioPCIBackend {
  let host: any EntropyHost
  let quota: UInt64
  weak var function: VirtioPCIFunction?
  var pump: QueuePump?
  var master = false
  var ram: GuestAperture { host.ram }

  init(_ host: any EntropyHost, quota: UInt64) {
    self.host = host
    self.quota = quota
  }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue == 0, pump == nil, host.pin(layout: layout) else { return false }
    pump = QueuePump(slots: Int(layout.size))
    return true
  }
  func reset() -> Bool {
    guard host.reset() else { return false }
    pump = nil
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled && pump != nil { host.schedule(waitingForEntropy: false) }
    return true
  }
  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue == 0, master, let function, var pump else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { VirtioRNG.transfer(segments: $0, quota: quota, host: host) },
      interrupt: { delivered = function.queueInterrupt(0) })
    self.pump = pump
    if result == .waiting || result == .reschedule {
      host.schedule(waitingForEntropy: result == .waiting)
    }
    return result != .broken && delivered
  }
  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }
  func readConfig(offset: Int, width: Int) -> UInt64? { nil }
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  // The device holds nothing of its own between requests: its state is
  // where its queue stands.
  func stoppedState() -> [UInt8]? {
    guard stoppedMasterMatches(master, function: function) else { return nil }
    return encodeQueues([pump], master: master)
  }
  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard pump == nil, let state = decodeQueues(bytes, count: 1, layouts: queues),
      stoppedMasterMatches(state.master, function: function)
    else {
      return false
    }
    if let position = state.queues[0] {
      guard pin(queue: 0, layout: queues[0]) else { return false }
      pump?.nextAvail = position.nextAvail
      pump?.nextUsed = position.nextUsed
      pump?.broken = position.broken
    }
    // A buffer the guest posted before the state was taken is filled now.
    return setBusMaster(state.master)
  }
}
