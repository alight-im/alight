import TarwinABI
import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinCallKernel
import TarwinDiagnosticsKernel
import TarwinSync
import TarwinSyscall
import TarwinTrace
import XCTest

@testable import TarwinLoader
@testable import TarwinTaskLifecycle

/// A small x64-shaped image sufficient for initializer inspection and image
/// registration. The system-call composition tests do not need a trap table;
/// loader tests own byte-format validation itself.
private func systemCallImageFixture() -> (file: [UInt8], table: Range<Int>) {
  let textBytes = 0x40
  let tableFile = 0x2000
  let tableBytes = 4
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
  put(0, tableFile, 4)
  return (file, tableFile..<tableFile + tableBytes)
}

private func systemCallImageRegistration(
  file: UnsafeRawBufferPointer,
  table: Range<Int>,
  systemCalls: Range<UInt64>?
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
    systemCallRange: systemCalls, gpuEntryCount: 0)
}

private final class SystemCallImageTableBacking {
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

  deinit { backing.deallocate() }
}

/// A pinned diagnostics log and the storage it writes through for the duration
/// of one test. The composition APIs borrow the noncopyable log synchronously;
/// this fixture keeps both halves alive without making test state shared.
private struct SystemCallDiagnosticsFixture: ~Copyable {
  var log: KernelDiagnosticsLog
  let storage: UnsafeMutableRawBufferPointer

  init(capacity: UInt64 = 64) {
    let bytes = KernelDiagnosticsLog.storageBytes(capacity: capacity)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    self.storage = storage
    log = KernelDiagnosticsLog(
      storage: storage, capacity: capacity, filter: KernelLogFilter(defaultLevel: .trace))!
  }

  deinit { storage.deallocate() }
}

private func systemCallDiagnosticReports(
  _ log: borrowing KernelDiagnosticsLog
) -> [TarwinDiagnosticReport] {
  var service = KernelLogServiceRing(mapping: log.serviceRingRegion)!
  var reports: [TarwinDiagnosticReport] = []
  while service.step(sink: { entry in
    if let report = entry.diagnosticReport { reports.append(report) }
    return true
  }) == .progress {}
  return reports
}

private struct SystemCallProvider: CallProvider {
  var entered = 0
  var copyResult = true
  var copyAddresses: [UInt64] = []
  var copyWordCounts: [Int] = []
  var invokedWords: [[UInt64]] = []

  func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.objectInfo: 2
    case TarwinCall.logWrite: 7
    default: nil
    }
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    copyAddresses.append(address)
    copyWordCounts.append(destination.count)
    for index in destination.indices {
      destination[index] = 0x100 + UInt64(index)
    }
    return copyResult
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    entered += 1
    invokedWords.append(Array(words))
    if number == TarwinCall.logWrite {
      return CallResult(
        status: 0, detail: number,
        first: words[5] + 1, second: words[6] + 2)
    }
    return CallResult(
      status: 0, detail: number,
      first: words[0] + 1, second: words[1] + 2)
  }
}

private struct SystemCallObserver: CallObserver {
  var entries = 0
  var exits = 0
  var numbers: [UInt64] = []

  mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {
    entries += 1
    numbers.append(number)
  }

  mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
  ) {
    exits += 1
    numbers.append(number)
  }
}

private func withSystemCallTrapFrame<T>(
  byteCount: Int,
  alignment: Int,
  _ body: (UnsafeMutableRawBufferPointer) throws -> T
) rethrows -> T {
  let storage = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
  return try body(UnsafeMutableRawBufferPointer(start: storage, count: byteCount))
}

private func storeSystemCallFrameWord(
  _ frame: UnsafeMutableRawBufferPointer,
  byteOffset: Int,
  value: UInt64
) {
  frame.storeBytes(of: value, toByteOffset: byteOffset, as: UInt64.self)
}

private func loadSystemCallFrameWord(
  _ frame: UnsafeMutableRawBufferPointer,
  byteOffset: Int
) -> UInt64 {
  frame.load(fromByteOffset: byteOffset, as: UInt64.self)
}

final class LifecycleSystemCallTrapCompositionTests: XCTestCase {
  private static let imageBase: UInt64 = 0x1_2340_0000
  private static var libraryCode: Range<UInt64> { imageBase + 0x10..<imageBase + 0x28 }

  private func admitSystemCallProcess(
    fixture: AdmissionFixture,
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

  /// Admit a process and bind one image whose LibTessera interval is the
  /// immutable range supplied here. The returned array keeps the signed bytes
  /// alive because registration cursors borrow them rather than copying.
  private func bindSystemCallImage(
    fixture: AdmissionFixture,
    registry: inout TaskLifecycleRegistry<AdmissionLock>,
    includeSystemCallRange: Bool = true
  ) -> (token: LifecycleProcessToken, koid: UInt64, backing: SystemCallImageTableBacking, file: [UInt8])? {
    guard let admitted = admitSystemCallProcess(fixture: fixture, registry: &registry)
    else { return nil }
    let koid = admitted.koid
    let backing = SystemCallImageTableBacking(imageCapacity: 1)
    let image = systemCallImageFixture()
    let registered: Bool = image.file.withUnsafeBytes { file in
      guard let registration = systemCallImageRegistration(
        file: file, table: image.table,
        systemCalls: includeSystemCallRange ? Self.libraryCode : nil)
      else { return false }
      guard case .registered = backing.tables.pointee.register(
        registration,
        placement: ImagePlacementReservation(
          range: Self.imageBase..<Self.imageBase + 0x10000,
          machine: ElfMachine.x64, span: 0x10000, alignment: 0x1000))
      else { return false }
      return true
    }
    guard registered else {
      XCTFail("system-call image registration failed")
      return nil
    }
    guard case .bound = registry.bindImageTables(
      backing.tables, exclusion: backing.exclusion,
      imageCapacity: 1, to: admitted.token)
    else {
      XCTFail("image-table binding failed")
      return nil
    }
    return (admitted.token, koid, backing, image.file)
  }

  private func withAarch64SystemCallFrame<T>(
    libraryPC: UInt64,
    _ body: (UnsafeMutableRawBufferPointer) throws -> T
  ) rethrows -> T {
    try withSystemCallTrapFrame(byteCount: ArmTrapLayout.allocationSize, alignment: 16) { frame in
      storeSystemCallFrameWord(
        frame, byteOffset: ArmTrapLayout.vectorSlotKind,
        value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
      storeSystemCallFrameWord(frame, byteOffset: ArmTrapLayout.esr, value: 0x5600_0000)
      storeSystemCallFrameWord(frame, byteOffset: ArmTrapLayout.spsr, value: 0)
      storeSystemCallFrameWord(frame, byteOffset: ArmTrapLayout.elr, value: libraryPC + 4)
      storeSystemCallFrameWord(frame, byteOffset: 0, value: 10)
      storeSystemCallFrameWord(frame, byteOffset: 8, value: 11)
      storeSystemCallFrameWord(frame, byteOffset: 32, value: 44)
      storeSystemCallFrameWord(frame, byteOffset: 16 * 8, value: TarwinCall.objectInfo)
      return try body(frame)
    }
  }

  func testAarch64SystemCallUsesTheRegisteredProcessRangeAndWritesOnlyResults() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    let diagnostics = SystemCallDiagnosticsFixture()
    fixture.withRegistry { registry in
      guard let bound = bindSystemCallImage(fixture: fixture, registry: &registry) else { return }
      var provider = SystemCallProvider()
      var observer = SystemCallObserver()
      var scratch = [UInt64](repeating: 0, count: 4)
      withAarch64SystemCallFrame(libraryPC: Self.imageBase + 0x10) { frame in
        scratch.withUnsafeMutableBufferPointer { scratch in
          let outcome = registry.dispatchAarch64SystemCall(
            frame: frame, process: bound.koid,
            userRange: 0x1_0000..<0x2_0000_0000,
            scratch: scratch, provider: &provider, observer: &observer,
            diagnostics: diagnostics.log, cpu: 0, at: { 0 })
          XCTAssertEqual(outcome, .dispatched(.resumeEL0))
        }
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: 0), 0)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: 8), TarwinCall.objectInfo)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: 16), 11)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: 24), 13)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: 32), 44)
      }
      XCTAssertEqual(provider.entered, 1)
      XCTAssertEqual(observer.entries, 1)
      XCTAssertEqual(observer.exits, 1)
      XCTAssertEqual(observer.numbers, [TarwinCall.objectInfo, TarwinCall.objectInfo])
      XCTAssertTrue(systemCallDiagnosticReports(diagnostics.log).isEmpty)
      _ = bound.backing
      _ = bound.file
    }
  }

  func testAarch64OutsideRegisteredRangeAndAbsentRangeAreBadOrigin() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 3)
    let diagnostics = SystemCallDiagnosticsFixture()
    fixture.withRegistry { registry in
      guard let bound = bindSystemCallImage(fixture: fixture, registry: &registry) else { return }
      var provider = SystemCallProvider()
      var scratch = [UInt64](repeating: 0, count: 4)
      withAarch64SystemCallFrame(libraryPC: Self.imageBase + 0x28) { frame in
        scratch.withUnsafeMutableBufferPointer { scratch in
          XCTAssertEqual(
            registry.dispatchAarch64SystemCall(
              frame: frame, process: bound.koid,
              userRange: 0x1_0000..<0x2_0000_0000,
              scratch: scratch, provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
            .dispatched(.terminateBadOrigin))
        }
      }

      guard let unranged = bindSystemCallImage(
        fixture: fixture, registry: &registry, includeSystemCallRange: false)
      else { return }
      withAarch64SystemCallFrame(libraryPC: Self.imageBase + 0x10) { frame in
        scratch.withUnsafeMutableBufferPointer { scratch in
          XCTAssertEqual(
            registry.dispatchAarch64SystemCall(
              frame: frame, process: unranged.koid,
              userRange: 0x1_0000..<0x2_0000_0000,
              scratch: scratch, provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
            .dispatched(.terminateBadOrigin))
        }
      }
      XCTAssertEqual(provider.entered, 0)
      XCTAssertEqual(systemCallDiagnosticReports(diagnostics.log), [
        TarwinDiagnosticReport(
          .systemCallOutsideLibTessera, subject: bound.koid, detail: Self.imageBase + 0x28)!,
        TarwinDiagnosticReport(
          .systemCallOutsideLibTessera, subject: unranged.koid, detail: Self.imageBase + 0x10)!,
      ])
      _ = bound.backing
      _ = bound.file
      _ = unranged.backing
      _ = unranged.file
    }
  }

  func testAarch64UnboundAssociationAndMalformedFrameFailClosed() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    let diagnostics = SystemCallDiagnosticsFixture()
    fixture.withRegistry { registry in
      guard let admitted = admitSystemCallProcess(fixture: fixture, registry: &registry)
      else { return }
      let koid = admitted.koid
      var provider = SystemCallProvider()
      var scratch = [UInt64](repeating: 0, count: 4)
      withAarch64SystemCallFrame(libraryPC: Self.imageBase + 0x10) { frame in
        scratch.withUnsafeMutableBufferPointer { scratch in
          XCTAssertEqual(
            registry.dispatchAarch64SystemCall(
              frame: frame, process: koid,
              userRange: 0x1_0000..<0x2_0000_0000,
              scratch: scratch, provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
            .imageAssociationUnavailable)
        }
        storeSystemCallFrameWord(
          frame, byteOffset: ArmTrapLayout.vectorSlotKind,
          value: UInt64(ArmExceptionVectorSlot.currentSPxSync.rawValue))
        scratch.withUnsafeMutableBufferPointer { scratch in
          XCTAssertEqual(
            registry.dispatchAarch64SystemCall(
              frame: frame, process: koid,
              userRange: 0x1_0000..<0x2_0000_0000,
              scratch: scratch, provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
            .invalidMachineEvidence)
        }
      }
      XCTAssertEqual(provider.entered, 0)
    }
  }

  func testTerminatedProcessAssociationFailsClosedWithoutDiagnosticEvidence() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    let diagnostics = SystemCallDiagnosticsFixture()
    fixture.withRegistry { registry in
      guard let bound = bindSystemCallImage(fixture: fixture, registry: &registry) else { return }
      var provider = SystemCallProvider()
      var scratch = [UInt64](repeating: 0, count: 4)
      XCTAssertTrue(registry.terminated(bound.token))
      withAarch64SystemCallFrame(libraryPC: Self.imageBase + 0x10) { frame in
        scratch.withUnsafeMutableBufferPointer { scratch in
          XCTAssertEqual(
            registry.dispatchAarch64SystemCall(
              frame: frame, process: bound.koid,
              userRange: 0x1_0000..<0x2_0000_0000,
              scratch: scratch, provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
            .imageAssociationUnavailable)
        }
      }
      XCTAssertEqual(provider.entered, 0)
      XCTAssertTrue(systemCallDiagnosticReports(diagnostics.log).isEmpty)
      _ = bound.backing
      _ = bound.file
    }
  }

  func testX64SystemCallUsesProcessRangeAndPreservesNonResultRegisters() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    let diagnostics = SystemCallDiagnosticsFixture()
    fixture.withRegistry { registry in
      guard let bound = bindSystemCallImage(fixture: fixture, registry: &registry) else { return }
      var provider = SystemCallProvider()
      var scratch = [UInt64](repeating: 0, count: 4)
      withSystemCallTrapFrame(
        byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment
      ) { frame in
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.vector, value: X64TrapLayout.syscallVector)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rcx, value: Self.imageBase + 0x12)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rip, value: Self.imageBase + 0x12)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rax, value: TarwinCall.objectInfo)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rdi, value: 20)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rsi, value: 21)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rbx, value: 55)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rbp, value: 66)
        scratch.withUnsafeMutableBufferPointer { scratch in
          XCTAssertEqual(
            registry.dispatchX64SystemCall(
              frame: frame, process: bound.koid,
              userRange: 0x1_0000..<0x2_0000_0000,
              scratch: scratch, provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
            .dispatched(.resumeUser))
        }
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rax), 0)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rdx), TarwinCall.objectInfo)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rsi), 21)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rdi), 23)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rbx), 55)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rbp), 66)
      }
      XCTAssertEqual(provider.entered, 1)
      _ = bound.backing
      _ = bound.file
    }
  }

  func testX64SystemCallGathersTheExactTailBlockBeforeInvoke() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    let diagnostics = SystemCallDiagnosticsFixture()
    fixture.withRegistry { registry in
      guard let bound = bindSystemCallImage(fixture: fixture, registry: &registry) else { return }
      var provider = SystemCallProvider()
      var scratch = [UInt64](repeating: 0, count: 7)
      withSystemCallTrapFrame(
        byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment
      ) { frame in
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.vector, value: X64TrapLayout.syscallVector)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rcx, value: Self.imageBase + 0x12)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rip, value: Self.imageBase + 0x12)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rax, value: TarwinCall.logWrite)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rdi, value: 1)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rsi, value: 2)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rdx, value: 3)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.r10, value: 4)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.r8, value: 5)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.r9, value: 0x1_8000)
        scratch.withUnsafeMutableBufferPointer { scratch in
          XCTAssertEqual(
            registry.dispatchX64SystemCall(
              frame: frame, process: bound.koid,
              userRange: 0x1_0000..<0x2_0000_0000,
              scratch: scratch, provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
            .dispatched(.resumeUser))
        }
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rax), 0)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rdx), TarwinCall.logWrite)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rsi), 0x101)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rdi), 0x103)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: X64TrapLayout.r9), 0x1_8000)
      }
      XCTAssertEqual(provider.entered, 1)
      XCTAssertEqual(provider.copyAddresses, [0x1_8000])
      XCTAssertEqual(provider.copyWordCounts, [2])
      XCTAssertEqual(provider.invokedWords, [[1, 2, 3, 4, 5, 0x100, 0x101]])
      _ = bound.backing
      _ = bound.file
    }
  }

  func testX64AndRv64BadOriginsWriteCanonicalDiagnostics() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    let diagnostics = SystemCallDiagnosticsFixture()
    fixture.withRegistry { registry in
      guard let bound = bindSystemCallImage(fixture: fixture, registry: &registry) else { return }
      var provider = SystemCallProvider()
      var scratch = [UInt64](repeating: 0, count: 4)
      var registers = [UInt64](repeating: 0, count: 32)
      scratch.withUnsafeMutableBufferPointer { scratch in
        withSystemCallTrapFrame(
          byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment
        ) { frame in
          storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.vector, value: X64TrapLayout.syscallVector)
          storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
          storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rcx, value: Self.imageBase + 0x30)
          storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rip, value: Self.imageBase + 0x30)
          storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rax, value: TarwinCall.objectInfo)
          XCTAssertEqual(
            registry.dispatchX64SystemCall(
              frame: frame, process: bound.koid,
              userRange: 0x1_0000..<0x2_0000_0000,
              scratch: scratch, provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
            .dispatched(.terminateBadOrigin))
        }
        withSystemCallTrapFrame(
          byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment
        ) { frame in
          storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 1)
          storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.scause, value: Rv64TrapLayout.ecallFromU)
          storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.sstatus, value: 0)
          storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.sepc, value: Self.imageBase + 0x28)
          storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.a7, value: TarwinCall.objectInfo)
          registers.withUnsafeMutableBufferPointer { registerStorage in
            XCTAssertEqual(
              registry.dispatchRv64SystemCall(
                frame: frame, process: bound.koid,
                userRange: 0x1_0000..<0x2_0000_0000,
                scratch: scratch, registerStorage: registerStorage,
                provider: &provider,
                diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
              .dispatched(.terminateBadOrigin))
          }
        }
      }
      XCTAssertEqual(provider.entered, 0)
      XCTAssertEqual(systemCallDiagnosticReports(diagnostics.log), [
        TarwinDiagnosticReport(
          .systemCallOutsideLibTessera, subject: bound.koid, detail: Self.imageBase + 0x2e)!,
        TarwinDiagnosticReport(
          .systemCallOutsideLibTessera, subject: bound.koid, detail: Self.imageBase + 0x28)!,
      ])
      _ = bound.backing
      _ = bound.file
    }
  }

  func testX64RejectsNonSyscallFrameEvidenceBeforeDispatch() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    let diagnostics = SystemCallDiagnosticsFixture()
    fixture.withRegistry { registry in
      guard let bound = bindSystemCallImage(fixture: fixture, registry: &registry) else { return }
      var provider = SystemCallProvider()
      var scratch = [UInt64](repeating: 0, count: 4)
      withSystemCallTrapFrame(
        byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment
      ) { frame in
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.vector, value: 13)
        storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
        scratch.withUnsafeMutableBufferPointer { scratch in
          XCTAssertEqual(
            registry.dispatchX64SystemCall(
              frame: frame, process: bound.koid,
              userRange: 0x1_0000..<0x2_0000_0000,
              scratch: scratch, provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
            .invalidMachineEvidence)
          storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.vector, value: X64TrapLayout.syscallVector)
          storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rcx, value: Self.imageBase + 0x12)
          storeSystemCallFrameWord(frame, byteOffset: X64TrapLayout.rip, value: Self.imageBase + 0x14)
          XCTAssertEqual(
            registry.dispatchX64SystemCall(
              frame: frame, process: bound.koid,
              userRange: 0x1_0000..<0x2_0000_0000,
              scratch: scratch, provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
            .invalidMachineEvidence)
        }
      }
      XCTAssertEqual(provider.entered, 0)
      _ = bound.backing
      _ = bound.file
    }
  }

  func testRv64SystemCallUsesProcessRangeAndCopiesResultsIntoArchitecturalFrame() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    let diagnostics = SystemCallDiagnosticsFixture()
    fixture.withRegistry { registry in
      guard let bound = bindSystemCallImage(fixture: fixture, registry: &registry) else { return }
      var provider = SystemCallProvider()
      var scratch = [UInt64](repeating: 0, count: 4)
      var registers = [UInt64](repeating: 0, count: 32)
      withSystemCallTrapFrame(
        byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment
      ) { frame in
        storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 1)
        storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.scause, value: Rv64TrapLayout.ecallFromU)
        storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.sstatus, value: 0)
        storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.sepc, value: Self.imageBase + 0x10)
        storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.a0, value: 30)
        storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.a1, value: 31)
        storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.a7, value: TarwinCall.objectInfo)
        storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.s0, value: 77)
        scratch.withUnsafeMutableBufferPointer { scratch in
          registers.withUnsafeMutableBufferPointer { registerStorage in
            XCTAssertEqual(
              registry.dispatchRv64SystemCall(
                frame: frame, process: bound.koid,
                userRange: 0x1_0000..<0x2_0000_0000,
                scratch: scratch, registerStorage: registerStorage,
                provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
              .dispatched(.resumeUser))
          }
        }
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.a0), 0)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.a1), TarwinCall.objectInfo)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.a2), 31)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.a3), 33)
        XCTAssertEqual(loadSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.s0), 77)
        XCTAssertEqual(registers[0], 0)
      }
      XCTAssertEqual(provider.entered, 1)
      _ = bound.backing
      _ = bound.file
    }
  }

  func testRv64RejectsMalformedFrameAndWrongStorageBeforeDispatch() {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    let diagnostics = SystemCallDiagnosticsFixture()
    fixture.withRegistry { registry in
      guard let bound = bindSystemCallImage(fixture: fixture, registry: &registry) else { return }
      var provider = SystemCallProvider()
      var scratch = [UInt64](repeating: 0, count: 4)
      var shortRegisters = [UInt64](repeating: 0, count: 31)
      var registers = [UInt64](repeating: 0, count: 32)
      withSystemCallTrapFrame(
        byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment
      ) { frame in
        storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 1)
        storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.scause, value: Rv64TrapLayout.ecallFromU)
        scratch.withUnsafeMutableBufferPointer { scratch in
          shortRegisters.withUnsafeMutableBufferPointer { registerStorage in
            XCTAssertEqual(
              registry.dispatchRv64SystemCall(
                frame: frame, process: bound.koid,
                userRange: 0x1_0000..<0x2_0000_0000,
                scratch: scratch, registerStorage: registerStorage,
                provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
              .invalidMachineEvidence)
          }
          registers.withUnsafeMutableBufferPointer { registerStorage in
            storeSystemCallFrameWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 0)
            XCTAssertEqual(
              registry.dispatchRv64SystemCall(
                frame: frame, process: bound.koid,
                userRange: 0x1_0000..<0x2_0000_0000,
                scratch: scratch, registerStorage: registerStorage,
                provider: &provider,
              diagnostics: diagnostics.log, cpu: 0, at: { 0 }),
              .invalidMachineEvidence)
          }
        }
      }
      XCTAssertEqual(provider.entered, 0)
      _ = bound.backing
      _ = bound.file
    }
  }
}
