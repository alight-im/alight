import Foundation
import FoundationSpecAuditVerificationCore

var verifier = FoundationSpecAuditVerifier()
let exitCode = verifier.run(arguments: CommandLine.arguments)
exit(Int32(exitCode))
