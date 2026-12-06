import TarwinArchX64
import TarwinIPCChannels
import TarwinObject

/// Construct the x64 first-entry register state of a child process.
///
/// The constructor is deliberately small and total: it proves the bootstrap
/// channel token against the exact child, job tree, channel pair and initial
/// translation root immediately before publication, then hands the resulting
/// child-local channel name to the architecture's validated first-entry
/// state. The caller must exclusively own the child task, channel, root and
/// all backing frames from setup through publication. It must supply the
/// private image set's exact process RX range and entry, never an address
/// supplied by the child.
///
/// No key, PCR, signing or launch authority is decided here; those stay with
/// the loader, security and task compositions. A nil result means the
/// bootstrap proof or the machine-state validation failed and no first-entry
/// frame may be published.
public func initialX64ChildFrame(
  _ bootstrap: ChildBootstrap, child: borrowing ProcessExecution, tree: borrowing JobTree,
  channel: borrowing ChannelPair, tables: borrowing X64UserTranslation,
  entry: UInt64, imageRX: Range<UInt64>, stack: Range<UInt64>, tcb: UInt64
) -> X64InitialState? {
  guard
    let name = channel.entryName(
      bootstrap, child: child, tree: tree, initialMap: tables.physicalRoot)
  else { return nil }
  return X64InitialState(
    tables: tables, entry: entry, imageRX: imageRX,
    bootstrapChannel: name, stack: stack, tcb: tcb)
}
