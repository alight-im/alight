import TarwinLoader
import TarwinLoaderKernel
import TarwinMM
import TarwinSecurity
import TarwinSecurityKernel

// One image instance in one process, from the authenticated file to sealed
// data, and back out (Tarwin.md section 7.2 step 3 and its last paragraph,
// sections 7.4 and 25.3). `ImageInstanceData` holds the instance's data,
// `ImageInstanceMapping` its code and `KernelProtectedData` its code-signing
// record; this is the one order in which a kernel uses the three for a
// process, and the one place that undoes a load that stopped part-way:
//
//   1. the instance's data template exists (made from the file once);
//   2. the process gets its copy-on-write clone, mapped read-write;
//   3. the loader's writes are made to the clone;
//   4. the process is attached to the instance's code;
//   5. the data takes its final protections, and for the first process the
//      instance's record is named and marked executable around that step.
//
// After `.loaded` the caller brings the code in with `populateImageCode`
// (a page budget at a time) on the mapping `mapping(of:)` returns. A failure
// at any step leaves the process with no mapping, clone or attachment of the
// instance, and an instance no process holds with no template, code object
// or record. No step's cost depends on how many processes hold the instance
// or how many instances exist.

/// Whether the instance is named in the protected code-signing records, and
/// as what. Pinned by the image cache beside the instance's `ImageCodeState`
/// and `ImageDataState`, under the same exclusion.
public struct ImageInstanceRecord {
  var image: CodeSigningReference?
  public init() {}

  /// The instance's record, from the first process's load until the last
  /// one's unload.
  public var reference: CodeSigningReference? { image }
}

/// The pinned state of one instance: what the image cache keeps for it.
public struct ImageInstanceStorage {
  public let code: UnsafeMutablePointer<ImageCodeState>
  public let data: UnsafeMutablePointer<ImageDataState>
  public let attachments: UnsafeMutableBufferPointer<ImageAttachment>
  public let record: UnsafeMutablePointer<ImageInstanceRecord>
  /// The element of `attachments` reserved for the one load this value is
  /// for, when the table is the image cache's (`ImageInstanceCache`).
  public let reservedAttachment: Int?

  public init(
    code: UnsafeMutablePointer<ImageCodeState>, data: UnsafeMutablePointer<ImageDataState>,
    attachments: UnsafeMutableBufferPointer<ImageAttachment>,
    record: UnsafeMutablePointer<ImageInstanceRecord>, reservedAttachment: Int? = nil
  ) {
    self.code = code
    self.data = data
    self.attachments = attachments
    self.record = record
    self.reservedAttachment = reservedAttachment
  }

  /// Whether nothing of the instance exists: no process, template, code
  /// object or record.
  public var isUnloaded: Bool {
    code.pointee.attachments == 0 && code.pointee.object == nil && !data.pointee.hasTemplate
      && data.pointee.processes == 0 && record.pointee.image == nil
  }
}

/// The process an instance is loaded into: its address space, where the
/// image's reservation starts in it, and its pinned record of the data.
public struct ImageProcessTarget {
  public let space: UnsafePointer<UserAddressSpace>
  public let base: UInt64
  public let data: UnsafeMutablePointer<ImageProcessData>

  public init(
    space: UnsafePointer<UserAddressSpace>, base: UInt64,
    data: UnsafeMutablePointer<ImageProcessData>
  ) {
    self.space = space
    self.base = base
    self.data = data
  }
}

/// One process's hold on an instance: what `unloadProcess` takes back.
public struct ImageProcessInstance: Equatable {
  /// The instance's code-signing record.
  public let image: CodeSigningReference
  /// The process's slot in the instance's attachment table.
  public let attachment: Int
  /// The attachment generation the load received. Kept outside the public
  /// surface so the token remains unforgeable; it stops a detached slot
  /// reused by another load from answering to this token.
  let attachmentSerial: UInt64
}

public enum ImageProcessLoad: Equatable {
  /// The process has the instance's data with its final protections and is
  /// attached to its code, which the record says is executable. No code page
  /// is mapped yet.
  case loaded(ImageProcessInstance)
  /// The immutable file, final protection plan, staging reservation, page
  /// frame or pinned instance/process state overlap or wrap. Nothing was made.
  case invalid
  /// The file is not the one the code was signed as, or there is no object
  /// or frame for the template.
  case templateFailed
  /// The process could not be given its copy of the data.
  case dataFailed(ImageDataAttachment)
  /// The loader's writes were refused or could not be stored.
  case writesFailed(ImageDataWrites)
  /// The instance's attachment table is full, or the base, page size or
  /// scratch frame is not this instance's.
  case attachmentFailed
  /// The instance was invalidated (section 25.3 rule 2) and still has
  /// processes that are ending: no new process loads it.
  case instanceInvalid
  /// The first process's load was refused: the image could not be named or
  /// marked executable, or its data could not be protected.
  case notExecutable(ImageInstanceLoad)
  /// The data of a later process could not take its final protections.
  case protectionFailed
}

extension KernelProtectedData {
  /// Load the instance `storage` holds into the process `target`. `image`
  /// and `file` are the admitted image (section 7.2 steps 1 and 2) and
  /// `code` its executable segment; `protections` is the final plan of
  /// `planImageLoadProtections` (one `ImagePageProtection` byte a page).
  /// `staging` is a reservation-sized, all-zero buffer and `frame` one page,
  /// both this call's alone. `writes` makes the loader's writes over the
  /// staging buffer with the process's base (`bindPlainImageInPlace`,
  /// `bindArmImageInPlace`); false refuses the image.
  public func loadProcess<Machine: ImageDataMachine>(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, code: NativeExecutableSegment,
    train: UInt32, protections: UnsafeBufferPointer<UInt8>,
    objects: UnsafePointer<MemoryObjectSpace>, storage: ImageInstanceStorage,
    target: ImageProcessTarget, staging: UnsafeMutableRawBufferPointer,
    frame: UnsafeMutableBufferPointer<UInt8>, machine: inout Machine,
    writes: (UnsafeMutableRawBufferPointer, UInt64) -> Bool
  ) -> ImageProcessLoad {
    let pageSize = UInt64(objects.pointee.pageSize)
    // Memory ownership is proved before any object or mapping is made:
    // otherwise staging or the page frame could rewrite the immutable file,
    // the protection plan or the pinned state the load and its rollback read.
    guard imageProcessLoadPinnedMemoryOwnership(
      file: file, protections: protections, staging: staging, frame: frame,
      storage: storage, target: target)
    else { return .invalid }
    // An invalidated instance is refused before anything is made for it.
    if let named = storage.record.pointee.image,
      !permitsExecution(named, identity: code.codeSigningIdentity)
    {
      return .instanceInvalid
    }
    guard UInt64(protections.count) <= UInt64.max / pageSize,
      ImageInstanceData.makeTemplate(
        image, file: file, code: code, reservationBytes: UInt64(protections.count) * pageSize,
        objects: objects, state: storage.data)
    else { return .templateFailed }

    // Undo the data half; the template goes with the last holder.
    func dropData(_ machine: inout Machine) {
      _ = ImageInstanceData.detach(
        protections: protections, space: target.space, objects: objects, state: storage.data,
        process: target.data, machine: &machine)
      if storage.data.pointee.processes == 0, storage.code.pointee.attachments == 0 {
        _ = ImageInstanceData.discardTemplate(state: storage.data, machine: &machine)
      }
    }

    let attached = ImageInstanceData.attach(
      protections: protections, space: target.space, base: target.base, objects: objects,
      state: storage.data, process: target.data, machine: &machine)
    guard attached == .attached else {
      if attached != .alreadyAttached { dropData(&machine) }
      return .dataFailed(attached)
    }
    let written = ImageInstanceData.write(
      image, file: file, objects: objects, state: UnsafePointer(storage.data),
      process: target.data, staging: staging, body: writes)
    guard written == .written else {
      dropData(&machine)
      return .writesFailed(written)
    }

    guard
      let slot = ImageInstanceAttachments.attach(
        space: target.space, base: target.base, state: storage.code,
        attachments: storage.attachments, reserved: storage.reservedAttachment)
    else {
      dropData(&machine)
      return .attachmentFailed
    }
    guard
      var mapping = ImageInstanceMapping(
        code: code, objects: objects, state: storage.code, attachments: storage.attachments,
        attachment: slot, frame: frame,
        attachmentSerial: storage.attachments[slot].reservation, machine: machine)
    else {
      _ = ImageInstanceAttachments.release(
        slot, state: storage.code, attachments: storage.attachments)
      dropData(&machine)
      return .attachmentFailed
    }

    // Undo both halves of this process; an instance nobody holds is unloaded.
    func drop(_ mapping: inout ImageInstanceMapping<Machine>, _ machine: inout Machine) {
      let last = mapping.detach()
      if last {
        if let named = storage.record.pointee.image {
          _ = unloadInstance(named, memory: &mapping)
          storage.record.pointee.image = nil
        } else {
          mapping.withdraw()
        }
      }
      machine = mapping.machine
      dropData(&machine)
    }

    if let named = storage.record.pointee.image {
      // The instance is executable: this process only seals its own data.
      // The code object is other processes' too and is not touched.
      guard mapping.sealData(protections: protections) else {
        drop(&mapping, &machine)
        return .protectionFailed
      }
      machine = mapping.machine
      return .loaded(
        ImageProcessInstance(
          image: named, attachment: slot,
          attachmentSerial: storage.attachments[slot].reservation))
    }
    let made = makeExecutable(code, train: train, protections: protections, memory: &mapping)
    guard case .executable(let named) = made else {
      drop(&mapping, &machine)
      return .notExecutable(made)
    }
    storage.record.pointee.image = named
    machine = mapping.machine
    return .loaded(
      ImageProcessInstance(
        image: named, attachment: slot,
        attachmentSerial: storage.attachments[slot].reservation))
  }

  /// The process `instance` belongs to is done with the instance, or its
  /// load is abandoned after `.loaded`: its code and data mappings, clone
  /// and attachment go. When it was the last process the instance is
  /// unloaded: its record names nothing and its code object and template
  /// are destroyed. True when the instance is unloaded.
  public func unloadProcess<Machine: ImageDataMachine>(
    _ instance: ImageProcessInstance, code: NativeExecutableSegment,
    protections: UnsafeBufferPointer<UInt8>, objects: UnsafePointer<MemoryObjectSpace>,
    storage: ImageInstanceStorage, target: ImageProcessTarget,
    frame: UnsafeMutableBufferPointer<UInt8>, machine: inout Machine
  ) -> Bool {
    guard imageProcessUnloadPinnedMemoryOwnership(
      protections: protections, frame: frame, storage: storage, target: target)
    else { return false }
    guard
      var mapping = ImageInstanceMapping(
        code: code, objects: objects, state: storage.code, attachments: storage.attachments,
        attachment: instance.attachment, frame: frame,
        attachmentSerial: instance.attachmentSerial, machine: machine)
    else { return storage.isUnloaded }
    let last = mapping.detach()
    if last {
      // The record first, as `unloadInstance` has it: a fault on another
      // CPU finds nothing executable behind the withdrawal.
      if let named = storage.record.pointee.image {
        _ = unloadInstance(named, memory: &mapping)
        storage.record.pointee.image = nil
      } else {
        mapping.withdraw()
      }
    }
    machine = mapping.machine
    _ = ImageInstanceData.detach(
      protections: protections, space: target.space, objects: objects, state: storage.data,
      process: target.data, machine: &machine)
    if last, storage.data.pointee.processes == 0 {
      _ = ImageInstanceData.discardTemplate(state: storage.data, machine: &machine)
    }
    return storage.isUnloaded
  }
}

extension ImageInstanceMapping {
  /// The mapping of a process `loadProcess` loaded, for `populateImageCode`
  /// and for code-page faults. `frame` is one page of scratch that is this
  /// call's alone.
  public init?(
    of instance: ImageProcessInstance, code: NativeExecutableSegment,
    objects: UnsafePointer<MemoryObjectSpace>, storage: ImageInstanceStorage,
    frame: UnsafeMutableBufferPointer<UInt8>, machine: Machine
  ) {
    self.init(
      code: code, objects: objects, state: storage.code, attachments: storage.attachments,
      attachment: instance.attachment, frame: frame,
      attachmentSerial: instance.attachmentSerial, machine: machine)
  }
}
