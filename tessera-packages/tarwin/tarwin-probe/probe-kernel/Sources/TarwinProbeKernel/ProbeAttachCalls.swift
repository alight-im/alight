import TarwinABI
import TarwinSyscall

/// What `Probe.attach` answers (Tarwin §27.4, PR-048 to PR-050).
public enum ProbeAttachOutcome: Equatable {
  /// The name of the new Probe handle.
  case ok(UInt64)
  /// A hook family or point that does not exist or do not go together, an
  /// authority-handle shape that does not match the hook family, more than
  /// 64 maps or one named twice, memory of the caller that cannot be read, or
  /// an image that is not a canonical probe of this kernel for this point
  /// with these maps.
  case invalidArgument
  case invalidHandle
  case wrongType
  /// The handle is not the `Probe` resource or lacks a right, a filter's
  /// second handle is not the `Network` resource or lacks a right, or the
  /// image is not signed by this device's key in the probe role.
  case accessDenied
  /// The hook point already has a probe, attached or still draining.
  case alreadyExists
  /// The kernel's signature workspace is in use by another attach.
  case busy
  /// The kernel cannot enforce probe execution because a CPU's retired-
  /// instruction meter is not armed. This is missing machine evidence, not
  /// a malformed caller argument.
  case unsupported
  /// No probe object or handle is free, or the image is larger than the
  /// kernel keeps.
  case limit
}

/// What `ProbeAttachCalls` needs of the kernel.
public protocol ProbeAttachContext {
  /// Copy the words of a call that has more than the registers carry.
  mutating func readWords(from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>)
    -> Bool
  mutating func attachProbe(
    resource: UInt64, hook: UInt64, point: UInt64, image: UInt64, imageBytes: UInt64,
    maps: UInt64, mapCount: UInt64, network: UInt64
  ) -> ProbeAttachOutcome
}

/// The `Probe.attach` system call (Tarwin §27.4): eight words, the `Probe`
/// resource, the hook family, the hook point, the address and length of
/// the signed image followed by its detached signature, the address
/// and count of the map handle names, and the filter authority handle. The
/// eighth word is zero for an observing hook and the `Network` resource for
/// a packet or endpoint filter. The first result word is the new handle.
///
/// The implementation transaction is claim-first, visibility-last: authority,
/// authentication, verification, pinning and the exclusive hook claim happen
/// before object-handle installation, but hits may enter the image only when
/// that final installation has succeeded and the attachment is committed. A
/// failure result therefore never denotes a probe that was visible outside a
/// successful attachment transaction.
public struct ProbeAttachCalls<C: ProbeAttachContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.probeAttach ? 8 : nil
  }
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe context.readWords(from: address, into: destination)
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return Self.error(10) }
    guard words.count == Int(count) else { return Self.error(1) }
    let outcome = unsafe context.attachProbe(
      resource: words[0], hook: words[1], point: words[2], image: words[3],
      imageBytes: words[4], maps: words[5], mapCount: words[6], network: words[7])
    switch outcome {
    case .ok(let first): return CallResult(first: first)
    case .invalidArgument: return Self.error(1)
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    case .alreadyExists: return Self.error(21)
    case .busy: return Self.error(22)
    case .unsupported: return Self.error(10)
    case .limit: return Self.error(33)
    }
  }
}
