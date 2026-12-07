import DocKit

/// DocKit conversion of `AH-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-046 — Sessions, policies and sealed storage in the hosted root of trust (RootOfTrust.swift…", path: "tarwin/decisions/ah/ah-046-sessions-policies-and-sealed-storage-in-the-hosted-1aca35e7")
enum DecisionAH046SessionsPoliciesAndSealedStorageIn1ACA35E7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sessions, policies and sealed storage in the hosted root of trust (`RootOfTrust.swift`, section 5.2; supersedes AH-045's "password sessions only" and its leaving sealing out). The TPM also executes StartAuthSession, PolicyPCR, PolicyOR, PolicyCommandCode, PolicyAuthValue, PolicyPassword, PolicyNvWritten, PolicyGetDigest, PolicyRestart, NV_ReadLock and NV_UndefineSpace, and FlushContext ends a session. Sealed storage is an index whose read (or write) needs a policy: a secret written to it is read only by a policy session whose digest matches, typically PolicyPCR over the measured boot, PolicyOR of two measured states across an update, optionally with the index's authorization or one command. Three session slots (`TPM_RC_SESSION_MEMORY` beyond); HMAC, policy and trial sessions; SHA-256 only; unbound or bound (to a hierarchy, PCR, index or sequence), never salted, since the TPM loads no keys. A command authorized by a session is checked against the command's parameter hash, the names of its handles (an index's name is the digest of its public area), both nonces and the session attributes, and the answer carries a fresh nonce and the TPM's code over the response, keyed with the authorization as it is after the command. Refused with the reference's codes: a session cipher (`TPM_RC_SYMMETRIC`), another session hash (`TPM_RC_HASH`), a salt or key, audit and parameter-encryption attributes and sessions beyond a command's authorizations (`TPM_RC_ATTRIBUTES`), a trial session as an authorization, a policy session where a hierarchy is authorized. A warm or cold reset drops every session; a soft reboot keeps them. One deliberate difference from the reference: a PolicyPCR assertion always remembers the PCR update count, so any later extend fails the session with `TPM_RC_PCR_CHANGED`; the reference treats an update count of zero as "no assertion made" and so misses the first extend after a restart. The dictionary-attack lockout is still absent.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 requires sealed storage of the root of trust, and section 32's volume and protected-slot keys are released only to the measured boot; without policy sessions the hosted TPM could store a secret but release it to any boot. PCR-bound indexes need no asymmetric keys or object hierarchy, so they give real sealing with exactly the machinery the wire protocol already had, where sealed data objects would need a storage hierarchy and key loading that nothing hosted would exercise. HMAC sessions come with it because a policy session's authorization is the same computation and a kernel should not send an index's authorization in the clear. Every session rule the library specification leaves to the implementation follows `swtpm`, and a parity test runs the whole scenario against both and compares the answers and the response codes step by step. The update-count difference is kept because the reference's behaviour is an accident of its counter starting at zero and would let a hosted test pass an unseal that raced a first measurement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2054, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
