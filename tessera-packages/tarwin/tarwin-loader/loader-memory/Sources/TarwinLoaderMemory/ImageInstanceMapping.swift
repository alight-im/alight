import TarwinLoader
import TarwinLoaderKernel
import TarwinMM
import TarwinSecurity
import TarwinSecurityKernel

// An image instance's code in the kernel's memory manager (Tarwin.md
// sections 7.2, 7.4, 13.3 and 25.3). The code of an instance is one `Code`
// memory object, the only kind the memory manager maps executable and only
// once it is sealed. The object is filled from the image's storage one
// verified page at a time, sealed when the last page is in, and then mapped
// read-execute into every process that loads the instance: the same frames
// in each (section 7.2, image sharing). A page that fails verification
// withdraws the object from every process and destroys it.

/// What the composition does under an image instance: storage, the
/// architecture's translations and the retirement of a memory object.
public protocol ImageMemoryMachine {
  /// Fill `frame` with the page of the image's storage at `fileOffset`, as
  /// the storage holds it now. False when it cannot be read.
  mutating func readImagePage(fileOffset: UInt64, into frame: UnsafeMutableBufferPointer<UInt8>)
    -> Bool

  /// The mappings of `[base, base + size)` in `space` lost access (became
  /// read-only or were removed): drop the translations and return when no
  /// CPU can use them.
  mutating func revokeTranslations(
    space: UnsafePointer<UserAddressSpace>, base: UInt64, size: UInt64)

  /// `object` is mapped nowhere and named by nothing: destroy it, with
  /// whatever compressed or swapped pages it has.
  mutating func destroyCodeObject(_ object: MemoryObjectHandle)
}

/// One process that loaded the instance: its address space and where the
/// image's reservation starts in it.
public struct ImageAttachment {
  var space: UnsafePointer<UserAddressSpace>?
  /// The instance state this attachment belongs to. A shared attachment table
  /// makes the element index ambiguous without it: one instance's attachment
  /// must never become a mapping of another instance after reuse.
  var owner: UnsafeMutablePointer<ImageCodeState>?
  var base: UInt64 = 0
  var codeMapped = false
  var next = -1
  var previous = -1
  /// Nonzero while the element is reserved for one load or attached to a
  /// process: that attachment's serial, kept through release so a process
  /// token cannot come to mean the element's next attachment after reuse.
  var reservation: UInt64 = 0
  public init() {}
}

/// The state of one instance's code, shared by the processes that load it.
/// Pinned by the image cache, which serializes every use of it.
public struct ImageCodeState {
  var object: MemoryObjectHandle?
  var populatedPages: UInt64 = 0
  var sealed = false
  var attachedHead = -1
  var freeHead = -1
  var attachedCount = 0
  var linked = false
  /// Whether the instance's attachments are elements of a table shared by
  /// every instance (`ImageInstanceCache`), each reserved for a load before
  /// it starts; otherwise the table is this instance's alone and its free
  /// list is `freeHead`.
  var pooled = false
  /// Serials given to attachments of a table this instance owns. Pooled
  /// attachments instead carry the image cache's unique load serial.
  var attachmentSerials: UInt64 = 0
  public init() {}

  /// Processes that have the instance attached.
  public var attachments: Int { attachedCount }
  /// Whether the code object is complete and sealed.
  public var isSealed: Bool { sealed }
}

/// What filling an instance's code came to.
public enum ImageCodePopulation: Equatable {
  /// Every page proved, the object is sealed and mapped read-execute in the
  /// attached process.
  case mapped
  /// The page budget of this call is spent; call again.
  case more
  /// A page did not arrive; the fault says why. Nothing is mapped.
  case stopped(CodePageFault)
  /// The record does not say the instance is executable.
  case notExecutable
  /// The complete object could not be sealed or mapped (no mapping record,
  /// or the reservation does not cover the code).
  case mapFailed
  /// The pinned page frame, witness scratch, immutable image file,
  /// page-index storage or mutable instance bookkeeping overlap. Nothing was
  /// read or written.
  case invalid
}

private func pageInExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard bytes >= 0 else { return nil }
  if bytes == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

/// Whether the three memory extents page-in uses are exactly separate. The
/// frame receives storage bytes, witness scratch receives rebuilt sibling
/// chaining values, and the nodes are the immutable page-index evidence both
/// reads consume. Overlap is not a verification failure of one page: it is a
/// caller memory-ownership violation, because writing one output can rewrite
/// the evidence or the other output before it is consumed.
func imagePageInMemoryOwnership(
  frame: UnsafeMutableBufferPointer<UInt8>,
  witnessScratch: UnsafeMutableRawBufferPointer,
  nodes: UnsafeBufferPointer<BlakeCv>
) -> Bool {
  guard nodes.count <= Int.max / MemoryLayout<BlakeCv>.stride,
    let frameExtent = pageInExtent(UnsafeRawPointer(frame.baseAddress), frame.count),
    let witnessExtent = pageInExtent(witnessScratch.baseAddress, witnessScratch.count),
    let nodesExtent = pageInExtent(
      UnsafeRawPointer(nodes.baseAddress), nodes.count * MemoryLayout<BlakeCv>.stride)
  else { return false }
  return !frameExtent.overlaps(witnessExtent)
    && !frameExtent.overlaps(nodesExtent)
    && !witnessExtent.overlaps(nodesExtent)
}

/// Whether the writable page-in extents are also exactly separate from the
/// immutable image whose storage bytes they are said to hold. The page frame
/// receives those bytes and the witness scratch receives proof bytes before
/// verification; either overlapping the image can rewrite the evidence the
/// same fault then verifies. `populateImageCode` does not carry the file, so
/// process-image entry points that do carry it make this proof before the
/// first witness or storage read.
func imageCodePageInMemoryOwnership(
  file: UnsafeRawBufferPointer,
  frame: UnsafeMutableBufferPointer<UInt8>,
  witnessScratch: UnsafeMutableRawBufferPointer,
  nodes: UnsafeBufferPointer<BlakeCv>
) -> Bool {
  guard imagePageInMemoryOwnership(
    frame: frame, witnessScratch: witnessScratch, nodes: nodes),
    let fileExtent = pageInExtent(file.baseAddress, file.count),
    let frameExtent = pageInExtent(UnsafeRawPointer(frame.baseAddress), frame.count),
    let witnessExtent = pageInExtent(witnessScratch.baseAddress, witnessScratch.count)
  else { return false }
  return !fileExtent.overlaps(frameExtent) && !fileExtent.overlaps(witnessExtent)
}

/// `ImageInstanceMemory` for one attached process, over the memory manager.
/// The caller holds the instance (the image cache's lock), the process's
/// address space and the object space exclusively for each call, as it does
/// for any other change to them. `frame` is one page of scratch nothing else
/// reaches during the call (per CPU); a verified page is copied from it
/// into the code object.
public struct ImageInstanceMapping<Machine: ImageMemoryMachine>: ImageInstanceMemory {
  private let objects: UnsafePointer<MemoryObjectSpace>
  private let state: UnsafeMutablePointer<ImageCodeState>
  private let attachments: UnsafeMutableBufferPointer<ImageAttachment>
  private let frame: UnsafeMutableBufferPointer<UInt8>
  /// The attachment generation this mapping owns. Construction proves the
  /// serial once; every later operation proves it again because the value can
  /// outlive the attachment it was made for.
  private let attachmentGeneration: UInt64
  /// Whether this value's own detach removed the instance's last attachment.
  /// Only that detach may use the released generation to unload the instance;
  /// a process that left while others remain has no instance-wide authority.
  private var detachedUnloadAuthority = false
  public let attachment: Int
  public let codeRVA: UInt64
  public let codePages: UInt64
  public let pageSize: UInt64
  public var machine: Machine

  /// Whether the call's witness scratch and immutable chaining values are
  /// exactly outside both the pinned frame and the mutable instance state this
  /// mapping can advance.
  func hasPageInMemoryOwnership(
    witnessScratch: UnsafeMutableRawBufferPointer, nodes: UnsafeBufferPointer<BlakeCv>
  ) -> Bool {
    imageInstancePageInMemoryOwnership(
      frame: frame, witnessScratch: witnessScratch, nodes: nodes,
      state: state, attachments: attachments)
  }

  /// Nil when the geometry disagrees: the page size of the segment, the
  /// object space, the address space and the scratch frame must be one, and
  /// `attachment` must be a live attachment of this instance. A non-nil
  /// `attachmentSerial` must also be the attachment's current serial, so an
  /// index reused after a detach cannot act through a stale process token.
  public init?(
    code: NativeExecutableSegment, objects: UnsafePointer<MemoryObjectSpace>,
    state: UnsafeMutablePointer<ImageCodeState>,
    attachments: UnsafeMutableBufferPointer<ImageAttachment>, attachment: Int,
    frame: UnsafeMutableBufferPointer<UInt8>, attachmentSerial: UInt64? = nil,
    machine: Machine
  ) {
    guard attachment >= 0, attachment < attachments.count,
      let space = attachments[attachment].space,
      attachments[attachment].owner == state,
      attachments[attachment].reservation != 0,
      attachmentSerial == nil
        || (attachmentSerial != 0 && attachments[attachment].reservation == attachmentSerial),
      code.pageSize == space.pointee.pageSize, Int(code.pageSize) == objects.pointee.pageSize,
      frame.count == Int(code.pageSize), code.rva % code.pageSize == 0,
      code.fileBytes != 0, code.fileBytes <= UInt64.max - (code.pageSize - 1)
    else { return nil }
    let pages = (code.fileBytes + code.pageSize - 1) / code.pageSize
    let objectBytes = pages * code.pageSize
    let base = attachments[attachment].base
    // Every later page-in, mapping and withdrawal forms addresses from this
    // one extent. Prove here that neither the image-relative end nor the
    // process-address end can wrap; a fixed mapping failure must never be
    // turned into revocation of the low end of the address space.
    guard objectBytes <= UInt64.max - code.rva,
      code.rva <= UInt64.max - base,
      objectBytes <= UInt64.max - (base + code.rva)
    else { return nil }
    self.objects = objects
    self.state = state
    self.attachments = attachments
    self.frame = frame
    attachmentGeneration = attachments[attachment].reservation
    self.attachment = attachment
    self.codeRVA = code.rva
    self.codePages = pages
    self.pageSize = code.pageSize
    self.machine = machine
  }

  /// Whether the attachment element still names the generation this mapping
  /// was made for. A detached element can be reserved by a later load; none
  /// of this value's operations may act through that newer attachment.
  private var liveAttachment: Bool {
    attachments[attachment].owner == state && attachments[attachment].space != nil
      && attachments[attachment].reservation == attachmentGeneration
  }

  /// Whether this value may still withdraw the instance. The last detach
  /// uses its mapping to unload the instance after the attachment has gone;
  /// that is safe only while the same generation is merely detached. Once
  /// the element is reserved again its serial changes, and once the cache
  /// hold is released its serial is zero, so neither successor nor free
  /// element gives a stale mapping instance-wide authority.
  private var withdrawAuthority: Bool {
    liveAttachment
      || (detachedUnloadAuthority && attachments[attachment].space == nil
        && attachments[attachment].owner == nil
        && attachments[attachment].reservation == attachmentGeneration)
  }

  /// Pages of the code object that are in.
  public var populatedPages: UInt64 {
    liveAttachment ? state.pointee.populatedPages : 0
  }

  /// The next page to verify, or nil when the object is complete.
  public var nextPageRVA: UInt64? {
    guard liveAttachment else { return nil }
    let populated = state.pointee.populatedPages
    return populated < codePages ? codeRVA + populated * pageSize : nil
  }

  private var space: UnsafePointer<UserAddressSpace> { attachments[attachment].space! }
  private var base: UInt64 { attachments[attachment].base }

  // MARK: ImageInstanceMemory

  public mutating func sealData(protections: UnsafeBufferPointer<UInt8>) -> Bool {
    guard liveAttachment else { return false }
    let read = ImagePageProtection.read.rawValue
    let write = ImagePageProtection.write.rawValue
    let execute = ImagePageProtection.execute.rawValue
    let present = ImagePageProtection.present.rawValue
    let known = read | write | execute | present
    let codeFirst = codeRVA / pageSize
    guard UInt64(protections.count) <= (UInt64.max - base) / pageSize,
      codeFirst <= UInt64(protections.count), codePages <= UInt64(protections.count) - codeFirst
    else { return false }
    // The plan and the segment must name the same executable pages: this
    // instance has one code object, and no other page may become executable.
    for page in 0..<protections.count {
      let byte = protections[page]
      let inCode = UInt64(page) >= codeFirst && UInt64(page) - codeFirst < codePages
      guard byte & ~known == 0, (byte & execute != 0) == inCode else { return false }
      if inCode {
        guard byte == present | read | execute else { return false }
      } else if byte != 0 {
        guard byte & present != 0, byte & read != 0 else { return false }
      }
    }
    var page = 0
    while page < protections.count {
      let byte = protections[page]
      var end = page + 1
      while end < protections.count, protections[end] == byte { end += 1 }
      let start = base + UInt64(page) * pageSize
      let size = UInt64(end - page) * pageSize
      if byte == 0 || byte & execute != 0 {
        // A hole, or code: whatever the loader staged there goes. Code
        // arrives only as the sealed object.
        guard space.pointee.unmapRange(base: start, size: size) else { return false }
        machine.revokeTranslations(space: space, base: start, size: size)
      } else if byte & write != 0 {
        guard
          space.pointee.protectRange(
            base: start, size: size, protection: .readWrite, space: objects.pointee)
        else { return false }
      } else {
        guard
          space.pointee.protectRange(
            base: start, size: size, protection: .read, space: objects.pointee)
        else { return false }
        machine.revokeTranslations(space: space, base: start, size: size)
      }
      page = end
    }
    return true
  }

  public mutating func readCodePage(fileOffset: UInt64) -> UnsafeMutableBufferPointer<UInt8>? {
    guard liveAttachment, !state.pointee.sealed else { return nil }
    return machine.readImagePage(fileOffset: fileOffset, into: frame) ? frame : nil
  }

  /// The verified page joins the code object. It is not mapped by this: an
  /// executable mapping needs the sealed object, which `mapCode` makes once
  /// the last page is in. Pages arrive in order, so a page is in exactly
  /// once.
  public mutating func publishCodePage(
    pageRVA: UInt64, frame: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    let populated = state.pointee.populatedPages
    // Only the exact pinned frame `readCodePage` filled may become a code
    // object page. A same-sized buffer at another address has not been the
    // input of the proof that authorized this publication.
    guard liveAttachment, !state.pointee.sealed, populated < codePages,
      frame.count == Int(pageSize),
      frame.baseAddress == self.frame.baseAddress,
      pageRVA == codeRVA + populated * pageSize, codePages <= UInt64(Int.max) / pageSize
    else { return false }
    let object: MemoryObjectHandle
    if let existing = state.pointee.object {
      object = existing
    } else {
      guard let made = objects.pointee.create(kind: .code, pages: Int(codePages)) else {
        return false
      }
      state.pointee.object = made
      object = made
    }
    guard
      objects.pointee.write(
        object, offset: Int(populated * pageSize), from: UnsafeRawBufferPointer(frame))
    else { return false }
    state.pointee.populatedPages = populated + 1
    return true
  }

  public mutating func discardCodePage(_ frame: UnsafeMutableBufferPointer<UInt8>) {
    // The scratch frame held bytes that did not prove; they leave with it.
    // No other extent is cleared: a caller mistake must not turn page-in
    // rollback into a write to memory the mapping does not own. A stale
    // mapping owns no generation's page-in scratch at all.
    guard liveAttachment,
      frame.count == self.frame.count, frame.baseAddress == self.frame.baseAddress
    else { return }
    for i in frame.indices { frame[i] = 0 }
  }

  public mutating func withdraw() {
    guard withdrawAuthority else { return }
    let bytes = codePages * pageSize
    var slot = state.pointee.attachedHead
    while slot >= 0 {
      if attachments[slot].codeMapped, let space = attachments[slot].space {
        let start = attachments[slot].base + codeRVA
        _ = space.pointee.unmapRange(base: start, size: bytes)
        machine.revokeTranslations(space: space, base: start, size: bytes)
        attachments[slot].codeMapped = false
      }
      slot = attachments[slot].next
    }
    if let object = state.pointee.object {
      machine.destroyCodeObject(object)
    }
    state.pointee.object = nil
    state.pointee.populatedPages = 0
    state.pointee.sealed = false
  }

  // MARK: The sealed object

  /// Seal the complete object and map it read-execute at the code's place in
  /// the attached process. False when a page is still missing, or the object
  /// cannot be sealed or mapped; nothing is mapped then.
  public mutating func mapCode() -> Bool {
    guard liveAttachment, state.pointee.populatedPages == codePages,
      let object = state.pointee.object
    else {
      return false
    }
    if attachments[attachment].codeMapped { return true }
    if !state.pointee.sealed {
      guard objects.pointee.seal(object) else { return false }
      state.pointee.sealed = true
    }
    guard base <= UInt64.max - codeRVA,
      space.pointee.map(
        space: objects.pointee, object: object, objectOffset: 0, size: codePages * pageSize,
        fixedBase: base + codeRVA, dynamicBase: 0, protection: .readExecute,
        writeRight: false, executeRight: true) != nil
    else { return false }
    objects.pointee.noteMapping(object)
    attachments[attachment].codeMapped = true
    return true
  }

  /// The process is done with the instance: its code mapping goes and the
  /// attachment is free. True when no process is left, which is when the
  /// caller unloads the instance (`unloadInstance`).
  public mutating func detach() -> Bool {
    guard liveAttachment else { return false }
    if attachments[attachment].codeMapped {
      let start = base + codeRVA
      let bytes = codePages * pageSize
      _ = space.pointee.unmapRange(base: start, size: bytes)
      machine.revokeTranslations(space: space, base: start, size: bytes)
    }
    let last = ImageInstanceAttachments.release(
      attachment, state: state, attachments: attachments)
    detachedUnloadAuthority = last
    return last
  }
}

/// The processes of one instance: constant-time attach and release over the
/// instance's pinned table.
public enum ImageInstanceAttachments {
  /// Attach `space`, whose reservation for the image starts at `base`. Nil
  /// when the table is full or `base` is not a page of the space. `reserved`
  /// is the element the image cache reserved for this load, for an instance
  /// whose table is the cache's; nil there too without one.
  public static func attach(
    space: UnsafePointer<UserAddressSpace>, base: UInt64,
    state: UnsafeMutablePointer<ImageCodeState>,
    attachments: UnsafeMutableBufferPointer<ImageAttachment>, reserved: Int? = nil
  ) -> Int? {
    guard base % space.pointee.pageSize == 0 else { return nil }
    let slot: Int
    let serial: UInt64
    if state.pointee.pooled {
      // The cache reserved the element for this load; it is on no list.
      guard let reserved, reserved >= 0, reserved < attachments.count,
        attachments[reserved].space == nil, attachments[reserved].reservation != 0
      else { return nil }
      slot = reserved
      serial = attachments[reserved].reservation
    } else {
      serial = state.pointee.attachmentSerials &+ 1
      guard serial != 0 else { return nil }
      if !state.pointee.linked {
        for i in attachments.indices {
          attachments[i] = ImageAttachment()
          attachments[i].next = i + 1 < attachments.count ? i + 1 : -1
        }
        state.pointee.freeHead = attachments.isEmpty ? -1 : 0
        state.pointee.attachedHead = -1
        state.pointee.attachedCount = 0
        state.pointee.linked = true
      }
      slot = state.pointee.freeHead
      guard slot >= 0 else { return nil }
      state.pointee.freeHead = attachments[slot].next
      state.pointee.attachmentSerials = serial
    }
    attachments[slot].space = space
    attachments[slot].owner = state
    attachments[slot].reservation = serial
    attachments[slot].base = base
    attachments[slot].codeMapped = false
    attachments[slot].previous = -1
    attachments[slot].next = state.pointee.attachedHead
    if state.pointee.attachedHead >= 0 { attachments[state.pointee.attachedHead].previous = slot }
    state.pointee.attachedHead = slot
    state.pointee.attachedCount += 1
    return slot
  }

  /// Free the attachment. True when it was the last.
  static func release(
    _ slot: Int, state: UnsafeMutablePointer<ImageCodeState>,
    attachments: UnsafeMutableBufferPointer<ImageAttachment>
  ) -> Bool {
    guard slot >= 0, slot < attachments.count, attachments[slot].space != nil else {
      return state.pointee.attachedCount == 0
    }
    let next = attachments[slot].next
    let previous = attachments[slot].previous
    if previous >= 0 { attachments[previous].next = next } else { state.pointee.attachedHead = next }
    if next >= 0 { attachments[next].previous = previous }
    let reservation = attachments[slot].reservation
    attachments[slot] = ImageAttachment()
    attachments[slot].reservation = reservation
    if !state.pointee.pooled {
      attachments[slot].next = state.pointee.freeHead
      state.pointee.freeHead = slot
    }
    state.pointee.attachedCount -= 1
    return state.pointee.attachedCount == 0
  }
}

extension KernelProtectedData {
  /// Bring the code of the instance `image` names into the attached process
  /// (sections 7.2 step 3 and 25.3 rule 2), after `makeExecutable`. Each
  /// page not yet in the code object is read from storage, proved against
  /// the build identifier and added; at most `pageBudget` pages in one call,
  /// so the caller bounds the time it holds the instance. When the object is
  /// complete it is sealed and mapped. For a process that loads an instance
  /// another process completed, this is one mapping and reads nothing.
  public func populateImageCode<Machine: ImageMemoryMachine>(
    _ code: NativeExecutableSegment, image: CodeSigningReference,
    nodes: UnsafeBufferPointer<BlakeCv>, witnessScratch: UnsafeMutableRawBufferPointer,
    pageBudget: Int, memory: inout ImageInstanceMapping<Machine>
  ) -> ImageCodePopulation {
    // Prove scratch ownership before the first witness is emitted or storage
    // is read. Otherwise witness generation can overwrite part of the page
    // frame, the immutable chaining values, or the instance bookkeeping whose
    // populated-page count and attachment links the same population advances.
    guard memory.hasPageInMemoryOwnership(witnessScratch: witnessScratch, nodes: nodes)
    else { return .invalid }
    var budget = pageBudget
    while let pageRVA = memory.nextPageRVA {
      guard budget > 0 else { return .more }
      budget -= 1
      let fault = codePageFault(
        code, image: image, pageRVA: pageRVA, nodes: nodes, witnessScratch: witnessScratch,
        memory: &memory)
      guard fault == .published else { return .stopped(fault) }
    }
    // The record is read again: a complete object is mapped only for an
    // instance that is executable now.
    guard permitsExecution(image, identity: code.codeSigningIdentity) else {
      return .notExecutable
    }
    return memory.mapCode() ? .mapped : .mapFailed
  }
}
