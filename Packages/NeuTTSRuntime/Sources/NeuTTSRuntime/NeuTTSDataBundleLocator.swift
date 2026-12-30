import Darwin
import Foundation

#if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
import NeuTTS
#endif

/// 已验证存在的 NeuTTS 文本前端数据目录位置（包含 `zh_g2p.bin` 与 `base/acronyms.txt`）。
public struct NeuTTSDataBundleLocation: Equatable, Hashable, Sendable {
    public let dataDirectoryURL: URL
    public let zhG2PFileURL: URL
    public let acronymsFileURL: URL
    public let frameworkBundleURL: URL?

    public init(
        dataDirectoryURL: URL,
        zhG2PFileURL: URL,
        acronymsFileURL: URL,
        frameworkBundleURL: URL?
    ) {
        self.dataDirectoryURL = dataDirectoryURL
        self.zhG2PFileURL = zhG2PFileURL
        self.acronymsFileURL = acronymsFileURL
        self.frameworkBundleURL = frameworkBundleURL
    }

    public var dataDirectoryPath: String { dataDirectoryURL.path }
    public var zhG2PFilePath: String { zhG2PFileURL.path }
}

/// 跨 iOS 真机、iOS Simulator 与 macOS（含 `swift test`）可靠定位 `NeuTTS.framework` 内置 `neutts-data` 目录。
public enum NeuTTSDataBundleLocator: Sendable {
    public static let frameworkBundleIdentifier = "com.neuphonic.NeuTTS"
    public static let dataDirectoryName = "neutts-data"

    /// 查找并校验包含 `zh_g2p.bin` 与 `base/acronyms.txt` 的 `neutts-data` 目录。
    public static func locate(additionalSearchDirectories: [URL] = []) -> NeuTTSDataBundleLocation? {
        var candidateFrameworks: [URL] = []
        var candidateDataDirs: [URL] = []

        // 1. 优先通过已加载的 Framework Bundle Identifier 查找（iOS App / macOS App 标准路径）
        if let bundle = Bundle(identifier: frameworkBundleIdentifier) {
            candidateFrameworks.append(bundle.bundleURL)
            if let dataURL = bundle.url(forResource: dataDirectoryName, withExtension: nil) {
                candidateDataDirs.append(dataURL)
            }
        }

        // 2. 通过 dladdr 定位动态库真实文件路径（macOS `swift test` 与 `@rpath` 加载场景必中）
        if let fwURL = frameworkURLFromLoadedDylib() {
            candidateFrameworks.append(fwURL)
            if let bundle = Bundle(url: fwURL),
               let dataURL = bundle.url(forResource: dataDirectoryName, withExtension: nil) {
                candidateDataDirs.append(dataURL)
            }
        }

        // 3. 扫描进程内已注册的 Frameworks / Bundles 与主包 PrivateFrameworks
        for bundle in Bundle.allFrameworks + Bundle.allBundles {
            if bundle.bundleIdentifier == frameworkBundleIdentifier
                || bundle.bundleURL.lastPathComponent == "NeuTTS.framework" {
                candidateFrameworks.append(bundle.bundleURL)
                if let dataURL = bundle.url(forResource: dataDirectoryName, withExtension: nil) {
                    candidateDataDirs.append(dataURL)
                }
            }
        }
        if let privateFW = Bundle.main.privateFrameworksURL?.appendingPathComponent("NeuTTS.framework", isDirectory: true) {
            candidateFrameworks.append(privateFW)
        }

        // 4. 展开各候选 Framework 内部路径（兼容 macOS Versions/Current/Resources 与 iOS 扁平布局）
        for fwURL in deduplicatedURLs(candidateFrameworks) {
            let resolved = fwURL.resolvingSymlinksInPath()
            let subpaths = [
                resolved.appendingPathComponent("Versions/Current/Resources/\(dataDirectoryName)", isDirectory: true),
                resolved.appendingPathComponent("Versions/A/Resources/\(dataDirectoryName)", isDirectory: true),
                resolved.appendingPathComponent("Resources/\(dataDirectoryName)", isDirectory: true),
                resolved.appendingPathComponent(dataDirectoryName, isDirectory: true),
            ]
            for dir in subpaths {
                if let valid = validatedLocation(dataDir: dir, frameworkURL: resolved) {
                    return valid
                }
            }
        }

        // 5. 检查已收集的直接候选目录和调用方额外传入目录
        for dir in deduplicatedURLs(candidateDataDirs + additionalSearchDirectories) {
            if let valid = validatedLocation(dataDir: dir, frameworkURL: nil) {
                return valid
            }
            let nested = dir.appendingPathComponent(dataDirectoryName, isDirectory: true)
            if let valid = validatedLocation(dataDir: nested, frameworkURL: nil) {
                return valid
            }
        }

        return nil
    }

    public static func dataDirectoryPath() -> String? {
        locate()?.dataDirectoryPath
    }

    public static func zhG2PFileURL() -> URL? {
        locate()?.zhG2PFileURL
    }

    private static func validatedLocation(dataDir: URL, frameworkURL: URL?) -> NeuTTSDataBundleLocation? {
        let fm = FileManager.default
        let resolvedDir = dataDir.resolvingSymlinksInPath()
        let zhG2P = resolvedDir.appendingPathComponent("zh_g2p.bin")
        let acronyms = resolvedDir.appendingPathComponent("base/acronyms.txt")
        guard fm.fileExists(atPath: zhG2P.path), fm.fileExists(atPath: acronyms.path) else {
            return nil
        }
        return NeuTTSDataBundleLocation(
            dataDirectoryURL: resolvedDir,
            zhG2PFileURL: zhG2P,
            acronymsFileURL: acronyms,
            frameworkBundleURL: frameworkURL
        )
    }

    private static func frameworkURLFromLoadedDylib() -> URL? {
        #if canImport(NeuTTS) && !targetEnvironment(macCatalyst)
        let fn: @convention(c) () -> UnsafePointer<CChar>? = neutts_version
        let addr = unsafeBitCast(fn, to: UnsafeRawPointer.self)
        var info = Dl_info()
        guard dladdr(addr, &info) != 0, let cPath = info.dli_fname else {
            return nil
        }
        let binaryURL = URL(fileURLWithPath: String(cString: cPath)).resolvingSymlinksInPath()
        var cursor = binaryURL.deletingLastPathComponent()
        for _ in 0..<6 {
            if cursor.pathExtension == "framework" {
                return cursor
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return nil
        #else
        return nil
        #endif
    }

    private static func deduplicatedURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var out: [URL] = []
        for url in urls {
            let key = url.resolvingSymlinksInPath().path
            if seen.insert(key).inserted {
                out.append(url)
            }
        }
        return out
    }
}
