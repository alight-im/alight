#if canImport(Glibc)
  import Glibc
#endif
import Foundation
import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall

extension CallContext: RandomCallContext {
  /// Swift's SystemRandomNumberGenerator is backed by the platform CSPRNG
  /// (getrandom on Linux), which is exactly the backend §19 specifies.
  func randomBytes(into buffer: UnsafeMutableRawBufferPointer) -> Bool {
    var generator = SystemRandomNumberGenerator()
    var offset = 0
    while offset < buffer.count {
      var word = generator.next()
      let chunk = min(8, buffer.count - offset)
      withUnsafeBytes(of: &word) { bytes in
        for i in 0..<chunk { buffer[offset + i] = bytes[i] }
      }
      offset += chunk
    }
    return true
  }
}

extension CallContext: LogCallContext {
  /// The kernel keeps a bounded ring of records per boot and mirrors them to
  /// the host console; privacy redaction is a no-op here because the ring
  /// never leaves the kernel in the hosted harness.
  func appendRecord(
    level: UInt32, subsystem: UnsafeRawBufferPointer, category: UnsafeRawBufferPointer,
    message: UnsafeRawBufferPointer
  ) {
    state.logRing.append(level: level, subsystem: subsystem, category: category, message: message)
    let text = String(decoding: message, as: UTF8.self)
    let sub = String(decoding: subsystem, as: UTF8.self)
    state.host.console("\(sub): \(text)")
  }
}

extension CallContext: SystemInfoContext {
  /// Struct production for the six version-1 topics of §20.3. Values the
  /// kernel genuinely owns are exact (page size, backend kind, enforcement
  /// capability, kernel limits); values the harness cannot know (device
  /// certification, attestation, OS CalVer) are reported as their zero
  /// representation rather than invented.
  func copyInfo(topic: UInt32, version: UInt32, into scratch: UnsafeMutableRawBufferPointer) {
    scratch.initializeMemory(as: UInt8.self, repeating: 0)
    func put<T>(_ value: T, at offset: Int) {
      var copy = value
      withUnsafeBytes(of: &copy) { bytes in
        scratch.baseAddress!.advanced(by: offset).copyMemory(
          from: bytes.baseAddress!, byteCount: bytes.count)
      }
    }
    switch topic {
    case 0:
      // VersionInfo: osCalVer and libTesseraAbi have no version authority in
      // the hosted harness yet; flags bit0 DEBUG_IMAGE reflects the build.
      var flags: UInt32 = 0
      #if DEBUG
        flags = 1
      #endif
      put(flags, at: 16)
    case 1:
      // MachineInfo: arch, page size, cpu and memory from the host.
      #if arch(x86_64)
        put(UInt32(1), at: 0)
        put(UInt32(64), at: 24)  // cacheLineSize
      #elseif arch(arm64)
        put(UInt32(0), at: 0)
        put(UInt32(128), at: 24)
      #else
        put(UInt32(2), at: 0)
        put(UInt32(64), at: 24)
      #endif
      put(UInt32(KernelState.memoryPageSize), at: 4)
      let cpus = UInt32(ProcessInfo.processInfo.activeProcessorCount)
      put(cpus, at: 8)
      put(cpus, at: 12)
      put(ProcessInfo.processInfo.physicalMemory, at: 16)
    case 2:
      // BackendInfo: Linux kind 0, kernel-version triplet from uname,
      // bit0 KERNEL_RIGHTS set — handle rights are kernel-enforced here.
      put(UInt32(0), at: 0)
      var uts = utsname()
      if uname(&uts) == 0 {
        withUnsafeBytes(of: uts.release) { raw in
          let release = String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
          let parts = release.split(separator: ".").compactMap { UInt32($0.prefix(while: { $0.isNumber })) }
          if parts.count >= 3 {
            put(parts[0], at: 4)
            put(parts[1], at: 8)
            put(parts[2], at: 12)
          }
        }
      }
      put(UInt64(1), at: 16)
    case 3:
      // DeviceInfoTopic: the harness is a desktop-class uncertified device.
      put(UInt32(1), at: 0)
      put(UInt32(1), at: 4)
      put(UInt32(6), at: 8)
    case 4:
      // LimitsInfo: the kernel's own enforcement constants. Unbounded-on-this-
      // backend resources report their harness ceilings, never infinity.
      put(UInt32(65536), at: 0)   // maxHandles (spec §Library)
      put(UInt32(65536), at: 4)   // maxChannelMessageBytes
      put(UInt32(64), at: 8)      // maxChannelHandles
      put(UInt32(1024), at: 12)   // maxChannelQueueMessages
      put(UInt64(16 * 1024 * 1024), at: 16)  // maxChannelQueueBytes
      put(UInt32(256), at: 24)    // maxPortUserPackets (port ring capacity)
      put(UInt32(1 << 20), at: 28)  // defaultStackSize: 1 MiB
      put(UInt32(4096), at: 32)   // maxPathBytes
      put(UInt32(255), at: 36)    // maxNameBytes
      put(UInt64(1 << 40), at: 40)  // maxFileSize: 1 TiB
      put(UInt64(1 << 36), at: 48)  // maxMappingBytes: 64 GiB
      put(UInt32(256), at: 56)    // maxThreads (thread slot table)
      put(UInt32(64), at: 60)     // maxProcessesInJob (job member slab)
      put(UInt32(64), at: 64)     // maxStreamBuffers
      put(UInt32(4096), at: 68)   // maxLogMessageBytes
    case 5:
      // SessionInfo: object identities of the caller. appId is the network
      // identity hash for launched apps, zero for kernel processes.
      put(process.processHeader.pointee.koid, at: 8)
      put(UInt64(bitPattern: Int64(process.networkAppID.hashValue)), at: 0)
    default:
      break
    }
  }
}

/// Bounded in-kernel ring of structured log records (§20.1): newest replaces
/// oldest, exactly as the lane provider contract assumes.
final class KernelLogRing {
  struct Record {
    var level: UInt32 = 0
    var subsystem = ""
    var category = ""
    var message = ""
  }
  private var storage: [Record]
  private var head = 0
  private(set) var count = 0
  init(capacity: Int = 256) { storage = [Record](repeating: Record(), count: capacity) }
  func append(
    level: UInt32, subsystem: UnsafeRawBufferPointer, category: UnsafeRawBufferPointer,
    message: UnsafeRawBufferPointer
  ) {
    var record = Record()
    record.level = level
    record.subsystem = String(decoding: subsystem, as: UTF8.self)
    record.category = String(decoding: category, as: UTF8.self)
    record.message = String(decoding: message, as: UTF8.self)
    storage[head] = record
    head = (head + 1) % storage.count
    count = min(count + 1, storage.count)
  }
}
