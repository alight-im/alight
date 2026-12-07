import TRFS
import TarwinFsWire
import TarwinABI
import TarwinCallKernel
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
  /// held, after the memory manager removed the mapping. The pages the
  /// mapping changed are written back first; a version that is over, or
  /// whose pages could not be written, leaves nothing changed in the cache.
  // Invariant: `memory` is the pinned table the initializer was promised.
  public func releaseFileMemory<Store: TrfsPageStore>(
    _ memory: FileMemory, pager: inout TrfsFilePager<Store>
  ) {
    let written = pager.flush(object: memory.id)
    if unsafe self.memory.pointee.release(memory.id, keep: written) {
      _ = pager.abandon(object: memory.id)
    }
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
