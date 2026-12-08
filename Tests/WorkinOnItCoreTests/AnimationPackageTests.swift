import Foundation
import XCTest
@testable import WorkinOnItCore

final class AnimationPackageTests: XCTestCase {
    private var tempRoot: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("workinonit-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        suiteName = "workinonit.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    func testLoadsValidPackageAndResolvesLocalFilesOnly() throws {
        let dir = try makePackageDirectory(
            folder: "night-sky",
            manifest: #"{"formatVersion": 1, "id": "my-saver.night-sky", "name": "Night Sky"}"#,
            extraFiles: ["styles/main.css": "body { background: #000; }"]
        )

        let package = try AnimationPackage(directory: dir)
        XCTAssertEqual(package.id, "my-saver.night-sky")
        XCTAssertEqual(package.name, "Night Sky")
        XCTAssertFalse(package.isBuiltIn)
        XCTAssertEqual(package.apiVersion, 1)
        XCTAssertFalse(package.supportsStatus)
        XCTAssertFalse(package.supportsMultiDisplay)
        XCTAssertNil(package.previewScenario)
        XCTAssertNotNil(package.localFile(["index.html"]))
        XCTAssertNotNil(package.localFile(["styles", "main.css"]))
        XCTAssertNil(package.localFile(["..", "secret.txt"]))
        XCTAssertNil(package.localFile(["styles/main.css"]))
        XCTAssertNil(package.localFile(["missing.js"]))

        let extendedDir = try makePackageDirectory(
            folder: "extended",
            manifest: """
            {
              "formatVersion": 1,
              "id": "my-saver.desk",
              "name": "Agent Desk",
              "apiVersion": 1,
              "supportsStatus": true,
              "supportsMultiDisplay": true,
              "description": "Live multi-agent desk.",
              "previewDefaults": { "scenario": "working-multi" }
            }
            """
        )
        let extended = try AnimationPackage(directory: extendedDir)
        XCTAssertTrue(extended.supportsStatus)
        XCTAssertTrue(extended.supportsMultiDisplay)
        XCTAssertEqual(extended.packageDescription, "Live multi-agent desk.")
        XCTAssertEqual(extended.previewScenario, "working-multi")
    }

    func testRejectsInvalidManifestsAndIDs() throws {
        let unsupported = try makePackageDirectory(
            folder: "v2",
            manifest: #"{"formatVersion": 2, "id": "my.saver", "name": "V2"}"#
        )
        XCTAssertThrowsError(try AnimationPackage(directory: unsupported)) { error in
            XCTAssertEqual(error as? AnimationPackageError, .unsupportedFormat)
        }

        let invalidID = try makePackageDirectory(
            folder: "bad-id",
            manifest: #"{"formatVersion": 1, "id": "Bad_ID", "name": "Bad"}"#
        )
        XCTAssertThrowsError(try AnimationPackage(directory: invalidID)) { error in
            XCTAssertEqual(error as? AnimationPackageError, .invalidID)
        }

        let missingEntry = try makePackageDirectory(
            folder: "no-entry",
            manifest: #"{"formatVersion": 1, "id": "valid.id", "name": "No Entry"}"#,
            includeIndex: false
        )
        XCTAssertThrowsError(try AnimationPackage(directory: missingEntry)) { error in
            XCTAssertEqual(error as? AnimationPackageError, .missingEntry)
        }
    }

    func testInstallReplaceAndRejectSymlinks() throws {
        let builtInDir = tempRoot.appendingPathComponent("built-in", isDirectory: true)
        let installedDir = tempRoot.appendingPathComponent("installed", isDirectory: true)
        try FileManager.default.createDirectory(at: builtInDir, withIntermediateDirectories: true)

        _ = try makePackageDirectory(
            parent: builtInDir,
            folder: "orbits",
            manifest: #"{"formatVersion": 1, "id": "app.saver.orbits", "name": "Orbits"}"#
        )

        let library = AnimationLibrary(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            defaults: defaults
        )

        // Default selection falls back to built-in Orbits
        XCTAssertEqual(library.selected?.id, "app.saver.orbits")

        // Installing a valid custom package succeeds
        let source = try makePackageDirectory(
            folder: "custom-v1",
            manifest: #"{"formatVersion": 1, "id": "example.wave", "name": "Wave"}"#,
            indexHTML: "<h1>v1</h1>"
        )
        let candidate = try library.candidate(from: source)
        let installed = try library.install(candidate, replacing: false)
        XCTAssertEqual(installed.id, "example.wave")
        XCTAssertTrue(library.isInstalled(candidate))

        // Duplicate install without replacing fails
        XCTAssertThrowsError(try library.install(candidate, replacing: false)) { error in
            XCTAssertEqual(error as? AnimationPackageError, .alreadyInstalled)
        }

        // Replacing updates files
        let sourceV2 = try makePackageDirectory(
            folder: "custom-v2",
            manifest: #"{"formatVersion": 1, "id": "example.wave", "name": "Wave 2"}"#,
            indexHTML: "<h1>v2</h1>"
        )
        let candidateV2 = try library.candidate(from: sourceV2)
        let replaced = try library.install(candidateV2, replacing: true)
        XCTAssertEqual(replaced.name, "Wave 2")

        // Selection persists
        library.select(replaced)
        XCTAssertEqual(library.selected?.id, "example.wave")

        // Built-in ID collision is rejected
        let collision = try makePackageDirectory(
            folder: "collision",
            manifest: #"{"formatVersion": 1, "id": "app.saver.orbits", "name": "Fake Orbits"}"#
        )
        XCTAssertThrowsError(try library.candidate(from: collision)) { error in
            XCTAssertEqual(error as? AnimationPackageError, .builtInID)
        }

        // Package containing an external symlink is rejected
        let externalFile = tempRoot.appendingPathComponent("outside.txt")
        try "secret".write(to: externalFile, atomically: true, encoding: .utf8)
        let symlinkPkgDir = try makePackageDirectory(
            folder: "symlink-pkg",
            manifest: #"{"formatVersion": 1, "id": "example.symlink", "name": "Symlink"}"#
        )
        try FileManager.default.createSymbolicLink(
            at: symlinkPkgDir.appendingPathComponent("leak.txt"),
            withDestinationURL: externalFile
        )
        let symlinkCandidate = try library.candidate(from: symlinkPkgDir)
        XCTAssertThrowsError(try library.install(symlinkCandidate, replacing: false)) { error in
            XCTAssertEqual(error as? AnimationPackageError, .unsupportedFile)
        }
    }

    func testReadsLegacySelectedAnimationPreferenceKey() throws {
        let builtInDir = tempRoot.appendingPathComponent("built-in", isDirectory: true)
        let installedDir = tempRoot.appendingPathComponent("installed", isDirectory: true)
        try FileManager.default.createDirectory(at: builtInDir, withIntermediateDirectories: true)

        _ = try makePackageDirectory(
            parent: builtInDir,
            folder: "orbits",
            manifest: #"{"formatVersion": 1, "id": "app.saver.orbits", "name": "Orbits"}"#
        )
        _ = try makePackageDirectory(
            parent: installedDir,
            folder: "example.legacy",
            manifest: #"{"formatVersion": 1, "id": "example.legacy", "name": "Legacy"}"#
        )

        defaults.set("example.legacy", forKey: "选中的锁屏动画")
        let library = AnimationLibrary(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            defaults: defaults
        )
        XCTAssertEqual(library.selected?.id, "example.legacy")
    }

    func testBuiltInRepositoryPackagesAreValidAndDefaultToHelios() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let builtInDir = repoRoot.appendingPathComponent("Resources/BuiltInAnimations", isDirectory: true)
        let installedDir = tempRoot.appendingPathComponent("installed-check", isDirectory: true)

        let library = AnimationLibrary(
            builtInDirectory: builtInDir,
            installedDirectory: installedDir,
            defaults: defaults
        )
        let ids = Set(library.packages.map(\.id))
        XCTAssertEqual(
            ids,
            [
                "app.saver.helios",
                "app.saver.ink-tide",
                "app.saver.chrono-atelier",
                "app.saver.topographic-pulse",
                "app.saver.orbits",
            ]
        )
        XCTAssertEqual(library.selected?.id, "app.saver.helios")

        for id in ["app.saver.helios", "app.saver.ink-tide", "app.saver.chrono-atelier", "app.saver.topographic-pulse"] {
            let pkg = try XCTUnwrap(library.packages.first(where: { $0.id == id }))
            XCTAssertTrue(pkg.isBuiltIn)
            XCTAssertTrue(pkg.supportsStatus)
            XCTAssertTrue(pkg.supportsMultiDisplay)
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func makePackageDirectory(
        parent: URL? = nil,
        folder: String,
        manifest: String,
        indexHTML: String = "<!doctype html><html><body></body></html>",
        includeIndex: Bool = true,
        extraFiles: [String: String] = [:]
    ) throws -> URL {
        let base = parent ?? tempRoot!
        let dir = base.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try manifest.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        if includeIndex {
            try indexHTML.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        }
        for (relativePath, content) in extraFiles {
            let fileURL = dir.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        return dir
    }
}
