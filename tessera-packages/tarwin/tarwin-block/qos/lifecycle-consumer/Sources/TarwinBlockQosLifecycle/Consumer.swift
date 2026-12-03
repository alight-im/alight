import TarwinBlockQos
import TarwinTaskLifecycle

/// The production fanout at task lifecycle's single policy-consumer edge.
/// Lifecycle owns one bounded worker and one ordered publication stream, but
/// block QoS and the shared scheduler/I/O projection are independent fixed
/// tables. This consumer publishes the same level-state fact to both, first
/// to block QoS and then to `next`, without scanning, allocating or dropping
/// one projection because the other is full.
///
/// The consumer remains move-only like both sides of the kernel composition.
/// The caller owns serialization: lifecycle's worker supplies publication order,
/// while block submission and this publication go through the same owner when
/// the composition relies on the QoS atomic-report invariant.
public struct BlockQosLifecycleConsumer<
  Context: BlockQosExecutionContext & ~Copyable,
  Next: LifecyclePolicyConsumer & ~Copyable
>: LifecyclePolicyConsumer, ~Copyable {
  /// The block-QoS projection owner. It is public because the composition uses
  /// the same value to authenticate block submissions between lifecycle worker
  /// publications.
  public var threading: BlockQosProcessThreading<Context>
  /// The downstream lifecycle consumer, normally the shared scheduler/I/O
  /// policy projection or another composition fanout.
  public var next: Next

  @_semantics("tarwin.context.any")
  public init(
    threading: consuming BlockQosProcessThreading<Context>, next: consuming Next
  ) {
    self.threading = consume threading
    self.next = consume next
  }

  /// Publish one lifecycle policy to both fixed projections. The block side
  /// consumes only `ioRank` and `terminating`; the downstream side receives the
  /// complete policy unchanged.
  @_semantics("tarwin.context.any")
  public mutating func apply(_ policy: LifecycleProcessPolicy, process: UInt64) {
    _ = threading.apply(
      ioCeiling: policy.ioRank, process: process, terminating: policy.terminating)
    next.apply(policy, process: process)
  }

  /// Publish exact process-generation teardown to both projections. Repeated
  /// or unknown removals remain no-ops in each fixed table.
  @_semantics("tarwin.context.any")
  public mutating func remove(process: UInt64) {
    _ = threading.remove(process: process)
    next.remove(process: process)
  }
}
