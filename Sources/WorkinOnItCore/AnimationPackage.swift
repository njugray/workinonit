import Foundation

public struct AnimationPackage: Sendable, Equatable {
    private struct Manifest: Decodable {
        struct PreviewDefaults: Decodable {
            let scenario: String?
        }

        let formatVersion: Int
        let id: String
        let name: String
        let apiVersion: Int?
        let supportsStatus: Bool?
        let supportsMultiDisplay: Bool?
        let description: String?
        let previewDefaults: PreviewDefaults?
    }

    public static let entry = "index.html"
    private static let manifestFile = "manifest.json"
    private static let validID = #"[a-z0-9]+([.-][a-z0-9]+)*"#

    public let id: String
    public let name: String
    public let directory: URL
    public let isBuiltIn: Bool
    public let apiVersion: Int
    public let supportsStatus: Bool
    public let supportsMultiDisplay: Bool
    public let packageDescription: String?
    public let previewScenario: String?

    public init(directory: URL, isBuiltIn: Bool = false) throws {
        let properties = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true else {
            throw AnimationPackageError.invalidDirectory
        }
        self.directory = directory.resolvingSymlinksInPath().standardizedFileURL
        self.isBuiltIn = isBuiltIn
        guard let manifestURL = Self.localFile([Self.manifestFile], in: self.directory),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
        else { throw AnimationPackageError.invalidManifest }
        guard manifest.formatVersion == 1 else { throw AnimationPackageError.unsupportedFormat }
        if let apiVersion = manifest.apiVersion, apiVersion < 1 {
            throw AnimationPackageError.invalidManifest
        }
        guard manifest.id.count <= 100,
              manifest.id.range(of: Self.validID, options: .regularExpression) == manifest.id.startIndex..<manifest.id.endIndex
        else { throw AnimationPackageError.invalidID }
        let name = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.rangeOfCharacter(from: .newlines) == nil else {
            throw AnimationPackageError.invalidManifest
        }
        guard Self.localFile([Self.entry], in: self.directory) != nil else {
            throw AnimationPackageError.missingEntry
        }
        self.id = manifest.id
        self.name = name
        self.apiVersion = manifest.apiVersion ?? 1
        self.supportsStatus = manifest.supportsStatus ?? false
        self.supportsMultiDisplay = manifest.supportsMultiDisplay ?? false
        let trimmedDescription = manifest.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.packageDescription = trimmedDescription?.isEmpty == true ? nil : trimmedDescription
        let trimmedScenario = manifest.previewDefaults?.scenario?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.previewScenario = trimmedScenario?.isEmpty == true ? nil : trimmedScenario
    }

    public func localFile(_ components: [String]) -> URL? {
        Self.localFile(components, in: directory)
    }

    private static func localFile(_ components: [String], in directory: URL) -> URL? {
        var candidate = directory
        for component in components {
            guard !component.isEmpty, component != ".", component != "..",
                  !component.contains("/"), !component.contains("\\"), !component.contains("\0")
            else { return nil }
            candidate.appendPathComponent(component)
        }
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        let boundary = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
        guard resolved.path.hasPrefix(boundary),
              let properties = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              properties.isRegularFile == true, properties.isSymbolicLink != true
        else { return nil }
        return resolved
    }
}

public struct AnimationLibrary {
    public static let defaultAnimationID = "app.saver.helios"
    private static let fallbackBuiltInIDs = [
        "app.saver.helios",
        "app.saver.topographic-pulse",
        "app.saver.chrono-atelier",
        "app.saver.ink-tide",
        "app.saver.orbits",
    ]
    private static let selectedKey = "selectedAnimationID"
    private static let legacySelectedKey = "选中的锁屏动画"
    private static let legacyBundleIdentifier = "local.njugray.animation-screen-saver"

    private let builtInDirectory: URL?
    private let installedDirectory: URL
    private let defaults: UserDefaults
    private let files = FileManager.default

    public static var defaultInstalledDirectory: URL {
        let directory = URL.applicationSupportDirectory
            .appendingPathComponent("workinonit/animations", isDirectory: true)
        let legacyDirectory = URL.applicationSupportDirectory
            .appendingPathComponent("动画屏保/动画", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path),
           FileManager.default.fileExists(atPath: legacyDirectory.path) {
            return legacyDirectory
        }
        return directory
    }

    public init(
        builtInDirectory: URL? = Bundle.main.resourceURL?.appendingPathComponent("BuiltInAnimations", isDirectory: true),
        installedDirectory: URL = AnimationLibrary.defaultInstalledDirectory,
        defaults: UserDefaults = .standard
    ) {
        self.builtInDirectory = builtInDirectory
        self.installedDirectory = installedDirectory
        self.defaults = defaults
    }

    public var packages: [AnimationPackage] {
        let builtIn = builtInPackages
        let builtInIDs = Set(builtIn.map(\.id))
        let installed = packages(in: installedDirectory, builtIn: false).filter {
            $0.directory.lastPathComponent == $0.id && !builtInIDs.contains($0.id)
        }
        return builtIn + installed
    }

    public var selected: AnimationPackage? {
        let available = packages
        let savedID = defaults.string(forKey: Self.selectedKey)
            ?? defaults.string(forKey: Self.legacySelectedKey)
            ?? (defaults === UserDefaults.standard
                ? UserDefaults(suiteName: Self.legacyBundleIdentifier)?.string(forKey: Self.legacySelectedKey)
                : nil)
        if let savedID, let matched = available.first(where: { $0.id == savedID }) {
            return matched
        }
        for preferredID in Self.fallbackBuiltInIDs {
            if let fallback = available.first(where: { $0.isBuiltIn && $0.id == preferredID }) {
                return fallback
            }
        }
        return available.first
    }

    public func select(_ package: AnimationPackage) {
        defaults.set(package.id, forKey: Self.selectedKey)
    }

    public func candidate(from directory: URL) throws -> AnimationPackage {
        let package = try AnimationPackage(directory: directory)
        guard !builtInPackages.contains(where: { $0.id == package.id }) else {
            throw AnimationPackageError.builtInID
        }
        return package
    }

    public func isInstalled(_ package: AnimationPackage) -> Bool {
        files.fileExists(atPath: installLocation(for: package).path)
    }

    @discardableResult
    public func install(_ package: AnimationPackage, replacing: Bool = false) throws -> AnimationPackage {
        let destination = installLocation(for: package)
        let installRoot = installedDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        guard package.directory != destination.resolvingSymlinksInPath().standardizedFileURL,
              installRoot != package.directory.path, !installRoot.hasPrefix(package.directory.path + "/")
        else {
            throw AnimationPackageError.overlappingDirectory
        }
        if isInstalled(package), !replacing { throw AnimationPackageError.alreadyInstalled }

        try rejectNonLocalFiles(in: package.directory)
        try files.createDirectory(at: installedDirectory, withIntermediateDirectories: true)
        let staging = installedDirectory.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: staging) }
        try files.copyItem(at: package.directory, to: staging)
        try rejectNonLocalFiles(in: staging)
        let stagedPackage = try candidate(from: staging)
        guard stagedPackage.id == package.id else { throw AnimationPackageError.changedDuringInstall }

        if replacing, isInstalled(package) {
            _ = try files.replaceItemAt(destination, withItemAt: staging)
        } else {
            try files.moveItem(at: staging, to: destination)
        }
        return try AnimationPackage(directory: destination)
    }

    private var builtInPackages: [AnimationPackage] {
        guard let builtInDirectory else { return [] }
        return packages(in: builtInDirectory, builtIn: true)
    }

    private func packages(in directory: URL, builtIn: Bool) -> [AnimationPackage] {
        let children = (try? files.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return children.compactMap { try? AnimationPackage(directory: $0, isBuiltIn: builtIn) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func installLocation(for package: AnimationPackage) -> URL {
        installedDirectory.appendingPathComponent(package.id, isDirectory: true)
    }

    private func rejectNonLocalFiles(in directory: URL) throws {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var enumerationError: (any Error)?
        guard let contents = files.enumerator(
            at: directory, includingPropertiesForKeys: keys, errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else { throw AnimationPackageError.invalidDirectory }
        for case let item as URL in contents {
            let properties = try item.resourceValues(forKeys: Set(keys))
            guard properties.isSymbolicLink != true,
                  properties.isDirectory == true || properties.isRegularFile == true
            else { throw AnimationPackageError.unsupportedFile }
        }
        if let enumerationError { throw enumerationError }
    }
}

public enum AnimationPackageError: LocalizedError, Equatable, Sendable {
    case invalidDirectory
    case invalidManifest
    case unsupportedFormat
    case invalidID
    case missingEntry
    case builtInID
    case overlappingDirectory
    case alreadyInstalled
    case unsupportedFile
    case changedDuringInstall

    public var errorDescription: String? {
        switch self {
        case .invalidDirectory:
            "Please choose an animation package folder."
        case .invalidManifest:
            "manifest.json is missing or invalid. Check the animation name, ID, and format version."
        case .unsupportedFormat:
            "This version of the app supports format version 1 animation packages."
        case .invalidID:
            "Animation IDs may only contain lowercase letters, digits, dots, and hyphens."
        case .missingEntry:
            "The animation package is missing a readable index.html file."
        case .builtInID:
            "This ID belongs to a built-in animation. Please choose a different ID in manifest.json."
        case .overlappingDirectory:
            "Please choose a standalone animation folder. You can copy it to your Desktop before installing."
        case .alreadyInstalled:
            "An animation with this ID is already installed."
        case .unsupportedFile:
            "Animation packages may only contain regular files and folders. Copy any linked files directly into the package."
        case .changedDuringInstall:
            "The animation package ID changed during installation. Please select the package again."
        }
    }
}
