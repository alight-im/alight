import VirtioGuest

/// Whether one positive byte range rooted at `address` is representable in
/// the machine's UInt64 address space without wrapping past its end.
func virtioFSRangeFits(_ address: UInt64, _ bytes: Int) -> Bool {
  guard bytes > 0 else { return false }
  return UInt64(bytes - 1) <= UInt64.max - address
}

/// Whether two positive half-open address ranges overlap. The comparison is
/// made from the lower start address rather than by adding an exclusive end,
/// so hostile device geometry cannot trap or wrap while being validated.
func virtioFSRangesOverlap(
  _ firstAddress: UInt64, _ firstBytes: Int,
  _ secondAddress: UInt64, _ secondBytes: Int
) -> Bool {
  guard virtioFSRangeFits(firstAddress, firstBytes),
    virtioFSRangeFits(secondAddress, secondBytes)
  else { return true }
  if firstAddress <= secondAddress {
    return secondAddress - firstAddress < UInt64(firstBytes)
  }
  return firstAddress - secondAddress < UInt64(secondBytes)
}

/// The outcome of polling a virtio-fs request completion ring.
public enum VirtioFSQueuePoll: Equatable {
  case empty
  /// The live transaction completed with this many bytes in the writable reply span.
  case completed(Int)
  /// Device-visible queue state was malformed or the live request can no longer be trusted.
  case broken
}

/// Serialized split-queue state for one synchronous virtio-fs transaction.
///
/// FUSE is message-framed. This owner publishes one descriptor chain whose
/// device-readonly prefix is one complete request frame and whose writable
/// suffix is one contiguous reply span. One live transaction is deliberate:
/// the client is synchronous and the staging pins are exclusive, while the
/// queue state still uses real virtio descriptor/available/used ordering.
/// The owner does not copy bytes, program registers or interpret FUSE; it
/// enforces the ownership facts that make those layers safe.
public struct VirtioFSTransactions {
  private var ring = SplitQueue()
  private var nextCookie: UInt64 = 0
  private var liveCookie: UInt64 = 0
  public private(set) var broken = false

  /// Creates queue state for a power-of-two descriptor count of at least two,
  /// the minimum size of one request/reply chain.
  public init?(descriptorCount: Int) {
    guard descriptorCount >= 2, ring.initialize(descriptorCount) else { return nil }
  }

  /// Whether a request has been published and not yet retired by a valid completion.
  public var live: Bool { liveCookie != 0 }

  /// Publish one complete FUSE input frame and its writable reply capacity.
  /// A FUSE input header is forty bytes and the smallest successful output
  /// header is sixteen; shorter spans are never valid protocol frames.
  public mutating func submit(
    frameBytes: UInt32,
    requestIova: UInt64,
    replyIova: UInt64,
    replyCapacity: UInt32,
    descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    available: (Int, UInt16) -> Void,
    publish: (UInt16) -> Void
  ) -> Bool {
    guard !broken, liveCookie == 0, nextCookie != .max, frameBytes >= 40,
      replyCapacity >= 16
    else { return false }
    let cookie = nextCookie + 1
    let parts = [
      Segment(iova: requestIova, length: frameBytes, deviceWrites: false),
      Segment(iova: replyIova, length: replyCapacity, deviceWrites: true),
    ]
    guard ring.submit(cookie, parts, descriptor, available, publish) else { return false }
    nextCookie = cookie
    liveCookie = cookie
    return true
  }

  /// Consume at most one completion. A completion for another cookie, an
  /// impossible used index or fewer bytes than a FUSE output header breaks
  /// the queue because reusing the pins or protocol session would guess the
  /// outcome of damaged device state.
  public mutating func poll(
    acquireUsed: () -> UInt16,
    usedID: (Int) -> UInt32,
    usedLength: (Int) -> UInt32
  ) -> VirtioFSQueuePoll {
    guard !broken else { return .broken }
    guard liveCookie != 0 else { return .empty }
    switch ring.consume(acquireUsed, usedID, usedLength) {
    case .empty:
      return .empty
    case .broken:
      broken = true
      return .broken
    case .completed(let used):
      guard used.cookie == liveCookie, used.written >= 16 else {
        broken = true
        return .broken
      }
      liveCookie = 0
      return .completed(Int(used.written))
    }
  }

  /// Mark the queue terminal. Queue reset, slow-path draining and pin release
  /// remain composition responsibilities because they depend on whether the
  /// device was reset, removed or merely timed out by policy.
  public mutating func stop() {
    broken = true
    liveCookie = 0
  }
}

/// Split-ring device-memory access supplied by virtio-fs composition.
/// Callbacks have the meanings of `SplitQueue`; they must implement
/// little-endian device memory with the virtio-required acquire/release
/// ordering. `waitForCompletion` is the scheduler and timeout boundary: it
/// may sleep for an interrupt, yield a polling loop or enforce removal.
public struct VirtioFSQueueAccess {
  public var descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void
  public var available: (Int, UInt16) -> Void
  public var publish: (UInt16) -> Void
  public var acquireUsed: () -> UInt16
  public var usedID: (Int) -> UInt32
  public var usedLength: (Int) -> UInt32
  public var notify: () -> Void
  public var waitForCompletion: () -> Bool

  public init(
    descriptor: @escaping (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
    available: @escaping (Int, UInt16) -> Void,
    publish: @escaping (UInt16) -> Void,
    acquireUsed: @escaping () -> UInt16,
    usedID: @escaping (Int) -> UInt32,
    usedLength: @escaping (Int) -> UInt32,
    notify: @escaping () -> Void,
    waitForCompletion: @escaping () -> Bool
  ) {
    self.descriptor = descriptor
    self.available = available
    self.publish = publish
    self.acquireUsed = acquireUsed
    self.usedID = usedID
    self.usedLength = usedLength
    self.notify = notify
    self.waitForCompletion = waitForCompletion
  }
}

/// DMA cache and ownership maintenance for virtio-fs staging pins. Pin
/// construction, IOMMU translation, revocation, draining and erasure are not
/// hidden in the filesystem package; these closures perform only the exact
/// cache/ownership transition needed around one completed transaction.
public struct VirtioFSDmaBoundary {
  public var prepareOutput: (UnsafeRawBufferPointer) -> Bool
  public var prepareInput: (UnsafeMutableRawBufferPointer) -> Bool
  public var completeOutput: (UnsafeRawBufferPointer) -> Bool
  public var completeInput: (UnsafeMutableRawBufferPointer, Int) -> Bool

  public init(
    prepareOutput: @escaping (UnsafeRawBufferPointer) -> Bool,
    prepareInput: @escaping (UnsafeMutableRawBufferPointer) -> Bool,
    completeOutput: @escaping (UnsafeRawBufferPointer) -> Bool,
    completeInput: @escaping (UnsafeMutableRawBufferPointer, Int) -> Bool
  ) {
    self.prepareOutput = prepareOutput
    self.prepareInput = prepareInput
    self.completeOutput = completeOutput
    self.completeInput = completeInput
  }
}

/// DMA cache and ownership maintenance for a hiprio one-way staging pin.
/// There is deliberately no input half: FORGET, BATCH_FORGET and INTERRUPT
/// produce no FUSE reply bytes, so giving the device writable memory would
/// create authority the protocol never uses.
public struct VirtioFSOneWayDmaBoundary {
  public var prepareOutput: (UnsafeRawBufferPointer) -> Bool
  public var completeOutput: (UnsafeRawBufferPointer) -> Bool

  public init(
    prepareOutput: @escaping (UnsafeRawBufferPointer) -> Bool,
    completeOutput: @escaping (UnsafeRawBufferPointer) -> Bool
  ) {
    self.prepareOutput = prepareOutput
    self.completeOutput = completeOutput
  }
}

/// A synchronous `FuseMessageTransport` for virtio-fs queue zero.
///
/// Queue zero exists so interrupt and forget traffic is not trapped behind
/// full ordinary request queues. This transport enforces the matching wire
/// shape: exactly one device-readonly descriptor, no writable reply capacity
/// and a zero-length used completion. The used completion is still required
/// because it is the terminal DMA-retirement edge for the request pin; a
/// fire-and-forget write without that edge could let composition unpin memory
/// while the device still owned it. Ordinary traffic and nonzero reply
/// capacity are protocol misuse and terminate the transport rather than being
/// silently routed through the wrong queue.
public final class VirtioFSHighPriorityTransport: FuseMessageTransport {
  private var ring = SplitQueue()
  private var nextCookie: UInt64 = 0
  private var liveCookie: UInt64 = 0
  private let access: VirtioFSQueueAccess
  private let dma: VirtioFSOneWayDmaBoundary
  private let requestPin: UnsafeMutableRawBufferPointer
  private let requestIova: UInt64
  private var open = true

  /// Create the transport over an already installed hiprio queue. The pin
  /// must be exclusively owned for the life of the object and large enough
  /// for every frame the client sends.
  public init?(
    descriptorCount: Int,
    requestPin: UnsafeMutableRawBufferPointer,
    requestIova: UInt64,
    access: VirtioFSQueueAccess,
    dma: VirtioFSOneWayDmaBoundary
  ) {
    guard descriptorCount >= 1, requestPin.count >= 40,
      requestPin.count <= Int(UInt32.max), requestPin.baseAddress != nil,
      ring.initialize(descriptorCount)
    else { return nil }
    self.access = access
    self.dma = dma
    self.requestPin = requestPin
    self.requestIova = requestIova
  }

  private func close() {
    open = false
    liveCookie = 0
  }

  /// Make later operations fail. Device reset and pin retirement remain with
  /// the composition that owns queue zero.
  public func invalidate() { close() }

  private static func littleEndian32(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
    UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
      | UInt32(bytes[3]) << 24
  }

  /// Perform one one-way transaction. A successful result is the empty array
  /// required by `FuseClient`; nil is terminal transport failure, never a
  /// dropped or partially consumed request.
  public func exchange(_ frame: [UInt8], highPriority: Bool, replyCapacity: Int) -> [UInt8]? {
    guard open, highPriority, replyCapacity == 0, frame.count >= 40,
      frame.count <= requestPin.count, frame.count <= Int(UInt32.max),
      liveCookie == 0, nextCookie != .max
    else {
      close()
      return nil
    }
    let declaredInput = frame.withUnsafeBytes { Self.littleEndian32($0) }
    let opcode = FuseWire.readU32(frame, 4)
    guard declaredInput == UInt32(frame.count),
      opcode == FuseWire.forget || opcode == FuseWire.batchForget || opcode == FuseWire.interrupt
    else {
      close()
      return nil
    }
    frame.withUnsafeBytes { source in
      requestPin.copyMemory(from: source)
    }
    let output = UnsafeRawBufferPointer(start: requestPin.baseAddress, count: frame.count)
    let cookie = nextCookie &+ 1
    guard dma.prepareOutput(output) else {
      close()
      return nil
    }
    guard ring.submit(
      cookie,
      [Segment(iova: requestIova, length: UInt32(frame.count), deviceWrites: false)],
      access.descriptor, access.available, access.publish)
    else {
      // The frame never reached the device, but its cache ownership did.
      // Retire that successful preparation before the terminal close so the
      // exclusive pin is never left in device ownership by a local queue
      // failure. The transport remains failed even if this best-effort
      // inverse fails; composition still owns reset and pin teardown.
      _ = dma.completeOutput(output)
      close()
      return nil
    }
    nextCookie = cookie
    liveCookie = cookie
    access.notify()

    while true {
      switch ring.consume(
        access.acquireUsed, access.usedID, access.usedLength)
      {
      case .completed(let used):
        guard used.cookie == liveCookie, used.written == 0 else {
          close()
          return nil
        }
        liveCookie = 0
        guard dma.completeOutput(output) else {
          close()
          return nil
        }
        return []
      case .empty:
        guard access.waitForCompletion() else {
          close()
          return nil
        }
      case .broken:
        close()
        return nil
      }
    }
  }
}

/// Routes one serialized FUSE client across the two virtio-fs queue lanes.
///
/// This composition object is deliberately not a fallback or retry layer. The
/// `highPriority` bit in `FuseMessageTransport` is exact routing authority:
/// FORGET, BATCH_FORGET and INTERRUPT go only to the queue-zero transport and
/// every ordinary frame goes only to its ordinary request queue transport.
/// Each lane keeps its own strict shape, DMA and failure semantics. In
/// particular an ordinary transport is never asked to carry one-way traffic
/// merely because queue zero failed, and queue zero is never given writable
/// reply authority for ordinary work.
public final class VirtioFSLaneRouter: FuseMessageTransport {
  private let ordinary: FuseMessageTransport
  private let hiprio: FuseMessageTransport

  public init(ordinary: FuseMessageTransport, hiprio: FuseMessageTransport) {
    self.ordinary = ordinary
    self.hiprio = hiprio
  }

  /// Ending a routed session ends both physical lanes. There is no lane of
  /// last resort: ordinary traffic must never fall into queue zero and hiprio
  /// traffic must never wait behind ordinary request descriptors.
  public func invalidate() {
    ordinary.invalidate()
    hiprio.invalidate()
  }

  public func exchange(_ frame: [UInt8], highPriority: Bool, replyCapacity: Int) -> [UInt8]? {
    if highPriority {
      return hiprio.exchange(frame, highPriority: true, replyCapacity: replyCapacity)
    }
    return ordinary.exchange(frame, highPriority: false, replyCapacity: replyCapacity)
  }
}

/// A synchronous `FuseMessageTransport` over one ordinary virtio-fs request
/// queue.
///
/// The adapter publishes IOVAs only, copies exactly one complete frame into
/// the device-readonly pin, waits for the device-retired completion, performs
/// cache maintenance and copies exactly the completed frame out. A reply
/// whose internal length differs from the virtio written byte count is
/// terminal, as are timeout, removal, reset, malformed ring state or cache
/// maintenance failure. No partial prefix or retry can know whether the host
/// performed the mutation.
///
/// High-priority one-way traffic is deliberately not multiplexed onto this
/// ordinary queue. `VirtioFSHighPriorityTransport` owns queue zero for
/// FORGET, INTERRUPT and BATCH_FORGET; composition wires the two transports
/// to disjoint staging instead of weakening either queue contract.
public final class VirtioFSSynchronousTransport: FuseMessageTransport {
  private var transactions: VirtioFSTransactions
  private let access: VirtioFSQueueAccess
  private let dma: VirtioFSDmaBoundary
  private let requestPin: UnsafeMutableRawBufferPointer
  private let requestIova: UInt64
  private let replyPin: UnsafeMutableRawBufferPointer
  private let replyIova: UInt64
  private var open = true

  /// Creates the transport over an already installed ordinary request queue.
  /// Host spans and device address ranges must be disjoint, exclusively
  /// owned and valid for the life of this object.
  public init?(
    descriptorCount: Int,
    requestPin: UnsafeMutableRawBufferPointer,
    requestIova: UInt64,
    replyPin: UnsafeMutableRawBufferPointer,
    replyIova: UInt64,
    access: VirtioFSQueueAccess,
    dma: VirtioFSDmaBoundary
  ) {
    guard let transactions = VirtioFSTransactions(descriptorCount: descriptorCount),
      requestPin.count >= 40, replyPin.count >= 16,
      requestPin.count <= Int(UInt32.max), replyPin.count <= Int(UInt32.max),
      let requestHost = requestPin.baseAddress, let replyHost = replyPin.baseAddress,
      !virtioFSRangesOverlap(
        UInt64(UInt(bitPattern: requestHost)), requestPin.count,
        UInt64(UInt(bitPattern: replyHost)), replyPin.count),
      !virtioFSRangesOverlap(requestIova, requestPin.count, replyIova, replyPin.count)
    else { return nil }
    self.transactions = transactions
    self.requestPin = requestPin
    self.requestIova = requestIova
    self.replyPin = replyPin
    self.replyIova = replyIova
    self.access = access
    self.dma = dma
  }

  private func close() {
    open = false
    transactions.stop()
  }

  /// Make all later exchanges fail. Device reset, interrupt draining and pin
  /// retirement remain with composition, which knows which one happened.
  public func invalidate() { close() }

  private static func littleEndian32(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
    UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
      | UInt32(bytes[3]) << 24
  }

  /// Perform exactly one framed transaction. Returning nil means the
  /// transport is terminal; callers never receive a prefix whose server-side
  /// effect is uncertain.
  public func exchange(_ frame: [UInt8], highPriority: Bool, replyCapacity: Int) -> [UInt8]? {
    guard open, !highPriority, frame.count >= 40, frame.count <= requestPin.count,
      frame.count <= Int(UInt32.max), replyCapacity >= 16,
      replyCapacity <= replyPin.count, replyCapacity <= Int(UInt32.max)
    else {
      close()
      return nil
    }
    // The input frame must be internally exact before publication. A client
    // bug is not something the device may observe as a different frame.
    let declaredInput = frame.withUnsafeBytes { Self.littleEndian32($0) }
    guard declaredInput == UInt32(frame.count) else {
      close()
      return nil
    }

    let output = UnsafeRawBufferPointer(start: requestPin.baseAddress, count: frame.count)
    let input = UnsafeMutableRawBufferPointer(start: replyPin.baseAddress, count: replyCapacity)
    frame.withUnsafeBytes { source in
      requestPin.copyMemory(from: source)
    }
    guard dma.prepareOutput(output) else {
      close()
      return nil
    }
    guard dma.prepareInput(input) else {
      // No descriptor was published, so the successful output preparation
      // still has an exact inverse. The failed input preparation's ownership
      // is already terminal damage and remains part of composition teardown.
      _ = dma.completeOutput(output)
      close()
      return nil
    }
    guard transactions.submit(
      frameBytes: UInt32(frame.count), requestIova: requestIova,
      replyIova: replyIova, replyCapacity: UInt32(replyCapacity),
      descriptor: access.descriptor, available: access.available, publish: access.publish)
    else {
      // A local queue rejection occurs before device visibility. Undo both
      // successful cache/ownership preparations with zero bytes written;
      // after timeout or device damage no such safe inverse exists and the
      // composition must reset or drain instead.
      _ = dma.completeOutput(output)
      _ = dma.completeInput(input, 0)
      close()
      return nil
    }
    access.notify()

    var written: Int?
    while written == nil {
      switch transactions.poll(
        acquireUsed: access.acquireUsed, usedID: access.usedID,
        usedLength: access.usedLength)
      {
      case .completed(let amount): written = amount
      case .empty:
        guard access.waitForCompletion() else {
          close()
          return nil
        }
      case .broken:
        close()
        return nil
      }
    }
    guard let amount = written, amount <= replyCapacity else {
      close()
      return nil
    }
    let outputCompleted = dma.completeOutput(output)
    let inputCompleted = dma.completeInput(input, amount)
    guard outputCompleted, inputCompleted else {
      close()
      return nil
    }
    let reply = UnsafeRawBufferPointer(start: replyPin.baseAddress, count: amount)
    guard amount >= 16, Self.littleEndian32(reply) == UInt32(amount) else {
      close()
      return nil
    }
    return Array(reply)
  }
}
