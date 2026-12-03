#if os(Linux)
import Glibc

// The Linux KVM interface, as far as the hosted hypervisor gate needs it.
// Request numbers and structure layouts are the stable x86-64 user ABI of
// <linux/kvm.h>, spelled here so that tvmm stays one Swift program.

enum KVM {
  private static func request(_ direction: UInt, _ number: UInt, _ size: UInt) -> UInt {
    direction << 30 | size << 16 | 0xae << 8 | number
  }
  static let getApiVersion = request(0, 0x00, 0)
  static let createVM = request(0, 0x01, 0)
  static let getVcpuMmapSize = request(0, 0x04, 0)
  static let getSupportedCpuid = request(3, 0x05, 8)
  static let createVcpu = request(0, 0x41, 0)
  static let getDirtyLog = request(1, 0x42, 16)
  static let setUserMemoryRegion = request(1, 0x46, 32)
  static let setTssAddress = request(0, 0x47, 0)
  static let setIdentityMapAddress = request(1, 0x48, 8)
  static let run = request(0, 0x80, 0)
  static let getRegs = request(2, 0x81, 144)
  static let setRegs = request(1, 0x82, 144)
  static let getSregs = request(2, 0x83, 312)
  static let setSregs = request(1, 0x84, 312)
  static let setCpuid2 = request(1, 0x90, 8)
  static let getClock = request(2, 0x7c, 48)
  static let setClock = request(1, 0x7b, 48)
  static let getMsrs = request(3, 0x88, 8)
  static let setMsrs = request(1, 0x89, 8)
  static let getLapic = request(2, 0x8e, 1024)
  static let setLapic = request(1, 0x8f, 1024)
  static let getMpState = request(2, 0x98, 4)
  static let setMpState = request(1, 0x99, 4)
  static let getVcpuEvents = request(2, 0x9f, 64)
  static let setVcpuEvents = request(1, 0xa0, 64)
  static let getDebugRegs = request(2, 0xa1, 128)
  static let setDebugRegs = request(1, 0xa2, 128)
  static let getTscKhz = request(0, 0xa3, 0)
  static let getXsave = request(2, 0xa4, 4096)
  static let setXsave = request(1, 0xa5, 4096)
  static let getXcrs = request(2, 0xa6, 392)
  static let setXcrs = request(1, 0xa7, 392)
  static let enableCap = request(1, 0xa3, 104)
  static let signalMsi = request(1, 0xa5, 32)

  static let capSplitIrqchip: UInt32 = 121
  static let memLogDirtyPages: UInt32 = 1
  static let memReadOnly: UInt32 = 2

  enum Exit {
    static let io: UInt32 = 2
    static let hlt: UInt32 = 5
    static let mmio: UInt32 = 6
    static let shutdown: UInt32 = 8
    static let intr: UInt32 = 10
    static let systemEvent: UInt32 = 24
  }

  /// `ioctl` retried over EINTR; the result, or -1 with errno set.
  static func call(_ fd: Int32, _ request: UInt, _ argument: UnsafeMutableRawPointer) -> Int32 {
    while true {
      let result = ioctl(fd, request, argument)
      if result != -1 || errno != EINTR { return result }
    }
  }
  static func call(_ fd: Int32, _ request: UInt, _ argument: UInt = 0) -> Int32 {
    // The request's argument is a plain word; a pointer carries it.
    guard let word = UnsafeMutableRawPointer(bitPattern: argument) else {
      while true {
        let result = ioctl(fd, request)
        if result != -1 || errno != EINTR { return result }
      }
    }
    return call(fd, request, word)
  }
}
#endif
