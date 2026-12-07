import Foundation
import FoundationSpecAuditVerificationCore

let exitCode = FoundationSpecAuditGenerator().run(arguments: CommandLine.arguments)
exit(Int32(exitCode))
