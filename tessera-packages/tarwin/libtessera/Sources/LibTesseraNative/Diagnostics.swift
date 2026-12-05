import LibTesseraTarwin
import TarwinABI

// LibTessera.md section 20.

public enum LogLevel: UInt32, Sendable, Comparable {
  case trace, debug, info, notice, warning, error, fault
  public static func < (a: LogLevel, b: LogLevel) -> Bool { a.rawValue < b.rawValue }
}

public enum FlowPhase: UInt32, Sendable { case start, step, end }

public enum InfoTopic: UInt32, Sendable { case version, machine, backend, device, limits, session }

public struct VersionInfo: Equatable, Sendable {
  public var osCalVer, libTesseraAbi: UInt32
  public var buildId: UInt64
  public var flags: UInt32
  public var isDebugImage: Bool { flags & 1 != 0 }
  public var isCertified: Bool { flags & 2 != 0 }
  public static let byteCount = 32
}

public struct MachineInfo: Equatable, Sendable {
  public var arch, pageSize, cpuCount, performanceCpuCount: UInt32
  public var memoryTotal: UInt64
  public var cacheLineSize: UInt32
  public var features, model: UInt64
  public static let byteCount = 64
}

public struct BackendInfo: Equatable, Sendable {
  public enum Kind: UInt32, Sendable { case linux, xnu, native }
  public var kind, major, minor, patch: UInt32
  public var capabilities: UInt64
  /// Handle rights are enforced by the kernel, as they always are on Tarwin.
  public var kernelRights: Bool { capabilities & 1 != 0 }
  public static let byteCount = 32
}

public struct DeviceInfoTopic: Equatable, Sendable {
  public var deviceClass, dynamicPlatform, formFactor: UInt32
  public var certified, attested: Bool
  public static let byteCount = 32
}

public struct LimitsInfo: Equatable, Sendable {
  public var maxHandles, maxChannelMessageBytes, maxChannelHandles, maxChannelQueueMessages:
    UInt32
  public var maxChannelQueueBytes: UInt64
  public var maxPortUserPackets, defaultStackSize, maxPathBytes, maxNameBytes: UInt32
  public var maxFileSize, maxMappingBytes: UInt64
  public var maxThreads, maxProcessesInJob, maxStreamBuffers, maxLogMessageBytes: UInt32
  public static let byteCount = 96
}

public struct SessionInfo: Equatable, Sendable {
  public var appId, processId, jobId: UInt64
  public var isMain: Bool
  public static let byteCount = 32
}

extension LibTessera {
  // MARK: Log

  /// Writes one record. Subsystem, category and message are UTF-8 strings;
  /// subsystem and category are at most 64 bytes, the message at most 4 KiB.
  /// A longer message is cut at a scalar boundary, never refused, so a log
  /// line cannot fail its caller over its length.
  public mutating func logWrite(
    _ level: LogLevel, subsystem: UnsafeRawBufferPointer, category: UnsafeRawBufferPointer,
    message: UnsafeRawBufferPointer
  ) throws(TesseraError) {
    guard subsystem.count <= 64, category.count <= 64 else { throw TesseraError(.nameTooLong) }
    guard wireValidUTF8(subsystem), wireValidUTF8(category),
      let messageCount = wireUTF8PrefixCount(message, maximumCount: 4096)
    else { throw TesseraError(.invalidArgument) }
    _ = try callWide(
      TarwinCall.logWrite, count: 7,
      (
        UInt64(level.rawValue), address(subsystem.baseAddress), UInt64(subsystem.count),
        address(category.baseAddress), UInt64(category.count), address(message.baseAddress),
        UInt64(messageCount), 0, 0, 0, 0, 0
      ))
  }

  // MARK: Trace

  /// Whether anyone is recording `category`. Check before building
  /// arguments: a disabled category then costs one call and nothing else.
  public mutating func traceEnabled(category: UnsafeRawBufferPointer) -> Bool {
    guard category.count <= 64, wireValidUTF8(category) else { return false }
    let r = gate.enter(
      number: TarwinCall.traceEnabled,
      registers: CallRegisters(address(category.baseAddress), UInt64(category.count)))
    return r.status == 0 && r.first != 0
  }

  public mutating func traceBegin(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer,
    arguments: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0)
  ) throws(TesseraError) {
    guard wireValidUTF8(category), wireValidUTF8(name) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.traceBegin, address(category.baseAddress), UInt64(category.count),
      address(name.baseAddress), UInt64(name.count), address(arguments.baseAddress),
      UInt64(arguments.count))
  }

  public mutating func traceEnd(category: UnsafeRawBufferPointer) throws(TesseraError) {
    guard wireValidUTF8(category) else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.traceEnd, address(category.baseAddress), UInt64(category.count))
  }

  public mutating func traceInstant(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer,
    arguments: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0)
  ) throws(TesseraError) {
    guard wireValidUTF8(category), wireValidUTF8(name) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.traceInstant, address(category.baseAddress), UInt64(category.count),
      address(name.baseAddress), UInt64(name.count), address(arguments.baseAddress),
      UInt64(arguments.count))
  }

  public mutating func traceCounter(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, value: Int64
  ) throws(TesseraError) {
    guard wireValidUTF8(category), wireValidUTF8(name) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.traceCounter, address(category.baseAddress), UInt64(category.count),
      address(name.baseAddress), UInt64(name.count), UInt64(bitPattern: value))
  }

  /// Links slices across threads and processes by `flowId`.
  public mutating func traceFlow(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, flowId: UInt64,
    phase: FlowPhase
  ) throws(TesseraError) {
    guard wireValidUTF8(category), wireValidUTF8(name) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.traceFlow, address(category.baseAddress), UInt64(category.count),
      address(name.baseAddress), UInt64(name.count), flowId, UInt64(phase.rawValue))
  }

  // MARK: Debug

  /// Stops in the attached debugger; without one the kernel does nothing.
  public mutating func debugBreak() {
    _ = gate.enter(number: TarwinCall.debugBreak, registers: CallRegisters())
  }

  public mutating func debugIsAttached() -> Bool {
    let r = gate.enter(number: TarwinCall.debugIsAttached, registers: CallRegisters())
    return r.status == 0 && r.first != 0
  }

  // MARK: System.info

  /// The raw call: returns the topic's size. A short `out` throws
  /// `bufferTooSmall` with the required size in the detail.
  public mutating func systemInfo(
    _ topic: InfoTopic, version: UInt32 = 1, out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    Int(
      try call(
        TarwinCall.systemInfo, UInt64(topic.rawValue), UInt64(version), address(out.baseAddress),
        UInt64(out.count)
      ).first)
  }

  private mutating func info<T>(
    _ topic: InfoTopic, _ byteCount: Int, _ decode: (UnsafeRawBufferPointer) -> T
  ) throws(TesseraError) -> T {
    try withRecord(byteCount) { (bytes) throws(TesseraError) in
      // A kernel that answers with fewer bytes than version 1 defines
      // gave no record at all.
      guard try systemInfo(topic, out: bytes) >= byteCount else {
        throw TesseraError(.unsupported)
      }
      return decode(UnsafeRawBufferPointer(bytes))
    }
  }

  public mutating func versionInfo() throws(TesseraError) -> VersionInfo {
    try info(.version, VersionInfo.byteCount) { b in
      VersionInfo(
        osCalVer: Wire.u32(b, 0), libTesseraAbi: Wire.u32(b, 4), buildId: Wire.u64(b, 8),
        flags: Wire.u32(b, 16))
    }
  }

  /// The only place a program learns the page size: never assume it.
  public mutating func machineInfo() throws(TesseraError) -> MachineInfo {
    try info(.machine, MachineInfo.byteCount) { b in
      MachineInfo(
        arch: Wire.u32(b, 0), pageSize: Wire.u32(b, 4), cpuCount: Wire.u32(b, 8),
        performanceCpuCount: Wire.u32(b, 12), memoryTotal: Wire.u64(b, 16),
        cacheLineSize: Wire.u32(b, 24), features: Wire.u64(b, 32), model: Wire.u64(b, 40))
    }
  }

  public mutating func backendInfo() throws(TesseraError) -> BackendInfo {
    try info(.backend, BackendInfo.byteCount) { b in
      BackendInfo(
        kind: Wire.u32(b, 0), major: Wire.u32(b, 4), minor: Wire.u32(b, 8),
        patch: Wire.u32(b, 12), capabilities: Wire.u64(b, 16))
    }
  }

  public mutating func deviceInfo() throws(TesseraError) -> DeviceInfoTopic {
    try info(.device, DeviceInfoTopic.byteCount) { b in
      DeviceInfoTopic(
        deviceClass: Wire.u32(b, 0), dynamicPlatform: Wire.u32(b, 4), formFactor: Wire.u32(b, 8),
        certified: Wire.u8(b, 12) != 0, attested: Wire.u8(b, 13) != 0)
    }
  }

  public mutating func limitsInfo() throws(TesseraError) -> LimitsInfo {
    try info(.limits, LimitsInfo.byteCount) { b in
      LimitsInfo(
        maxHandles: Wire.u32(b, 0), maxChannelMessageBytes: Wire.u32(b, 4),
        maxChannelHandles: Wire.u32(b, 8), maxChannelQueueMessages: Wire.u32(b, 12),
        maxChannelQueueBytes: Wire.u64(b, 16), maxPortUserPackets: Wire.u32(b, 24),
        defaultStackSize: Wire.u32(b, 28), maxPathBytes: Wire.u32(b, 32),
        maxNameBytes: Wire.u32(b, 36), maxFileSize: Wire.u64(b, 40),
        maxMappingBytes: Wire.u64(b, 48), maxThreads: Wire.u32(b, 56),
        maxProcessesInJob: Wire.u32(b, 60), maxStreamBuffers: Wire.u32(b, 64),
        maxLogMessageBytes: Wire.u32(b, 68))
    }
  }

  public mutating func sessionInfo() throws(TesseraError) -> SessionInfo {
    try info(.session, SessionInfo.byteCount) { b in
      SessionInfo(
        appId: Wire.u64(b, 0), processId: Wire.u64(b, 8), jobId: Wire.u64(b, 16),
        isMain: Wire.u8(b, 24) != 0)
    }
  }
}
