import Synchronization
import TarwinSyncCalls
import TarwinSyscall
import TarwinSync

func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

func string(_ raw: UnsafeRawBufferPointer) -> String {
  String(decoding: raw, as: UTF8.self)
}

/// The process's memory is the test's own: an address is a host address.
struct HostCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? {
    guard address >= 4096, let at = UnsafePointer<UInt8>(bitPattern: UInt(address)) else {
      return nil
    }
    return at.pointee
  }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    guard address >= 4096, let at = UnsafeMutablePointer<UInt8>(bitPattern: UInt(address))
    else { return false }
    at.pointee = value
    return true
  }
}

/// A wait word in the test's own memory.
struct HostWord: PinnedWaitWord {
  let address: UInt64
  let width: UInt32
  var physical: WaitAddress {
    WaitAddress(frame: address >> 12, offset: UInt32(truncatingIfNeeded: address & 4095))
  }
  func load() -> UInt64? {
    guard address >= 4096, let raw = UnsafeRawPointer(bitPattern: UInt(address)) else {
      return nil
    }
    if width == 8 {
      return raw.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.load(
        ordering: .sequentiallyConsistent)
    }
    return UInt64(
      raw.assumingMemoryBound(to: Atomic<UInt32>.self).pointee.load(
        ordering: .sequentiallyConsistent))
  }
}
