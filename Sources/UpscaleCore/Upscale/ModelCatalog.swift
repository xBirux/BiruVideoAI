import CoreML
import Foundation

/// The upscaling models shipped with the app, as the user picks them.
public enum UpscaleModel: String, CaseIterable, Sendable {
    /// Real-CUGAN conservative, native ×2 and ×4 ("Anime").
    case anime
    /// Real-ESRGAN AnimeVideo v3, ×4 ("Anime suave").
    case animeSoft
    /// Real-ESRGAN general v3, ×4, three denoise levels ("Vídeo real").
    case generalLow, generalMedium, generalHigh

    /// The Core ML file (`<name>.mlpackage` / `<name>.mlmodelc`) used for an
    /// output `scale` of 2 or 4, and that file's native scale. A ×4 file asked
    /// for ×2 is Lanczos-downscaled by `CoreMLUpscaler`.
    public func file(forScale scale: Int) -> (fileName: String, nativeScale: Int) {
        switch self {
        case .anime: scale == 2 ? ("AnimeCUGAN2x", 2) : ("AnimeCUGAN4x", 4)
        case .animeSoft: ("AnimeV3", 4)
        case .generalLow: ("GeneralV3Low", 4)
        case .generalMedium: ("GeneralV3Medium", 4)
        case .generalHigh: ("GeneralV3High", 4)
        }
    }

    /// Every distinct model file the app can load, in `allCases` order.
    public static var allModelFiles: [String] {
        var names: [String] = []
        for model in allCases {
            for scale in [2, 4] {
                let name = model.file(forScale: scale).fileName
                if !names.contains(name) { names.append(name) }
            }
        }
        return names
    }
}

public enum ModelCatalogError: Error, CustomStringConvertible {
    case notFound(model: String, searched: [String])

    public var description: String {
        switch self {
        case let .notFound(model, searched):
            "Core ML model \(model) not found. Searched: \(searched.joined(separator: ", "))"
        }
    }
}

/// Locates the compiled `.mlmodelc` for a model file.
public enum ModelCatalog {
    /// Serialises dev-fallback compilation (tests load models in parallel).
    private static let compileLock = NSLock()

    /// Lookup order: app bundle `Resources/Models`, then `$BIRU_MODELS_DIR`, then a
    /// checkout's `Models/<Name>.mlpackage` (see below), compiled once and cached in
    /// `$TMPDIR/BiruVideoAIModels`.
    public static func url(fileName: String) throws -> URL {
        let compiled = fileName + ".mlmodelc"
        var searched: [String] = []
        let fm = FileManager.default

        if let resources = Bundle.main.resourceURL {
            let url = resources.appending(path: "Models").appending(path: compiled)
            if fm.fileExists(atPath: url.path(percentEncoded: false)) { return url }
            searched.append(url.path(percentEncoded: false))
        }
        if let dir = ProcessInfo.processInfo.environment["BIRU_MODELS_DIR"], !dir.isEmpty {
            let url = URL(filePath: dir, directoryHint: .isDirectory).appending(path: compiled)
            if fm.fileExists(atPath: url.path(percentEncoded: false)) { return url }
            searched.append(url.path(percentEncoded: false))
        }
        // A checkout's `Models/`: from the working directory (`swift run upscale-bench`
        // in the repo, also in release builds), or in debug builds and tests from this
        // source file's location.
        let package = fileName + ".mlpackage"
        let workingCopy = URL(filePath: fm.currentDirectoryPath, directoryHint: .isDirectory)
            .appending(path: "Models").appending(path: package)
        if fm.fileExists(atPath: workingCopy.path(percentEncoded: false)) {
            return try compileCached(package: workingCopy, as: compiled)
        }
        searched.append(workingCopy.path(percentEncoded: false))
        #if DEBUG
        if let found = repoPackage(named: package) {
            return try compileCached(package: found, as: compiled)
        }
        searched.append("Models/\(package) above \(#filePath)")
        #endif
        throw ModelCatalogError.notFound(model: fileName, searched: searched)
    }

    #if DEBUG
    // Development and tests only: release builds must not embed this file's absolute
    // path (`#filePath`), which would leak the build machine's folders.

    /// Walks up from this source file looking for `Models/<name>`.
    private static func repoPackage(named name: String) -> URL? {
        var dir = URL(filePath: #filePath).deletingLastPathComponent()
        while dir.pathComponents.count > 1 {
            let candidate = dir.appending(path: "Models").appending(path: name)
            if FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
                return candidate
            }
            dir = dir.deletingLastPathComponent()
        }
        return nil
    }
    #endif

    private static func compileCached(package: URL, as compiled: String) throws -> URL {
        compileLock.lock()
        defer { compileLock.unlock() }
        let fm = FileManager.default
        let cacheDir = fm.temporaryDirectory.appending(path: "BiruVideoAIModels", directoryHint: .isDirectory)
        let cached = cacheDir.appending(path: compiled)
        if fm.fileExists(atPath: cached.path(percentEncoded: false)) { return cached }
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let temp = try MLModel.compileModel(at: package)
        do {
            try fm.moveItem(at: temp, to: cached)
        } catch where fm.fileExists(atPath: cached.path(percentEncoded: false)) {
            // Another process cached it first; use theirs.
            try? fm.removeItem(at: temp)
        }
        return cached
    }
}
