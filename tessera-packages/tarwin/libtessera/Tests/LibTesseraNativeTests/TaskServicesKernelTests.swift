import Foundation
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import Testing

// The fused `Thread.spawn` (section 11.3 rule 1), `Crash.setReporter`
// (section 11.4 rule 3) and `System.info` against the kernel's task context
// (`TarwinCallKernel`: `ThreadSpawn.swift`, `CrashReporter.swift`,
// `SystemInfo.swift`), through the entry dispatcher and `ThreadSpawnCalls`,
// `CrashReporterCalls` and `SystemInfoCalls` (LT-044). The thread object, its
// admission to the job, the handle, the reporter's registration, the
// exception route and the published page are the kernel's. The test is the
// memory manager (where a thread's guard, stack and control block lie), the
// fault that raises an exception, the channel package that would write the
// report, and the boot code that publishes the system information.

/// What the machine under `TaskKernel` keeps for these calls.
final class TaskServices: @unchecked Sendable {
  struct Region: Equatable {
    var base, guardBytes, stackBytes, controlBytes: UInt64
  }
  struct Report: Equatable {
    var reporter, thread, address: UInt64
    /// Crashes the crash handler had recorded when the report was written.
    var recordedBefore: Int
  }

  static let pageBytes: UInt64 = 16384
  static let version = SystemVersionFacts(
    osCalVer: 2027_03, libTesseraAbi: 7, buildId: 0xB01D_0000_1234, debugImage: true,
    certified: false)
  static let machine = SystemMachineFacts(
    arch: 2, pageSize: UInt32(pageBytes), cpuCount: 12, performanceCpuCount: 8,
    memoryTotal: 48 << 30, cacheLineSize: 128, features: 0xFEA7, model: 0x0D0E)
  static let device = SystemDeviceFacts(
    deviceClass: 3, dynamicPlatform: 1, formFactor: 4, certified: true, attested: false)
  static let limits = SystemLimitFacts(
    maxHandles: 1001, maxChannelMessageBytes: 1002, maxChannelHandles: 1003,
    maxChannelQueueMessages: 1004, maxChannelQueueBytes: 1005, maxPortUserPackets: 1006,
    defaultStackSize: 40 * UInt32(pageBytes), maxPathBytes: 1008, maxNameBytes: 1009,
    maxFileSize: 1010, maxMappingBytes: 1011, maxThreads: 1012, maxProcessesInJob: 1013,
    maxStreamBuffers: 1014, maxLogMessageBytes: 1015)
  static let kernelVersion: (major: UInt32, minor: UInt32, patch: UInt32) = (9, 8, 7)

  private let lock = NSLock()
  private let page = UnsafeMutableRawBufferPointer.allocate(
    byteCount: PublishedSystemInfo.byteCount, alignment: 8)
  let info: PublishedSystemInfo
  fileprivate var exceptions: UnsafeMutablePointer<KernelExceptionSpace>?

  private var regions: [UInt64: Region] = [:]
  private var releasedRegions: [UInt64] = []
  private var launches: [UInt64: ThreadLaunch] = [:]
  private var nextBase: UInt64 = 1 << 32
  private var addressRoom: UInt64 = 1 << 40
  private var memoryRoom: UInt64 = .max
  private var crashEntitled = true
  private var reporterAccepts = true
  private var written: [Report] = []
  private var crashes: [UInt64] = []
  private var destroyedObjects: [UInt64] = []

  init() {
    info = PublishedSystemInfo(
      page: page, version: Self.version, machine: Self.machine,
      kernelVersion: Self.kernelVersion, device: Self.device, limits: Self.limits)!
  }

  deinit {
    page.deallocate()
    exceptions?.deallocate()
  }

  func destroyed(_ koid: UInt64) { lock.withLock { destroyedObjects.append(koid) } }
  func prepared(_ thread: UInt64, _ launch: ThreadLaunch) {
    lock.withLock { launches[thread] = launch }
  }

  fileprivate func reserve(_ thread: UInt64, _ guardBytes: UInt64, _ stack: UInt64, _ control: UInt64)
    -> ThreadRegion
  {
    lock.withLock {
      let total = guardBytes + stack + control
      guard total <= addressRoom else { return .invalidArgument }
      guard stack + control <= memoryRoom else { return .outOfMemory }
      addressRoom -= total
      memoryRoom -= stack + control
      let base = nextBase
      nextBase += total
      regions[thread] = Region(
        base: base, guardBytes: guardBytes, stackBytes: stack, controlBytes: control)
      return .reserved(base: base)
    }
  }
  fileprivate func release(_ thread: UInt64) {
    lock.withLock {
      if let region = regions.removeValue(forKey: thread) {
        addressRoom += region.guardBytes + region.stackBytes + region.controlBytes
        memoryRoom += region.stackBytes + region.controlBytes
      }
      releasedRegions.append(thread)
    }
  }
  fileprivate var entitled: Bool { lock.withLock { crashEntitled } }
  fileprivate func report(_ reporter: UInt64, _ thread: UInt64, _ address: UInt64) -> Bool {
    lock.withLock {
      written.append(
        Report(reporter: reporter, thread: thread, address: address, recordedBefore: crashes.count))
      return reporterAccepts
    }
  }
  fileprivate func record(crashOf thread: UInt64) { lock.withLock { crashes.append(thread) } }

  /// The reservation a live thread holds, and the launch the kernel built
  /// from it.
  func region(of thread: UInt64) -> Region? { lock.withLock { regions[thread] } }
  func launch(of thread: UInt64) -> ThreadLaunch? { lock.withLock { launches[thread] } }
  var regionCount: Int { lock.withLock { regions.count } }
  var released: [UInt64] { lock.withLock { releasedRegions } }
  var reports: [Report] { lock.withLock { written } }
  var recordedCrashes: [UInt64] { lock.withLock { crashes } }
  var destroyedKoids: [UInt64] { lock.withLock { destroyedObjects } }
  /// The address space has `bytes` left for reservations.
  func leaveAddressRoom(_ bytes: UInt64) { lock.withLock { addressRoom = bytes } }
  /// The job's memory limit admits `bytes` more.
  func leaveMemory(_ bytes: UInt64) { lock.withLock { memoryRoom = bytes } }
  /// Whether an image's signed note grants `tessera.debug.crash`.
  func grantCrashReports(_ granted: Bool) { lock.withLock { crashEntitled = granted } }
  /// Whether a reporter's channel has room for a report.
  func reporterTakesReports(_ takes: Bool) { lock.withLock { reporterAccepts = takes } }
}

extension TaskKernel.Machine: ThreadSpawnMachine {
  var pageBytes: UInt64 { TaskServices.pageBytes }
  var defaultStackBytes: UInt64 { UInt64(TaskServices.limits.defaultStackSize) }
  func reserveThreadRegion(
    for thread: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadRegion {
    kernel.services.reserve(thread, guardBytes, stackBytes, controlBytes)
  }
  func releaseThreadRegion(for thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>)
  {
    kernel.services.release(thread)
  }
}

extension TaskKernel.Machine: SystemInfoMachine {
  var systemInfo: PublishedSystemInfo { kernel.services.info }
}

extension TaskKernel.Machine: CrashReporterMachine {
  func permitsCrashReporter(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    kernel.services.entitled
  }
}

extension TaskKernel.Machine: ExceptionMachine {
  /// No test binds a lane: an exception goes straight to the end of its
  /// route.
  func offerException(
    _ message: borrowing ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool { false }
  func recordCrash(_ message: borrowing ExceptionMessage) {
    kernel.services.record(crashOf: message.threadKoid)
  }
  func sendCrashReport(
    _ message: borrowing ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    kernel.services.report(reporter.pointee.koid, message.threadKoid, message.faultingAddress)
  }
}

extension TaskKernel {
  /// Give the kernel exception delivery with room for `lanes` handlers and
  /// reporters.
  func bindExceptions(lanes: Int = 4) {
    let exceptions = UnsafeMutablePointer<KernelExceptionSpace>.allocate(capacity: 1)
    exceptions.initialize(
      to: KernelExceptionSpace(
        space: UnsafePointer(space), lanes: slab(ExceptionLaneSlot.self, lanes),
        laneIndex: slab(Int.self, 8), exchanges: slab(ExceptionExchangeSlot.self, 4),
        threadIndex: slab(Int.self, 8), handlerIndex: slab(Int.self, 8))!)
    tasks.pointee.bind(exceptions: UnsafePointer(exceptions))
    services.exceptions = exceptions
  }

  var reporterCount: Int { services.exceptions?.pointee.laneCount ?? 0 }

  /// An object of another part of the kernel that `holder`'s table holds the
  /// only reference to.
  func held(_ kind: UInt32, rights: UInt64 = TarwinRights.defaultCreated, by holder: Process)
    -> (handle: Handle, koid: UInt64)
  {
    let header = object(kind, rights: TarwinRights.genericMask)
    let handle = install(header, rights: rights, in: holder)
    _ = header.pointee.release()
    return (handle, header.pointee.koid)
  }

  /// `thread` of `process` takes a fault at `address` that nothing handles.
  func fault(_ process: Process, thread: UInt64, address: UInt64) -> ExceptionDeliveryOutcome? {
    let registers = [UInt64](repeating: 0, count: 34)
    let outcome: ExceptionDeliveryOutcome? = registers.withUnsafeBufferPointer { registers in
      guard
        let message = ExceptionMessage(
          cause: .pageNotMapped, threadKoid: thread, processKoid: process.pointee.koid,
          faultingAddress: address, registers: registers,
          backtrace: UnsafeBufferPointer(start: nil, count: 0))
      else { return nil }
      var context = KernelTaskContext(
        tasks: tasks, process: process, thread: thread,
        machine: Machine(
          kernel: self, threadSlot: 1, objectWait: false, thread: thread, process: process))
      return context.raise(message)
    }
    _ = reschedule(caller: thread, of: process)
    return outcome
  }
}

private func code(_ body: () throws -> Void) -> ErrorCode? {
  do {
    try body()
    return nil
  } catch let error as TesseraError {
    return error.code
  } catch {
    return .internal
  }
}

extension LibTessera where G == TaskGate {
  fileprivate func terminated(_ handle: Handle) -> Bool {
    var copy = self
    return (try? copy.objectWait(handle, signals: .terminated, deadline: 0))?.contains(.terminated)
      ?? false
  }
  fileprivate func koid(_ handle: Handle) -> UInt64? {
    var copy = self
    return try? copy.handleInfo(handle).objectId
  }
}

private var isas: [CallISA] { [.aarch64, .x64, .rv64] }

private func rounded(_ bytes: UInt64) -> UInt64 {
  (bytes + TaskServices.pageBytes - 1) / TaskServices.pageBytes * TaskServices.pageBytes
}

// MARK: Thread.spawn

@Test func aSpawnedThreadRunsOnAStackTheKernelReserved() throws {
  for isa in isas {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    let process = try #require(kernel.launch())
    var tessera = kernel.tessera(process, isa: isa)

    // No options: the default stack, the least guard the kernel allows and
    // one page for the control block, in that order from the bottom.
    let first = try tessera.threadSpawnInKernel(entry: 0x40_0000, argument: 0xA5A5)
    let id = try tessera.threadId(first)
    #expect(try tessera.handleInfo(first).type == ObjectType.thread)
    #expect(kernel.started == [id])
    #expect(kernel.gate(id, of: process) == .dispatch)
    let region = try #require(kernel.services.region(of: id))
    #expect(region.stackBytes == UInt64(try tessera.limitsInfo().defaultStackSize))
    #expect(region.guardBytes == rounded(ThreadLaunch.minimumGuardBytes))
    #expect(region.controlBytes == UInt64(try tessera.machineInfo().pageSize))
    let launch = try #require(kernel.services.launch(of: id))
    #expect(launch.entry == 0x40_0000)
    #expect(launch.argument == 0xA5A5)
    #expect(launch.stackBase == region.base + region.guardBytes)
    #expect(launch.stackSize == region.stackBytes)
    #expect(launch.threadControlBlock == launch.stackBase + launch.stackSize)

    // Sizes are rounded up to whole pages, and the name is the object's.
    var options = ThreadOptions()
    options.stackSize = 100_000
    options.guardSize = 200_000
    options.qos = .utility
    let name = Array("worker".utf8)
    let second = try name.withUnsafeBytes {
      try tessera.threadSpawnInKernel(entry: 0x40_1000, argument: 2, options: options, name: $0)
    }
    let other = try tessera.threadId(second)
    let sized = try #require(kernel.services.region(of: other))
    #expect(sized.stackBytes == rounded(100_000))
    #expect(sized.guardBytes == rounded(200_000))
    #expect(sized.base >= region.base + region.guardBytes + region.stackBytes + region.controlBytes)
    let header = try #require(kernel.object(named: second, in: process))
    var read = [UInt8](repeating: 0, count: 64)
    let count = read.withUnsafeMutableBytes { header.pointee.copyDiagnosticName(into: $0) }
    #expect(Array(read[..<Int(count)]) == name)
    #expect(kernel.started == [id, other])

    // It is a thread like any other: it can be killed, and its storage
    // returns with its last handle.
    try tessera.threadKill(second)
    #expect(tessera.terminated(second))
    #expect(!tessera.terminated(first))
    try tessera.handleClose(second)
    kernel.settle()
    #expect(kernel.threads.pointee.threadCount == 1)
    #expect(kernel.services.released.isEmpty)
  }
}

@Test func aDetachedThreadHasNoHandle() throws {
  for isa in isas {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    let process = try #require(kernel.launch())
    var tessera = kernel.tessera(process, isa: isa)
    let handles = kernel.handleCount(of: process)

    var options = ThreadOptions()
    options.detached = true
    let spawned = try tessera.threadSpawnInKernel(entry: 0x40_0000, argument: 1, options: options)

    #expect(spawned == Handle.invalid)
    #expect(kernel.handleCount(of: process) == handles)
    #expect(kernel.threads.pointee.threadCount == 1)
    let id = try #require(kernel.started.first)
    #expect(kernel.gate(id, of: process) == .dispatch)
    #expect(kernel.services.region(of: id) != nil)
  }
}

@Test func aRefusedSpawnLeavesNothingBehind() throws {
  for isa in isas {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    let launcher = try #require(kernel.launch())
    var manager = kernel.tessera(launcher, isa: isa)
    var limits = JobPolicy()
    limits.maxProcesses = 2
    limits.maxThreads = 2
    limits.maxQos = Qos.utility.rawValue
    let job = try manager.jobCreate(parent: kernel.rootHandle(in: launcher), policy: limits)
    let process = try #require(kernel.launch(in: job, of: launcher))
    var tessera = kernel.tessera(process, isa: isa)
    var options = ThreadOptions()
    func nothingWasMade(_ threads: Int, sourceLocation: SourceLocation = #_sourceLocation) {
      kernel.settle()
      #expect(kernel.threads.pointee.threadCount == threads, sourceLocation: sourceLocation)
      #expect(kernel.services.regionCount == threads, sourceLocation: sourceLocation)
      #expect(kernel.started.count == threads, sourceLocation: sourceLocation)
    }

    // A class above the job's ceiling, and the realtime class, which a
    // thread gets from `Thread.setRealtime` once it exists.
    options.qos = .userInitiated
    #expect(
      code { _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0, options: options) }
        == .accessDenied)
    let plain = try #require(kernel.launch())
    var inPlain = kernel.tessera(plain, isa: isa)
    options.qos = .realtime
    #expect(
      code { _ = try inPlain.threadSpawnInKernel(entry: 0x4000, argument: 0, options: options) }
        == .notEntitled)
    let entitled = try #require(kernel.launch(entitlements: TarwinEntitlement.schedulingRealtime))
    var inEntitled = kernel.tessera(entitled, isa: isa)
    #expect(
      code { _ = try inEntitled.threadSpawnInKernel(entry: 0x4000, argument: 0, options: options) }
        == .unsupported)
    nothingWasMade(0)

    // No room in the address space, then no memory for the stack.
    options.qos = .utility
    kernel.services.leaveAddressRoom(TaskServices.pageBytes)
    #expect(
      code { _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0, options: options) }
        == .invalidArgument)
    kernel.services.leaveAddressRoom(1 << 40)
    kernel.services.leaveMemory(TaskServices.pageBytes)
    #expect(
      code { _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0, options: options) }
        == .outOfMemory)
    kernel.services.leaveMemory(.max)
    // A stack no address space holds.
    options.stackSize = 1 << 50
    #expect(
      code { _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0, options: options) }
        == .invalidArgument)
    options.stackSize = 0
    // A name that is not text.
    let broken: [UInt8] = [0x66, 0xFF, 0x6F]
    #expect(
      code {
        try broken.withUnsafeBytes {
          _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0, options: options, name: $0)
        }
      } == .invalidArgument)
    nothingWasMade(0)

    // The job's thread limit: the reservation made for the thread that is
    // not admitted is given back.
    _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0, options: options)
    _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 1, options: options)
    #expect(
      code { _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 2, options: options) }
        == .quotaExceeded)
    #expect(kernel.services.released.count == 1)
    nothingWasMade(2)

    // What no kernel accepts is refused before it is entered.
    let entries = tessera.gate.entries
    #expect(
      code { _ = try tessera.threadSpawnInKernel(entry: 0, argument: 0, options: options) }
        == .invalidArgument)
    let long = [UInt8](repeating: 0x61, count: 65)
    #expect(
      code {
        try long.withUnsafeBytes {
          _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0, options: options, name: $0)
        }
      } == .nameTooLong)
    #expect(tessera.gate.entries == entries)
  }
}

@Test func aProcessThatIsEndingTakesNoNewThread() throws {
  let kernel = TaskKernel(rootLimits: TaskKernel.wide)
  let launcher = try #require(kernel.launch())
  var manager = kernel.tessera(launcher)
  let process = try #require(kernel.launch())
  let handle = kernel.handle(to: process, in: launcher)
  var tessera = kernel.tessera(process)
  _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0)

  try manager.processKill(handle)

  #expect(code { _ = try tessera.threadSpawnInKernel(entry: 0x4000, argument: 1) } == .badState)
  #expect(kernel.started.count == 1)
  #expect(kernel.services.released.count == 1)
}

// MARK: Crash.setReporter

@Test func aFatalFaultIsReportedToTheChannelTheProcessRegistered() throws {
  for isa in isas {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    kernel.bindExceptions()
    let launcher = try #require(kernel.launch())
    let watcher = kernel.tessera(launcher, isa: isa)
    let process = try #require(kernel.launch())
    let handle = kernel.handle(to: process, in: launcher)
    var tessera = kernel.tessera(process, isa: isa)
    let thread = try tessera.threadId(try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0))
    let channel = kernel.held(TarwinKind.channel, by: process)
    // Another process's reporter is not this one's.
    let bystander = try #require(kernel.launch())
    var inBystander = kernel.tessera(bystander, isa: isa)
    let other = kernel.held(TarwinKind.channel, by: bystander)
    try inBystander.crashSetReporter(other.handle)

    try tessera.crashSetReporter(channel.handle)
    #expect(kernel.reporterCount == 2)
    #expect(kernel.services.reports.isEmpty)

    #expect(kernel.fault(process, thread: thread, address: 0x7777) == .processTerminatedUnhandled)

    // The report is written before the crash handler records the crash.
    #expect(
      kernel.services.reports
        == [
          TaskServices.Report(
            reporter: channel.koid, thread: thread, address: 0x7777, recordedBefore: 0)
        ])
    #expect(kernel.services.recordedCrashes == [thread])
    #expect(watcher.terminated(handle))
    #expect(kernel.ended == [process.pointee.koid])
    // The registration ended with the process; the bystander's stands.
    #expect(kernel.reporterCount == 1)
    // A process that has ended registers nothing more.
    #expect(code { try tessera.crashSetReporter(channel.handle) } != nil)
    #expect(kernel.reporterCount == 1)
  }
}

@Test func aReporterIsKeptForTheProcessAndReplacedByTheNext() throws {
  let kernel = TaskKernel(rootLimits: TaskKernel.wide)
  kernel.bindExceptions()
  let process = try #require(kernel.launch())
  var tessera = kernel.tessera(process)
  let thread = try tessera.threadId(try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0))
  let first = kernel.held(TarwinKind.channel, by: process)
  let second = kernel.held(TarwinKind.channel, by: process)

  // The kernel keeps the channel, not the handle.
  try tessera.crashSetReporter(first.handle)
  try tessera.handleClose(first.handle)
  #expect(!kernel.services.destroyedKoids.contains(first.koid))
  #expect(kernel.reporterCount == 1)

  // A second registration lets the first channel go.
  try tessera.crashSetReporter(second.handle)
  #expect(kernel.services.destroyedKoids.contains(first.koid))
  #expect(kernel.reporterCount == 1)

  // A channel with no room loses the report; the crash is recorded and the
  // process ends all the same.
  kernel.services.reporterTakesReports(false)
  #expect(kernel.fault(process, thread: thread, address: 0x10) == .processTerminatedUnhandled)
  #expect(kernel.services.reports.map(\.reporter) == [second.koid])
  #expect(kernel.services.recordedCrashes == [thread])
  #expect(kernel.ended == [process.pointee.koid])
}

@Test func aReporterIsRefusedWithoutAWritableChannelOrTheEntitlement() throws {
  for isa in isas {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    kernel.bindExceptions(lanes: 1)
    let process = try #require(kernel.launch())
    var tessera = kernel.tessera(process, isa: isa)
    let thread = try tessera.threadId(try tessera.threadSpawnInKernel(entry: 0x4000, argument: 0))
    let channel = kernel.held(TarwinKind.channel, by: process)
    let readOnly = kernel.held(TarwinKind.channel, rights: TarwinRights.read, by: process)
    let event = kernel.held(TarwinKind.event, by: process)

    #expect(code { try tessera.crashSetReporter(Handle(raw: 0x7FFF_0000)) } == .invalidHandle)
    #expect(code { try tessera.crashSetReporter(event.handle) } == .wrongType)
    #expect(code { try tessera.crashSetReporter(readOnly.handle) } == .accessDenied)
    kernel.services.grantCrashReports(false)
    #expect(code { try tessera.crashSetReporter(channel.handle) } == .notEntitled)
    // The handle is judged before the entitlement.
    #expect(code { try tessera.crashSetReporter(event.handle) } == .wrongType)
    kernel.services.grantCrashReports(true)
    #expect(kernel.reporterCount == 0)

    // The record pool is bounded: one registration fills this kernel's.
    let neighbour = try #require(kernel.launch())
    var inNeighbour = kernel.tessera(neighbour, isa: isa)
    try inNeighbour.crashSetReporter(kernel.held(TarwinKind.channel, by: neighbour).handle)
    #expect(code { try tessera.crashSetReporter(channel.handle) } == .outOfMemory)

    // Nothing was registered for this process, so nothing is reported.
    #expect(kernel.fault(process, thread: thread, address: 1) == .processTerminatedUnhandled)
    #expect(kernel.services.reports.isEmpty)
    #expect(kernel.services.recordedCrashes == [thread])
  }
}

@Test func aKernelThatDeliversNoExceptionsTakesNoReporter() throws {
  let kernel = TaskKernel(rootLimits: TaskKernel.wide)
  let process = try #require(kernel.launch())
  var tessera = kernel.tessera(process)
  let channel = kernel.held(TarwinKind.channel, by: process)

  #expect(code { try tessera.crashSetReporter(channel.handle) } == .badState)
}

// MARK: System.info

@Test func systemInfoReadsWhatTheKernelPublishedAtBoot() throws {
  for isa in isas {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    let process = try #require(kernel.launch())
    var tessera = kernel.tessera(process, isa: isa)

    let version = try tessera.versionInfo()
    #expect(version.osCalVer == TaskServices.version.osCalVer)
    #expect(version.libTesseraAbi == TaskServices.version.libTesseraAbi)
    #expect(version.buildId == TaskServices.version.buildId)
    #expect(version.isDebugImage == TaskServices.version.debugImage)
    #expect(version.isCertified == TaskServices.version.certified)

    let machine = try tessera.machineInfo()
    #expect(machine.arch == TaskServices.machine.arch)
    #expect(machine.pageSize == TaskServices.machine.pageSize)
    #expect(machine.cpuCount == TaskServices.machine.cpuCount)
    #expect(machine.performanceCpuCount == TaskServices.machine.performanceCpuCount)
    #expect(machine.memoryTotal == TaskServices.machine.memoryTotal)
    #expect(machine.cacheLineSize == TaskServices.machine.cacheLineSize)
    #expect(machine.features == TaskServices.machine.features)
    #expect(machine.model == TaskServices.machine.model)

    // Tarwin is the native backend, and its kernel enforces rights.
    let backend = try tessera.backendInfo()
    #expect(backend.kind == BackendInfo.Kind.native.rawValue)
    #expect(backend.kernelRights)
    #expect(backend.major == TaskServices.kernelVersion.major)
    #expect(backend.minor == TaskServices.kernelVersion.minor)
    #expect(backend.patch == TaskServices.kernelVersion.patch)

    let device = try tessera.deviceInfo()
    #expect(device.deviceClass == TaskServices.device.deviceClass)
    #expect(device.dynamicPlatform == TaskServices.device.dynamicPlatform)
    #expect(device.formFactor == TaskServices.device.formFactor)
    #expect(device.certified == TaskServices.device.certified)
    #expect(device.attested == TaskServices.device.attested)

    let limits = try tessera.limitsInfo()
    let published = TaskServices.limits
    #expect(limits.maxHandles == published.maxHandles)
    #expect(limits.maxChannelMessageBytes == published.maxChannelMessageBytes)
    #expect(limits.maxChannelHandles == published.maxChannelHandles)
    #expect(limits.maxChannelQueueMessages == published.maxChannelQueueMessages)
    #expect(limits.maxChannelQueueBytes == published.maxChannelQueueBytes)
    #expect(limits.maxPortUserPackets == published.maxPortUserPackets)
    #expect(limits.defaultStackSize == published.defaultStackSize)
    #expect(limits.maxPathBytes == published.maxPathBytes)
    #expect(limits.maxNameBytes == published.maxNameBytes)
    #expect(limits.maxFileSize == published.maxFileSize)
    #expect(limits.maxMappingBytes == published.maxMappingBytes)
    #expect(limits.maxThreads == published.maxThreads)
    #expect(limits.maxProcessesInJob == published.maxProcessesInJob)
    #expect(limits.maxStreamBuffers == published.maxStreamBuffers)
    #expect(limits.maxLogMessageBytes == published.maxLogMessageBytes)
  }
}

@Test func sessionInfoIsTheCallingProcesssOwn() throws {
  for isa in isas {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    let launcher = try Launcher(kernel)
    var tessera = kernel.tessera(launcher.process, isa: isa)
    let job = try #require(tessera.koid(launcher.root))

    var options = ProcessCreateOptions(
      executable: launcher.node, bootstrap: launcher.bootstrap().handle)
    options.appId = 0xA11
    options.flags = .mainProcess
    let main = try tessera.processCreate(launch: launcher.launch, job: launcher.root, options: options)
    options = ProcessCreateOptions(executable: launcher.node, bootstrap: launcher.bootstrap().handle)
    options.appId = 0xB22
    let helper = try tessera.processCreate(
      launch: launcher.launch, job: launcher.root, options: options)

    var inMain = kernel.tessera(
      try #require(kernel.child(main.process, in: launcher.process)), isa: isa)
    var inHelper = kernel.tessera(
      try #require(kernel.child(helper.process, in: launcher.process)), isa: isa)
    let ofMain = try inMain.sessionInfo()
    #expect(ofMain.appId == 0xA11)
    #expect(ofMain.processId == main.processId)
    #expect(ofMain.jobId == job)
    #expect(ofMain.isMain)
    let ofHelper = try inHelper.sessionInfo()
    #expect(ofHelper.appId == 0xB22)
    #expect(ofHelper.processId == helper.processId)
    #expect(ofHelper.jobId == job)
    #expect(!ofHelper.isMain)
  }
}

@Test func systemInfoRefusesAShortBufferAndAnUnknownVersion() throws {
  for isa in isas {
    let kernel = TaskKernel(rootLimits: TaskKernel.wide)
    let process = try #require(kernel.launch())
    var tessera = kernel.tessera(process, isa: isa)
    var bytes = [UInt8](repeating: 0xEE, count: 128)

    // A short buffer is told the size and left as it was.
    do {
      _ = try bytes.withUnsafeMutableBytes {
        try tessera.systemInfo(.limits, out: UnsafeMutableRawBufferPointer(rebasing: $0[..<40]))
      }
      Issue.record("a short buffer was accepted")
    } catch let error as TesseraError {
      #expect(error.code == .bufferTooSmall)
      #expect(error.detail == UInt64(LimitsInfo.byteCount))
    }
    #expect(bytes.allSatisfy { $0 == 0xEE })

    // A larger one is written the topic's bytes and no more.
    let written = try bytes.withUnsafeMutableBytes { try tessera.systemInfo(.limits, out: $0) }
    #expect(written == LimitsInfo.byteCount)
    #expect(bytes[written...].allSatisfy { $0 == 0xEE })

    #expect(
      code { _ = try bytes.withUnsafeMutableBytes { try tessera.systemInfo(.version, version: 2, out: $0) } }
        == .invalidArgument)
  }
}
