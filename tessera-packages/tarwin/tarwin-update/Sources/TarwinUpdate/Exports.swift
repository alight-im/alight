// `Digest256`, SHA-256 and the system-call table digest live in
// `TarwinUpdateDigest`, so the build step that states this train's table
// (`Plugins/CallTableDigest`) can use them without this module. They are part
// of this module's interface.
@_exported import TarwinUpdateDigest

// The train version, its windows and the change log (§33) live in
// `TarwinUpdateVersion`, so the build step that states this train and its
// window (`Plugins/RunningTrain`) can use them without this module.
@_exported import TarwinUpdateVersion
