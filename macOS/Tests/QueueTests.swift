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
        XCTAssertTrue(store.stopping)
        XCTAssertTrue(store.busy)
        try await settle(store)
        XCTAssertFalse(store.stopping)
        XCTAssertEqual(store.waitingCount, 1)
        XCTAssertEqual(store.outputs.map(\.lastPathComponent), ["groß.wux"])
        XCTAssertEqual(store.failedCount, 0)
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

    @MainActor func testDirectLinkDoesNotTrashItsTarget() async throws {
        let store = ConversionStore()
        let input = url("source.wud"), link = url("link.wud")
        try Data(count: 65536).write(to: input)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: input)
        store.enqueue([link])
        try await settle(store)
        store.cleanup.trash = { _ in XCTFail("Link target must be preserved") }
        store.cleanup.mode = .trash
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.count, 1)
        XCTAssertEqual(store.cleanup.warnings.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
    }

    @MainActor func testCleanupRequiresVerificationAndResetsBetweenRuns() async throws {
        let store = ConversionStore()
        let input = url("a.wud")
        try Data(count: 65536).write(to: input)
        store.enqueue([input])
        try await settle(store)
        XCTAssertEqual(store.cleanup.mode, .keep)
        store.cleanup.trash = { _ in XCTFail("Unverified cleanup") }
        store.cleanup.mode = .trash
        store.verify = false
        XCTAssertEqual(store.cleanup.mode, .keep)
        store.cleanup.mode = .trash
        store.start()
        try await settle(store)
        XCTAssertEqual(store.cleanup.mode, .keep)
        XCTAssertEqual(store.outputs.count, 1)
        XCTAssertEqual(store.cleanup.moved, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
    }

    @MainActor func testCleanupOnlyAfterSuccessForInitialQueue() async throws {
        let store = ConversionStore()
        let first = url("a.wud"), second = url("b.wud"), late = url("c.wud")
        let moved = url("moved"), output = url("a.wux")
        for file in [first, second, late] { try Data(count: 65536).write(to: file) }
        store.enqueue([first, second])
        try await settle(store)
        try Data([1]).write(to: url("b.wux"))
        store.cleanup.trash = { source in
            XCTAssertEqual(source.lastPathComponent, first.lastPathComponent)
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
            try FileManager.default.moveItem(at: source, to: moved)
        }
        store.cleanup.mode = .trash
        store.start()
        store.enqueue([late])
        try await settle(store)
        XCTAssertEqual(store.cleanup.mode, .keep)
        XCTAssertEqual(store.cleanup.moved, 1)
        XCTAssertEqual(store.failedCount, 1)
        XCTAssertEqual(store.outputs.count, 2)
        for file in [moved, second, late] { XCTAssertTrue(FileManager.default.fileExists(atPath: file.path)) }
    }

    @MainActor func testTrashFailureRetainsSourceAndCompletedOutput() async throws {
        let store = ConversionStore()
        let original = url("game.wud")
        try Data(count: 65536).write(to: original)
        store.enqueue([original])
        try await settle(store)
        store.cleanup.mode = .trash
        store.cleanup.trash = { _ in throw CocoaError(.fileWriteNoPermission) }
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.count, 1)
        XCTAssertEqual(store.failedCount, 0)
        XCTAssertEqual(store.cleanup.warnings.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    func testCleanupRejectsReplacementAndMissingOutput() throws {
        let original = url("game.wud"), output = url("game.wux")
        try Data(count: 64).write(to: original)
        let reject: TrashAction = { _ in XCTFail("Unexpected cleanup") }
        let missing = try SourceCleanupJob.run(.file(original), action: .trash(reject)) { (0, output) }
        XCTAssertEqual(missing.report.warnings.count, 1)
        let replaced = try SourceCleanupJob.run(.file(original), action: .trash(reject)) {
            try Data(count: 64).write(to: original, options: .atomic)
            try Data(count: 32).write(to: output)
            return (0, output)
        }
        XCTAssertEqual(replaced.report.warnings.count, 1)
    }

    func testCancelledCleanupKeepsOriginal() async throws {
        let source = url("source.wud"), target = url("target.wux")
        try Data(count: 64).write(to: source)
        let job = Task.detached {
            try SourceCleanupJob.run(.file(source), action: .trash({ _ in XCTFail("Cancelled cleanup") })) {
                try Data(count: 32).write(to: target)
                withUnsafeCurrentTask { $0?.cancel() }
                return (0, target)
            }
        }
        let result = try await job.value
        XCTAssertEqual(result.report.moved, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    @MainActor func testPermanentDeletionOnlyForConfirmedSuccessfulConversions() async throws {
        let store = ConversionStore()
        let input = url("a.wud"), failed = url("b.wud"), late = url("late.wud")
        for file in [input, failed, late] { try Data(count: 65536).write(to: file) }
        store.enqueue([input, failed])
        try await settle(store)
        try Data([1]).write(to: url("b.wux"))
        var prompts = 0
        store.cleanup.mode = .delete
        store.cleanup.trash = { _ in XCTFail("Unexpected use of Trash") }
        store.cleanup.confirmDeletion = { files in
            prompts += 1
            XCTAssertEqual(Set(files.map(\.lastPathComponent)), ["a.wud", "b.wud"])
            return true
        }
        store.start()
        store.enqueue([late])
        try await settle(store)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(store.cleanup.mode, .keep)
        XCTAssertEqual(store.cleanup.deleted, 1)
        XCTAssertEqual(store.cleanup.moved, 0)
        XCTAssertEqual(store.failedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("a.wux").path))
        for file in [failed, late] { XCTAssertTrue(FileManager.default.fileExists(atPath: file.path)) }
    }

    @MainActor func testCancelPermanentDeletionAndDisableVerification() async throws {
        let input = url("a.wud")
        try Data(count: 65536).write(to: input)
        let store = ConversionStore()
        store.enqueue([input])
        try await settle(store)
        store.cleanup.mode = .delete
        var prompts = 0
        store.cleanup.confirmDeletion = { _ in
            prompts += 1
            return false
        }
        for attempt in 1...2 {
            store.start()
            XCTAssertEqual(prompts, attempt)
            XCTAssertFalse(store.busy)
            XCTAssertEqual(store.waitingCount, 1)
            XCTAssertEqual(store.cleanup.mode, .delete)
            XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: url("a.wux").path))
        }
        store.verify = false
        XCTAssertEqual(store.cleanup.mode, .keep)
        store.cleanup.mode = .delete
        store.cleanup.confirmDeletion = { _ in XCTFail("Unverified cleanup"); return true }
        store.start()
        try await settle(store)
        XCTAssertEqual(store.outputs.count, 1)
        XCTAssertEqual(store.cleanup.deleted, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
    }

    func testDeletionRequiresConfirmedUnchangedSource() throws {
        let input = url("original.wux"), target = url("output.wud")
        try Data([1]).write(to: input)
        try Data([2]).write(to: target)
        let denied = try SourceCleanupJob.run(.file(input), action: .delete([])) { (0, target) }
        XCTAssertEqual(denied.report.warnings.count, 1)
        let changed = try SourceCleanupJob.run(.file(input), action: .delete([input])) {
            try Data([3]).write(to: input, options: .atomic)
            return (0, target)
        }
        XCTAssertEqual(changed.report.warnings.count, 1)
        XCTAssertEqual(try Data(contentsOf: input), Data([3]))
    }
}

extension QueueTests {
    @MainActor func testPersistentQueuePreservesDestinationAndSkipsFinishedJobs() async throws {
        let file = url("queue.json")
        let destination = url("dest")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        for name in ["a.wud", "b.wud"] { try Data(count: 65536).write(to: url(name)) }
        let store = ConversionStore()
        store.attach(file)
        store.enqueue([url("a.wud"), url("b.wud")])
        try await settle(store)
        store.setDirectory(destination)
        store.setFolderFilter(.wud)
        store.cleanup.mode = .delete
        store.cleanup.confirmDeletion = { _ in true }
        store.start()
        store.cancel()
        try await settle(store)
        store.batch.flush()
        XCTAssertEqual(store.cleanup.deleted, 1)
        let recovered = ConversionStore()
        recovered.attach(file)
        XCTAssertTrue(recovered.batch.restored)
        XCTAssertFalse(recovered.busy)
        XCTAssertEqual(recovered.cleanup.mode, .keep)
        XCTAssertEqual(recovered.folderFilter, .wud)
        XCTAssertEqual(recovered.directory?.path, destination.resolvingSymlinksInPath().path)
        XCTAssertEqual(recovered.outputs.count, 1)
        XCTAssertEqual(recovered.waitingCount, 1)
        recovered.start()
        try await settle(recovered)
        XCTAssertEqual(recovered.outputs.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("b.wud").path))
        recovered.clear()
        recovered.batch.flush()
        XCTAssertNil(try QueueStorage(file).load())
    }

    @MainActor func testPauseAndContinueWithoutRestartingOrSkipping() async throws {
        let store = ConversionStore()
        let input = url("pause.wud")
        try Data(count: 8 * 1024 * 1024).write(to: input)
        store.enqueue([input])
        try await settle(store)
        store.start()
        XCTAssertTrue(store.batch.preventingSleep)
        store.batch.togglePause()
        XCTAssertTrue(store.batch.paused)
        XCTAssertFalse(store.batch.preventingSleep)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(store.busy)
        XCTAssertTrue(store.outputs.isEmpty)
        store.batch.togglePause()
        XCTAssertTrue(store.batch.preventingSleep)
        try await settle(store)
        XCTAssertFalse(store.batch.preventingSleep)
        XCTAssertEqual(store.outputs.count, 1)
        XCTAssertEqual(store.batch.fraction, 1)
    }

    @MainActor func testLogExportAndRetryOnlyFailedDiscs() async throws {
        let store = ConversionStore()
        try Data(count: 0).write(to: url("fix.wud"))
        try Data(count: 65536).write(to: url("other.wud"))
        store.enqueue([url("fix.wud"), url("other.wud")])
        try await settle(store)
        XCTAssertEqual(store.failedCount, 1)
        try store.batch.export(to: url("errors.txt"))
        XCTAssertTrue(try String(contentsOf: url("errors.txt"), encoding: .utf8).contains(url("fix.wud").path))
        try Data(count: 65536).write(to: url("fix.wud"))
        store.retryFailed()
        try await settle(store)
        XCTAssertEqual(store.failedCount, 0)
        XCTAssertEqual(store.waitingCount, 1)
        XCTAssertEqual(store.outputs.map(\.lastPathComponent), ["fix.wux"])
    }

    @MainActor func testBatchRateProgressAndPauseAccounting() {
        let batch = Batch()
        batch.begin(4, locations: [])
        batch.update(fraction: 0, bytes: 0, phase: "read", at: 1)
        batch.update(fraction: 0.5, bytes: 15_000_000, phase: "read", at: 2)
        XCTAssertEqual(batch.speed, 15, accuracy: 0.01)
        XCTAssertEqual(batch.fraction, 0.125)
        batch.togglePause()
        batch.update(fraction: 1, bytes: 20_000_000, phase: "read", at: 3)
        XCTAssertEqual(batch.fraction, 0.125)
        batch.requestStop()
        XCTAssertFalse(batch.paused)
        batch.completed()
        XCTAssertEqual(batch.fraction, 0.25)
        batch.end()
        XCTAssertFalse(batch.preventingSleep)
    }

    func testAdaptiveLimitsBackOffAndRecover() {
        var window = AdaptiveWindow(maximum: 4, now: 0)
        for _ in 0..<16 { window.completed(now: 1) }
        XCTAssertEqual(window.limit, 3)
        for _ in 0..<16 { window.completed(now: 6) }
        XCTAssertEqual(window.limit, 2)
        for _ in 0..<16 { window.completed(now: 7) }
        XCTAssertEqual(window.limit, 3)
        var sizer = TransferSizer(network: true)
        for _ in 0..<10 { sizer.observe(seconds: 1) }
        XCTAssertEqual(sizer.size, 512 * 1024)
        for _ in 0..<10 { sizer.observe(seconds: 0.01) }
        XCTAssertEqual(sizer.size, 4 * 1024 * 1024)
    }
}

extension QueueTests {
    func testCrashRecoveryReplaysMultipleCompletionsAndResetsRunningEntry() throws {
        let storage = QueueStorage(url("batch.json"))
        var rows = ["a", "b", "c"].map { ConversionStore.Entry(source: url($0 + ".wud")) }
        for i in rows.indices { rows[i].state = .running }
        storage.save(QueueDocument(discs: rows), clearReceipt: true) { message in XCTFail(message) }
        for i in 0..<2 {
            try storage.published(Receipt(key: rows[i].id.uuidString, output: url("\(i).wux"),
                                          bytes: 42, verified: true))
        }
        let document = try XCTUnwrap(storage.load())
        XCTAssertEqual(document.discs.compactMap(\.output), [url("0.wux"), url("1.wux")])
        XCTAssertEqual(document.discs[2].state, .waiting)
        storage.save(document, clearReceipt: true) { message in XCTFail(message) }
        XCTAssertEqual(try storage.load()?.discs[1].state, .finished(bytes: 42, verified: true))
    }

    func testReceiptFailureKeepsVerifiedResultAndOriginal() async throws {
        let input = url("source.wud")
        let output = url("verified.wux")
        try Data([1]).write(to: input)
        let result = try await SourceCleanupJob.runWithRetry(
            .file(input), destination: output, action: .delete([input]), waiting: { _ in },
            published: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        ) {
            try Data([2]).write(to: output)
            return (42, output)
        }
        XCTAssertEqual(result.report.warnings.count, 1)
        XCTAssertEqual(result.report.deleted, 0)
        XCTAssertEqual(try Data(contentsOf: input), Data([1]))
        XCTAssertEqual(try Data(contentsOf: output), Data([2]))
    }
}
