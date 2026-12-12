import CoreML
import Foundation

/// The Real-ESRGAN ×4 models shipped with the app.
public enum UpscaleModel: String, CaseIterable, Sendable {
    case anime, generalLow, generalMedium, generalHigh

    /// Base file name of the model (`<name>.mlpackage` / `<name>.mlmodelc`).
    public var fileName: String {
        switch self {
        case .anime: "AnimeV3"
        case .generalLow: "GeneralV3Low"
        case .generalMedium: "GeneralV3Medium"
        case .generalHigh: "GeneralV3High"
        }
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

/// Locates the compiled `.mlmodelc` for a model.
public enum ModelCatalog {
    /// Serialises dev-fallback compilation (tests load models in parallel).
    private static let compileLock = NSLock()

    /// Lookup order: app bundle `Resources/Models`, then `$IAU_MODELS_DIR`, then
    /// (development/tests) the repo's `Models/<Name>.mlpackage`, compiled once and
    /// cached in `$TMPDIR/IAUpscalingModels`.
    public static func url(for model: UpscaleModel) throws -> URL {
        let compiled = model.fileName + ".mlmodelc"
        var searched: [String] = []
        let fm = FileManager.default

        if let resources = Bundle.main.resourceURL {
            let url = resources.appending(path: "Models").appending(path: compiled)
            if fm.fileExists(atPath: url.path(percentEncoded: false)) { return url }
            searched.append(url.path(percentEncoded: false))
        }
        if let dir = ProcessInfo.processInfo.environment["IAU_MODELS_DIR"], !dir.isEmpty {
            let url = URL(filePath: dir, directoryHint: .isDirectory).appending(path: compiled)
            if fm.fileExists(atPath: url.path(percentEncoded: false)) { return url }
            searched.append(url.path(percentEncoded: false))
        }
        if let package = repoPackage(named: model.fileName + ".mlpackage") {
            return try compileCached(package: package, as: compiled)
        }
        searched.append("Models/\(model.fileName).mlpackage above \(#filePath)")
        throw ModelCatalogError.notFound(model: model.fileName, searched: searched)
    }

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

    private static func compileCached(package: URL, as compiled: String) throws -> URL {
        compileLock.lock()
        defer { compileLock.unlock() }
        let fm = FileManager.default
        let cacheDir = fm.temporaryDirectory.appending(path: "IAUpscalingModels", directoryHint: .isDirectory)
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
