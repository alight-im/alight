import LibTesseraTarwin

// LibTessera.md section 20.3 with Tarwin.md Appendix A.2: System.info is
// synchronous because its records live in a shared read-only page mapped when
// the process starts. The kernel writes the page before the process's first
// instruction; nothing in it changes while the process runs.

/// Where each version-1 topic lies in the system-information page (LT-047):
/// the five machine-wide topics in topic order, then the caller's Session.
public enum SystemInfoPageLayout {
  /// Bytes of one topic, or zero for a topic that does not exist.
  @inline(__always)
  public static func size(topic: UInt32) -> Int {
    switch topic {
    case 0: return VersionInfo.byteCount
    case 1: return MachineInfo.byteCount
    case 2: return BackendInfo.byteCount
    case 3: return DeviceInfoTopic.byteCount
    case 4: return LimitsInfo.byteCount
    case 5: return SessionInfo.byteCount
    default: return 0
    }
  }

  /// The topic's offset from the start of the page. With 6, the end of the
  /// last topic and therefore the bytes of the page a reader needs.
  @inline(__always)
  public static func offset(topic: UInt32) -> Int {
    var offset = 0
    var each: UInt32 = 0
    while each < topic && each < 6 {
      offset += size(topic: each)
      each += 1
    }
    return offset
  }

  public static var byteCount: Int { offset(topic: 6) }
}

/// The shared read-only page behind `System.info`. Reading one copies at
/// most one fixed-size record and never enters the kernel.
public struct SystemInfoPage {
  private let page: UnsafeRawBufferPointer

  /// `page` is the whole mapped page, at its page-aligned address.
  public init?(page: UnsafeRawBufferPointer) {
    guard let base = page.baseAddress, page.count == 4096 || page.count == 16384,
      UInt(bitPattern: base) % UInt(page.count) == 0
    else { return nil }
    self.page = page
  }

  /// Where the kernel maps the page: the LibTessera shared page that follows
  /// the generation page in the region at the top of the user range
  /// (Appendix A.2, LT-047).
  public static func address(userRangeBits: UInt64, pageSize: UInt64) -> UInt64? {
    guard pageSize == 4096 || pageSize == 16384,
      let generation = GenerationPage.address(userRangeBits: userRangeBits, pageSize: pageSize)
    else { return nil }
    return generation + pageSize
  }

  /// Copy `topic` in version `version` into `out`. The result is the
  /// topic's size, as `System.info` answers it. A short buffer is refused
  /// before anything is written, with the needed size in the error's detail.
  @inline(__always)
  public func copy(
    topic: InfoTopic, version: UInt32 = 1, into out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) -> Int {
    guard version == 1 else { throw TesseraError(.invalidArgument) }
    let needed = SystemInfoPageLayout.size(topic: topic.rawValue)
    guard out.count >= needed else {
      throw TesseraError(.bufferTooSmall, detail: UInt64(needed))
    }
    guard needed != 0, let source = page.baseAddress, let target = out.baseAddress else {
      throw TesseraError(.invalidArgument)
    }
    target.copyMemory(
      from: source + SystemInfoPageLayout.offset(topic: topic.rawValue), byteCount: needed)
    return needed
  }

  @inline(__always)
  private func record<T>(
    _ topic: InfoTopic, _ byteCount: Int, _ decode: (UnsafeRawBufferPointer) -> T
  ) throws(TesseraError) -> T {
    try withRecord(byteCount) { bytes throws(TesseraError) in
      _ = try copy(topic: topic, into: bytes)
      return decode(UnsafeRawBufferPointer(bytes))
    }
  }

  public func versionInfo() throws(TesseraError) -> VersionInfo {
    try record(.version, VersionInfo.byteCount) { b in
      VersionInfo(
        osCalVer: Wire.u32(b, 0), libTesseraAbi: Wire.u32(b, 4), buildId: Wire.u64(b, 8),
        flags: Wire.u32(b, 16))
    }
  }

  /// The only place a program learns the page size: never assume it.
  public func machineInfo() throws(TesseraError) -> MachineInfo {
    try record(.machine, MachineInfo.byteCount) { b in
      MachineInfo(
        arch: Wire.u32(b, 0), pageSize: Wire.u32(b, 4), cpuCount: Wire.u32(b, 8),
        performanceCpuCount: Wire.u32(b, 12), memoryTotal: Wire.u64(b, 16),
        cacheLineSize: Wire.u32(b, 24), features: Wire.u64(b, 32), model: Wire.u64(b, 40))
    }
  }

  public func backendInfo() throws(TesseraError) -> BackendInfo {
    try record(.backend, BackendInfo.byteCount) { b in
      BackendInfo(
        kind: Wire.u32(b, 0), major: Wire.u32(b, 4), minor: Wire.u32(b, 8),
        patch: Wire.u32(b, 12), capabilities: Wire.u64(b, 16))
    }
  }

  public func deviceInfo() throws(TesseraError) -> DeviceInfoTopic {
    try record(.device, DeviceInfoTopic.byteCount) { b in
      DeviceInfoTopic(
        deviceClass: Wire.u32(b, 0), dynamicPlatform: Wire.u32(b, 4), formFactor: Wire.u32(b, 8),
        certified: Wire.u8(b, 12) != 0, attested: Wire.u8(b, 13) != 0)
    }
  }

  public func limitsInfo() throws(TesseraError) -> LimitsInfo {
    try record(.limits, LimitsInfo.byteCount) { b in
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

  public func sessionInfo() throws(TesseraError) -> SessionInfo {
    try record(.session, SessionInfo.byteCount) { b in
      SessionInfo(
        appId: Wire.u64(b, 0), processId: Wire.u64(b, 8), jobId: Wire.u64(b, 16),
        isMain: Wire.u8(b, 24) != 0)
    }
  }
}

extension LibTessera {
  /// `System.info` from the shared page, with no kernel entry. The syscall
  /// form remains for early bootstrap before the page is known; where the
  /// page is supplied, even the call's refusals are made locally.
  @inline(__always)
  public func systemInfo(
    _ topic: InfoTopic, version: UInt32 = 1, out: UnsafeMutableRawBufferPointer,
    page: SystemInfoPage
  ) throws(TesseraError) -> Int {
    try page.copy(topic: topic, version: version, into: out)
  }

  public func versionInfo(page: SystemInfoPage) throws(TesseraError) -> VersionInfo {
    try page.versionInfo()
  }
  public func machineInfo(page: SystemInfoPage) throws(TesseraError) -> MachineInfo {
    try page.machineInfo()
  }
  public func backendInfo(page: SystemInfoPage) throws(TesseraError) -> BackendInfo {
    try page.backendInfo()
  }
  public func deviceInfo(page: SystemInfoPage) throws(TesseraError) -> DeviceInfoTopic {
    try page.deviceInfo()
  }
  public func limitsInfo(page: SystemInfoPage) throws(TesseraError) -> LimitsInfo {
    try page.limitsInfo()
  }
  public func sessionInfo(page: SystemInfoPage) throws(TesseraError) -> SessionInfo {
    try page.sessionInfo()
  }
}
