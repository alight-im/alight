import TarwinImage
import TarwinLoader

var zeroChainingValue: BlakeCv { BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0) }

extension KernelImageMetadata {
  /// Metadata for a kernel built for the architecture's unmodified TVISA
  /// baseline target. The feature names are the loader's canonical baseline
  /// set, so producer and consumer cannot drift apart.
  public static func baseline(
    _ architecture: KernelImageArchitecture, buildTrain: KernelImageVersion,
    tirVersion: KernelImageVersion, expiryTrain: KernelImageVersion
  ) -> KernelImageMetadata? {
    let machine = architecture.machine
    let count = baselineCPUFeatureSetByteCount(machine)
    guard count >= 2 else { return nil }
    var wire = [UInt8](repeating: 0, count: count)
    let written = wire.withUnsafeMutableBytes { writeBaselineCPUFeatureSet(machine, into: $0) }
    guard written == count else { return nil }
    var features: [String] = []
    var at = 2
    while at + 2 <= count {
      let length = Int(wire[at]) | Int(wire[at + 1]) << 8
      guard at + 2 + length <= count else { return nil }
      features.append(String(decoding: wire[(at + 2)..<(at + 2 + length)], as: UTF8.self))
      at += 2 + length
    }
    let target: String
    let vectors: KernelScalableVectors
    switch architecture {
    case .aarch64: (target, vectors) = ("aarch64.base", .fixed(vscale: 1))
    case .x64: (target, vectors) = ("x64.v3", .fixed(vscale: 2))
    case .rv64: (target, vectors) = ("rv64.base", .agnostic)
    }
    return KernelImageMetadata(
      buildTrain: buildTrain, tirVersion: tirVersion, expiryTrain: expiryTrain, target: target,
      features: features, scalableVectors: vectors)
  }
}
