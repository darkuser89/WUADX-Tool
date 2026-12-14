import Foundation
import XCTest

final class LocalizationTests: XCTestCase {
    func testPreferenceOrderAndFallback() {
        XCTAssertEqual(AppLanguage.preferred(["fr-FR", "ro-RO", "de"]), .ro)
        XCTAssertEqual(AppLanguage.preferred(["de-AT", "en"]), .de)
        XCTAssertEqual(AppLanguage.preferred(["en-GB", "ro"]), .en)
        XCTAssertEqual(AppLanguage.preferred(["fr"]), .en)
    }

    func testAllTranslationsAndArguments() throws {
        var tables = [AppLanguage: [String: String]]()
        for choice in [AppLanguage.de, .en, .ro] {
            let url = try XCTUnwrap(AppLanguage.resources[choice]?.url(forResource: "Localizable", withExtension: "strings"))
            let data = try Data(contentsOf: url)
            tables[choice] = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
        }
        let source = try XCTUnwrap(tables[.de])
        XCTAssertGreaterThan(source.count, 130)
        for table in tables.values {
            XCTAssertEqual(Set(table.keys), Set(source.keys))
            for (key, value) in table {
                XCTAssertFalse(value.isEmpty)
                XCTAssertEqual(value.components(separatedBy: "%@").count, key.components(separatedBy: "%@").count, key)
            }
        }
        XCTAssertEqual(AppLanguage.ro.text("WUA entpacken"), "Extrage WUA")
        XCTAssertEqual(AppLanguage.en.text("WUA erstellen"), "Create WUA")
        XCTAssertEqual(AppLanguage.de.text("Nur WUD"), "Nur WUD")
        XCTAssertEqual(AppLanguage.ro.text("Datei %@ von %@ · %@", values: ["2", "3", "100% %@"]), "Fișierul 2 din 3 · 100% %@")
    }
}
