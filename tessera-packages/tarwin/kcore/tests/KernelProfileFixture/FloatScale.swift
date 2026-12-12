// Fixture for check-kernel-profile.sh: scalar floating-point arithmetic,
// which an unrestricted x86-64 compile performs in SSE registers. The x86-64
// machine-code scan must find them in the object; compiled the way the kernel
// compiles it (no SSE), the same arithmetic could not be emitted at all. This
// fixture is never compiled with the kernel's register restriction: it exists
// to prove the scan sees what the restriction prevents.
public func scaleFixture(_ x: Double) -> Double {
  x * 1.5 + 2.5
}
