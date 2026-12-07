import TarwinArchX64
import TarwinIPCChannels
import TarwinObject

/// First-entry x64 control-flow evidence bound to one ordinary user stack.
/// `X64InitialControlStack` proves the architectural shadow-stack leaf shape
/// and sizing at construction; this wrapper keeps the sizing input and
/// virtual extent with that proof so the later first-entry binder can prove
/// that the evidence is for the exact stack being entered rather than for
/// another stack of the same unpublished root.
///
/// The memory composition owns allocation, zeroing, pinning, publication,
/// aliases and destruction. This type neither allocates nor grants authority.
public struct X64ChildControlStack {
  /// The architecture's validated control-stack proof.
  public let architectural: X64InitialControlStack
  /// The exact user virtual extent whose shadow-stack pages were validated.
  public let shadow: Range<UInt64>
  /// Bytes of the ordinary user stack the shadow was sized for.
  public let threadStackBytes: UInt64

  /// Construct both the architectural proof and its launch-binding evidence
  /// in one total validation step. `stackBytes` is the size of the ordinary
  /// usable user stack, excluding its guard.
  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing X64UserTranslation, shadow: Range<UInt64>, physical: UInt64,
    stackBytes: UInt64
  ) {
    guard
      let architectural = X64InitialControlStack(
        tables: tables, shadow: shadow, physical: physical, stackBytes: stackBytes)
    else { return nil }
    self.architectural = architectural
    self.shadow = shadow
    threadStackBytes = stackBytes
  }
}

/// A validated x64 first-entry state together with the control-flow evidence
/// needed to publish it. Keeping the two in one value is deliberate: the raw
/// architecture state alone serializes integer, floating-point and segment
/// state but cannot prove the mandatory CET half of the first user return.
public struct X64InitialChildFrame {
  /// The architecture's validated first-entry integer and XSAVE state. This
  /// is inspection evidence only: serializing it directly would bypass CET.
  public let state: X64InitialState
  /// The exact control-stack evidence bound to the entered ordinary stack.
  public let controlStack: X64ChildControlStack
  private let la57: Bool

  @_semantics("tarwin.context.any")
  init(state: X64InitialState, controlStack: X64ChildControlStack, la57: Bool) {
    self.state = state
    self.controlStack = controlStack
    self.la57 = la57
  }

  /// Serialize the whole first user frame. This writes the ordinary IRET and
  /// XSAVE state and the mandatory user CET control word and PL3 shadow-stack
  /// pointer of the validated control-stack proof. The caller owns pinned,
  /// private, 64-byte-aligned kernel storage and excludes user access, DMA
  /// and every other CPU until the IRET transition has consumed the frame.
  // Invariant: `frame` is validated by the architecture serializers and trap
  // view before any architectural write. Both writers use only their checked
  // X64TrapLayout offsets in that caller-owned frame. CET evidence and frame
  // layout are validated before the ordinary frame is written, so a false
  // result can only precede mutation or reflect a violation of the
  // architecture serialization invariant itself, never malformed user
  // evidence.
  @_semantics("tarwin.context.any")
  @unsafe public func writeTrapFrame(into frame: UnsafeMutableRawBufferPointer) -> Bool {
    let pointer = controlStack.architectural.pointer
    guard x64ValidUserControlFlowState(
      control: X64UserCET.tarwinUser, shadowStackPointer: pointer, la57: la57),
      var view = unsafe X64TrapFrame(bytes: frame),
      unsafe state.writeTrapFrame(into: frame)
    else { return false }
    return view.setUserControlFlow(
      control: X64UserCET.tarwinUser, shadowStackPointer: pointer, la57: la57)
  }
}

/// Construct the x64 first-entry register and control-flow state of a child
/// process.
///
/// The constructor proves the bootstrap channel token against the exact
/// child, job tree, channel pair and initial translation root immediately
/// before publication, then validates the architecture state and binds the
/// mandatory control-stack proof to the same root and exact ordinary stack.
/// The caller must exclusively own the child task, channel, root and all
/// backing frames from setup through publication. It must supply the private
/// image set's exact process RX range and entry, never an address supplied
/// by the child.
///
/// No key, PCR, signing or launch authority is decided here; those stay with
/// the loader, security and task compositions. A nil result means the
/// bootstrap proof, machine-state validation or control-stack binding failed
/// and no first-entry frame may be published.
@_semantics("tarwin.context.any")
public func initialX64ChildFrame(
  _ bootstrap: ChildBootstrap, child: borrowing ProcessExecution, tree: borrowing JobTree,
  channel: borrowing ChannelPair, tables: borrowing X64UserTranslation,
  entry: UInt64, imageRX: Range<UInt64>, stack: Range<UInt64>, tcb: UInt64,
  controlStack: X64ChildControlStack
) -> X64InitialChildFrame? {
  guard
    let name = channel.entryName(
      bootstrap, child: child, tree: tree, initialMap: tables.physicalRoot)
  else { return nil }
  guard controlStack.architectural.root == tables.physicalRoot,
    controlStack.threadStackBytes == stack.upperBound - stack.lowerBound,
    controlStack.architectural.pointer == controlStack.shadow.upperBound,
    let state = X64InitialState(
      tables: tables, entry: entry, imageRX: imageRX,
      bootstrapChannel: name, stack: stack, tcb: tcb)
  else { return nil }
  return X64InitialChildFrame(state: state, controlStack: controlStack, la57: tables.la57)
}
