import KCore
import TarwinMM
import TarwinMMVirt

// The memory space's own composition-owned object lifecycle (decisions
// MM-255 through MM-258). `Memory.create`, `Memory.resize`, `Memory.slice`,
// `Memory.read`, object sealing and purgeable-object control are operations
// a process reaches through handles and rights; the kernel subsystems that
// build a process before it runs — the loader creating an image's data
// template, resizing or copy-on-write cloning that template for one process,
// reading relocation or TLS bytes back, sealing verified code, and rolling
// the objects away when a later load step refuses — own no such handle.
// They may nevertheless never use the object space as though it were the
// owner of process memory: clone and seal change write authority, so every
// cached writable translation of the exact backing must leave first; resize
// and destruction consume backing ownership, so they are valid only under
// the mapping, alias and exclusive-ownership proofs this memory space can
// make. This file is the one lifecycle path composition code may take.

extension KernelMemorySpace {
  /// Create a composition-owned memory object of `pages` pages (decision
  /// MM-255), for a kernel subsystem that owns no Memory call of its own.
  /// The object has no kernel handle, no binding and no mapping: it is the
  /// caller's exact ownership until `mapObject` moves it into the memory
  /// space's mapping-owned record or `destroyObject` rolls it back.
  ///
  /// Anonymous and code objects are demand-zero backing. A contiguous object
  /// owns the reserve run the object space selects; a physical object names
  /// exactly the aligned physical range and use the caller supplies. File,
  /// clone, shared-window and empty objects are not created here: file
  /// backing carries storage ownership this operation does not have, while
  /// clone and shared-window objects exist only as derivatives of existing
  /// backing. `discardable` is the composition-owned form of Memory.create's
  /// Discardable option for anonymous and contiguous memory: the object is
  /// volatile before it has backing, so its first materialization joins the
  /// exact volatile reclamation class without a second ownership edge.
  ///
  /// This is the one path composition code may create those objects through.
  /// Creating them beside the memory space would leave no disciplined
  /// rollback edge: destruction could run while the object was mapped, and
  /// copy-on-write or sealing could later change write authority without the
  /// translation withdrawal the memory space proves.
  ///
  /// When `pressure` is present, the completed serialized creation attempt
  /// is sampled for a free-memory threshold crossing before this function
  /// returns. Contiguous creation and discardable rollback are backing edges;
  /// passing nil leaves the observation to an explicit pressure sample.
  ///
  /// The outer nil is a caller that may not sleep. The inner nil is every
  /// creation refusal of the object space — an unsupported kind or physical
  /// parameter shape, a discardable kind the object space cannot admit,
  /// object storage exhaustion, or no contiguous reserve run — with nothing
  /// created.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; the returned object is the caller's until it is mapped or
  // destroyed through this same memory space; a non-nil `pressure` is pinned
  // for the kernel lifetime by the composition.
  @_semantics("tarwin.context.sleepable")
  public static func createObject(
    _ space: UnsafePointer<KernelMemorySpace<Lock>>,
    kind: MemoryObjectKind, pages: Int,
    physicalBase: UInt64? = nil, physicalUse: PhysicalMemoryUse? = nil,
    discardable: Bool = false,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>? = nil
  ) -> MemoryObjectHandle?? {
    let created: MemoryObjectHandle?? = unsafe space.pointee.serialized {
      switch kind {
      case .anonymous, .code:
        guard physicalBase == nil, physicalUse == nil else { return nil }
      case .contiguous:
        guard physicalBase == nil, physicalUse == nil else { return nil }
      case .physical:
        guard physicalBase != nil, physicalUse != nil else { return nil }
      case .empty, .file, .clone, .shared:
        return nil
      }
      // Only anonymous and contiguous creation can carry the purgeable
      // ownership of Memory.create's Discardable option. Clone and file
      // objects are derivatives, and code or physical memory is not a
      // volatile-backing kind in the object space.
      if discardable, kind != .anonymous && kind != .contiguous { return nil }
      // Invariant: as for the function; creation is of the composition's
      // own live state under the memory lock.
      guard
        let object = unsafe space.pointee.memory.objects.create(
          kind: kind, pages: pages, physicalBase: physicalBase, physicalUse: physicalUse)
      else { return nil }
      if discardable {
        // Invariant: as above; the transition is of the object just created,
        // still unmapped and exclusively owned by this composition path.
        guard unsafe space.pointee.memory.objects.markPurgeable(object, volatile: true) != nil
        else {
          // Invariant: as above; rollback destroys only the object just
          // created, still unmapped and exclusively owned by this path.
          _ = unsafe space.pointee.memory.destroyObject(object)
          return nil
        }
      }
      return object
    }
    // Contiguous creation reserves ordinary backing immediately and a
    // discardable rollback can release it. Anonymous creation usually leaves
    // its pages demand-zero, but sampling the completed serialized attempt is
    // still the one edge discipline every mutation path shares.
    if created != nil, let pressure = unsafe pressure {
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: `pressure` is the composition's pinned pressure object, alive for the kernel lifetime; the sample itself serializes with memory ownership.
    }
    return created
  }

  /// The composition's memory-object page quantum (decision MM-255), for
  /// image and thread-area geometry computed before any object exists. This
  /// is the same page size the address space validates mappings against;
  /// composition code must never recover it by reaching into the object
  /// space beside the memory owner's serialization.
  ///
  /// The result is nil when the caller is not a thread that may sleep.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`.
  @_semantics("tarwin.context.sleepable")
  public static func objectPageSize(
    _ space: UnsafePointer<KernelMemorySpace<Lock>>
  ) -> Int? {
    return unsafe space.pointee.serialized {
      // Invariant: as for the function; the quantum is read from the
      // composition's own live state under the memory lock.
      unsafe space.pointee.memory.objects.pageSize
    }
  }

  /// Read `output.count` bytes of the composition-owned object `object` at
  /// byte `offset` (decision MM-255). This is the backing-transparent kernel
  /// read of `Memory.read` minus its caller mechanics: there is no handle to
  /// resolve, no rights word to check because the composition is the
  /// authority they gate, and no user memory to copy through because the
  /// destination is already the kernel's. Compressed, swapped and unrestored
  /// file backing is brought back through the composition's backing
  /// providers before the copy; demand-zero holes read as zero. Restoration
  /// is first touch by the thread executing this composition operation: when
  /// firmware topology is installed, the machine's current processor chooses
  /// its memory node for exactly this serialized read. A refusal copies
  /// nothing, though backing restoration before it may already have changed
  /// residency exactly as fault restoration can.
  ///
  /// When `pressure` is present, or the machine carries the composition's
  /// pressure object, the completed serialized read attempt is sampled for a
  /// free-memory threshold crossing before this function returns, because
  /// restoration is backing allocation even when a later refusal copies
  /// nothing.
  ///
  /// The result is nil when the caller is not a thread that may sleep and
  /// false when the range is outside the object or backing restoration
  /// refuses. True means exactly the output bytes were written.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `output` is the caller's storage, valid for its count for
  // the duration of the call; `machine` is composition-pinned for the kernel
  // lifetime by its own contract; a non-nil `pressure` is pinned for the
  // kernel lifetime by the composition.
  @_semantics("tarwin.context.sleepable")
  public static func readObject<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    object: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer,
    machine: M, pressure: UnsafePointer<KernelMemoryPressure<M.MemoryLock>>? = nil
  ) -> Bool? {
    let read: Bool? = unsafe space.pointee.serialized {
      let allocationNode = unsafe firstTouchAllocationNode(  // Invariant: as for the function; topology is immutable composition state read under the memory lock.
        of: machine, in: space.pointee.memory.objects)
      // Invariant: as for the function; the read is of the composition's
      // own live state under the memory lock, and the first-touch node hint
      // is installed only for this serialized backing restoration.
      return unsafe space.pointee.memory.objects.withAllocationNode(allocationNode) {
        unsafe space.pointee.memory.readObject(object, offset: offset, into: output)
      }
    }
    // Restoration allocates ordinary backing even when a later byte-range
    // refusal makes the read itself false.
    if read != nil {
      if let pressure = unsafe pressure {
        _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: as for `createObject`.
      } else {
        sampleFreeMemoryPressure(machine)
      }
    }
    return read
  }

  /// Make the full-object copy-on-write snapshot of the composition-owned
  /// object `object` (decision MM-255), for a kernel subsystem such as the
  /// loader giving one process its private copy of an image data template.
  /// The contract is the copy-on-write half of `Memory.slice`'s own:
  /// before the snapshot shares a frame, every writable translation of the
  /// parent's whole backing leaves every processor and every bound device
  /// through every object that shares it, with directed reverse-index
  /// consumers retired in the same serialization when the machine carries a
  /// virt fault director. A cached writable translation would otherwise keep
  /// changing storage the snapshot now shares without ever taking the
  /// copy-on-write fault that separates it.
  ///
  /// A refused translation or device invalidation creates no snapshot.
  /// Write authority already withdrawn stays withdrawn, which only costs
  /// its owners a later fault; backing ownership is unchanged. Compressed
  /// and swapped backing is retained through the composition's backing
  /// providers exactly as the caller-backed clone path retains it.
  ///
  /// The outer nil is a caller that may not sleep. The inner nil is every
  /// refusal above, object-storage exhaustion, pinned backing the clone
  /// discipline cannot share, or a stale object handle. Success returns the
  /// caller-owned clone; neither object has a kernel handle by virtue of
  /// this operation.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `machine` is composition-pinned for the kernel lifetime
  // by its own contract.
  @_semantics("tarwin.context.sleepable")
  public static func cloneObject<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    object: MemoryObjectHandle, machine: M
  ) -> MemoryObjectHandle?? {
    return unsafe space.pointee.serialized {
      guard let info = unsafe space.pointee.memory.objects.info(object) else { return nil }  // Invariant: `space` is the pinned memory space, alive for the kernel lifetime; the access is of its live state under the memory lock.
      if info.pages != 0 {
        // Invariant: as for the function; the revocation is of the memory
        // space's own live state under the memory lock.
        guard
          unsafe space.pointee.revokeTranslations(
            .write, of: object, pageRange: 0..<info.pages,
            translations: machine.translations,
            director: machine.virtFaultDirector,
            invalidateDevice: { device, pasid, base, size in
              machine.invalidateDeviceTranslations(
                device: device, pasid: pasid, base: base, size: size)
            })
        else { return nil }
      }
      // Invariant: as for the function; cloning is of the composition's
      // own live state under the memory lock.
      return unsafe space.pointee.memory.cloneObject(object)
    }
  }

  /// Make the shared window of exactly `length` bytes at `offset` in the
  /// composition-owned object `object` (decision MM-256). This is the
  /// shared half of `Memory.slice` minus the caller mechanics: there is no
  /// parent handle to resolve, no duplication right to check because the
  /// composition is the authority that right gates, and no child handle to
  /// mint. Everything behavioral stands: the byte range is nonzero, whole
  /// pages and inside the parent, and every child page is a write-through
  /// alias of the corresponding ultimate backing entry rather than a copy
  /// of its references. Bytes materialized later through either object are
  /// therefore the same backing, exactly as LibTessera's shared slice
  /// requires. Because no write authority changes, shared slicing publishes
  /// no translation revocation.
  ///
  /// The child is caller-owned composition memory in the same sense as a
  /// `createObject` result: it has no kernel object header, binding or
  /// mapping, and `destroyObject` is its rollback edge while ownership is
  /// exclusive. The alias references are object-lifetime ownership of the
  /// parent, so destroying the parent refuses until every shared window is
  /// destroyed; destruction of a shared window never drops a copy-on-write,
  /// compressed or swap reference it never owned.
  ///
  /// The outer nil is a caller that may not sleep. The inner nil is a stale
  /// object, a malformed or out-of-object range, object-storage exhaustion,
  /// or an alias-reference limit of the exact backing entries. Failure
  /// creates no object and changes no backing.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; the returned object is the caller's until it is mapped or
  // destroyed through this same memory space.
  @_semantics("tarwin.context.sleepable")
  public static func sliceObjectShared(
    _ space: UnsafePointer<KernelMemorySpace<Lock>>,
    object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> MemoryObjectHandle?? {
    return unsafe space.pointee.serialized {
      guard let info = unsafe space.pointee.memory.objects.info(object) else { return nil }  // Invariant: `space` is the pinned memory space, alive for the kernel lifetime; the access is of its live state under the memory lock.
      let pageSize = UInt64(unsafe space.pointee.memory.objects.pageSize)  // Invariant: as above.
      guard length != 0, offset % pageSize == 0, length % pageSize == 0,
        offset / pageSize <= UInt64(Int.max), length / pageSize <= UInt64(Int.max)
      else { return nil }
      let pageOffset = Int(offset / pageSize)
      let pageCount = Int(length / pageSize)
      guard pageOffset <= info.pages, pageCount <= info.pages - pageOffset else { return nil }
      // Invariant: as for the function; slicing is of the composition's own
      // live state under the memory lock.
      return unsafe space.pointee.memory.objects.sliceShared(
        object, offset: pageOffset, count: pageCount)
    }
  }

  /// Make the copy-on-write snapshot of exactly `length` bytes at `offset`
  /// in the composition-owned object `object` (decision MM-256), for a
  /// kernel subsystem that needs a window of an image or data template
  /// rather than the whole-object snapshot `cloneObject` makes. The contract
  /// is the copy-on-write half of `Memory.slice` minus the caller mechanics:
  /// the byte range is nonzero, whole pages and inside the parent; before
  /// the snapshot shares a frame, every writable translation of that exact
  /// page window leaves every processor and every bound device through every
  /// object that shares the frames, with directed reverse-index consumers
  /// retired in the same serialization when the machine carries a virt fault
  /// director. Writable translations outside the window are not withdrawn.
  ///
  /// A refused translation or device invalidation creates no snapshot. Write
  /// authority already withdrawn stays withdrawn, which only costs its owners
  /// a later fault; backing ownership is unchanged. Compressed and swapped
  /// backing inside the window is retained through the composition's backing
  /// providers exactly as the caller-backed slice path retains it. Physical
  /// and pinned backing refuses rather than being shared with an owner that
  /// never took the device reference.
  ///
  /// The child is caller-owned composition memory in the same sense as a
  /// `cloneObject` result. The outer nil is a caller that may not sleep. The
  /// inner nil is a stale object, a malformed or out-of-object range,
  /// object-storage exhaustion, an ownership shape the object space cannot
  /// snapshot, or any revocation refusal above. Failure creates no object.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `machine` is composition-pinned for the kernel lifetime
  // by its own contract.
  @_semantics("tarwin.context.sleepable")
  public static func sliceObjectCopyOnWrite<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    object: MemoryObjectHandle, offset: UInt64, length: UInt64, machine: M
  ) -> MemoryObjectHandle?? {
    return unsafe space.pointee.serialized {
      guard let info = unsafe space.pointee.memory.objects.info(object) else { return nil }  // Invariant: as for `sliceObjectShared`.
      let pageSize = UInt64(unsafe space.pointee.memory.objects.pageSize)  // Invariant: as for `sliceObjectShared`.
      guard length != 0, offset % pageSize == 0, length % pageSize == 0,
        offset / pageSize <= UInt64(Int.max), length / pageSize <= UInt64(Int.max)
      else { return nil }
      let pageOffset = Int(offset / pageSize)
      let pageCount = Int(length / pageSize)
      guard pageOffset <= info.pages, pageCount <= info.pages - pageOffset else { return nil }
      // Invariant: as for the function; the revocation is of the memory
      // space's own live state under the memory lock.
      guard
        unsafe space.pointee.revokeTranslations(
          .write, of: object, pageRange: pageOffset..<(pageOffset + pageCount),
          translations: machine.translations,
          director: machine.virtFaultDirector,
          invalidateDevice: { device, pasid, base, size in
            machine.invalidateDeviceTranslations(
              device: device, pasid: pasid, base: base, size: size)
          })
      else { return nil }
      // Invariant: as for the function; slicing is of the composition's own
      // live state under the memory lock.
      return unsafe space.pointee.memory.sliceObjectCopyOnWrite(
        object, offset: pageOffset, count: pageCount)
    }
  }

  /// Resize the composition-owned object `object` to exactly `size` bytes
  /// (decision MM-257). This is `Memory.resize` minus the caller mechanics:
  /// there is no handle to resolve, no manage right to check because the
  /// composition is the authority that right gates, and no caller-visible
  /// resizability bit because the object never had a Memory.create binding.
  /// The behavioral shape is unchanged. The size is whole memory-object
  /// pages; physical, shared, file-backed and sealed objects refuse; growth
  /// is demand-zero; truncation validates and drops resident, compressed
  /// and swapped backing through the composition's providers exactly once;
  /// file-backed objects refuse rather than resizing pager ownership; and
  /// pinned, aliased or otherwise still-owned backing refuses before any
  /// page is released.
  ///
  /// A truncation is also refused when any address space the memory space
  /// knows maps part of the tail being removed, or when a shared window
  /// aliases entries outside the new shape. Those are the two ownership
  /// proofs the object space cannot know by itself: dropping the backing
  /// while a mapping still names it would leave a fault path reaching a
  /// page the object no longer has, and cutting through a shared window
  /// would change the window's shape without its owner. A translation of a
  /// truncated page cannot exist without such a mapping in this
  /// composition, so successful truncation has no processor or device
  /// translation left to withdraw. Backing shared copy-on-write outside the
  /// truncated object remains owned by its surviving objects and needs no
  /// revocation.
  ///
  /// The operation refuses an object a process-visible Memory binding
  /// names: that object's shape belongs to the caller-backed `Memory.resize`
  /// path, not to this composition-owned one. An internal mapping-owned
  /// object has no such caller, so the memory owner may resize it when the
  /// mapping and backing proofs above pass.
  ///
  /// When `pressure` is present, the completed serialized resize attempt is
  /// sampled for a free-memory threshold crossing before this function
  /// returns, because truncation releases backing and reshaping can restore
  /// backing even when the operation later refuses.
  ///
  /// The result is nil when the caller is not a thread that may sleep and
  /// false for a stale object, malformed size, caller-visible object,
  /// blocked truncation or backing-provider refusal. False changes no
  /// object shape and drops no backing. True means the object has exactly
  /// the requested page count.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; the caller owns the object under the composition-owned
  // lifecycle contract; a non-nil `pressure` is pinned for the kernel lifetime
  // by the composition.
  @_semantics("tarwin.context.sleepable")
  public static func resizeObject(
    _ space: UnsafePointer<KernelMemorySpace<Lock>>, object: MemoryObjectHandle, size: UInt64,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>? = nil
  ) -> Bool? {
    let resized: Bool? = unsafe space.pointee.serialized {
      guard let info = unsafe space.pointee.memory.objects.info(object) else { return false }  // Invariant: as for `cloneObject`.
      let pageSize = UInt64(unsafe space.pointee.memory.objects.pageSize)  // Invariant: as for `cloneObject`.
      guard size % pageSize == 0, size / pageSize <= UInt64(Int.max) else { return false }
      let pages = Int(size / pageSize)
      // Process-visible objects are the caller-backed Memory operation's
      // ownership. This composition path must not become a second,
      // rightless resize interface to them.
      if unsafe space.pointee.memory.koid(forObject: object) != nil { return false }
      let (oldBytes, overflow) = UInt64(info.pages).multipliedReportingOverflow(by: pageSize)
      guard !overflow else { return false }
      if size < oldBytes {
        let removed = oldBytes - size
        // Invariant: as for the function; both ownership checks are of the
        // memory space's own live state under the memory lock.
        if unsafe space.pointee.objectRangeIsMapped(object, offset: size, length: removed) {
          return false
        }
        if unsafe space.pointee.memory.objects.sharedSliceBlocksResize(object, pages: pages) {
          return false
        }
      }
      // Invariant: as for the function; resizing is of the composition's
      // own live state under the memory lock and uses its compressed, swap
      // and pager providers.
      return unsafe space.pointee.memory.resizeObject(object, pages: pages)
    }
    // Truncation releases backing, and compressed or swapped backing can be
    // restored while the object space reshapes the object.
    if resized != nil, let pressure = unsafe pressure {
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: as for `createObject`.
    }
    return resized
  }

  /// Take the composition-owned purgeable object `object` out of the
  /// volatile reclamation class and report whether its contents survived
  /// (decision MM-258). This is `Memory.lock` minus the handle, manage
  /// right and Discardable binding bit: the composition is the authority
  /// those caller mechanics gate, and the object became purgeable either at
  /// `createObject(..., discardable: true)` or through `unlockObject`.
  /// Locking is the exact observation edge of section 13.8's purgeable
  /// memory: false means pressure discarded at least one backing page while
  /// the object was volatile, so later reads are demand-zero rather than
  /// the bytes the owner wrote; true means no loss was recorded in that
  /// volatile epoch. Either survival answer consumes the loss evidence and
  /// leaves the object nonvolatile until it is explicitly unlocked again.
  ///
  /// The outer nil is a caller that may not sleep. The inner nil is a
  /// stale object, an object kind the object space does not admit to the
  /// purgeable lifecycle, or an object a process-visible Memory binding
  /// names. The inner value is the survival bit.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; the caller owns the object under the composition-owned
  // lifecycle contract.
  @_semantics("tarwin.context.sleepable")
  public static func lockObject(
    _ space: UnsafePointer<KernelMemorySpace<Lock>>, object: MemoryObjectHandle
  ) -> Bool?? {
    return unsafe space.pointee.serialized {
      if unsafe space.pointee.memory.koid(forObject: object) != nil { return nil }  // Invariant: as for `resizeObject`.
      // Invariant: as for the function; the purge transition is of the
      // composition's own live state under the memory lock.
      return unsafe space.pointee.memory.objects.markPurgeable(object, volatile: false)
    }
  }

  /// Return the composition-owned object `object` to the volatile
  /// reclamation class (decision MM-258), the composition-owned form of
  /// `Memory.unlock`. From here pressure may revoke every translation of
  /// the whole object and discard its resident, compressed, swapped and
  /// file-lease backing through the ordinary reclaim rung; pinned frames
  /// and write-sealed shared ownership still block the discard exactly as
  /// they do for caller-owned volatile memory. Unlocking an already
  /// volatile object is the object space's idempotent edge. It does not
  /// erase a loss already recorded: the next `lockObject` still reports
  /// that loss exactly once.
  ///
  /// The result is nil when the caller is not a thread that may sleep and
  /// false for a stale object, an object kind the object space does not
  /// admit to the purgeable lifecycle, or an object a process-visible
  /// Memory binding names. True means the object is volatile.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; the caller owns the object under the composition-owned
  // lifecycle contract.
  @_semantics("tarwin.context.sleepable")
  public static func unlockObject(
    _ space: UnsafePointer<KernelMemorySpace<Lock>>, object: MemoryObjectHandle
  ) -> Bool? {
    return unsafe space.pointee.serialized {
      if unsafe space.pointee.memory.koid(forObject: object) != nil { return false }  // Invariant: as for `resizeObject`.
      // Invariant: as for `lockObject`.
      guard let marked = unsafe space.pointee.memory.objects.markPurgeable(object, volatile: true)
      else { return false }
      return marked
    }
  }

  /// Seal the contents and shape of the composition-owned object `object`
  /// (decision MM-255), as the loader does when the last verified code page
  /// has entered a code object. The object space's seal is the authority
  /// change; the memory space's obligation is the write withdrawal that
  /// change requires. Before the seal is set, every writable translation of
  /// the object's whole backing leaves every processor and every bound
  /// device through every object that shares it, with directed reverse-index
  /// consumers retired in the same serialization when the machine carries a
  /// virt fault director. Otherwise a translation published while the
  /// object was writable would continue storing into memory the sealed
  /// object no longer permits writing.
  ///
  /// A refused translation or device invalidation seals nothing. Write
  /// authority already withdrawn stays withdrawn, which only costs its
  /// owners a later fault. If the object space then refuses the seal — a
  /// pinned resident page or file lease, or an unsatisfiable shared-window
  /// write-seal reference — its contents and shape are unchanged. Sealing
  /// never makes non-code memory executable; execute admission remains the
  /// mapping validation's own kind-and-seal test.
  ///
  /// The result is nil when the caller is not a thread that may sleep,
  /// false for a stale object or any refusal above, and true when the
  /// object is sealed. Sealing an already sealed object is true exactly as
  /// the object space's idempotent edge answers.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `machine` is composition-pinned for the kernel lifetime
  // by its own contract.
  @_semantics("tarwin.context.sleepable")
  public static func sealObject<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    object: MemoryObjectHandle, machine: M
  ) -> Bool? {
    return unsafe space.pointee.serialized {
      guard let info = unsafe space.pointee.memory.objects.info(object) else { return false }  // Invariant: as for `cloneObject`.
      if info.pages != 0 {
        // Invariant: as for `cloneObject`.
        guard
          unsafe space.pointee.revokeTranslations(
            .write, of: object, pageRange: 0..<info.pages,
            translations: machine.translations,
            director: machine.virtFaultDirector,
            invalidateDevice: { device, pasid, base, size in
              machine.invalidateDeviceTranslations(
                device: device, pasid: pasid, base: base, size: size)
            })
        else { return false }
      }
      // Invariant: as for the function; sealing is of the composition's
      // own live state under the memory lock.
      return unsafe space.pointee.memory.objects.seal(object)
    }
  }

  /// Destroy an unmapped composition-owned object (decision MM-255), the
  /// exact rollback edge of `createObject` and `cloneObject`. The operation
  /// refuses before any backing mutation when the object is still mapped in
  /// any address space the memory space knows, when a caller-visible Memory
  /// binding names it, or when the mapping-owned internal record has already
  /// taken its lifetime. Those are not resource failures: they mean the
  /// caller does not hold the exclusive ownership this operation consumes.
  /// Once `mapObject` succeeds, unmapping — never this operation — is the
  /// edge that eventually destroys the object.
  ///
  /// Because exclusivity is proved first, no processor or device translation
  /// of the object remains to revoke. The backing-aware destruction then
  /// validates and drops compressed, swapped, file-lease, pinned and shared
  /// ownership exactly as the object space requires; a refusal destroys
  /// nothing and may be retried after the owner of the blocking reference
  /// releases it.
  ///
  /// When `pressure` is present, the completed serialized destruction
  /// attempt is sampled for a free-memory threshold crossing before this
  /// function returns, because destruction is one of the composition-owned
  /// lifecycle's largest upward free-memory edges.
  ///
  /// The result is nil when the caller is not a thread that may sleep and
  /// false for a stale object, nonexclusive ownership or a backing-owned
  /// refusal. True means the object handle names nothing afterwards.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; a non-nil `pressure` is pinned for the kernel lifetime by
  // the composition.
  @_semantics("tarwin.context.sleepable")
  public static func destroyObject(
    _ space: UnsafePointer<KernelMemorySpace<Lock>>, object: MemoryObjectHandle,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>? = nil
  ) -> Bool? {
    let destroyed: Bool? = unsafe space.pointee.serialized {
      guard let info = unsafe space.pointee.memory.objects.info(object) else { return false }  // Invariant: as for `cloneObject`.
      let pageSize = UInt64(unsafe space.pointee.memory.objects.pageSize)  // Invariant: as for `cloneObject`.
      let (bytes, overflow) = UInt64(info.pages).multipliedReportingOverflow(by: pageSize)
      guard !overflow else { return false }
      // Invariant: as for the function; the mapping lookup and lifetime
      // classification are of the memory space's own live state under the
      // memory lock.
      if unsafe space.pointee.objectRangeIsMapped(object, offset: 0, length: bytes),
        bytes != 0
      {
        return false
      }
      let callerVisible = unsafe space.pointee.memory.koid(forObject: object) != nil
      let internallyOwned = unsafe space.pointee.memory.isInternalObject(object)
      if callerVisible || internallyOwned { return false }
      // Invariant: as for the function; destruction is of the
      // composition's own live state under the memory lock.
      return unsafe space.pointee.memory.destroyObject(object)
    }
    // Destruction is one of the largest upward free-memory edges in the
    // composition-owned lifecycle: it can release resident, compressed,
    // swapped and contiguous reservation ownership in one serialized attempt.
    if destroyed != nil, let pressure = unsafe pressure {
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: as for `createObject`.
    }
    return destroyed
  }
}
