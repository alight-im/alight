// Fixture for check-kernel-profile.sh: no floating-point type appears, yet a
// compiler free to use every register zeroes this buffer through vector
// registers. Compiled for general-purpose registers only it must not.

// Invariant: the caller passes a buffer of at least 64 words.
@unsafe public func zeroWords(_ words: UnsafeMutablePointer<UInt64>) {
  for index in 0..<64 {
    unsafe words[index] = 0
  }
}
