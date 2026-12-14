import Foundation
import XCTest

final class QueueTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    @MainActor private func settle(_ store: ConversionStore) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while store.preparing || store.busy {
            guard ContinuousClock.now < deadline else { throw ConversionError("Zeitüberschreitung") }
            XCTAssertLessThanOrEqual(store.entries.filter { $0.state == .running }.count, 1)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor func testMixedQueueAndAppendWhileRunning() async throws {
        let data = Data(repeating: 21, count: 65536)
        try data.write(to: url("A.wud"))
        _ = try Converter(source: url("A.wud"), destination: url("B.wux")).run()
        try data.write(to: url("C.WUD"))
        let store = ConversionStore()
        store.enqueue([url("B.wux"), url("A.wud"), url("B.wux")])
        try await settle(store)
        XCTAssertEqual(store.waitingCount, 2)
        store.start()
        XCTAssertEqual(store.activeIndex, 0)
        XCTAssertEqual(store.entries[1].state, .waiting)
        store.enqueue([url("C.WUD")])
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.map(\.lastPathComponent), ["B.wud", "A.wux", "C.wux"])
        XCTAssertEqual(try Data(contentsOf: url("B.wud")), data)
        XCTAssertEqual(try Data(contentsOf: url("A.wux")), try Data(contentsOf: url("C.wux")))
    }

    @MainActor func testSameNameInSharedFolder() async throws {
        let store = ConversionStore()
        let files = ["a", "b"].map { url($0).appendingPathComponent("Spiel.wud") }
        for (i, file) in files.enumerated() {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: UInt8(i), count: 32768).write(to: file)
        }
        try Data([8]).write(to: url("Spiel.wux"))
        store.enqueue(files)
        try await settle(store)
        store.setDirectory(folder)
        XCTAssertEqual(store.entries.compactMap { $0.destination?.lastPathComponent }, ["Spiel 2.wux", "Spiel 3.wux"])
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.count, 2)
        XCTAssertEqual(try Data(contentsOf: url("Spiel.wux")), Data([8]))
        XCTAssertNotEqual(try Data(contentsOf: url("Spiel 2.wux")), try Data(contentsOf: url("Spiel 3.wux")))
    }

    @MainActor func testBadInputAndWriteConflictDoNotBlockNextFile() async throws {
        let store = ConversionStore()
        try Data(count: 12).write(to: url("kaputt.wux"))
        try Data(count: 32768).write(to: url("erste.wud"))
        try Data(count: 32768).write(to: url("zweite.wud"))
        store.enqueue([url("kaputt.wux"), url("erste.wud"), url("zweite.wud")])
        try await settle(store)
        try Data([11]).write(to: url("erste.wux"))
        store.start()
        try await settle(store)
        XCTAssertEqual(store.failedCount, 2)
        XCTAssertEqual(store.outputs.map(\.lastPathComponent), ["zweite.wux"])
        XCTAssertEqual(try Data(contentsOf: url("erste.wux")), Data([11]))
    }

    @MainActor func testStopAndRestart() async throws {
        let store = ConversionStore()
        try Data(count: 8 * 1024 * 1024).write(to: url("groß.wud"))
        try Data(count: 32768).write(to: url("klein.wud"))
        store.enqueue([url("groß.wud"), url("klein.wud")])
        try await settle(store)
        store.start()
        store.cancel()
        try await settle(store)
        XCTAssertEqual(store.waitingCount, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("klein.wux").path))
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.count, 2)
        store.clear()
        XCTAssertTrue(store.entries.isEmpty)
    }
}

extension QueueTests {
    @MainActor func testFolderAndOverlappingDropsConvertNestedImagesOnce() async throws {
        let nested = url("Sammlung/Teil 2/Weitere")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let raw = url("Sammlung/Erstes.WuD")
        let compressed = nested.appendingPathComponent("Zweites.WUX")
        let data = Data(repeating: 22, count: 65536)
        try data.write(to: raw)
        _ = try Converter(source: raw, destination: compressed).run()
        try data.write(to: nested.appendingPathComponent("falsch.wux.txt"))
        try data.write(to: url("Sammlung/Info.txt"))
        let store = ConversionStore()
        store.enqueue([url("Sammlung"), raw, nested])
        store.enqueue([compressed, url("Sammlung/Teil 2")])
        try await settle(store)
        XCTAssertEqual(store.entries.map { $0.source.lastPathComponent }, ["Erstes.WuD", "Zweites.WUX"])
        XCTAssertEqual(store.waitingCount, 2)
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.count, 2)
        XCTAssertEqual(try Data(contentsOf: url("Sammlung/Erstes.wux")), try Data(contentsOf: compressed))
        XCTAssertEqual(try Data(contentsOf: nested.appendingPathComponent("Zweites.wud")), data)
    }

    @MainActor func testSymlinkLoopEmptyFolderAndSearchCancellation() async throws {
        let root = url("A")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: url("A/Schleife"), withDestinationURL: folder)
        try Data(count: 65536).write(to: url("Außen.wud"))
        let store = ConversionStore()
        store.enqueue([root])
        try await settle(store)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertNotNil(store.error)
        store.clear()
        store.enqueue([folder])
        store.stopSearch()
        store.enqueue([root])
        try await settle(store)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(store.scanning)
    }

    @MainActor func testFolderAppendedDuringConversionExcludesOwnOutput() async throws {
        let source = url("Eins.wud")
        try Data(count: 65536).write(to: source)
        try Data(count: 65536).write(to: url("Zwei.wud"))
        let store = ConversionStore()
        store.enqueue([source])
        try await settle(store)
        store.start()
        store.enqueue([folder])
        try await settle(store)
        XCTAssertEqual(store.outputs.map(\.lastPathComponent), ["Eins.wux", "Zwei.wux"])
        XCTAssertEqual(store.entries.count, 2)
    }

    @MainActor func testSeveralRootsAndMissingFolder() async throws {
        let roots = [url("B"), url("A")]
        for root in roots {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(count: 65536).write(to: root.appendingPathComponent("Abbild.wud"))
        }
        let store = ConversionStore()
        store.enqueue(roots + [url("Fehlt")])
        try await settle(store)
        XCTAssertEqual(store.waitingCount, 2)
        XCTAssertEqual(store.failedCount, 1)
        XCTAssertEqual(store.entries.prefix(2).map { $0.source.deletingLastPathComponent().lastPathComponent }, ["B", "A"])
        store.setDirectory(folder)
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.map(\.lastPathComponent), ["Abbild.wux", "Abbild.wux"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("A/Abbild.wux").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("B/Abbild.wux").path))
    }
}

extension QueueTests {
    private func mixedFolder() throws -> (wud: URL, wux: URL) {
        try FileManager.default.createDirectory(at: url("Archiv/Tief"), withIntermediateDirectories: true)
        let raw = url("Archiv/Roh.WuD")
        let packed = url("Archiv/Tief/Klein.WuX")
        try Data(repeating: 93, count: 65536).write(to: raw)
        _ = try Converter(source: raw, destination: packed).run()
        return (raw, packed)
    }

    @MainActor func testWUDOnlyThenSwitchToWUX() async throws {
        let pair = try mixedFolder()
        let store = ConversionStore()
        store.setFolderFilter(.wud)
        store.enqueue([url("Archiv")])
        try await settle(store)
        XCTAssertEqual(store.entries.map(\.source.lastPathComponent), ["Roh.WuD"])
        XCTAssertEqual(store.hiddenCount, 1)
        store.start()
        store.setFolderFilter(.wux)
        XCTAssertEqual(store.folderFilter, .wud)
        try await settle(store)
        XCTAssertEqual(store.outputs.map(\.lastPathComponent), ["Roh.wux"])
        XCTAssertEqual(try Data(contentsOf: url("Archiv/Roh.wux")), try Data(contentsOf: pair.wux))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("Archiv/Tief/Klein.wud").path))

        store.setFolderFilter(.wux)
        try await settle(store)
        XCTAssertEqual(store.waitingCount, 1)
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.map(\.lastPathComponent), ["Klein.wud"])
        XCTAssertEqual(try Data(contentsOf: url("Archiv/Tief/Klein.wud")), try Data(contentsOf: pair.wud))
        store.setFolderFilter(.both)
        XCTAssertEqual(store.outputs.count, 2)
        XCTAssertEqual(store.waitingCount, 0)
    }

    @MainActor func testChangeFilterAfterScanningAndChangeOutputFolder() async throws {
        _ = try mixedFolder()
        let store = ConversionStore()
        store.enqueue([url("Archiv")])
        try await settle(store)
        XCTAssertEqual(store.waitingCount, 2)
        store.setFolderFilter(.wud)
        store.setDirectory(folder)
        store.setFolderFilter(.wux)
        try await settle(store)
        XCTAssertEqual(store.entries.map(\.source.lastPathComponent), ["Klein.WuX"])
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.map(\.lastPathComponent), ["Klein.wud"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("Archiv/Tief/Klein.wud").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("Klein.wud").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("Roh.wux").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("Archiv/Roh.wux").path))
    }

    @MainActor func testExplicitFileOverridesFolderFilterWithoutDuplicates() async throws {
        let pair = try mixedFolder()
        let store = ConversionStore()
        store.setFolderFilter(.wud)
        store.enqueue([url("Archiv/Tief")])
        try await settle(store)
        XCTAssertEqual(store.hiddenCount, 1)
        XCTAssertTrue(store.entries.isEmpty)
        store.start()
        XCTAssertFalse(store.busy)
        store.enqueue([pair.wux])
        try await settle(store)
        XCTAssertEqual(store.waitingCount, 1)
        XCTAssertEqual(store.hiddenCount, 0)
        store.clear()
        store.enqueue([url("Archiv"), pair.wux, pair.wux])
        try await settle(store)
        XCTAssertEqual(store.waitingCount, 2)
        store.setFolderFilter(.wux)
        XCTAssertEqual(store.entries.map(\.source.lastPathComponent), ["Klein.WuX"])
        store.setFolderFilter(.both)
        XCTAssertEqual(store.waitingCount, 2)
    }

    @MainActor func testFilteredBrokenFileIsNotOpened() async throws {
        try Data(count: 65536).write(to: url("Roh.wud"))
        try Data(count: 1).write(to: url("Kaputt.wux"))
        let store = ConversionStore()
        store.setFolderFilter(.wud)
        store.enqueue([folder])
        try await settle(store)
        XCTAssertEqual(store.failedCount, 0)
        XCTAssertEqual(store.waitingCount, 1)
        store.setFolderFilter(.both)
        try await settle(store)
        XCTAssertEqual(store.failedCount, 1)
        store.setFolderFilter(.wud)
        store.clear()
        store.setFolderFilter(.both)
        XCTAssertTrue(store.entries.isEmpty)
    }
}

extension QueueTests {
    @discardableResult private func directory(_ name: String) throws -> URL {
        let path = url(name)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }

    @MainActor func testMirrorIncludesEmptyDirectoriesAndPreservesCollisions() async throws {
        let pair = try mixedFolder()
        try directory("Archiv/Extras/Leer")
        try directory("Archiv/Extras/Abb. 1")
        try Data([5]).write(to: url("Archiv/Extras/Lies mich.txt"))
        let target = try directory("Ziel")
        let store = ConversionStore()
        store.enqueue([url("Archiv")])
        try await settle(store)
        store.setDirectory(target)
        XCTAssertEqual(store.entries.compactMap(\.destinationLabel), ["Archiv/Roh.wux", "Archiv/Tief/Klein.wud"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("Ziel/Archiv").path))
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.count, 2)
        XCTAssertEqual(try Data(contentsOf: url("Ziel/Archiv/Roh.wux")), try Data(contentsOf: pair.wux))
        XCTAssertEqual(try Data(contentsOf: url("Ziel/Archiv/Tief/Klein.wud")), try Data(contentsOf: pair.wud))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("Ziel/Archiv/Extras/Leer").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("Ziel/Archiv/Extras/Lies mich.txt").path))
        store.enqueue([url("Archiv")])
        try await settle(store)
        store.setDirectory(target)
        XCTAssertEqual(store.entries.compactMap(\.destinationLabel), ["Archiv/Roh 2.wux", "Archiv/Tief/Klein 2.wud"])
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.count, 2)
    }

    @MainActor func testSeparateBranchesSameFileNamesAndSingleFile() async throws {
        let target = try directory("Ausgabe")
        for (i, suffix) in ["A", "B/Übung 01"].enumerated() {
            let path = try directory("Sammlung/" + suffix)
            try Data(repeating: UInt8(i), count: 65536).write(to: path.appendingPathComponent("Titel.wud"))
        }
        try Data(count: 65536).write(to: url("Solo.wud"))
        let store = ConversionStore()
        store.enqueue([url("Sammlung/B"), url("Sammlung"), url("Solo.wud")])
        try await settle(store)
        store.setDirectory(target)
        store.setDirectory(nil)
        XCTAssertEqual(store.entries.compactMap(\.destinationLabel), ["Titel.wux", "Titel.wux", "Solo.wux"])
        store.setDirectory(target)
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.count, 3)
        XCTAssertNotEqual(try Data(contentsOf: url("Ausgabe/Sammlung/A/Titel.wux")),
                          try Data(contentsOf: url("Ausgabe/Sammlung/B/Übung 01/Titel.wux")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("Ausgabe/Solo.wux").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("Ausgabe/Titel.wux").path))
    }

    @MainActor func testExistingSymlinkCannotRedirectOutput() async throws {
        _ = try mixedFolder()
        try directory("Ziel/Archiv")
        let other = try directory("Fremd")
        try FileManager.default.createSymbolicLink(at: url("Ziel/Archiv/Tief"), withDestinationURL: other)
        let store = ConversionStore()
        store.enqueue([url("Archiv")])
        try await settle(store)
        store.setDirectory(url("Ziel"))
        store.start()
        try await settle(store)
        XCTAssertEqual(store.failedCount, 1)
        XCTAssertEqual(store.outputs.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url("Fremd/Klein.wud").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("Ziel/Archiv/Roh.wux").path))
    }

    @MainActor func testSameSourceAndTargetAndAddingFolderWhileRunning() async throws {
        let pair = try mixedFolder()
        let store = ConversionStore()
        store.enqueue([url("Archiv")])
        try await settle(store)
        store.setDirectory(url("Archiv"))
        XCTAssertEqual(store.entries.compactMap(\.destinationLabel), ["Roh.wux", "Tief/Klein.wud"])
        let target = try directory("Ausgabe")
        try directory("Später/Teil 1")
        try Data(count: 65536).write(to: url("Später/Teil 1/Test.wud"))
        store.setDirectory(target)
        store.start()
        store.enqueue([url("Später")])
        try await settle(store)
        XCTAssertEqual(store.outputs.count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("Ausgabe/Später/Teil 1/Test.wux").path))
        XCTAssertEqual(try Data(contentsOf: url("Ausgabe/Archiv/Tief/Klein.wud")), try Data(contentsOf: pair.wud))
    }
}
