// §27.3 typed hook contexts. Every kernel hook site builds its context with
// one of these constructors, so the lanes a probe was verified against
// (`ProbeContextLayout`) are filled by exactly one definition per hook family
// instead of by each calling package's idea of the order. Unused lanes are
// zero: a probe can never read a stale word left by an earlier hit.

/// §27.3 "Switches, wake-ups, migrations".
public enum ProbeSchedulerEvent: UInt64, Sendable {
  case contextSwitch = 1
  case wakeUp = 2
  case migration = 3
}

/// §27.3 "Requests and completions" for block and file hooks.
public enum ProbeIOEvent: UInt64, Sendable {
  case request = 1
  case completion = 2
}

/// §27.3 "A packet on an interface's ingress or egress".
public enum ProbePacketDirection: UInt64, Sendable {
  case ingress = 1
  case egress = 2
}

/// §27.3 "Handle creation, entitlement checks, process creation".
public enum ProbeAuditEvent: UInt64, Sendable {
  case handleCreation = 1
  case entitlementCheck = 2
  case processCreation = 3
}

public struct ProbeContext: Sendable {
  public static let maximumLanes: UInt64 = 11

  public let hook: ProbeHook
  @usableFromInline var words: InlineArray<11, UInt64>

  @usableFromInline
  init(_ hook: ProbeHook) {
    self.hook = hook
    words = .init(repeating: 0)
  }

  /// Number of lanes a probe attached to this hook family may read.
  public var laneCount: UInt64 { ProbeContextLayout.lanes(for: hook) }

  /// Lane `index`, or nil outside this hook family's context. The native
  /// entry trampoline uses the same bound when it hands lanes to the image.
  @inlinable
  public func lane(_ index: UInt64) -> UInt64? {
    index < ProbeContextLayout.lanes(for: hook) ? words[Int(index)] : nil
  }

  /// The lanes as the contiguous little-endian-native words the native entry
  /// receives. The pointer is valid only inside `body` and covers exactly
  /// `laneCount` words.
  @inlinable
  public func withLanes<R>(_ body: (UnsafeBufferPointer<UInt64>) -> R) -> R {
    var copy = words
    let count = Int(ProbeContextLayout.lanes(for: hook))
    return withUnsafeMutablePointer(to: &copy) { pointer in
      pointer.withMemoryRebound(to: UInt64.self, capacity: count) {
        body(UnsafeBufferPointer(start: $0, count: count))
      }
    }
  }

  /// Tracepoint: the record's word count, then at most four record words.
  /// A record longer than four words is not representable and yields nil
  /// rather than a silently truncated context.
  @inlinable
  public static func tracepoint(wordCount: UInt64, word: (UInt64) -> UInt64) -> ProbeContext? {
    guard wordCount <= 4 else { return nil }
    var context = ProbeContext(.tracepoint)
    context.words[0] = wordCount
    var index: UInt64 = 0
    while index < wordCount {
      context.words[Int(1 + index)] = word(index)
      index += 1
    }
    return context
  }

  /// Function entry: the argument count, then at most six integer arguments
  /// of the exported kernel function.
  @inlinable
  public static func functionEntry(
    argumentCount: UInt64, argument: (UInt64) -> UInt64
  ) -> ProbeContext? {
    guard argumentCount <= 6 else { return nil }
    var context = ProbeContext(.entry)
    context.words[0] = argumentCount
    var index: UInt64 = 0
    while index < argumentCount {
      context.words[Int(1 + index)] = argument(index)
      index += 1
    }
    return context
  }

  /// Function exit: the arguments as at entry, then the function's result.
  @inlinable
  public static func functionExit(
    argumentCount: UInt64, argument: (UInt64) -> UInt64, result: UInt64
  ) -> ProbeContext? {
    guard argumentCount <= 6 else { return nil }
    var context = ProbeContext(.exit)
    context.words[0] = argumentCount
    var index: UInt64 = 0
    while index < argumentCount {
      context.words[Int(1 + index)] = argument(index)
      index += 1
    }
    context.words[7] = result
    return context
  }

  /// Scheduler event. For a context switch `thread` is the incoming thread
  /// and both CPU lanes name the switching CPU; for a wake-up `targetCPU` is
  /// the CPU chosen to run the thread; for a migration the thread moves from
  /// `sourceCPU` to `targetCPU`.
  @inlinable
  public static func scheduler(
    _ event: ProbeSchedulerEvent, thread: UInt64, cpu: UInt64, sourceCPU: UInt64,
    targetCPU: UInt64
  ) -> ProbeContext {
    var context = ProbeContext(.scheduler)
    context.words[0] = event.rawValue
    context.words[1] = thread
    context.words[2] = cpu
    context.words[3] = sourceCPU
    context.words[4] = targetCPU
    return context
  }

  /// System-call entry: the call number and its six argument words.
  @inlinable
  public static func systemCallEntry(
    number: UInt64, argument: (UInt64) -> UInt64
  ) -> ProbeContext {
    var context = ProbeContext(.sysEnter)
    context.words[0] = number
    var index: UInt64 = 0
    while index < 6 {
      context.words[Int(1 + index)] = argument(index)
      index += 1
    }
    return context
  }

  /// System-call exit: the entry lanes, then status, detail and the two
  /// result words of the call's reply.
  @inlinable
  public static func systemCallExit(
    number: UInt64, argument: (UInt64) -> UInt64, status: UInt64, detail: UInt64,
    first: UInt64, second: UInt64
  ) -> ProbeContext {
    var context = ProbeContext(.sysExit)
    context.words[0] = number
    var index: UInt64 = 0
    while index < 6 {
      context.words[Int(1 + index)] = argument(index)
      index += 1
    }
    context.words[7] = status
    context.words[8] = detail
    context.words[9] = first
    context.words[10] = second
    return context
  }

  /// Block request or completion. `status` is zero for a request.
  @inlinable
  public static func block(
    _ event: ProbeIOEvent, device: UInt64, request: UInt64, firstBlock: UInt64,
    blockCount: UInt64, quality: UInt64, status: UInt64
  ) -> ProbeContext {
    var context = ProbeContext(.block)
    context.words[0] = event.rawValue
    context.words[1] = device
    context.words[2] = request
    context.words[3] = firstBlock
    context.words[4] = blockCount
    context.words[5] = quality
    context.words[6] = status
    return context
  }

  /// File request or completion. `status` is zero for a request.
  @inlinable
  public static func file(
    _ event: ProbeIOEvent, volume: UInt64, node: UInt64, request: UInt64,
    operation: UInt64, status: UInt64
  ) -> ProbeContext {
    var context = ProbeContext(.fileEvent)
    context.words[0] = event.rawValue
    context.words[1] = volume
    context.words[2] = node
    context.words[3] = request
    context.words[4] = operation
    context.words[5] = status
    return context
  }

  /// A packet on an interface. Payload bytes are not copied into the context;
  /// a probe reads them only through `probePacketRead`.
  @inlinable
  public static func packet(
    interface: UInt64, direction: ProbePacketDirection, byteCount: UInt64,
    transportProtocol: UInt64, flow: UInt64
  ) -> ProbeContext {
    var context = ProbeContext(.packet)
    context.words[0] = interface
    context.words[1] = direction.rawValue
    context.words[2] = byteCount
    context.words[3] = transportProtocol
    context.words[4] = flow
    return context
  }

  /// A packet about to be delivered to an endpoint.
  @inlinable
  public static func endpoint(
    endpoint: UInt64, byteCount: UInt64, transportProtocol: UInt64, flow: UInt64
  ) -> ProbeContext {
    var context = ProbeContext(.endpoint)
    context.words[0] = endpoint
    context.words[1] = byteCount
    context.words[2] = transportProtocol
    context.words[3] = flow
    return context
  }

  /// Security audit event. `right` is the requested rights mask for a handle
  /// creation, the entitlement identifier for an entitlement check and zero
  /// for a process creation; `result` is the kernel's decision status.
  @inlinable
  public static func audit(
    _ event: ProbeAuditEvent, process: UInt64, object: UInt64, right: UInt64,
    result: UInt64
  ) -> ProbeContext {
    var context = ProbeContext(.audit)
    context.words[0] = event.rawValue
    context.words[1] = process
    context.words[2] = object
    context.words[3] = right
    context.words[4] = result
    return context
  }
}
