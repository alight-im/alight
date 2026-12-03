#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A kernel thread stack with the topology of section 8.3: the stack
/// pages with an inaccessible guard page immediately below them, so
/// running off the bottom faults instead of overwriting a neighbour.
///
/// The kernel's own stack size (32 KiB on aarch64, 24 KiB on x64 and rv64)
/// is what `kernelStackBytes` reports. The mapping is larger: host frames
/// of unoptimised code and the host threading library's own use of the
/// stack do not fit the kernel's size. Depth is measured, so a test can
/// still hold code to the kernel's budget. The shadow stack beside it is a
/// `HostedShadowStack`.
public final class HostedKernelStack: @unchecked Sendable {
  /// The stack size section 8.3 gives the instruction set this was built for.
  public static var kernelStackBytes: Int {
    #if arch(arm64)
      return 32 * 1024
    #else
      return 24 * 1024
    #endif
  }

  /// The hosted mapping used when the caller does not choose one.
  public static var defaultMappedBytes: Int { 512 * 1024 }

  private static let fill: UInt = 0x5441_5257_494e_5354

  private let region: UnsafeMutableRawPointer
  private let regionBytes: Int
  public let guardBytes: Int
  /// Usable stack bytes above the guard.
  public let stackBytes: Int

  /// Lowest usable address; the guard page ends here.
  public var base: UnsafeMutableRawPointer { region + guardBytes }
  /// One past the highest usable address: the initial stack pointer.
  public var top: UnsafeMutableRawPointer { region + regionBytes }
  var buffer: UnsafeMutableRawBufferPointer { .init(start: base, count: stackBytes) }

  /// Maps a stack of at least `bytes`, rounded up to whole pages. Nil when
  /// the size is smaller than the kernel's own stack or the host has no
  /// memory for it.
  public init?(bytes: Int = HostedKernelStack.defaultMappedBytes) {
    let page = hostPageBytes()
    guard bytes >= Self.kernelStackBytes, bytes <= Int.max - 2 * page else { return nil }
    let rounded = (bytes + page - 1) & ~(page - 1)
    #if canImport(Darwin)
      let flags = MAP_PRIVATE | MAP_ANON
    #else
      let flags = MAP_PRIVATE | MAP_ANONYMOUS
    #endif
    guard let mapped = mmap(nil, rounded + page, PROT_READ | PROT_WRITE, flags, -1, 0),
      mapped != MAP_FAILED
    else { return nil }
    guard mprotect(mapped, page, PROT_NONE) == 0 else {
      munmap(mapped, rounded + page)
      return nil
    }
    region = mapped
    regionBytes = rounded + page
    guardBytes = page
    stackBytes = rounded
    let words = (mapped + page).bindMemory(to: UInt.self, capacity: rounded / MemoryLayout<UInt>.size)
    words.initialize(repeating: Self.fill, count: rounded / MemoryLayout<UInt>.size)
  }

  deinit { munmap(region, regionBytes) }

  /// True when the address lies in the guard page.
  public func isGuard(_ address: UInt) -> Bool {
    let low = UInt(bitPattern: region)
    return address >= low && address < low + UInt(guardBytes)
  }

  /// True when the address lies in the usable stack.
  public func contains(_ address: UInt) -> Bool {
    address >= UInt(bitPattern: base) && address < UInt(bitPattern: top)
  }

  /// The deepest the stack has ever been used, in bytes below `top`. This
  /// reads the stack once from the bottom; it is a measurement for tests
  /// and diagnostics, not something a running path calls.
  public func highWaterBytes() -> Int {
    let count = stackBytes / MemoryLayout<UInt>.size
    let words = base.assumingMemoryBound(to: UInt.self)
    var index = 0
    while index < count, words[index] == Self.fill { index += 1 }
    return (count - index) * MemoryLayout<UInt>.size
  }

  /// True when the measured depth is within the share of the stack that
  /// section 8.3 allows a path to use (`TARWIN-K0002` beyond it).
  public func withinDepthRule(of budget: Int? = nil) -> Bool {
    highWaterBytes() * 5 <= (budget ?? stackBytes) * 4
  }
}
