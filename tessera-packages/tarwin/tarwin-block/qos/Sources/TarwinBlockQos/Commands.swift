import TarwinBlock
import TarwinBlockWire

/// Command-level enforcement helpers. The class functions are the decision;
/// these apply that decision to the whole command in one step so an
/// integration cannot stamp one command and submit another. Every field the
/// scheduler already accepted as the operation's shape is carried through
/// byte-for-byte; enforcement touches only the class.
public enum BlockQosCommands {
  /// The kernel client's command for work running on the current thread.
  /// `command`'s class is the volume link's fallback class: where no thread
  /// exists it is the class the command keeps, exactly as the issuer
  /// resolution documents. Where a thread exists the running thread's
  /// enforced class replaces it — including when the replacement is lower,
  /// because a kernel thread of a capped job must not inherit a more urgent
  /// volume class for its own work.
  public static func issued<T: BlockQosThreading & ~Copyable>(
    _ command: BlockCommand, threading: borrowing T
  ) -> BlockCommand {
    let qos = BlockQosIssuer.issuerClass(threading) ?? command.qos
    return replacingClass(of: command, with: qos)
  }

  /// The kernel-mediated client command for work submitted through a port
  /// boundary, with the client's requested class explicit. `requested` is
  /// never authority and is honored only as a lowering; nil means the client
  /// expressed no preference and receives exactly the authenticated class.
  /// A nil result is the threadless case: such a context is not an
  /// authenticated client boundary and no command may be stamped for it.
  public static func stamped<T: BlockQosThreading & ~Copyable>(
    _ command: BlockCommand, requested: IoQos?, threading: borrowing T
  ) -> BlockCommand? {
    guard let qos = BlockQosEnforcement.stampedClass(
      requested: requested, threading: threading)
    else { return nil }
    return replacingClass(of: command, with: qos)
  }

  /// The same stamping for a wire-shaped client submission whose class byte
  /// is itself the client's request. Boundaries with an explicit
  /// no-preference state use the overload above so a placeholder byte cannot
  /// accidentally lower work the client never asked to lower.
  public static func stamped<T: BlockQosThreading & ~Copyable>(
    _ command: BlockCommand, threading: borrowing T
  ) -> BlockCommand? {
    stamped(command, requested: command.qos, threading: threading)
  }

  /// Rebuild a command with another class. Rebuilding through the public
  /// initializer keeps this helper honest if the command representation
  /// grows validation: enforcement never reaches into scheduler storage.
  /// This is not itself an entry point: only the issuer and client stamping
  /// rules above may choose the replacement class.
  private static func replacingClass(of command: BlockCommand, with qos: IoQos) -> BlockCommand {
    BlockCommand(
      op: command.op, lba: command.lba, blocks: command.blocks, qos: qos,
      queue: command.queue, zone: command.zone)
  }
}
