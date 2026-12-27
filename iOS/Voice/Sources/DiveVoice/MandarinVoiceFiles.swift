import CryptoKit
import Foundation

/// Kokoro v1.1-zh's legacy assets, kept apart from the Paradee installation.
public enum MandarinVoiceFiles {
    public enum Problem: Error { case unverified, download, damaged }

    private static let version = "mandarin-v1"
    private static let revision = "2a6fab11d9a58509115c37b56a82a1b3357893b9"
    private static let source = "https://huggingface.co/FluidInference/kokoro-82m-coreml/resolve/\(revision)/ANE-zh/"
    private static let receipt = Data(revision.utf8)
    private static let flexibleShapeAttribute = Data("[FlexibleShapeInformation =".utf8)

    private struct Item {
        let path: String
        let localPath: String
        let bytes: String
        let sha256: String

        init(_ path: String, localPath: String? = nil, bytes: String, sha256: String) {
            self.path = path
            self.localPath = localPath ?? path
            self.bytes = bytes
            self.sha256 = sha256
        }

        var verifiedSize: Int? {
            guard let size = Int(bytes), size > 0, sha256.count == 64,
                  sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            return size
        }

        func isPresent(at file: URL) -> Bool {
            guard let size = verifiedSize,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  attributes[.type] as? FileAttributeType == .typeRegular else { return false }
            return attributes[.size] as? Int == size
        }

        func isVerified(at file: URL) -> Bool {
            guard isPresent(at: file), let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
            return matches(data)
        }

        func matches(_ data: Data) -> Bool {
            guard let size = verifiedSize, data.count == size else { return false }
            // The SDK otherwise replaces legacy stages without this OS 27 metadata.
            if path.hasPrefix("Kokoro"), path.hasSuffix(".mlmodelc/model.mil"),
               data.range(of: MandarinVoiceFiles.flexibleShapeAttribute) == nil { return false }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256
        }
    }

    // Compare each leaf with the pinned Hugging Face tree and fill in the
    // exact size and content SHA-256 before enabling the pack.
    private static let required = [
        Item("KokoroAlbert.mlmodelc/analytics/coremldata.bin", bytes: "243", sha256: "e3b66851b7a61e9b2f2fb17a5050a46f5d98acaec46b3822b65c3e509c15c94e"),
        Item("KokoroAlbert.mlmodelc/coremldata.bin", bytes: "433", sha256: "bae8190320b079bc995d69b19c2247c2e66faf5ebefe0cfb99bddf4efa98a86c"),
        Item("KokoroAlbert.mlmodelc/metadata.json", bytes: "2480", sha256: "d5fbc004f1b6eb8e15efe4392e702b7d064e704536e1b585e7cd910a62680fd2"),
        Item("KokoroAlbert.mlmodelc/model.mil", bytes: "101485", sha256: "3af07f753779fdd7d81cf482098a2a94feda50f677b8ce606c14596c2f44e732"),
        Item("KokoroAlbert.mlmodelc/weights/weight.bin", bytes: "5718848", sha256: "8c3d8458f357f2e60380de284139af566c6c22e3719bb985524616d0a4f57e5b"),
        Item("KokoroAlignment.mlmodelc/analytics/coremldata.bin", bytes: "243", sha256: "7c84c8820e2e6f1b27229db6ce4ec2cc2817c546aa31d2d2f677d35be5445443"),
        Item("KokoroAlignment.mlmodelc/coremldata.bin", bytes: "484", sha256: "8bede89325746a1b540c3350a473ceeaea39a5cea7a641c340e9013655865936"),
        Item("KokoroAlignment.mlmodelc/metadata.json", bytes: "3021", sha256: "a1e61d00267f01da2ea32fea44a2c1c04e1a04533b1464bdbc48de03f69e3099"),
        Item("KokoroAlignment.mlmodelc/model.mil", bytes: "8194", sha256: "107daf70364aab37665fd29509c3be81a1b046c04a368d780ec43b0afe5b5064"),
        Item("KokoroAlignment.mlmodelc/weights/weight.bin", bytes: "4128", sha256: "2e7d69128b59d615fc3d3cf85637a687235fc086b1eb136359adb11a61615f6b"),
        Item("KokoroNoise_v2.mlmodelc/analytics/coremldata.bin", bytes: "243", sha256: "7eacfc0eb5b0f576ccc38e6ac8c1746e740dab1459cb9a3408542576723cc012"),
        Item("KokoroNoise_v2.mlmodelc/coremldata.bin", bytes: "440", sha256: "3d8f933a62fc1d0b08f97bd776afa61d887bca7c3f93a21b5ff3d92cb88099ee"),
        Item("KokoroNoise_v2.mlmodelc/metadata.json", bytes: "3091", sha256: "44e7cab52849d84da4b603e17b2b6ab61ee31f5ea5645b4765b5160942b63afa"),
        Item("KokoroNoise_v2.mlmodelc/model.mil", bytes: "93152", sha256: "58b78ba89d89e1e3aacecabd2ad5f504f6eae5ae1796b11b819598452afb1dc3"),
        Item("KokoroNoise_v2.mlmodelc/weights/weight.bin", bytes: "4580160", sha256: "2bf3f47ba8851668634ae7e28e0df8854c0f56add4177ca38054036a846de24a"),
        Item("KokoroPostAlbert.mlmodelc/analytics/coremldata.bin", bytes: "243", sha256: "9ac50dad158a0dc349a240675d84ad920ae3202f282fc70fb2b833d78eb6829f"),
        Item("KokoroPostAlbert.mlmodelc/coremldata.bin", bytes: "556", sha256: "c9246412170c6118149ccf412efafbb76db5bd47946776a1897b046ca2576f95"),
        Item("KokoroPostAlbert.mlmodelc/metadata.json", bytes: "4171", sha256: "fdc356568fef6d2a7a88a31d1934498c9466da48e95822e7176d9ec055b8be5c"),
        Item("KokoroPostAlbert.mlmodelc/model.mil", bytes: "60047", sha256: "325c79e75c3f883b575dbef00efd22a9cee523bdd6a556efe5506c505c2a624d"),
        Item("KokoroPostAlbert.mlmodelc/weights/weight.bin", bytes: "13806464", sha256: "bca73c9f402ccd18052fe8cc418741caa196c3caceeb3637187cdc5d67d8daf7"),
        Item("KokoroProsody_v2.mlmodelc/analytics/coremldata.bin", bytes: "243", sha256: "623c7ad069ba684c8d58d545de23e72456d66deeb5ce84c59ae2f70ccbaa37a2"),
        Item("KokoroProsody_v2.mlmodelc/coremldata.bin", bytes: "422", sha256: "ae6eb6035b2e24124753a6fe42a66972723da55630d966def4dc3fc655f3e1ff"),
        Item("KokoroProsody_v2.mlmodelc/model.mil", bytes: "73353", sha256: "b44105f7428f17dcb8f0b1544f08b3ce038927610180ad726c3ff5aec693fa7e"),
        Item("KokoroProsody_v2.mlmodelc/weights/weight.bin", bytes: "8513664", sha256: "9835a7d16162985bbac5cde1ad206b1092e935ffc958146a4d137ab83eeae82f"),
        Item("KokoroTail_v2.mlmodelc/analytics/coremldata.bin", bytes: "243", sha256: "cbffea509dfcba72fae7a9dc7ae424e19f8af08eabc70360fe30fd7c1de09151"),
        Item("KokoroTail_v2.mlmodelc/coremldata.bin", bytes: "392", sha256: "94e611a84f91c7b135b031a0f978cc47b0edab42912e68a86c3f3e78f9edf6a0"),
        Item("KokoroTail_v2.mlmodelc/metadata.json", bytes: "1872", sha256: "d3c8a18ae48455281d614c098658c606174c2f02f594022232d427ac7070c899"),
        Item("KokoroTail_v2.mlmodelc/model.mil", bytes: "7014", sha256: "05abf10a8c6fdc77a614948a1d2a8b2374ac71daf2b24aaee077044067fde15f"),
        Item("KokoroTail_v2.mlmodelc/weights/weight.bin", bytes: "81088", sha256: "242d455874b12c81bd09919d22cbd3d863242dc7a19b726dfff08142d59f2971"),
        Item("KokoroVocoder.mlmodelc/analytics/coremldata.bin", bytes: "243", sha256: "80953c7c1509d2f2d16e822a1a64e173addf98810e34df868c340bd184e10d56"),
        Item("KokoroVocoder.mlmodelc/coremldata.bin", bytes: "627", sha256: "64c49e62863d689ca4482681373e6466cc6cdb02edadd30c5a33ab19dc9e7ab3"),
        Item("KokoroVocoder.mlmodelc/metadata.json", bytes: "4331", sha256: "9275b838abe7ca664ecfe3822c9c1f1c116b5ecc992a69f649b1b619243300fc"),
        Item("KokoroVocoder.mlmodelc/model.mil", bytes: "308997", sha256: "50da6295d0bebec8bba55bdc07ce15d774b9041c95fd2178c0f601f579e3e965"),
        Item("KokoroVocoder.mlmodelc/weights/weight.bin", bytes: "48889920", sha256: "daa560673b32e3efce3ca99299d083c42c5844dd8022a8a847c23f2d00b20c6b"),
        Item("vocab.json", bytes: "1796", sha256: "3c4eb3ae5080b67c6ddae731f35e1bad0a3dd7d7afc9c356f906284ae0f9e6f3"),
        Item("voices/zf_001.bin", bytes: "522240", sha256: "0a89ec12bb93fb9c74077924daf02568baad64e1f869389f5aaee01a386035f8"),
        Item("voices/zm_009.bin", bytes: "522240", sha256: "7b74d6ed22f201e2fa28758e78ce6197082779f2b80e69ea1bf877908609514a"),
        Item("assets/pinyin_phrases.bin", localPath: "g2p/pinyin_phrases.bin", bytes: "9552083", sha256: "ee86607bd17bee526a2a503c9aa99e87adfe61f336707531ba7eec866f796049"),
        Item("assets/pinyin_single.bin", localPath: "g2p/pinyin_single.bin", bytes: "480169", sha256: "6afc4165be18718ab64ca623044ea1dfef30e7b652e59917967bd752b7c9d73f"),
        Item("assets/jieba_hmm_start.bin", localPath: "g2p/jieba_hmm_start.bin", bytes: "16", sha256: "2520ce1008bb3803a000998d623b3fdb487a07309426e129567ce4e8dcc9a7c8"),
        Item("assets/jieba_hmm_trans.bin", localPath: "g2p/jieba_hmm_trans.bin", bytes: "64", sha256: "c70b88ddbe0416844bd742861c5d3d339c4356212c477ab9096f74e2209091a7"),
        Item("assets/jieba_hmm_emit.bin", localPath: "g2p/jieba_hmm_emit.bin", bytes: "292640", sha256: "40462d336a6cd0b28cf644e1953c5b1f51791f60af8573dbdfbbf2241bc9f8bd"),
    ]

    // The optional g2pW enhancement can be installed separately under the
    // same repository directory. Mandarin remains ready without it.
    private static let g2pw = [
        Item("g2pw/g2pw.mlmodelc/analytics/coremldata.bin", bytes: "243", sha256: "b5697bf7c53b3ef37aed797c91ba198ff8804fe04858131710644023e62f15c7"),
        Item("g2pw/g2pw.mlmodelc/coremldata.bin", bytes: "515", sha256: "3a4aa20b8e59a846f0946f8213e41e121294866218716c3c670ad0371ef1e06e"),
        Item("g2pw/g2pw.mlmodelc/metadata.json", bytes: "3717", sha256: "c938ccdebac94bce1a72dfb0e96eb86caa8b4ec530382e1a530fd164e39b2bbc"),
        Item("g2pw/g2pw.mlmodelc/model.mil", bytes: "245446", sha256: "168f7e71f7501c33583ec3fa4c61fe725e42493b73660f8369f5e38328f0388b"),
        Item("g2pw/g2pw.mlmodelc/weights/weight.bin", bytes: "159294962", sha256: "95b5d709600e2133f8ea5139268ed2b5e539787d37e1f69d8bed37ba2cdc5aaa"),
        Item("g2pw/POLYPHONIC_CHARS.txt", bytes: "102449", sha256: "b63cd02d842dbaea32ca55b3fbbdef986a617854967cc2fb9ec1f2126715b747"),
        Item("g2pw/vocab.txt", bytes: "109540", sha256: "45bbac6b341c319adc98a532532882e91a9cefc0329aa57bac9ae761c27b291c"),
    ]

    /// The model root passed to KokoroAneManager.
    public static func directory(in folder: URL) -> URL { folder.appending(path: version) }

    static func repository(in folder: URL) -> URL {
        directory(in: folder).appending(path: "kokoro-82m-coreml/ANE-zh")
    }

    private static func receiptURL(in folder: URL) -> URL {
        directory(in: folder).appending(path: "verified")
    }

    /// The download verified every file and the installed files are still present at the expected lengths.
    public static func complete(in folder: URL) -> Bool {
        guard (try? Data(contentsOf: receiptURL(in: folder))) == receipt else { return false }
        let repo = repository(in: folder)
        return required.allSatisfy { $0.isPresent(at: repo.appending(path: $0.localPath)) }
    }

    /// Recheck the installation once before opening the compiled models.
    static func verified(in folder: URL) -> Bool {
        guard complete(in: folder) else { return false }
        let repo = repository(in: folder)
        guard required.allSatisfy({ $0.isVerified(at: repo.appending(path: $0.localPath)) }) else {
            try? FileManager.default.removeItem(at: receiptURL(in: folder))
            return false
        }
        return true
    }

    static func hasG2pw(in folder: URL) -> Bool {
        let repo = repository(in: folder)
        return g2pw.allSatisfy { $0.isVerified(at: repo.appending(path: $0.localPath)) }
    }

    /// Reuse verified files from a partial install. New bytes are written after checksum validation.
    public static func download(to folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let sizes = required.compactMap(\.verifiedSize)
        guard sizes.count == required.count else { throw Problem.unverified }
        let total = sizes.reduce(0, +)
        let files = FileManager.default
        let repo = repository(in: folder)
        try files.createDirectory(at: repo, withIntermediateDirectories: true)
        var root = directory(in: folder)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var done = 0
        for (item, size) in zip(required, sizes) {
            try Task.checkCancellation()
            let target = repo.appending(path: item.localPath)
            if !item.isVerified(at: target) {
                guard let url = URL(string: source + item.path) else { throw Problem.download }
                let start = done
                let data = try await fetch(url, session: session) { received in
                    progress(Double(start + min(received, size)) / Double(total))
                }
                guard item.matches(data) else { throw Problem.damaged }
                try Task.checkCancellation()
                try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
            }
            done += size
            progress(Double(done) / Double(total))
        }
        try Task.checkCancellation()
        try receipt.write(to: receiptURL(in: folder), options: .atomic)
    }

    private static func fetch(
        _ url: URL, session: URLSession, received: @escaping @Sendable (Int) -> Void
    ) async throws -> Data {
        for attempt in 1...3 {
            do {
                let (file, response) = try await session.download(from: url, delegate: Progress(received))
                defer { try? FileManager.default.removeItem(at: file) }
                if (response as? HTTPURLResponse)?.statusCode == 200 {
                    return try Data(contentsOf: file, options: .mappedIfSafe)
                }
            } catch {
                try Task.checkCancellation()
            }
            if attempt < 3 { try await Task.sleep(for: .seconds(attempt)) }
        }
        throw Problem.download
    }

    private final class Progress: NSObject, URLSessionDownloadDelegate {
        let received: @Sendable (Int) -> Void

        init(_ received: @escaping @Sendable (Int) -> Void) { self.received = received }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytes: Int64,
                        totalBytesWritten total: Int64, totalBytesExpectedToWrite: Int64) { received(Int(total)) }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}
