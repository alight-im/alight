import TRFS
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSync

/// The production wiring of a file-system server's change subscription into
/// the kernel's Watch objects (Tarwin section 20.5, decision ST-078): an
/// `FsServerLink` decorator a composition constructs once per server mount,
/// binding the mount's volume and epoch to the pinned object space, file
/// space and file-memory table the kernel's file calls run over. Every
/// operation of the pair — grant, revoke, notify, wait and the section 27.3
/// request events — reaches the decorated link unchanged; the two
/// subscription facts do what `KernelFileContext.serverEvent` and
/// `serverOverflow` do for a call-thread delivery.
///
/// The volume calls `watchEvent` while it holds its mount's lock, so the
/// delivery never touches the mount: direct watches of the object receive
/// the exact fact, recursive watches rescan because the wire names no parent
/// chain, and a content or attribute change ends the file's current
/// file-memory version so a new mapping cannot share pages the server has
/// since changed. The wire's name bytes are borrowed for the call only; the
/// event queues copy them before the subscription is re-armed.
///
/// The link is a handle to kernel state, copied freely: the storage it names
/// is the pinned storage the file context is built over, and the machine is
/// the same value a call context carries. A composition's watch pump may
/// sleep in `wait` on a copy outside the mount lock; when the server signal
/// wakes it, `KernelFileContext.pollServerWatch` services a completion
/// already in the ring under that lock.
@safe
public struct KernelServerWatchLink<Base: FsServerLink, M: CallMachine>: FsServerLink {
  /// The link of the mount's ring pair, asked for everything but the two
  /// subscription facts.
  public let base: Base
  /// The volume number and mount epoch this link's events concern.
  public let volume: UInt64, mount: UInt64
  private let machine: M
  private let space: UnsafePointer<KernelObjectSpace>
  private let files: UnsafePointer<KernelFileSpace>
  private let memory: UnsafePointer<KernelFileMemory>

  /// `space`, `files` and `memory` are the pinned kernel storage the file
  /// context is built over, alive for as long as the mount; `machine` is
  /// the value the composition's call contexts carry. `volume` and `mount`
  /// are the server volume's number and epoch, so an event of this link can
  /// never be routed to another mount's watches.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    base: Base, volume: UInt64, mount: UInt64, machine: M,
    space: UnsafePointer<KernelObjectSpace>, files: UnsafePointer<KernelFileSpace>,
    memory: UnsafePointer<KernelFileMemory>
  ) {
    self.base = base
    self.volume = volume
    self.mount = mount
    self.machine = machine
    unsafe self.space = space
    unsafe self.files = files
    unsafe self.memory = memory
  }

  /// Wake the waiters of a Watch whose signals changed, as the file
  /// context's notification path does.
  // Invariant: `header` is a live header of the file space, held by it.
  @_semantics("tarwin.context.any")
  private func wake(_ header: UnsafePointer<ObjectHeader>) {
    let machine = self.machine
    _ = unsafe wakeObjectWaiters(
      space.pointee.objectWaits, object: header,
      change: { machine.schedule($0, deadline: .max) })
    unsafe machine.signalsChanged(header)
  }

  @_semantics("tarwin.context.any")
  public func grant(_ share: FsShare) -> Bool { base.grant(share) }

  @_semantics("tarwin.context.any")
  public func revoke(input: UInt64, output: UInt64) -> Bool {
    base.revoke(input: input, output: output)
  }

  @_semantics("tarwin.context.any")
  public func notify() { base.notify() }

  @_semantics("tarwin.context.any")
  public func wait() -> Bool { base.wait() }

  @_semantics("tarwin.context.any")
  public func observe(_ event: FsEvent) { base.observe(event) }

  /// One server-originated watch event. Exact content and attribute changes
  /// end the file-memory version of the object before the fact is posted:
  /// attribute evidence carries size, and a new mapping must not share pages
  /// or an extent that the server has since changed.
  // Invariant: `space`, `files` and `memory` are the pinned storage the
  // initializer was promised; `name` is borrowed for this call only and is
  // copied into the event queues before it ends.
  @_semantics("tarwin.context.any")
  public func watchEvent(
    mask: UInt16, object: UInt64, node: UInt64, cookie: UInt16,
    name: UnsafeBufferPointer<UInt8>
  ) {
    let event = UInt32(mask)
    if event & (TrfsWatchMask.modified | TrfsWatchMask.attributesChanged) != 0 {
      unsafe memory.pointee.changed(volume: volume, mount: mount, object: object)
    }
    unsafe files.pointee.postServerEvent(
      volume: volume, mount: mount, object: object, event: event, node: node, cookie: cookie,
      name: name, notify: { unsafe wake($0) })
  }

  /// The server lost events of this mount: every Watch of the mount, direct
  /// or recursive, rescans.
  // Invariant: `space` and `files` are the pinned storage the initializer
  // was promised.
  @_semantics("tarwin.context.any")
  public func watchOverflow() {
    unsafe files.pointee.overflow(volume: volume, mount: mount, notify: { unsafe wake($0) })
  }
}
