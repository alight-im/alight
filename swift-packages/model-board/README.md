# ModelBoard

ModelBoard is a Swift package that owns the AI model registry: the `Model`,
`ModelIdentity`, `ModelCapabilities`, `Modality`, `Provider`, `Family`,
`Variant`, `RemoteModelID`, `Service`, `AIProtocol` and `Region` types, and the
complete catalog of built-in models. It depends on nothing from the AI SDK; the
`AI` package imports ModelBoard, so applications use one catalog across
supported providers.

## Add the packages

Add ModelBoard as a local package dependency. Applications that also send
requests add the AI SDK, which depends on ModelBoard:

~~~swift
dependencies: [
    .package(path: "../ai-sdk/ai-core"),
    .package(path: "../model-board")
]
~~~

~~~swift
import AI
import ModelBoard
~~~

The model registry guide is in `../../docs/swift-packages/Sources/SwiftPackagesDocumentation/ModelBoardGuide.swift`.
