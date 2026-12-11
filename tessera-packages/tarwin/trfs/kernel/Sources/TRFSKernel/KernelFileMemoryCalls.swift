import TRFS
import TarwinFsWire
import TarwinABI
import TarwinCallKernel
import TarwinMM
import TarwinObject

/// File memory objects over mounted volumes (Tarwin sections 13.3 and
/// 20.3): what the memory calls' file-backing boundary is answered with.
extension KernelFileContext {
  /// Take the file memory a mapping of the File object `header` is made
  /// of: the version of the file that is its contents now, shared with every
  /// other mapping made while no file call changed the file. The reference
  /// lasts until `releaseFileMemory`, whatever becomes of the File handle.
  /// Nil when `header` is not a File, its volume is not mounted, the file
  /// is gone, or every record is mapped.
  // Invariant: The caller holds a reference to `header`; `files` and
  // `memory` are the pinned storage the initializer was promised.
  public func acquireFileMemory(_ header: UnsafePointer<ObjectHeader>) -> FileMemory? {
    guard unsafe header.pointee.kind == TarwinKind.file,
      let view = unsafe files.pointee.view(header)
    else { return nil }
    let memory = unsafe self.memory
    let made = calls.machine.withMount(volume: view.volume, mount: view.mount) {
      mount -> FileMemory? in
      guard let root = mount.volume.snapshot,
        let size = mount.volume.length(view.object, in: root)
      else { return nil }
      return unsafe memory.pointee.acquire(
        volume: view.volume, mount: view.mount, object: view.object, root: root, size: size,
        writable: view.rights & TarwinRights.write != 0)
    }
    if let made { return made }
    // A file of a file-system server's volume (section 20.5): its size is
    // what the server says now, and its pages come from the server.
    let served = calls.machine.withServer(volume: view.volume, mount: view.mount) {
      mount -> FileMemory? in
      guard case .success(let found) = mount.volume.attributes(of: view.object),
        found.type == .file
      else { return nil }
      return unsafe memory.pointee.acquire(
        volume: view.volume, mount: view.mount, object: view.object, root: nil, size: found.size,
        writable: view.rights & TarwinRights.write != 0,
        coherenceEpoch: mount.volume.memoryEpoch)
    }
    return served ?? nil
  }

  /// Give back one acquisition, under the pager's lock and with no mount
  /// held, after the memory manager removed the mapping and released its
  /// leases. The pages the mapping changed are written back first. A writer
  /// still held by another surviving backing is deferred rather than treated
  /// as failed writeback; only a store failure makes the version unsafe to
  /// keep.
  // Invariant: `memory` is the pinned table the initializer was promised.
  public func releaseFileMemory<Store: TrfsPageStore>(
    _ memory: FileMemory, pager: inout TrfsFilePager<Store>
  ) {
    let written = pager.flushDeferringWriters(object: memory.id)
    if unsafe self.memory.pointee.release(memory.id, keep: written) {
      _ = pager.abandon(object: memory.id)
    }
  }

  /// The memory call surface's stable backing for a pinned File object
  /// (`MemoryCallMachine.acquireFileBacking`). The object number is the
  /// pager's version identity, never the caller-visible File koid, and the
  /// retention is exactly the `acquireFileMemory` handoff above. A kernel
  /// machine forwards its memory call here rather than reinterpreting the
  /// File header or the version table itself.
  // Invariant: As `acquireFileMemory`.
  public func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? {
    guard let memory = unsafe acquireFileMemory(header) else { return nil }
    guard let backing = MemoryFileBacking(object: memory.id, size: memory.size) else {
      _ = unsafe self.memory.pointee.release(memory.id, keep: false)
      return nil
    }
    return backing
  }

  /// Release one backing acquired through `acquireFileBacking`
  /// (`MemoryCallMachine.releaseFileBacking`). The memory composition calls
  /// this exactly once for every successful acquisition after its mappings
  /// are gone; the pager writeback and version retirement rules are those of
  /// `releaseFileMemory`. A mismatched byte size is not an acquisition of
  /// the version named by `object`, so it is refused rather than releasing
  /// another backing by accident.
  // Invariant: As `releaseFileMemory`.
  @discardableResult
  public func releaseFileBacking<Store: TrfsPageStore>(
    _ backing: MemoryFileBacking, pager: inout TrfsFilePager<Store>
  ) -> Bool {
    guard unsafe self.memory.pointee.version(backing.object)?.size == backing.size
    else { return false }
    releaseFileMemory(FileMemory(id: backing.object, size: backing.size), pager: &pager)
    return true
  }

  /// The file-system half of `FileCallMachine.flushFileMemory` for backing
  /// identity `memory`: write every dirty or writably leased cached page
  /// after the memory manager has made those leases' translations read-only.
  /// Translation write-protection and TLB completion remain the memory
  /// machine's first half and are deliberately not repeated here. False
  /// when the identity names no live version or a page cannot be stored; a
  /// file call treats false as unsettled mapped state rather than reading
  /// stale bytes.
  // Invariant: `memory` is the pinned table the initializer was promised;
  // the pager is serialized by the memory composition calling here.
  public func flushFileBacking<Store: TrfsPageStore>(
    _ memory: UInt64, pager: inout TrfsFilePager<Store>
  ) -> Bool {
    guard unsafe self.memory.pointee.version(memory) != nil else { return false }
    return pager.flushWriteProtected(object: memory)
  }

  /// Bring a file up to date with its mappings before a file call reads or
  /// changes it: every mapped version that may hold changed pages is
  /// written back. Called with no mount held. False when one could not be.
  // Invariant: `memory` is the pinned table the initializer was promised.
  func settle(_ view: FileObjectView) -> Bool {
    var settled = true
    var after: UInt64 = 0
    while let id = unsafe memory.pointee.nextWritten(
      volume: view.volume, mount: view.mount, object: view.object, after: after)
    {
      if !calls.machine.flushFileMemory(id) { settled = false }
      after = id
    }
    return settled
  }
}
