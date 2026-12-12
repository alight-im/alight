import TarwinABI
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

/// Object.info invocation boundary for lifecycle composition when the object
/// being queried is task-owned. The provider deliberately keeps handle type,
/// Inspect rights, object lifetime, foreign-topic routing and concrete record
/// production in the object/context owner; it replaces only the wire half
/// with `TaskObjectInformationScalarContract` so argument width, UInt32
/// narrowing and output-extent arithmetic cannot drift beside lifecycle's
/// task-information publication edge.
///
/// The provider owns no object information bytes itself. It validates the
/// complete scalar shape before object authority is consumed. A task-owned
/// version-one topic then crosses the task-information refinement with its
/// original handle and sizing evidence intact, while a foreign topic or an
/// unsupported version follows the unchanged generic object-property path so
/// handle validity, rights and ownership precedence remain with the object
/// owner. In particular a foreign topic is still forwarded after valid scalar
/// geometry: this boundary must not steal topics owned by memory, file,
/// power or other object packages merely because lifecycle composes the
/// task-owned subset.
public struct LifecycleObjectInformationCalls<C: LifecycleObjectInformationContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.objectInfo ? UInt32(TaskObjectInformationScalarContract.argumentCount) : nil
  }

  /// Object.info carries all scalar input in argument registers. This legacy
  /// numberless tail-copy hook therefore fails closed exactly as the other
  /// lifecycle scalar providers do.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32, detail: UInt64 = 0) -> CallResult {
    CallResult(status: syscallStatus(code, 1), detail: detail)
  }

  // Invariant: `words` is the dispatcher's checked argument buffer. It is
  // assessed before any word becomes object authority, and the context receives
  // only the preserved scalars; user output remains an address/capacity pair
  // for the context's fault-recoverable copy, never a kernel pointer here.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.objectInfo else { return Self.error(10) }
    guard case .valid(let scalar) = unsafe TaskObjectInformationScalarContract.assess(
      words: words, userRange: context.userRange)
    else { return Self.error(1) }

    let lookup: ObjectLookup<ObjectInfoOutcome>
    switch scalar.taskRequest() {
    case .valid(let request):
      lookup = context.taskObjectInfo(request: request)
    case .foreignTopic(_), .unsupportedVersion(_):
      lookup = context.objectInfo(
        named: scalar.object,
        topic: scalar.topic,
        version: scalar.version,
        address: scalar.outputAddress,
        bytesAvailable: scalar.outputCapacity)
    }
    switch lookup {
    case .value(let outcome):
      switch outcome {
      case .written(let size): return CallResult(first: size)
      case .bufferTooSmall(let required): return Self.error(7, detail: required)
      case .unsupported: return Self.error(10)
      case .fault: return Self.error(1)
      }
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    }
  }
}
