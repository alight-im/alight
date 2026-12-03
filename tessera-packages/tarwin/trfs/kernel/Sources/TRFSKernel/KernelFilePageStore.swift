import TRFS
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinKernelCalls
import TarwinObject

/// The physical frames the file cache keeps its pages in: the memory
/// manager's, reached through the kernel's own mapping of them.
public protocol FileFrames {
  /// A frame of `bytes` bytes, or nil when memory has none.
  mutating func acquire(_ bytes: UInt64) -> UInt64?
  /// The kernel's view of a frame `acquire` answered, its whole length.
  func mapping(_ physical: UInt64) -> UnsafeMutableRawBufferPointer?
  mutating func release(_ physical: UInt64, bytes: UInt64)
}

/// The store behind the TRFS pager in the kernel (Tarwin section 20.3): it
/// fills a cached page from the file version its identity names and writes
/// a changed page back into the file, on whichever mounted volume the file
/// is.
///
/// The pager calls it under the pager's lock, and it takes the mount for
/// each page it reads or writes: the order is pager, then mount. A file
/// call holds a mount and never the pager.
@safe
public struct KernelFilePageStore<M: FileCallMachine, Frames: FileFrames>: TrfsPageStore {
  private let machine: M
  private let files: UnsafePointer<KernelFileSpace>
  private let memory: UnsafePointer<KernelFileMemory>
  private var frames: Frames

  /// `files` and `memory` are pinned kernel storage that outlives the store.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    machine: M, files: UnsafePointer<KernelFileSpace>, memory: UnsafePointer<KernelFileMemory>,
    frames: Frames
  ) {
    self.machine = machine
    unsafe self.files = files
    unsafe self.memory = memory
    self.frames = frames
  }

  // Invariant: `memory` is the pinned table the initializer was promised.
  public func mayFault(object: UInt64, write: Bool) -> Bool {
    guard let version = unsafe memory.pointee.version(object) else { return false }
    return !write || version.writable
  }

  public mutating func acquireFrame(bytes: UInt64) -> UInt64? { frames.acquire(bytes) }

  // Invariant: The frame is the pager's, mapped whole by `frames`; every
  // sub-range below is inside the count just checked.
  public func load(object: UInt64, offset: UInt64, valid: UInt64, into frame: UInt64) -> Bool {
    guard let version = unsafe memory.pointee.version(object),
      let page = unsafe frames.mapping(frame), page.count >= 4096, page.count % 4096 == 0,
      offset % UInt64(page.count) == 0, offset < version.size,
      valid == min(version.size - offset, UInt64(page.count))
    else { return false }
    let count = Int(valid)
    let read = machine.withMount(volume: version.volume, mount: version.mount) { mount -> Bool in
      var at = 0
      while at < count {
        let part = unsafe UnsafeMutableRawBufferPointer(rebasing: page[at..<(at + 4096)])
        // A version a mapping wrote back reads the file as it is now, which
        // may have grown past the version's end; never less than its bytes.
        guard
          let got = unsafe mount.volume.readPage(
            version.object, index: (offset + UInt64(at)) / 4096, in: version.root, into: part),
          got >= min(4096, count - at)
        else { return false }
        at += 4096
      }
      return true
    }
    guard read == true else {
      // A frame that is not published keeps no part of the file.
      unsafe page.initializeMemory(as: UInt8.self, repeating: 0)
      return false
    }
    return true
  }

  // Invariant: As `load`.
  public func clear(frame: UInt64, from: UInt64, to: UInt64) {
    guard let page = unsafe frames.mapping(frame), from <= to, to <= UInt64(page.count) else {
      return
    }
    guard from < to else { return }
    unsafe UnsafeMutableRawBufferPointer(rebasing: page[Int(from)..<Int(to)]).initializeMemory(
      as: UInt8.self, repeating: 0)
  }

  /// Write a changed page into the file as it is now. The bytes go where
  /// the file still has them: a page past the end of a file that was cut
  /// since has nothing to write.
  // Invariant: As `load`; `files` and `memory` are the pinned storage the
  // initializer was promised, and the merge page is this operation's while
  // it holds the mount.
  public mutating func store(object: UInt64, offset: UInt64, valid: UInt64, from frame: UInt64)
    -> Bool
  {
    guard let version = unsafe memory.pointee.version(object), version.writable,
      let page = unsafe frames.mapping(frame), offset % 4096 == 0, valid > 0,
      valid <= UInt64(page.count)
    else { return false }
    let machine = self.machine
    let files = unsafe self.files
    let memory = unsafe self.memory
    let wrote = machine.withMount(volume: version.volume, mount: version.mount) { mount -> Bool in
      guard let head = mount.volume.snapshot,
        let size = mount.volume.length(version.object, in: head)
      else { return false }
      guard offset < size else { return true }
      let count = Int(min(valid, size - offset))
      let bytes = unsafe UnsafeRawBufferPointer(rebasing: page[0..<count])
      guard
        unsafe TrfsFileData.write(
          volume: &mount.volume, file: version.object, offset: offset, bytes: bytes,
          mergePage: mount.merge) == count,
        let next = mount.volume.snapshot
      else { return false }
      unsafe memory.pointee.wroteBack(object, root: next)
      let none = unsafe UnsafeBufferPointer<UInt8>(start: nil, count: 0)
      unsafe files.pointee.post(
        volume: version.volume, mount: version.mount, object: version.object,
        event: TrfsWatchMask.modified, node: version.object, cookie: 0, name: none,
        recursiveOnly: false,
        notify: { header in
          _ = unsafe wakeObjectWaiters(
            files.pointee.objects.pointee.objectWaits, object: header,
            change: { machine.schedule($0, deadline: .max) })
          unsafe machine.signalsChanged(header)
        })
      return true
    }
    return wrote == true
  }

  public mutating func releaseFrame(_ frame: UInt64, bytes: UInt64) {
    frames.release(frame, bytes: bytes)
  }
}
