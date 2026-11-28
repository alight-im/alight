/// Copy-mode bridge from pump egress to the interface transmit queue
/// (COMPOSITION.md §4): the publication adapter that makes NetEgress real
/// on an InterfaceTxQueue. Each egress is copied into a bounded frame pool
/// and enqueued as a memory-referenced TxPacket; the queue's fair scheduler
/// then applies departure times, per-flow finish times and background
/// yielding exactly as §21.5 specifies. Zero-copy TX — endpoint writes
/// pinned at the source, never copied — is the deeper composition this
/// bridge's shape anticipates: the copy lives only in the pool fill, the
/// queue path is already reference-based.
///
/// Serialized with the owning NetPump: composition calls publish from the
/// pump's emit path and drain on timers/writable notifications.
public final class NetTxBridge {
  /// Class-boxed because InterfaceTxQueue is noncopyable.
  private final class QueueBox {
    var queue: InterfaceTxQueue
    init(_ queue: consuming InterfaceTxQueue) { self.queue = queue }
  }
  private let box: QueueBox
  /// Frame pool: slotCount fixed-size frames in one allocation. memory is a
  /// stable nonzero identifier; offsets index into it.
  private let pool: UnsafeMutableRawBufferPointer
  private let slotBytes: Int, slotCount: Int
  private var free: [Int]
  /// pool-slot index per outstanding pin token.
  private var slotOfPin: [UInt64: Int] = [:]
  /// flow identity per pin, for the transmit handoff.
  private var flowOfPin: [UInt64: UInt64] = [:]
  private var nextPin: UInt64 = 0
  /// QoS/policy attribution for enqueued packets: composition maps the pump
  /// connection id (zero for datagrams) to the owning process koid.
  private let attribute: (UInt64) -> UInt64
  private let memoryId: UInt64 = 1

  public init?(
    slots: Int, slotBytes: Int, queuePackets: Int, queueFlows: Int,
    attribute: @escaping (UInt64) -> UInt64
  ) {
    guard slots > 0, slotBytes >= 128, queuePackets > 0, queueFlows > 0 else { return nil }
    self.slotBytes = slotBytes
    slotCount = slots
    pool = UnsafeMutableRawBufferPointer.allocate(byteCount: slots * slotBytes, alignment: 4096)
    free = Array((0..<slots).reversed())
    let packets = UnsafeMutableBufferPointer<TxSlot>.allocate(capacity: queuePackets)
    let flows = UnsafeMutableBufferPointer<TxFlow>.allocate(capacity: queueFlows)
    packets.initialize(repeating: TxSlot())
    flows.initialize(repeating: TxFlow())
    box = QueueBox(InterfaceTxQueue(packets: packets, flows: flows))
    self.attribute = attribute
  }

  deinit { pool.deallocate() }

  /// Copy one egress into the pool and enqueue it. False when the packet is
  /// malformed for the queue or the pool/queue is full — the pump keeps its
  /// output retryable, so a full queue is backpressure, not loss.
  public func publish(_ egress: NetEgress) -> Bool {
    guard egress.bytes.count <= slotBytes, !free.isEmpty, let process = Optional(attribute(egress.connection)),
      process != 0
    else { return false }
    let slot = free.removeLast()
    let offset = slot * slotBytes
    egress.bytes.withUnsafeBytes { src in
      UnsafeMutableRawBufferPointer(rebasing: pool[offset..<offset + egress.bytes.count])
        .copyMemory(from: src)
    }
    var pinToken: UInt64 = 0
    let key = box.queue.enqueue(
      TxPacket(
        process: process, flow: egress.flow, memory: memoryId, offset: UInt64(offset),
        bytes: UInt32(egress.bytes.count), notBefore: egress.notBefore,
        background: egress.background),
      allowed: { _, _ in true },
      pin: { _, _, _, _ in
        nextPin &+= 1
        pinToken = nextPin
        self.slotOfPin[pinToken] = slot
        self.flowOfPin[pinToken] = egress.flow
        return pinToken
      })
    if key == 0 {
      free.append(slot)
      return false
    }
    return true
  }

  /// Transmit everything due: the fair scheduler picks in finish-time
  /// order, departure times gate eligibility, background yields under
  /// congestion. Synchronous completion model — a successful transmit
  /// completes immediately and returns its pool slot. `transmit` receives
  /// the wire bytes and flow identity; false means retry later (ring full).
  /// Returns the number of packets transmitted.
  @discardableResult
  public func drain(at now: UInt64, congested: Bool, transmit: (ArraySlice<UInt8>, UInt64) -> Bool)
    -> Int
  {
    var sent = 0
    while true {
      var key: UInt64 = 0
      var epoch: UInt64 = 0
      // Transmit inside the publish closure: false there means nothing was
      // published, so ring backpressure leaves the packet queued for retry
      // rather than stuck in the published-but-incomplete state.
      let dispatched = box.queue.dispatch(now: now, congested: congested) { e, k, pin, n in
        guard let slot = slotOfPin[pin], let flow = flowOfPin[pin] else { return false }
        let copy = Array(
          UnsafeRawBufferPointer(rebasing: pool[slot * slotBytes..<slot * slotBytes + Int(n)]))
        guard transmit(copy[...], flow) else { return false }
        key = k
        epoch = e
        return true
      }
      guard dispatched else { break }
      sent += 1
      _ = box.queue.complete(epoch: epoch, key: key) { _, pin, _ in
        if let slot = self.slotOfPin.removeValue(forKey: pin) {
          self.free.append(slot)
        }
        self.flowOfPin.removeValue(forKey: pin)
      }
    }
    return sent
  }
}
