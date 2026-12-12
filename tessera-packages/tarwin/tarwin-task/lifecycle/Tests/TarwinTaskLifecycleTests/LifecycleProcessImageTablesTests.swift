import TarwinArchX64
import TarwinCallKernel
import TarwinMemoryKernel
import TarwinMM
import TarwinObject
import TarwinSync
import XCTest

@testable import TarwinLoader
@testable import TarwinTaskLifecycle

/// A two-segment x64 image whose executable segment holds trap instructions
/// and whose `.tirtrap` table names them. The lifecycle tests need only the
/// registration shape; loader tests own the byte-format validation itself.
private func lifecycleTrapFixture(sites: Int, firstCode: UInt16 = 0x100) -> (file: [UInt8], table: Range<Int>) {
  let textBytes = 0x10 + sites * 8
  let tableFile = (0x1000 + textBytes + 0xfff) & ~0xfff
  let tableBytes = 4 + sites * 8
  var file = [UInt8](repeating: 0, count: tableFile + tableBytes)
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(0x464c_457f, 0, 4)
  file[4...6] = [2, 1, 1]
  put(3, 16, 2)
  put(UInt64(ElfMachine.x64), 18, 2)
  put(64, 32, 8)
  put(64, 52, 2)
  put(56, 54, 2)
  put(2, 56, 2)
  func program(_ index: Int, _ flags: UInt64, _ offset: Int, _ address: Int, _ bytes: Int) {
    let at = 64 + index * 56
    put(1, at, 4)
    put(flags, at + 4, 4)
    put(UInt64(offset), at + 8, 8)
    put(UInt64(address), at + 16, 8)
    put(UInt64(bytes), at + 32, 8)
    put(UInt64(bytes), at + 40, 8)
    put(0x1000, at + 48, 8)
  }
  program(0, 5, 0x1000, 0, textBytes)
  program(1, 4, tableFile, tableFile - 0x1000, tableBytes)
  put(UInt64(sites), tableFile, 4)
  for site in 0..<sites {
    let offset = 0x10 + site * 8
    let code = (UInt64(firstCode) + UInt64(site)) & 0xffff
    file[0x1000 + offset] = 0x0f
    file[0x1000 + offset + 1] = 0xb9
    file[0x1000 + offset + 2] = 0x80
    put(code, 0x1000 + offset + 3, 4)
    put(UInt64(offset), tableFile + 4 + site * 8, 4)
    put(code, tableFile + 8 + site * 8, 2)
  }
  return (file, tableFile..<tableFile + tableBytes)
}

private func lifecycleImageRegistration(
  file: UnsafeRawBufferPointer,
  table: Range<Int>,
  systemCalls: Range<UInt64>? = nil,
  gpu: UInt32 = 0
) -> ImageLoadRegistration? {
  let image = InspectedImage(
    entry: 0x10, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
  guard
    let trap = ImageTrapCursor(section: table, image: image, file: file, machine: ElfMachine.x64),
    let initializers = inspectImageInitializers(
      image, file: file, machine: ElfMachine.x64, context: .processMainThread)
  else { return nil }
  let tables = ImageExceptionTables(
    trap: trap,
    unwindIndex: ImageSectionExtent(fileRange: 0x40..<0x60, imageAddress: 0x40),
    unwindFrame: ImageSectionExtent(fileRange: 0x60..<0xa0, imageAddress: 0x60),
    lsda: nil)
  return ImageLoadRegistration(
    exceptionTables: tables, initializers: initializers,
    systemCallRange: systemCalls, gpuEntryCount: gpu)
}

private func lifecycleImagePlacement(_ base: UInt64, span: UInt64 = 0x10000) -> ImagePlacementReservation {
  ImagePlacementReservation(
    range: base..<base + span, machine: ElfMachine.x64, span: span, alignment: 0x1000)
}

/// Pinned backing for one process-owned table. The lifecycle association
/// stores addresses only; this test owner keeps the backing alive exactly as
/// the launch/memory composition must.
private final class LifecycleImageTableBacking {
  let backing: UnsafeMutableRawBufferPointer
  let tables: UnsafeMutablePointer<ProcessImageTables>
  let exclusion: UnsafePointer<KernelSpinLock>

  init(imageCapacity: Int) {
    guard let layout = LifecycleImageTableBackingLayout(imageCapacity: imageCapacity)
    else { preconditionFailure("test backing capacity must be representable") }
    let alignment = max(
      MemoryLayout<ProcessImageTables>.alignment,
      max(MemoryLayout<KernelSpinLock>.alignment, MemoryLayout<ProcessImageRecord>.alignment))
    let backing = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(layout.bytes), alignment: alignment)
    guard let initialized = TaskLifecycleRegistry<AdmissionLock>.initializeImageTablesBacking(
      backing, imageCapacity: imageCapacity)
    else { preconditionFailure("exactly laid-out backing must initialize") }
    self.backing = backing
    self.tables = initialized.tables
    self.exclusion = initialized.exclusion
  }

  deinit {
    backing.deallocate()
  }
}

private struct LifecycleImageTestConsumer: LifecyclePolicyConsumer {
  mutating func apply(_ policy: LifecycleProcessPolicy, process: UInt64) {}
  mutating func remove(process: UInt64) {}
}

final class LifecycleProcessImageTablesTests: XCTestCase {
  private func admitProcess(
    _ fixture: AdmissionFixture,
    registry: inout TaskLifecycleRegistry<AdmissionLock>
  ) -> (token: LifecycleProcessToken, koid: UInt64)? {
    let process = fixture.makeProcess()
    let koid = process.pointee.koid
    switch registry.admitCreated(process: process, tasks: fixture.tasks) {
    case .success(let token): return (token, koid)
    case .failure(let failure):
      XCTFail("admission failed: \(failure)")
      return nil
    }
  }

  func testPreloadedImageTablesBecomeProcessOwnedAtAdmissionBinding() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    fixture.withRegistry { registry in
      guard let admitted = admitProcess(fixture, registry: &registry) else { return }
      let token = admitted.token
      let backing = LifecycleImageTableBacking(imageCapacity: 2)
      let image = lifecycleTrapFixture(sites: 3)
      let base: UInt64 = 0x1_2340_0000
      image.file.withUnsafeBytes { file in
        guard let registration = lifecycleImageRegistration(
          file: file, table: image.table,
          systemCalls: base + 0x10..<base + 0x28,
          gpu: 17)
        else {
          XCTFail("registration fixture is invalid")
          return
        }
        // The executable's first registration can predate lifecycle binding:
        // the image is loaded before the process object exists, but no trap
        // or dynamic image operation can reach it before publication.
        guard case .registered(let directHandle) = backing.tables.pointee.register(
          registration, placement: lifecycleImagePlacement(base))
        else {
          XCTFail("pre-admission registration failed")
          return
        }
        let processKoid = admitted.koid
        XCTAssertEqual(registry.imageTrapCode(at: base + 0x10, process: processKoid), .unavailable)
        XCTAssertEqual(
          registry.bindImageTables(
            backing.tables, exclusion: backing.exclusion, imageCapacity: 2,
            to: token),
          .bound)
        XCTAssertEqual(
          registry.imageTrapCode(at: base + 0x10, process: processKoid),
          .trap(code: 0x100))
        XCTAssertEqual(
          registry.imageTrapCode(at: base + 0x11, process: processKoid),
          .notTrapSite)
        XCTAssertEqual(
          registry.imageSystemCallRange(ofProcess: processKoid),
          .range(base + 0x10..<base + 0x28))
        switch registry.imageUnwindTables(containing: base + 0x80, process: processKoid) {
        case .found(let unwind):
          XCTAssertEqual(unwind.image, base..<base + 0x10000)
          XCTAssertEqual(unwind.index, ProcessImageSection(address: base + 0x40, bytes: 0x20))
          XCTAssertEqual(unwind.frame, ProcessImageSection(address: base + 0x60, bytes: 0x40))
        default:
          XCTFail("registered unwind tables were not found")
        }
        XCTAssertEqual(
          registry.imageGPUEntryCount(directHandle, process: processKoid),
          .count(17))
        XCTAssertEqual(
          registry.projectX64UserException(
            kind: .undefinedInstruction, vector: .invalidOpcode,
            interruptedPC: base + 0x10, process: processKoid),
          .synchronousFault(.tirTrap(code: 0x100)))
        XCTAssertEqual(
          registry.projectX64UserException(
            kind: .undefinedInstruction, vector: .invalidOpcode,
            interruptedPC: base + 0x11, process: processKoid),
          .synchronousFault(.undefinedInstruction))
        XCTAssertEqual(
          registry.imageSystemCallAdmission(at: base + 0x24, width: 4, process: processKoid),
          .admitted)
        XCTAssertEqual(
          registry.imageSystemCallAdmission(at: base + 0x25, width: 4, process: processKoid),
          .outsideRange)
        XCTAssertEqual(
          registry.imageSystemCallAdmission(at: base + 0x10, width: 8, process: processKoid),
          .outsideRange)
        XCTAssertEqual(
          registry.imageSystemCallAdmission(at: base + 0x0f, width: 2, process: processKoid),
          .outsideRange)
      }
    }
  }

  func testRegistrationAndWithdrawalUseTheLiveProcessAssociation() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    fixture.withRegistry { registry in
      guard let admitted = admitProcess(fixture, registry: &registry) else { return }
      let token = admitted.token
      let backing = LifecycleImageTableBacking(imageCapacity: 1)
      let processKoid = admitted.koid
      let image = lifecycleTrapFixture(sites: 2, firstCode: 0x220)
      let base: UInt64 = 0x6_0000_0000
      var unboundHandle: ProcessImageHandle?
      image.file.withUnsafeBytes { file in
        if let registration = lifecycleImageRegistration(file: file, table: image.table),
          case .registered(let registered) = backing.tables.pointee.register(
            registration, placement: lifecycleImagePlacement(base))
        {
          unboundHandle = registered
          XCTAssertTrue(backing.tables.pointee.withdraw(registered))
        }
      }
      if let unboundHandle {
        XCTAssertEqual(
          registry.withdrawImage(unboundHandle, process: processKoid),
          .unavailable)
      } else {
        XCTFail("could not construct withdrawal evidence")
      }
      XCTAssertEqual(
        registry.bindImageTables(
            backing.tables, exclusion: backing.exclusion, imageCapacity: 1,
            to: token),
        .bound)
      image.file.withUnsafeBytes { file in
        guard let registration = lifecycleImageRegistration(file: file, table: image.table) else {
          XCTFail("registration fixture is invalid")
          return
        }
        var handle: ProcessImageHandle?
        switch registry.registerImage(
          registration, placement: lifecycleImagePlacement(base), process: processKoid)
        {
        case .registered(let registered): handle = registered
        case let other:
          XCTFail("registration through lifecycle failed: \(other)")
        }
        XCTAssertEqual(
          registry.registerImage(
            registration, placement: lifecycleImagePlacement(base + 0x8000), process: processKoid),
          .overlaps)
        guard let handle else { return }
        XCTAssertEqual(
          registry.imageTrapCode(at: base + 0x18, process: processKoid),
          .trap(code: 0x221))
        XCTAssertEqual(registry.withdrawImage(handle, process: processKoid), .withdrawn)
        XCTAssertEqual(registry.withdrawImage(handle, process: processKoid), .unknownRegistration)
        XCTAssertEqual(
          registry.imageTrapCode(at: base + 0x18, process: processKoid),
          .notTrapSite)
      }
    }
  }

  func testTerminationEndsTheAssociationWithoutDestroyingTableBacking() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    fixture.withRegistry { registry in
      guard let admitted = admitProcess(fixture, registry: &registry) else { return }
      let token = admitted.token
      let backing = LifecycleImageTableBacking(imageCapacity: 1)
      let processKoid = admitted.koid
      XCTAssertEqual(
        registry.bindImageTables(
            backing.tables, exclusion: backing.exclusion, imageCapacity: 1,
            to: token),
        .bound)
      let image = lifecycleTrapFixture(sites: 1)
      let base: UInt64 = 0x2_0000_0000
      image.file.withUnsafeBytes { file in
        guard let registration = lifecycleImageRegistration(file: file, table: image.table),
          case .registered(let handle) = ({
            registry.registerImage(
              registration, placement: lifecycleImagePlacement(base), process: processKoid)
          }())
        else {
          XCTFail("registration through lifecycle failed")
          return
        }
        XCTAssertTrue(registry.terminated(token))
        XCTAssertEqual(
          registry.imageTrapCode(at: base + 0x10, process: processKoid),
          .unavailable)
        XCTAssertEqual(
          registry.registerImage(
            registration, placement: lifecycleImagePlacement(base + 0x1_0000), process: processKoid),
          .unavailable)
        XCTAssertNil(
          registry.projectX64UserException(
            kind: .undefinedInstruction, vector: .invalidOpcode,
            interruptedPC: base + 0x10, process: processKoid))
        XCTAssertEqual(
          registry.imageSystemCallAdmission(at: base + 0x10, width: 4, process: processKoid),
          .unavailable)
        // Ending the association is not destructive: the image owner can
        // still withdraw exact registrations from the pinned backing while
        // memory teardown completes.
        XCTAssertEqual(backing.tables.pointee.count, 1)
        XCTAssertTrue(backing.tables.pointee.withdraw(handle))
      }
    }
  }

  func testBindingIsGenerationedAcrossSlotRecycling() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 4)
    fixture.withRegistry { registry in
      guard let oldAdmitted = admitProcess(fixture, registry: &registry) else { return }
      let oldToken = oldAdmitted.token
      XCTAssertTrue(registry.terminated(oldToken))
      var consumer = LifecycleImageTestConsumer()
      XCTAssertEqual(registry.drainTerminations(maximum: 1, consumer: &consumer).popped, 1)
      guard let newAdmitted = admitProcess(fixture, registry: &registry) else { return }
      let newToken = newAdmitted.token
      let oldBacking = LifecycleImageTableBacking(imageCapacity: 1)
      XCTAssertEqual(
        registry.bindImageTables(
          oldBacking.tables, exclusion: oldBacking.exclusion, imageCapacity: 1,
          to: oldToken),
        .invalidToken)
      let newBacking = LifecycleImageTableBacking(imageCapacity: 1)
      XCTAssertEqual(
        registry.bindImageTables(
          newBacking.tables, exclusion: newBacking.exclusion, imageCapacity: 1,
          to: newToken),
        .bound)
      XCTAssertEqual(
        registry.bindImageTables(
          newBacking.tables, exclusion: newBacking.exclusion, imageCapacity: 1,
          to: newToken),
        .alreadyBound)
    }
  }

  func testBackingMemoryAndInvalidStorageValidation() {
    let tableBytes = UInt64(MemoryLayout<ProcessImageTables>.stride)
    let lockAlignment = UInt64(MemoryLayout<KernelSpinLock>.alignment)
    let recordAlignment = UInt64(MemoryLayout<ProcessImageRecord>.alignment)
    let exclusionOffset = (tableBytes + lockAlignment - 1) & ~(lockAlignment - 1)
    let afterLock = exclusionOffset + UInt64(MemoryLayout<KernelSpinLock>.stride)
    let recordsOffset = (afterLock + recordAlignment - 1) & ~(recordAlignment - 1)
    let expectedBytes = recordsOffset + UInt64(3 * MemoryLayout<ProcessImageRecord>.stride)
    let layout = LifecycleImageTableBackingLayout(imageCapacity: 3)
    XCTAssertEqual(layout?.tableOffset, 0)
    XCTAssertEqual(layout?.exclusionOffset, exclusionOffset)
    XCTAssertEqual(layout?.recordsOffset, recordsOffset)
    XCTAssertEqual(layout?.bytes, expectedBytes)
    XCTAssertEqual(
      TaskLifecycleRegistry<AdmissionLock>.imageTableBackingMemory(imageCapacity: 3),
      expectedBytes)
    XCTAssertNil(TaskLifecycleRegistry<AdmissionLock>.imageTableBackingMemory(imageCapacity: -1))
    XCTAssertNil(TaskLifecycleRegistry<AdmissionLock>.imageTableBackingMemory(imageCapacity: .max))
    guard let exactBytes = TaskLifecycleRegistry<AdmissionLock>.imageTableBackingMemory(
      imageCapacity: 1)
    else {
      XCTFail("one-record backing layout must be representable")
      return
    }
    let alignment = max(
      MemoryLayout<ProcessImageTables>.alignment,
      max(MemoryLayout<KernelSpinLock>.alignment, MemoryLayout<ProcessImageRecord>.alignment))
    let short = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(exactBytes) - 1, alignment: alignment)
    XCTAssertNil(
      TaskLifecycleRegistry<AdmissionLock>.initializeImageTablesBacking(short, imageCapacity: 1))
    short.deallocate()
    let misalignedAllocation = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(exactBytes) + 1, alignment: alignment)
    let misaligned = UnsafeMutableRawBufferPointer(rebasing: misalignedAllocation[1...])
    XCTAssertNil(
      TaskLifecycleRegistry<AdmissionLock>.initializeImageTablesBacking(
        misaligned, imageCapacity: 1))
    misalignedAllocation.deallocate()

    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    fixture.withRegistry { registry in
      guard let admitted = admitProcess(fixture, registry: &registry) else { return }
      let token = admitted.token
      let empty = LifecycleImageTableBacking(imageCapacity: 0)
      XCTAssertEqual(
        registry.bindImageTables(
            empty.tables, exclusion: empty.exclusion, imageCapacity: 0,
            to: token),
        .invalidStorage)
      XCTAssertEqual(
        registry.bindImageTables(
            empty.tables, exclusion: empty.exclusion, imageCapacity: -1,
            to: token),
        .invalidStorage)
    }
  }
}
