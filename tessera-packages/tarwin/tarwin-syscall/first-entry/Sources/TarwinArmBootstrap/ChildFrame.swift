import TarwinArchAarch64
import TarwinIPCChannels
import TarwinObject

/// First-entry aarch64 control-stack evidence bound to one ordinary user
/// stack. `ArmInitialControlStack` proves the shadow mapping and sizing at
/// construction; this wrapper keeps the sizing input and virtual extent with
/// that proof so the later first-entry binder can prove that the evidence is
/// for the exact stack being entered rather than for another stack of the
/// same unpublished root.
///
/// The proof remains first-thread-only evidence. The memory composition owns
/// allocation, zeroing, pinning, publication, aliases and destruction; this
/// type neither allocates nor grants authority.
public struct ArmChildControlStack {
  /// The architecture's validated control-stack proof.
  public let architectural: ArmInitialControlStack
  /// The exact user virtual extent whose pages were validated.
  public let shadow: Range<UInt64>
  /// Bytes of the ordinary user stack the shadow was sized for.
  public let threadStackBytes: UInt64

  /// Construct both the architectural proof and its launch-binding evidence
  /// in one total validation step. `stackBytes` is the size of the ordinary
  /// usable user stack, excluding its guard.
  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing ArmUserTranslation, shadow: Range<UInt64>, physical: UInt64,
    stackBytes: UInt64
  ) {
    guard
      let architectural = ArmInitialControlStack(
        tables: tables, shadow: shadow, physical: physical, stackBytes: stackBytes)
    else { return nil }
    self.architectural = architectural
    self.shadow = shadow
    threadStackBytes = stackBytes
  }
}

/// Construct registers only. The caller exclusively owns the child task,
/// channel, root and all backing frames from setup through publication.
/// Use the private image set's exact process RX and its plan's entry, never
/// an address supplied by the child. No key, PCR or launch authority here.
///
/// `controlStack` is present exactly when the machine admits FEAT_GCS. When
/// present it must belong to the same unpublished root and have been sized
/// for the exact usable stack range being entered; evidence for another
/// stack or root is nil rather than a frame with unbound control state.
@_semantics("tarwin.context.any")
public func initialArmChildFrame(
  _ bootstrap: ChildBootstrap, child: borrowing ProcessExecution, tree: borrowing JobTree,
  channel: borrowing ChannelPair, tables: borrowing ArmUserTranslation,
  entry: UInt64, imageRX: Range<UInt64>, stack: Range<UInt64>, tcb: UInt64,
  controlStack: ArmChildControlStack? = nil
) -> ArmInitialState? {
  guard
    let name = channel.entryName(
      bootstrap, child: child, tree: tree, initialMap: tables.physicalRoot)
  else { return nil }
  if let controlStack {
    guard controlStack.architectural.root == tables.physicalRoot,
      controlStack.threadStackBytes == stack.upperBound - stack.lowerBound,
      controlStack.architectural.pointer == controlStack.shadow.upperBound - 8
    else { return nil }
  }
  return ArmInitialState(
    tables: tables, entry: entry, imageRX: imageRX,
    bootstrapChannel: name, stack: stack, tcb: tcb,
    controlStack: controlStack?.architectural)
}
