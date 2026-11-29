import TarwinSecurity

// Hosted entropy for the security service (Tarwin §25.7, decision SE-074).
// On a booted Tarwin the service draws seed material from the kernel's
// entropy pool through the security resource. Hosted on macOS, Linux or
// Windows there is no such call, so the service seeds from the platform's
// own cryptographic random source through the standard library's system
// generator, which is the operating system's non-blocking kernel entropy
// interface on every supported host. The hosted path exists so the exact
// pool behavior — seeding threshold, absorb ordering, draw refusal — is
// exercised with real entropy rather than test fixtures.

/// Fill `output` with fresh entropy bytes from the hosting platform's
/// cryptographic random source. This is a seed source only: it feeds
/// `KernelEntropyPool.absorb`, and the pool's own accounting decides when
/// enough has been absorbed. Never fails: every supported host blocks a
/// boot-time-unseeded read inside its own kernel interface rather than
/// returning weak bytes, so the bytes delivered here always carry entropy.
public func hostedEntropyFill(_ output: UnsafeMutableRawBufferPointer) {
  var generator = SystemRandomNumberGenerator()
  var offset = 0
  while offset < output.count {
    var word = generator.next()
    let take = min(MemoryLayout<UInt64>.size, output.count - offset)
    withUnsafeBytes(of: &word) { bytes in
      for index in 0..<take {
        output[offset + index] = bytes[index]
      }
    }
    offset += take
    word = 0
  }
}

/// Absorb `count` bytes of hosted platform entropy into `pool`. A no-op
/// when `count` is zero. Callers reseed by absorbing at least
/// `kernelRandomnessSeedThresholdBytes` at boot and again whenever their
/// reseed policy fires.
public func hostedEntropyAbsorb(into pool: inout KernelEntropyPool, count: Int) {
  guard count > 0 else { return }
  var material = [UInt8](repeating: 0, count: count)
  material.withUnsafeMutableBytes { bytes in
    hostedEntropyFill(bytes)
    pool.absorb(UnsafeRawBufferPointer(bytes))
    for index in 0..<bytes.count { bytes[index] = 0 }
  }
}
