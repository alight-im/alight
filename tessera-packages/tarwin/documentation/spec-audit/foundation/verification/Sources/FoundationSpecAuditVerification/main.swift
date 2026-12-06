import Foundation

var verifier = FoundationSpecAuditVerifier()
let exitCode = verifier.run(arguments: CommandLine.arguments)
exit(Int32(exitCode))
