import FuzzCore
import ImageFuzz
import SyscallEntryFuzz

/// Every malformed-input target of the kernel, in a stable order.
public func fuzzDrivers() -> [FuzzDriver] {
  [
    FuzzDriver(ImageFuzz.self),
    FuzzDriver(SyscallEntryFuzz.self),
  ]
}
