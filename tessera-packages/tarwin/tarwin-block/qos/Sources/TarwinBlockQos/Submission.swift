import TarwinBlock
import TarwinBlockWire

/// Queue submission at the enforcement boundary. Stamping a class and then
/// separately enqueueing a command would leave a step in which the two could
/// diverge; these entry points keep them one operation. The scheduler still
/// receives exactly the `BlockCommand` it already defines, with only its
/// class resolved — enforcement is not a second operation shape.
///
/// The caller holds the device queue lock just as it does for
/// `BlockQueue.enqueue`. These helpers never serialize submission state
/// themselves: the running-thread snapshot is the composition's atomic
/// report, and queue mutation is the scheduler's existing critical section.
public enum BlockQosSubmission {
  /// Enqueue kernel-client work running on the current thread. Where no
  /// thread exists the command keeps the volume link's class, matching
  /// `BlockQosCommands.issued`. The returned ID is the scheduler's, zero
  /// when the device refuses the operation's shape or capacity.
  public static func issued<T: BlockQosThreading & ~Copyable>(
    _ queue: inout BlockQueue, _ command: BlockCommand, threading: borrowing T
  ) -> UInt64 {
    queue.enqueue(BlockQosCommands.issued(command, threading: threading))
  }

  /// Enqueue kernel-mediated client work. The explicit `requested` class is
  /// honored only as a lowering of the authenticated class; nil expresses no
  /// preference. A nil result means the context had no thread and therefore
  /// is not an authenticated client boundary — nothing was enqueued. An
  /// optional zero is impossible to confuse with that case: `.some(0)` is
  /// the device's ordinary refusal of a command it was offered.
  public static func stamped<T: BlockQosThreading & ~Copyable>(
    _ queue: inout BlockQueue, _ command: BlockCommand, requested: IoQos?,
    threading: borrowing T
  ) -> UInt64? {
    guard let stamped = BlockQosCommands.stamped(
      command, requested: requested, threading: threading)
    else { return nil }
    return queue.enqueue(stamped)
  }

  /// The same authenticated client submission for a wire-shaped command
  /// whose class byte is itself the client's request. Boundaries with an
  /// explicit no-preference state use the overload above.
  public static func stamped<T: BlockQosThreading & ~Copyable>(
    _ queue: inout BlockQueue, _ command: BlockCommand, threading: borrowing T
  ) -> UInt64? {
    stamped(&queue, command, requested: command.qos, threading: threading)
  }
}
