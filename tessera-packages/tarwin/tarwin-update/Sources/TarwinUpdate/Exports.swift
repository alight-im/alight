// `Digest256`, SHA-256 and the system-call table digest live in
// `TarwinUpdateDigest`, so the build step that states this train's table
// (`Plugins/CallTableDigest`) can use them without this module. They are part
// of this module's interface.
@_exported import TarwinUpdateDigest
