import TarwinDevice

// Test composition for domains whose exact consent surface is not the
// subject of the test: every legacy binding helper presents the one consent
// it mints here, as a kernel composition would after authenticating the
// manager's record. Tests of the authentication boundary itself construct
// proofs and validators explicitly.
extension SvaDomain {
  mutating func bind(
    process: UInt64, attach: (UInt32) -> Bool
  ) -> Result<SvaBinding, SvaBindRejection> {
    let lease = GroupLease(node: 1, group: group, process: 77, epoch: 1)
    guard let proof = SvaConsentProof(id: process, process: process, lease: lease)
    else { return .failure(.consentInvalid) }
    return bind(
      consent: proof,
      validateLease: { $0 == lease },
      validateConsent: { $0 == proof },
      attach: attach)
  }
}
