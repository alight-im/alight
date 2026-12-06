import Foundation
import SystemsSpecAuditVerificationCore

var verifier = SystemsSpecAuditVerifier()
let exitCode = verifier.run(arguments: CommandLine.arguments)
exit(Int32(exitCode))
