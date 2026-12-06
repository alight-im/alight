// SwiftPM links every test target in this package into one test bundle. The
// panic platform machine therefore lives in TarwinEntryTestPlatform, where its
// C symbols have exactly one definition; this file keeps the entry tests' old
// support import in one place.
@_exported import TarwinEntryTestPlatform
