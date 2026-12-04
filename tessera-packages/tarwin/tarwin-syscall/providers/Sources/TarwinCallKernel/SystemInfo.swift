import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

/// What `System.info(.Version)` reports (LibTessera 20.3).
public struct SystemVersionFacts: Sendable {
  public var osCalVer, libTesseraAbi: UInt32
  public var buildId: UInt64
  public var debugImage, certified: Bool

  @_semantics("tarwin.context.any")
  public init(
    osCalVer: UInt32, libTesseraAbi: UInt32, buildId: UInt64, debugImage: Bool, certified: Bool
  ) {
    self.osCalVer = osCalVer
    self.libTesseraAbi = libTesseraAbi
    self.buildId = buildId
    self.debugImage = debugImage
    self.certified = certified
  }
}

/// What `System.info(.Machine)` reports. `arch` is the wire value
/// (Arm64 0, X64 1, RiscV64 2).
public struct SystemMachineFacts: Sendable {
  public var arch, pageSize, cpuCount, performanceCpuCount, cacheLineSize: UInt32
  public var memoryTotal, features, model: UInt64

  @_semantics("tarwin.context.any")
  public init(
    arch: UInt32, pageSize: UInt32, cpuCount: UInt32, performanceCpuCount: UInt32,
    memoryTotal: UInt64, cacheLineSize: UInt32, features: UInt64, model: UInt64
  ) {
    self.arch = arch
    self.pageSize = pageSize
    self.cpuCount = cpuCount
    self.performanceCpuCount = performanceCpuCount
    self.memoryTotal = memoryTotal
    self.cacheLineSize = cacheLineSize
    self.features = features
    self.model = model
  }
}

/// What `System.info(.Device)` reports, in the wire values of LibTessera 20.3.
public struct SystemDeviceFacts: Sendable {
  public var deviceClass, dynamicPlatform, formFactor: UInt32
  public var certified, attested: Bool

  @_semantics("tarwin.context.any")
  public init(
    deviceClass: UInt32, dynamicPlatform: UInt32, formFactor: UInt32, certified: Bool,
    attested: Bool
  ) {
    self.deviceClass = deviceClass
    self.dynamicPlatform = dynamicPlatform
    self.formFactor = formFactor
    self.certified = certified
    self.attested = attested
  }
}

/// What `System.info(.Limits)` reports.
public struct SystemLimitFacts: Sendable {
  public var maxHandles, maxChannelMessageBytes, maxChannelHandles, maxChannelQueueMessages: UInt32
  public var maxChannelQueueBytes: UInt64
  public var maxPortUserPackets, defaultStackSize, maxPathBytes, maxNameBytes: UInt32
  public var maxFileSize, maxMappingBytes: UInt64
  public var maxThreads, maxProcessesInJob, maxStreamBuffers, maxLogMessageBytes: UInt32

  @_semantics("tarwin.context.any")
  public init(
    maxHandles: UInt32, maxChannelMessageBytes: UInt32, maxChannelHandles: UInt32,
    maxChannelQueueMessages: UInt32, maxChannelQueueBytes: UInt64, maxPortUserPackets: UInt32,
    defaultStackSize: UInt32, maxPathBytes: UInt32, maxNameBytes: UInt32, maxFileSize: UInt64,
    maxMappingBytes: UInt64, maxThreads: UInt32, maxProcessesInJob: UInt32,
    maxStreamBuffers: UInt32, maxLogMessageBytes: UInt32
  ) {
    self.maxHandles = maxHandles
    self.maxChannelMessageBytes = maxChannelMessageBytes
    self.maxChannelHandles = maxChannelHandles
    self.maxChannelQueueMessages = maxChannelQueueMessages
    self.maxChannelQueueBytes = maxChannelQueueBytes
    self.maxPortUserPackets = maxPortUserPackets
    self.defaultStackSize = defaultStackSize
    self.maxPathBytes = maxPathBytes
    self.maxNameBytes = maxNameBytes
    self.maxFileSize = maxFileSize
    self.maxMappingBytes = maxMappingBytes
    self.maxThreads = maxThreads
    self.maxProcessesInJob = maxProcessesInJob
    self.maxStreamBuffers = maxStreamBuffers
    self.maxLogMessageBytes = maxLogMessageBytes
  }
}

/// The page `System.info` answers from (LibTessera 20.3): the five topics
/// that are the same for every process, written once at boot in their wire
/// layout, one after another in topic order. Nothing writes the page after
/// `init`, so a call reads it with no lock, and a kernel may map the same
/// page read-only into a process.
@safe
public struct PublishedSystemInfo: @unchecked Sendable {
  /// Bytes of the page the topics take.
  public static var byteCount: Int {
    @_semantics("tarwin.context.any") get { Int(offset(of: 5)) }
  }

  private let page: UnsafeRawPointer

  /// The offset in the page of machine-wide topic `topic` (0 to 4); with 5,
  /// the end of the last one.
  @_semantics("tarwin.context.any")
  public static func offset(of topic: UInt32) -> UInt64 {
    var offset: UInt64 = 0
    var each: UInt32 = 0
    while each < topic && each < 5 {
      offset += systemInfoTopicSize(each)
      each += 1
    }
    return offset
  }

  /// Write the topics into `page`, which is pinned kernel storage of at
  /// least `byteCount` bytes that outlives every call and that nothing else
  /// writes. Nil when the page is too small. The backend is Native with
  /// kernel-enforced rights (Tarwin section 9.2), at `kernelVersion`.
  // Invariant: The caller's promise above. Every store is at a constant
  // offset inside `byteCount`, which the guard proved the page holds.
  @_semantics("tarwin.context.any")
  public init?(
    page: UnsafeMutableRawBufferPointer, version: SystemVersionFacts, machine: SystemMachineFacts,
    kernelVersion: (major: UInt32, minor: UInt32, patch: UInt32), device: SystemDeviceFacts,
    limits: SystemLimitFacts
  ) {
    guard page.count >= Self.byteCount, let base = page.baseAddress else { return nil }
    var index = 0
    while index < Self.byteCount {
      unsafe base.storeBytes(of: 0, toByteOffset: index, as: UInt8.self)
      index += 1
    }
    func put32(_ value: UInt32, _ topic: UInt32, _ offset: Int) {
      unsafe base.storeBytes(
        of: value.littleEndian, toByteOffset: Int(Self.offset(of: topic)) + offset,
        as: UInt32.self)
    }
    func put64(_ value: UInt64, _ topic: UInt32, _ offset: Int) {
      unsafe base.storeBytes(
        of: value.littleEndian, toByteOffset: Int(Self.offset(of: topic)) + offset,
        as: UInt64.self)
    }
    func put8(_ value: Bool, _ topic: UInt32, _ offset: Int) {
      unsafe base.storeBytes(
        of: value ? 1 : 0, toByteOffset: Int(Self.offset(of: topic)) + offset, as: UInt8.self)
    }
    put32(version.osCalVer, 0, 0)
    put32(version.libTesseraAbi, 0, 4)
    put64(version.buildId, 0, 8)
    put32((version.debugImage ? 1 : 0) | (version.certified ? 2 : 0), 0, 16)

    put32(machine.arch, 1, 0)
    put32(machine.pageSize, 1, 4)
    put32(machine.cpuCount, 1, 8)
    put32(machine.performanceCpuCount, 1, 12)
    put64(machine.memoryTotal, 1, 16)
    put32(machine.cacheLineSize, 1, 24)
    put64(machine.features, 1, 32)
    put64(machine.model, 1, 40)

    put32(2, 2, 0)
    put32(kernelVersion.major, 2, 4)
    put32(kernelVersion.minor, 2, 8)
    put32(kernelVersion.patch, 2, 12)
    put64(1, 2, 16)

    put32(device.deviceClass, 3, 0)
    put32(device.dynamicPlatform, 3, 4)
    put32(device.formFactor, 3, 8)
    put8(device.certified, 3, 12)
    put8(device.attested, 3, 13)

    put32(limits.maxHandles, 4, 0)
    put32(limits.maxChannelMessageBytes, 4, 4)
    put32(limits.maxChannelHandles, 4, 8)
    put32(limits.maxChannelQueueMessages, 4, 12)
    put64(limits.maxChannelQueueBytes, 4, 16)
    put32(limits.maxPortUserPackets, 4, 24)
    put32(limits.defaultStackSize, 4, 28)
    put32(limits.maxPathBytes, 4, 32)
    put32(limits.maxNameBytes, 4, 36)
    put64(limits.maxFileSize, 4, 40)
    put64(limits.maxMappingBytes, 4, 48)
    put32(limits.maxThreads, 4, 56)
    put32(limits.maxProcessesInJob, 4, 60)
    put32(limits.maxStreamBuffers, 4, 64)
    put32(limits.maxLogMessageBytes, 4, 68)
    unsafe self.page = UnsafeRawPointer(base)
  }

  /// Copy machine-wide topic `topic` into `out`, which is that topic's size.
  /// False for another topic or another size.
  // Invariant: `page` holds `byteCount` initialized bytes for good; the guard
  // keeps the copy inside one topic's bytes and inside `out`.
  @_semantics("tarwin.context.any")
  public func copy(topic: UInt32, into out: UnsafeMutableRawBufferPointer) -> Bool {
    guard topic < 5, UInt64(out.count) == systemInfoTopicSize(topic), let to = out.baseAddress
    else { return false }
    unsafe to.copyMemory(
      from: page + Int(Self.offset(of: topic)), byteCount: out.count)
    return true
  }
}

/// What `System.info` needs of the kernel beyond the call machine: the page
/// it published at boot.
public protocol SystemInfoMachine: CallMachine {
  var systemInfo: PublishedSystemInfo { get }
}

extension KernelTaskContext {
  // Invariant: `source` is the provider's kernel scratch; the user address
  // goes only to the machine's fault-recoverable accessors.
  @_semantics("tarwin.context.any")
  public mutating func writeBytes(to address: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    unsafe copyBytesToUser(
      to: address, from: source, range: machine.userRange, primitive: machine.copy)
  }
}

/// `System.info` (LibTessera 20.3) over the kernel's call context. The five
/// machine-wide topics are copied from the published page; Session is the
/// calling process's own identity, which was set before its first thread
/// ran. A call costs one copy of at most one topic and takes no lock.
extension KernelTaskContext: SystemInfoContext where M: SystemInfoMachine {
  // Invariant: `process` is the pinned state the initializer was promised;
  // `into` is the provider's scratch of the topic's size, and every store is
  // at a constant offset the size guard covers.
  @_semantics("tarwin.context.any")
  public mutating func copyInfo(
    topic: UInt32, version: UInt32, into: UnsafeMutableRawBufferPointer
  ) {
    if unsafe machine.systemInfo.copy(topic: topic, into: into) { return }
    guard topic == 5, UInt64(into.count) == systemInfoTopicSize(5), let base = into.baseAddress
    else { return }
    let identity = unsafe process.pointee.identity
    unsafe base.storeBytes(of: identity.appId.littleEndian, toByteOffset: 0, as: UInt64.self)
    unsafe base.storeBytes(of: process.pointee.koid.littleEndian, toByteOffset: 8, as: UInt64.self)
    unsafe base.storeBytes(of: process.pointee.job.littleEndian, toByteOffset: 16, as: UInt64.self)
    unsafe base.storeBytes(
      of: (identity.isMain ? 1 : 0 as UInt64).littleEndian, toByteOffset: 24, as: UInt64.self)
  }
}
