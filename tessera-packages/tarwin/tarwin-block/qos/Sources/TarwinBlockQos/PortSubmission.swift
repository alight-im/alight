import TarwinBlock
import TarwinBlockWire
import TarwinIPC
import TarwinIoCompletion

extension BlockQosSubmission {
  /// Submit kernel-mediated client work through its completion-port queue.
  /// This is the port boundary's form of the same atomic chain as raw queue
  /// submission: the class is resolved from the authenticated thread report,
  /// and exactly that stamped command receives the scheduler slot and port
  /// reservation. `object`, `key`, `owner`, `port` and `ports` are the
  /// completion binding `PortBlockQueue.submit` already defines; QoS
  /// enforcement adds no second client identity and never looks inside the
  /// port.
  ///
  /// A nil result means the context had no thread and therefore is not an
  /// authenticated client boundary — nothing was submitted and no port
  /// credit was reserved. `.some(0)` is the queue's ordinary refusal after
  /// the command was offered (shape, capacity, byte overflow or reservation
  /// failure), never the threadless case.
  public static func stamped<T: BlockQosThreading & ~Copyable, P: IoPorts & ~Copyable>(
    _ queue: inout PortBlockQueue, _ command: BlockCommand, requested: IoQos?,
    object: UInt64, key: UInt64, owner: OperationHandle? = nil, port: UInt64, ports: inout P,
    threading: inout T
  ) -> UInt64? {
    guard let stamped = BlockQosCommands.stamped(
      command, requested: requested, threading: &threading)
    else { return nil }
    return queue.submit(stamped, object: object, key: key, owner: owner, port: port, ports: &ports)
  }

  /// The same port submission for a wire-shaped command whose class byte is
  /// itself the client's request. Boundaries with an explicit no-preference
  /// state use the overload above.
  public static func stamped<T: BlockQosThreading & ~Copyable, P: IoPorts & ~Copyable>(
    _ queue: inout PortBlockQueue, _ command: BlockCommand,
    object: UInt64, key: UInt64, owner: OperationHandle? = nil, port: UInt64, ports: inout P,
    threading: inout T
  ) -> UInt64? {
    stamped(
      &queue, command, requested: command.qos, object: object, key: key, owner: owner,
      port: port, ports: &ports, threading: &threading)
  }
}
