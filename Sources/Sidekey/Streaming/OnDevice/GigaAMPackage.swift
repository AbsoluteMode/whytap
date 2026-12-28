import Foundation

/// GigaAM v4 RNN-T, e2e head. This Core ML export is outside FluidAudio's
/// registry. Pin both the file list and contents to a single model revision.
enum GigaAMPackage {
    static let remotePath = "smkrv/gigaam-v4-e2e-rnnt-coreml"
    static let revision = "bf15fb5fa968c9ebcb02f443707ae8e4209868b6"
    static let files: [OnDeviceModelDownloader.RemoteFile] = [
        .init(path: "GigaAMv4DecoderStep.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 4_952,
              sha256: "6c38066ce00c07e8f7b09204b62dfd0a7a377d59d1c98b8a8bba3791951c9e4b"),
        .init(path: "GigaAMv4DecoderStep.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 4_594_240,
              sha256: "b31da45fb56c79e1b9cb2d39ff63ef907e8eb8d554f21f5506e9bf8ed8f24b46"),
        .init(path: "GigaAMv4DecoderStep.mlpackage/Manifest.json", size: 617,
              sha256: "17318ef018cd07c2f0e3846df372cb71ffb26428e3900a011372ab292b843395"),
        .init(path: "GigaAMv4Encoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 1_192_895,
              sha256: "8a7ccad1d408d7bd0abf1cb33ea4230cb42e5907792f63e1a82f87f5f2dcc695"),
        .init(path: "GigaAMv4Encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 474_624_576,
              sha256: "4b603bf7fd65eb51f271b4104afcf6345ec6f3c46fc559cb4551a9cd4e9fd6f8"),
        .init(path: "GigaAMv4Encoder.mlpackage/Manifest.json", size: 617,
              sha256: "0630272118ee26be7fcdc12f25ee31ad03b9ed736fccef2ace635fb176894a00"),
        .init(path: "GigaAMv4JointStep.mlpackage/Data/com.apple.CoreML/model.mlmodel", size: 2_133,
              sha256: "37ba1347756fa1c3f248b8eb8490ac05f7b07b1c3852aa4d5ba6d859867054a2"),
        .init(path: "GigaAMv4JointStep.mlpackage/Data/com.apple.CoreML/weights/weight.bin", size: 2_711_808,
              sha256: "504e10d0822ad73a34702686a08dca7851a3cced785a986521377a12042846dd"),
        .init(path: "GigaAMv4JointStep.mlpackage/Manifest.json", size: 617,
              sha256: "1ae2246d802402d8edff4c3e9c0afe697f3b8e24c54d1c90287ecd7bd84c1cf0"),
        .init(path: "LICENSE", size: 1_070,
              sha256: "f00de6715714c7a63d08639cdbfaa40224eefc407302614bd19f1a8b98c875aa"),
        .init(path: "convert_info.json", size: 479,
              sha256: "74c9fd213d20056987dc395bd81d5fd2918fe2f97985810c085be7358e65e3c5"),
        .init(path: "model_info.json", size: 1_252,
              sha256: "0d50456641f456c447b8923a02113ebe737c3914744a1946fc8ecb2a1b9ce854"),
        .init(path: "tokens.json", size: 9_038,
              sha256: "378b4f20614bff4a70560d1b2b434a78a4d2e38dca24b4a80d8765149acf061d")
    ]

    /// Called synchronously by route resolution. The downloader checks the
    /// hashes before publishing each file, so a take never re-reads 483 MB.
    static func filesExist(at directory: URL) -> Bool {
        files.allSatisfy { $0.hasExpectedSize(at: directory.appendingPathComponent($0.path)) }
    }
}
