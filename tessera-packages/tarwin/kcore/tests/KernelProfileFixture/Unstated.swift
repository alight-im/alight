// Fixture for check-kernel-profile.sh: an `unsafe` expression whose comment
// states no invariant.

// A comment that says nothing about why this is sound.
@unsafe public func unstated(_ pointer: UnsafePointer<UInt8>) -> UInt8 {
  unsafe pointer.pointee
}
