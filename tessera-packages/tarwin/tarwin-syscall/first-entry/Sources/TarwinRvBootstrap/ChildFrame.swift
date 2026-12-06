import TarwinArchRv64
import TarwinIPCChannels
import TarwinObject

/// Construct the rv64 first-entry register state of a child process.
///
/// The constructor proves the bootstrap channel token against the exact
/// child, job tree, channel pair and initial translation root immediately
/// before publication, then hands the resulting child-local channel name and
/// the caller's validated shadow-control-stack proof to the architecture's
/// first-entry state. The caller must exclusively own the child task,
/// channel, root and all backing frames from setup through publication. It
/// must supply the private image set's exact process RX range and entry,
/// never an address supplied by the child.
///
/// The control-stack proof is part of the machine-state contract, not a
/// launch authority: proof construction, publication and key or PCR policy
/// remain with the memory, security and task compositions. A nil result
/// means the bootstrap proof or machine-state validation failed and no
/// first-entry frame may be published.
public func initialRvChildFrame(
  _ bootstrap: ChildBootstrap, child: borrowing ProcessExecution, tree: borrowing JobTree,
  channel: borrowing ChannelPair, tables: borrowing RvUserTranslation,
  entry: UInt64, imageRX: Range<UInt64>, stack: Range<UInt64>, tcb: UInt64,
  controlStack: RvInitialControlStack
) -> RvInitialState? {
  guard
    let name = channel.entryName(
      bootstrap, child: child, tree: tree, initialMap: tables.physicalRoot)
  else { return nil }
  return RvInitialState(
    tables: tables, entry: entry, imageRX: imageRX,
    bootstrapChannel: name, stack: stack, tcb: tcb, controlStack: controlStack)
}
