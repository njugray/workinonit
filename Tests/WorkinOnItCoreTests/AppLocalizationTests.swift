import XCTest
@testable import WorkinOnItCore

final class AppLocalizationTests: XCTestCase {
    func testResolveMatchesPreferredChineseAndEnglishVariants() {
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["zh-Hans-CN", "en-CN"]), .chinese)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["zh-Hans-SG"]), .chinese)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["zh-Hant-TW", "en-US"]), .chinese)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["zh_CN"]), .chinese)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["en-US", "zh-Hans-CN"]), .english)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["ja-JP", "zh-Hans-CN"]), .chinese)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["fr-FR", "de-DE"]), .english)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: []), .english)
    }

    func testLocalizedTextSelectsExpectedLanguage() {
        XCTAssertEqual(
            AppLocalization.text(zh: "调试", en: "Debug", language: .chinese),
            "调试"
        )
        XCTAssertEqual(
            AppLocalization.text(zh: "调试", en: "Debug", language: .english),
            "Debug"
        )
    }
}
