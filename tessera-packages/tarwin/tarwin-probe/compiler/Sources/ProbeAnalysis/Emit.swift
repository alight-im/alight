import TarwinProbe

public enum ProbeManifestEmission {
  case emitted(cost: UInt64)
  case analysisFailed(AnalysisFailure)
  case manifestInvalid
}

/// Compile-service boundary between verification and native image emission.
/// The worst-case cost written into `.tarwin.probe` is the exact result of the
/// structured verifier run over the same map declarations; there is no separate
/// mutable annotation that could drift before signing. Machine-code emission,
/// ELF construction and device-key signing consume the image containing this
/// section as later pipeline steps.
public func emitVerifiedProbeManifest(
  terms: [ProbeTerm], hook: ProbeHook, hookIdentifier: UInt64,
  maps: [ProbeMapShape], architecture: ProbeArchitecture, train: ProbeTrainVersion, hardening: UInt64,
  write: (UInt64, UInt8) -> Bool
) -> ProbeManifestEmission {
  switch worstCase(terms, hook, maps: maps) {
  case .failure(let failure):
    return .analysisFailed(failure)
  case .success(let cost):
    let encoded = encodeProbeManifest(
      hook: hook, hookIdentifier: hookIdentifier, architecture: architecture, train: train,
      hardening: hardening, worstCaseCost: cost, mapCount: UInt64(maps.count),
      map: { index in index < UInt64(maps.count) ? maps[Int(index)] : nil }, write: write)
    return encoded ? .emitted(cost: cost) : .manifestInvalid
  }
}
