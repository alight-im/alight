/// Object.info topic production for the execution objects. The wire records
/// are serialized explicitly in little-endian byte order; Swift field layout
/// is never part of the ABI. A topic is the object type it describes, and
/// version 1 is the only version defined by LibTessera for these records.
public enum ObjectInfoWire {
  public static let threadV1Bytes: UInt64 = 48
  public static let processV1Bytes: UInt64 = 96
  public static let jobV1Bytes: UInt64 = 48

  private static func put32(_ output: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt32) {
    for i in 0..<4 { output[offset + i] = UInt8(truncatingIfNeeded: value >> UInt32(i * 8)) }
  }

  private static func put64(_ output: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt64) {
    for i in 0..<8 { output[offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8)) }
  }

  private static func prepare(
    _ output: UnsafeMutableRawBufferPointer, bytes: UInt64, version: UInt32
  ) -> Bool {
    guard version == 1, output.count >= Int(bytes), output.baseAddress != nil else { return false }
    // Only the topic record belongs to this write. Bytes after the required
    // size are the caller's spare output capacity and must remain untouched.
    for i in 0..<Int(bytes) { output[i] = 0 }
    return true
  }

  /// ThreadInfo v1, exactly LibTessera §7.2's 48-byte layout.
  public static func writeThreadV1(
    into output: UnsafeMutableRawBufferPointer,
    version: UInt32,
    threadId: UInt64,
    processId: UInt64,
    phase: ThreadPhase,
    qos: UInt8,
    exitCode: Int64,
    cpuTime: UInt64
  ) -> Bool {
    // Validate every input before touching the destination: a rejected topic
    // version or value must not become a partial output write.
    guard version == 1, qos <= 5 else { return false }
    let state: UInt32
    switch phase {
    case .created: state = 0
    case .runnable: state = 1
    case .blocked: state = 2
    case .terminated: state = 3
    }
    guard prepare(output, bytes: threadV1Bytes, version: version) else { return false }
    put64(output, 0, threadId)
    put64(output, 8, processId)
    put32(output, 16, state)
    put32(output, 20, UInt32(qos))
    put64(output, 24, UInt64(bitPattern: exitCode))
    put64(output, 32, cpuTime)
    return true
  }

  /// ProcessInfo v1, exactly LibTessera §11.2's 96-byte layout. Stopping and
  /// cleaning are transitional kernel phases and report as running: the
  /// public state becomes terminated only when cleanup has finished and the
  /// terminal signal/accounting state is visible.
  public static func writeProcessV1(
    into output: UnsafeMutableRawBufferPointer,
    version: UInt32,
    processId: UInt64,
    jobId: UInt64,
    appId: UInt64,
    phase: ProcessPhase,
    isMain: Bool,
    exitCode: Int64,
    startTime: UInt64,
    cpuTime: UInt64,
    threadCount: UInt32,
    handleCount: UInt32,
    residentBytes: UInt64,
    mappedBytes: UInt64,
    terminationReason: ExitReason
  ) -> Bool {
    guard prepare(output, bytes: processV1Bytes, version: version) else { return false }
    let state: UInt32
    switch phase {
    case .created: state = 0
    case .running, .stopping, .cleaning: state = 1
    case .suspended: state = 2
    case .terminated: state = 3
    }
    let reason: UInt32
    switch terminationReason {
    case .exited: reason = 0
    case .killed: reason = 1
    case .crashed: reason = 2
    case .jobKilled: reason = 3
    case .outOfMemory: reason = 4
    }
    put64(output, 0, processId)
    put64(output, 8, jobId)
    put64(output, 16, appId)
    put32(output, 24, state)
    output[28] = isMain ? 1 : 0
    put64(output, 32, UInt64(bitPattern: exitCode))
    put64(output, 40, startTime)
    put64(output, 48, cpuTime)
    put32(output, 56, threadCount)
    put32(output, 60, handleCount)
    put64(output, 64, residentBytes)
    put64(output, 72, mappedBytes)
    put32(output, 80, reason)
    return true
  }

  /// JobInfo v1, exactly LibTessera §11.2's 48-byte layout.
  public static func writeJobV1(
    into output: UnsafeMutableRawBufferPointer,
    version: UInt32,
    jobId: UInt64,
    parentJobId: UInt64,
    processCount: UInt32,
    childJobCount: UInt32,
    state: UInt32,
    residentBytes: UInt64,
    cpuTime: UInt64
  ) -> Bool {
    guard version == 1, state <= 2 else { return false }
    guard prepare(output, bytes: jobV1Bytes, version: version) else { return false }
    put64(output, 0, jobId)
    put64(output, 8, parentJobId)
    put32(output, 16, processCount)
    put32(output, 20, childJobCount)
    put32(output, 24, state)
    put64(output, 32, residentBytes)
    put64(output, 40, cpuTime)
    return true
  }

  /// Validate the topic/type relation required by LibTessera: an object-info
  /// topic is the object type it describes, not an independent namespace.
  public static func topicMatches(kind: UInt32, topic: UInt32) -> Bool {
    kind == topic
  }
}
