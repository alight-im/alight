import TarwinABI
import TarwinObject
import TarwinSyscall

/// Per-direction bound on a mediated firmware service's scalar arguments
/// (DV-016). ACPI method arguments and SCMI message payloads that fit the
/// mediated contract are small integer tuples; a larger or memory-carrying
/// firmware contract is not mediatable at all.
public let maximumFirmwareServiceWords = 16

/// One mediatable firmware service of one device, bound by trusted
/// enumeration. The driver names the service only by its index in this
/// table; the platform invocation target (the ACPI namespace scope or the
/// SCMI channel, protocol and message identity) is chosen at enumeration and
/// is never driver input. Services whose firmware contract carries memory
/// references cannot appear here: the scalar-only wire cannot translate them
/// into the device's IOMMU domain, so an untranslated physical address from
/// a driver would be a DMA escape (DV-016).
public struct FirmwareService: Equatable, Sendable {
  public let inputs: UInt8
  public let outputs: UInt8

  public init?(inputs: UInt8, outputs: UInt8) {
    guard inputs <= maximumFirmwareServiceWords, outputs <= maximumFirmwareServiceWords
    else { return nil }
    self.inputs = inputs
    self.outputs = outputs
  }
}

/// The immutable mediated-service table published for one live slot epoch.
/// The table is owned by trusted enumeration for at least as long as the
/// lease can be active, exactly like the wired-interrupt inventory. Power
/// and reset methods the kernel itself serializes (section 19.2's
/// setPowerState and reset paths) must not be part of a mediated table: a
/// driver invoking them directly would bypass the kernel's transition
/// ordering.
public struct SlotFirmwareServices {
  public let slot: UnsafePointer<ObjectHeader>
  public let lease: GroupLease
  // Invariant: addresses enumeration's initialized, immutable service table
  // for at least as long as the lease can be active.
  public let services: UnsafeBufferPointer<FirmwareService>

  public init?(
    slot: UnsafePointer<ObjectHeader>, lease: GroupLease,
    services: UnsafeBufferPointer<FirmwareService>
  ) {
    guard slot.pointee.kind == TarwinKind.deviceSlot, lease.epoch != 0,
      services.count <= 256
    else { return nil }
    self.slot = slot
    self.lease = lease
    self.services = services
  }
}

/// The scalar words of one firmware answer, held inline: a service returns at
/// most `maximumFirmwareServiceWords` words, so an answer is a fixed value.
public struct FirmwareWords: Equatable, Sendable {
  private var words = InlineArray<16, UInt64>(repeating: 0)
  public private(set) var count = 0
  /// A word was offered beyond the bound. Such an answer is malformed
  /// whatever the service declares.
  public private(set) var overflowed = false

  public init() {}

  public init(_ source: UnsafeBufferPointer<UInt64>) {
    for index in 0..<source.count { append(source[index]) }
  }

  public mutating func append(_ word: UInt64) {
    guard count < maximumFirmwareServiceWords else {
      overflowed = true
      return
    }
    words[count] = word
    count += 1
  }

  public subscript(index: Int) -> UInt64 {
    precondition(index >= 0 && index < count, "firmware word index outside the answer")
    return words[index]
  }

  /// Run `body` over the words as contiguous memory.
  public func withWords<R>(_ body: (UnsafeBufferPointer<UInt64>) -> R) -> R {
    var copy = words
    return withUnsafeMutablePointer(to: &copy) { pointer in
      // Invariant: an InlineArray of sixteen UInt64 is sixteen contiguous
      // words, and `count` never exceeds sixteen.
      pointer.withMemoryRebound(to: UInt64.self, capacity: 16) {
        body(UnsafeBufferPointer(start: $0, count: count))
      }
    }
  }

  public static func == (left: FirmwareWords, right: FirmwareWords) -> Bool {
    guard left.count == right.count, left.overflowed == right.overflowed else { return false }
    for index in 0..<left.count where left.words[index] != right.words[index] { return false }
    return true
  }
}

#if !hasFeature(Embedded)
  extension FirmwareWords: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: UInt64...) {
      self.init()
      for word in elements { append(word) }
    }
    public init(_ source: [UInt64]) {
      self.init()
      for word in source { append(word) }
    }
  }
#endif

/// The platform binding's answer to one invocation. `completed` carries
/// exactly the service's declared output words; any other count is a
/// malformed platform answer and is reported as a fault with nothing
/// written. `uncertain` means the firmware may have acted and completion is
/// unknown: the kernel does not retry, because the service's idempotency is
/// not kernel evidence. It is reported as a distinct definite error and the
/// driver decides through DeviceKit's published service description.
public enum FirmwareInvocation: Equatable {
  case completed(FirmwareWords)
  case unsupported
  case uncertain
  case fault
}

private func firmwareError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 5))
}

/// DeviceSlot.firmwareCall(slot, service, input, inputCount, output,
/// outputCapacity). `input` and `output` are user UInt64 arrays; counts are
/// in entries, not bytes. inputCount must be exactly the service's declared
/// input count and outputCapacity exactly its declared output count: a
/// firmware service has a fixed scalar contract, so partial calls do not
/// exist (DV-016). A zero-count direction requires a zero address. On
/// success first is the number of output words written and second is zero.
public struct SlotFirmwareCallQuery {
  fileprivate let slot: UInt64, service: UInt64
  fileprivate let input: UInt64, inputCount: UInt64
  fileprivate let output: UInt64, outputCapacity: UInt64

  /// Pin the slot the call names, in the caller's read epoch. The call
  /// needs Manage.
  public func pin(_ reader: HandleReadView) -> PinResult {
    reader.pinWithinEpoch(slot, kind: TarwinKind.deviceSlot, need: 512)
  }

  /// Whether the arguments have the shape of a firmware call at all,
  /// whatever the service: bounded counts, and an aligned nonzero address
  /// exactly for a nonzero count.
  public var wellFormed: Bool {
    service < 256 && inputCount <= maximumFirmwareServiceWords
      && outputCapacity <= maximumFirmwareServiceWords
      && ((inputCount == 0 && input == 0)
        || (inputCount != 0 && input != 0 && input & 7 == 0))
      && ((outputCapacity == 0 && output == 0)
        || (outputCapacity != 0 && output != 0 && output & 7 == 0))
  }

  /// The user address and word count of the input array of a well-formed
  /// call, and the user address of its output array.
  public var inputAddress: UInt64 { input }
  public var inputWords: Int { Int(inputCount) }
  public var outputAddress: UInt64 { output }

  /// Decide whether `owner` may invoke the named service through the pinned
  /// slot `header` now. `binding` is the slot's live service table, nil when
  /// the slot has lost its lease; `permitted` is the registry's answer for
  /// the binding's lease. The caller holds the lock that keeps both true
  /// until the invocation it admits has returned, or admits again under
  /// that lock before invoking.
  public func admit(
    _ binding: SlotFirmwareServices?, slot header: UnsafePointer<ObjectHeader>, owner: UInt64,
    permitted: (GroupLease) -> Bool
  ) -> FirmwareAdmission {
    guard wellFormed else { return .refused(firmwareError(1)) }
    guard let binding, binding.slot == header else { return .refused(firmwareError(70)) }
    guard binding.lease.process == owner else { return .refused(firmwareError(4)) }
    guard permitted(binding.lease) else { return .refused(firmwareError(70)) }
    guard service < UInt64(binding.services.count) else { return .refused(firmwareError(1)) }
    let entry = binding.services[Int(service)]
    guard inputCount == UInt64(entry.inputs), outputCapacity == UInt64(entry.outputs)
    else { return .refused(firmwareError(1)) }
    return .admitted(lease: binding.lease, service: UInt32(service), entry: entry)
  }

  /// The answer to the caller for the platform's answer to an admitted
  /// invocation: the output words to copy out, or the definite error.
  public func settle(_ result: FirmwareInvocation, entry: FirmwareService) -> FirmwareOutcome {
    switch result {
    case .completed(let outputs):
      guard !outputs.overflowed, outputs.count == Int(entry.outputs) else {
        return .failed(firmwareError(70))
      }
      return .completed(outputs)
    case .unsupported: return .failed(firmwareError(10))
    case .uncertain: return .failed(firmwareError(24))
    case .fault: return .failed(firmwareError(70))
    }
  }

  /// The call's result once its output words reached the caller (`copied`)
  /// or could not be written. The invocation cannot be rolled back: a
  /// failed copy is reported, and the driver learns through the error that
  /// the service may have acted.
  public func finish(copied: Bool) -> CallResult {
    copied ? CallResult(first: outputCapacity, second: 0) : firmwareError(1)
  }

  /// `copyIn` and `copyOut` must use section 10.3's fault-recoverable
  /// unprivileged accesses. `invoke` receives the exact live group, epoch
  /// and service index plus the copied scalar input words; it must target
  /// only the enumeration-bound firmware object of this device and must be
  /// bounded. The invocation itself cannot be rolled back: if the output
  /// copy fails after a definite completion the call reports the copy
  /// failure, and the driver learns through the error that the service may
  /// have acted.
  public func issue(
    to process: inout ProcessExecution, tree: borrowing JobTree,
    registry: borrowing HardwareRegistry,
    lookup: (UnsafePointer<ObjectHeader>) -> SlotFirmwareServices?,
    copyIn: (UInt64, UnsafeMutableBufferPointer<UInt64>) -> Bool,
    invoke: (UInt64, UInt64, UInt32, UnsafeBufferPointer<UInt64>) -> FirmwareInvocation,
    copyOut: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> CallResult {
    let owner = process.member.id
    return process.withHandles(tree: tree) { table in
      switch pin(table.reader) {
      case .invalidHandle: return firmwareError(2)
      case .wrongType: return firmwareError(3)
      case .accessDenied: return firmwareError(4)
      case .found(let pin):
        let header = pin.header
        pin.drop { _ in preconditionFailure("live slot lost its table reference") }
        guard wellFormed else { return firmwareError(1) }
        let admission = admit(lookup(header), slot: header, owner: owner) { lease in
          registry.permits(lease, process: owner, node: lease.node)
            && registry.node(lease.node) != nil
        }
        guard case .admitted(let lease, let index, let entry) = admission else {
          if case .refused(let result) = admission { return result }
          return firmwareError(70)
        }
        // The input count was bounded above, so the words fit this frame.
        var inputWords = InlineArray<16, UInt64>(repeating: 0)
        let result: FirmwareInvocation? = withUnsafeMutablePointer(to: &inputWords) { pointer in
          // Invariant: sixteen contiguous words, of which the first
          // `inputCount` (at most sixteen) are handed out.
          pointer.withMemoryRebound(to: UInt64.self, capacity: 16) { words in
            let buffer = UnsafeMutableBufferPointer(start: words, count: Int(inputCount))
            if inputCount != 0, !copyIn(input, buffer) { return nil }
            return invoke(lease.group, lease.epoch, index, UnsafeBufferPointer(buffer))
          }
        }
        guard let result else { return firmwareError(1) }
        switch settle(result, entry: entry) {
        case .failed(let error): return error
        case .completed(let outputs):
          guard outputCapacity != 0 else { return finish(copied: true) }
          return finish(
            copied: outputs.withWords { copyOut(output, UnsafeRawBufferPointer($0)) })
        }
      }
    } ?? firmwareError(23)
  }
}

/// Whether a firmware call may proceed to its invocation.
public enum FirmwareAdmission {
  /// The call ends with this result; firmware was not reached.
  case refused(CallResult)
  /// The live lease, the service's index in its table and its contract.
  case admitted(lease: GroupLease, service: UInt32, entry: FirmwareService)
}

/// What an admitted invocation came to.
public enum FirmwareOutcome {
  case failed(CallResult)
  /// Exactly the service's declared output words.
  case completed(FirmwareWords)
}

public protocol FirmwareCallContext {
  mutating func withLockedFirmwareCall(_ query: SlotFirmwareCallQuery) -> CallResult
}

/// Provider for DeviceSlot.firmwareCall. The selector has no tail arguments
/// on any supported ISA, so the user-word copy entry point is deliberately
/// not a memory access mechanism; the scalar input and output arrays are
/// copied inside the locked query through the composition's fault-recoverable
/// accessors.
public struct FirmwareCalls<C: FirmwareCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.deviceSlotFirmwareCall ? 6 : nil
  }

  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.deviceSlotFirmwareCall else {
      return firmwareError(10)
    }
    guard words.count == 6 else { return firmwareError(1) }
    return context.withLockedFirmwareCall(
      SlotFirmwareCallQuery(
        slot: words[0], service: words[1], input: words[2], inputCount: words[3],
        output: words[4], outputCapacity: words[5]))
  }
}
