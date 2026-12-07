import TarwinProbe

/// Canonical wire serialization of one complete signed probe build.
///
/// `Probe.attach` does not take separate image and signature objects. Its
/// wire bytes are the canonical ELF image immediately followed by the exact
/// detached hybrid signature. Keeping that concatenation in one compile-service
/// operation removes the silent composition choice every caller otherwise
/// reimplements; the function deliberately does not validate the cryptographic
/// tuple, which remains `verifyProbeSignedBuild`'s responsibility.
///
/// Nil means the value cannot be a signed-build wire at all: the signature is
/// not exactly the canonical detached object, the image is empty, or their
/// combined length is not representable. Writers are invoked in ascending wire
/// order and a false writer answer stops the operation immediately.
public func writeProbeSignedBuildAttachWire(
  _ build: ProbeSignedBuild,
  write: (UInt64, UInt8) -> Bool
) -> Bool {
  guard !build.image.isEmpty,
    build.signature.count == Int(ProbeDeviceSignatureLayout.bytes),
    build.image.count <= Int.max - build.signature.count
  else { return false }
  var index: UInt64 = 0
  for byte in build.image {
    guard write(index, byte) else { return false }
    index += 1
  }
  for byte in build.signature {
    guard write(index, byte) else { return false }
    index += 1
  }
  return true
}

/// The exact resident byte string `Probe.attach` copies into kernel memory.
/// This is the canonical concatenation primitive behind `--signed-output` and
/// behind tests or services reconstructing an independently stored compile
/// result. It is not an admission decision: malformed or wrongly signed builds
/// remain malformed or wrongly signed wires.
public func probeSignedBuildAttachWire(_ build: ProbeSignedBuild) -> [UInt8]? {
  guard build.image.count <= Int.max - build.signature.count else { return nil }
  var wire = [UInt8]()
  wire.reserveCapacity(build.image.count + build.signature.count)
  guard writeProbeSignedBuildAttachWire(build, write: { index, byte in
    guard index == UInt64(wire.count) else { return false }
    wire.append(byte)
    return true
  }) else { return nil }
  return wire
}

extension ProbeSignedBuild {
  /// The exact image-plus-detached-signature wire representation consumed by
  /// `Probe.attach`, or nil when this reconstructed tuple cannot have that
  /// representation because its signature half is not the canonical size.
  public var attachWire: [UInt8]? {
    probeSignedBuildAttachWire(self)
  }
}
