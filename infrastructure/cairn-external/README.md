# Cairn client

Cairn's command line and workspace daemon sync, inspect, and edit repositories.
The client includes workspace mounting through FSKit on macOS, FUSE on Linux,
and Cloud Files on Windows.

From this directory, build the CLI and daemon with Swift 6.4.

```sh
swift build --product cairn
swift build --product cairnd
```

On Ubuntu, install `libfuse3-dev` before building. Installing the client
does not require a local Cairn server. Run `cairn login --help` to connect to
a server.

Swift applications can use `CairnAPIExternalFramework` for the HTTP client
and wire types or `CairnExternalFramework` for workspace operations.
