import Foundation
import CryptoKit
import XCTest
import os

final class WUATests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult private func title(_ name: String, _ kind: WiiTitle.Kind, key: String = "10144000",
                                          version: UInt16 = 0, region: Int = 2, productCode: String = "") throws -> URL {
        let path = root.appendingPathComponent(name)
        for subdirectory in ["meta", "code", "content/part", "content/empty"] {
            try FileManager.default.createDirectory(at: path.appendingPathComponent(subdirectory),
                                                    withIntermediateDirectories: true)
        }
        let appID = kind.rawValue + key
        let metaID = kind == .update ? "00050000" + key : appID
        let xml = "<app><title_id>\(appID)</title_id><title_version>\(String(format: "%04X", version))</title_version></app>"
        let meta = "<menu><title_id>\(metaID)</title_id><product_code>\(productCode)</product_code><shortname_de>Test:Spiel</shortname_de><region>\(region)</region></menu>"
        try Data(xml.utf8).write(to: path.appendingPathComponent("code/app.xml"))
        try Data(meta.utf8).write(to: path.appendingPathComponent("meta/meta.xml"))
        try Data(repeating: UInt8(version), count: 613987).write(to: path.appendingPathComponent("content/part/data.bin"))
        if kind == .game { try Data([1, 2, 3]).write(to: path.appendingPathComponent("code/test.rpx")) }
        return path
    }

    private func tga(width: UInt8) -> Data {
        var header = [UInt8](repeating: 0, count: 18)
        header[2] = 2
        header[12] = width
        header[14] = width
        header[16] = 32
        header[17] = 8
        return Data(header) + Data(repeating: 255, count: Int(width) * Int(width) * 4)
    }

    @MainActor func testGameIconPrefersBaseThenMatchingUpdateOnly() async throws {
        let base = try title("base", .game).appendingPathComponent("meta/iconTex.tga")
        let update = try title("update", .update).appendingPathComponent("meta/iconTex.tga")
        let dlc = try title("dlc", .dlc).appendingPathComponent("meta/iconTex.tga")
        let plan = try XCTUnwrap(WUACatalog.discover([root]).grouped().plans.first)
        let loader = GameArtworkLoader()
        let artwork = GameArtwork(plan)
        try tga(width: 64).write(to: dlc)
        let missing = await loader.image(for: artwork)
        XCTAssertNil(missing)
        try tga(width: 32).write(to: update)
        try tga(width: 128).write(to: base)
        let preferred = await loader.image(for: artwork)
        XCTAssertEqual(preferred?.width, 128)
        try Data(repeating: 0, count: 40).write(to: base)
        let fallback = await loader.image(for: artwork)
        XCTAssertEqual(fallback?.width, 32)
    }

    @MainActor func testDiscIconsUseMatchingNamesAndSkipLinks() async throws {
        let loader = GameArtworkLoader()
        let icon = root.appendingPathComponent("Game.EU.tga")
        try tga(width: 200).write(to: icon)
        for ext in ["wud", "wux"] {
            let image = await loader.image(for: .disc(root.appendingPathComponent("Game.EU." + ext)))
            XCTAssertEqual(image?.width, 128)
        }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Other.tga"),
                                                   withDestinationURL: icon)
        let other = await loader.image(for: .disc(root.appendingPathComponent("Other.wud")))
        XCTAssertNil(other)
    }

    func testSameNameTwoRegionsAndHexVersion() throws {
        try title("a", .game)
        try title("b", .update, version: 16)
        try title("c", .dlc)
        try title("d", .game, key: "1014e100", region: 4)
        try title("e", .update, key: "1014e100", version: 16, region: 4)
        try title("f", .dlc, key: "1014e100", region: 4)
        let result = try WUACatalog.discover([root, root.appendingPathComponent("b")]).grouped()
        XCTAssertTrue(result.notes.isEmpty)
        XCTAssertEqual(result.plans.count, 2)
        XCTAssertEqual(result.plans.map { $0.game.regionName }, ["USA", "EUR"])
        for plan in result.plans {
            XCTAssertEqual(plan.titles.count, 3)
            XCTAssertEqual(plan.update?.version, 16)
            XCTAssertEqual(Set(plan.titles.map(\.family)).count, 1)
        }
    }

    func testOrphansMismatchingRegionAndVersionSelection() throws {
        try title("game", .game)
        try title("old", .update, version: 16)
        try title("new", .update, version: 32)
        try title("wrong", .dlc, region: 4)
        try title("orphan", .update, key: "12345678")
        let result = try WUACatalog.discover([root]).grouped()
        XCTAssertEqual(result.plans.count, 1)
        let plan = try XCTUnwrap(result.plans.first)
        XCTAssertNil(plan.dlc)
        XCTAssertEqual(plan.update?.version, 32)
        XCTAssertEqual(result.notes.count, 3)
    }

    func testJapaneseRunbowIncludesARNJDLCAndPreservesMetadata() throws {
        let key = "101dd700"
        try title("Runbow", .game, key: key, version: 1, region: 1, productCode: "WUP-P-ARNJ")
        try title("patch", .update, key: key, version: 49, region: 1, productCode: "WUP-P-ARNJ")
        let dlc = try title("extra", .dlc, key: key, version: 16, region: 4, productCode: "WUP-M-ARNJ")
        let grouped = try WUACatalog.discover([root]).grouped()
        XCTAssertEqual(grouped.notes, [])
        let plan = try XCTUnwrap(grouped.plans.first)
        XCTAssertEqual(plan.titles.map(\.version), [1, 49, 16])
        let target = plan.output(in: root)
        _ = try WUAEncoder(plan: plan, destination: target).run()
        let folder = try WUAExtractor(source: target, directory: root).run()
        let restored = try XCTUnwrap(WUACatalog.discover([folder]).grouped().plans.first)
        XCTAssertEqual(restored.titles.map(\.archiveRoot), plan.titles.map(\.archiveRoot))
        let extra = try XCTUnwrap(restored.dlc)
        XCTAssertEqual(extra.region, 4)
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: dlc.path, andPath: extra.folder.path))
    }

    func testRunbowExceptionRequiresBothIDsProductCodesAndRegions() throws {
        let key = "101dd700"
        try title("game", .game, key: key, region: 1, productCode: "WUP-P-ARNJ")
        try title("wrongDLC", .dlc, key: key, region: 4, productCode: "WUP-M-ARNP")
        try title("wrongMask", .dlc, key: key, region: 2, productCode: "WUP-M-ARNJ")
        try title("wrongUpdate", .update, key: key, region: 4, productCode: "WUP-M-ARNJ")
        try title("otherGame", .game, region: 1, productCode: "WUP-P-ARNJ")
        try title("otherDLC", .dlc, region: 4, productCode: "WUP-M-ARNJ")
        let grouped = try WUACatalog.discover([root]).grouped()
        XCTAssertEqual(grouped.plans.count, 2)
        XCTAssertTrue(grouped.plans.allSatisfy { $0.titles.count == 1 })
        XCTAssertEqual(grouped.notes.count, 2)
        let game = try title("wrongGameCode", .game, key: key, region: 1, productCode: "WUP-P-ARNP")
        let extra = try title("rightDLC", .dlc, key: key, region: 4, productCode: "WUP-M-ARNJ")
        let selection = try WUACatalog.discover([game, extra]).grouped()
        XCTAssertEqual(selection.notes.count, 1)
        XCTAssertNil(selection.plans.first?.dlc)
    }

    private func sampleArchive() throws -> URL {
        let game = try title("game", .game)
        try title("update", .update, version: 16)
        try title("dlc", .dlc)
        try tga(width: 128).write(to: game.appendingPathComponent("meta/iconTex.tga"))
        try Data().write(to: game.appendingPathComponent("content/empty.bin"))
        try Data([42]).write(to: game.appendingPathComponent("content/" + String(repeating: "n", count: 130)))
        let plan = try XCTUnwrap(WUACatalog.discover([root]).grouped().plans.first)
        let archive = root.appendingPathComponent("Test.wua")
        _ = try WUAEncoder(plan: plan, destination: archive).run()
        return archive
    }

    func testRestoreRoundTripAndCollision() throws {
        let archive = try sampleArchive()
        let original = try Data(contentsOf: archive)
        let preview = try WUAExtractor.preview(archive)
        XCTAssertEqual(Set(preview.titles), ["Spiel v0", "Update v16", "DLC v0"])
        XCTAssertEqual(preview.icon, tga(width: 128))
        let job = WUAExtractor(source: archive, directory: root)
        let first = try job.run()
        let second = try job.run()
        XCTAssertEqual(second.lastPathComponent, "Test 2")
        XCTAssertEqual(try Data(contentsOf: archive), original)
        let catalog = try WUACatalog.discover([first])
        XCTAssertEqual(catalog.titles.count, 3)
        XCTAssertTrue(catalog.problems.isEmpty)
        for item in catalog.titles {
            let name = item.kind == .game ? "game" : (item.kind == .update ? "update" : "dlc")
            XCTAssertTrue(FileManager.default.contentsEqual(atPath: root.appendingPathComponent(name).path,
                                                            andPath: item.folder.path))
        }
    }

    func testRestoreUsesFullGameTitleAndEachArchiveID() throws {
        let game = try title("base", .game)
        try title("update", .update, version: 16)
        try title("extra", .dlc)
        let meta = """
        <menu><region>2</region><shortname_en>ABC</shortname_en>
        <longname_de>Anderer Name</longname_de>
        <longname_en>Example: Explore the
        Dungeon Because I Don't Know!</longname_en></menu>
        """
        try Data(meta.utf8).write(to: game.appendingPathComponent("meta/meta.xml"))
        let plan = try XCTUnwrap(WUACatalog.discover([root]).grouped().plans.first)
        let archive = root.appendingPathComponent("ABC.wua")
        _ = try WUAEncoder(plan: plan, destination: archive).run()
        let output = try WUAExtractor(source: archive, directory: root).run()
        let name = "Example Explore the Dungeon Because I Dont Know"
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: output.path)), [
            "\(name) [Game] [0005000010144000]",
            "\(name) [Update] [0005000e10144000]",
            "\(name) [DLC] [0005000c10144000]"
        ])
        let newPlan = try XCTUnwrap(WUACatalog.discover([output]).grouped().plans.first)
        XCTAssertEqual(newPlan.titles.map(\.archiveRoot), plan.titles.map(\.archiveRoot))
    }

    func testRestoreNamesMissingMetadataAndMultipleVersions() throws {
        let folders = ["0005000E10144000_v16", "0005000e10144000_v32"]
        let archive = root.appendingPathComponent("Example Game [USA] [0005000010144000].wua")
        let names = try RestoredTitleFolders.components(roots: folders, archive: archive) { _ in nil }
        XCTAssertEqual(Set(names.values), [
            "Example Game [v16] [Update] [0005000e10144000]",
            "Example Game [v32] [Update] [0005000e10144000]"
        ])
    }

    func testRestoreFolderNameSafetyAndLength() throws {
        XCTAssertNil(RestoredTitleFolders.clean(".../..//?"))
        XCTAssertEqual(RestoredTitleFolders.clean("../Game: One/Two™!"), "Game One Two")
        let name = try XCTUnwrap(RestoredTitleFolders.clean(String(repeating: "遊", count: 200)))
        XCTAssertLessThanOrEqual(name.utf8.count, 200)
        XCTAssertFalse(name.isEmpty)
    }

    func testRestoreRejectsDamageAndUnsafePaths() throws {
        let archive = try sampleArchive()
        let job = WUAExtractor(source: archive, directory: root)
        let original = try Data(contentsOf: archive)
        var damaged = original
        damaged[0] ^= 1
        try damaged.write(to: archive)
        XCTAssertThrowsError(try job.run()) { XCTAssertTrue($0.localizedDescription.contains("SHA-256")) }
        var altered = original
        let index = try XCTUnwrap(altered.range(of: Data([4] + Array("part".utf8)), options: .backwards))
        altered.replaceSubrange(index, with: Data([4] + Array("../x".utf8)))
        let range = (original.count - 48)..<(original.count - 16)
        altered.resetBytes(in: range)
        let hash = SHA256.hash(data: altered)
        altered.replaceSubrange(range, with: Data(hash))
        try altered.write(to: archive)
        XCTAssertThrowsError(try job.run()) { XCTAssertEqual($0.localizedDescription, tr("Ungültiger Dateiname im Archiv.")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Test").path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".part") })
    }

    func testCancelledExtractionLeavesNoPartialFolder() async throws {
        let archive = try sampleArchive()
        let job = WUAExtractor(source: archive, directory: root, parallelWrites: true)
        let task = Task.detached {
            try job.run { status in
                if status.fraction > 0.25 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await task.value; XCTFail("Fehlender Abbruch") } catch is CancellationError {}
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(Set(files), ["game", "update", "dlc", "Test.wua"])
    }

    @MainActor func testRestoreQueueNestedTargetAndContinueAfterDamage() async throws {
        let archive = try sampleArchive()
        let folder = root.appendingPathComponent("Quelle/Gruppe")
        let target = root.appendingPathComponent("Ziel")
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
        var damaged = try Data(contentsOf: archive)
        damaged[0] ^= 1
        try damaged.write(to: folder.appendingPathComponent("A.wua"))
        try manager.copyItem(at: archive, to: folder.appendingPathComponent("B.WUA"))
        let store = RestoreStore()
        store.directory = target
        store.scan([root.appendingPathComponent("Quelle"), folder])
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while store.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.entries.count, 2)
        store.start()
        while store.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.failures.count, 1)
        XCTAssertEqual(store.outputs.count, 1)
        XCTAssertEqual(store.outputs.values.first?.path, target.appendingPathComponent("Quelle/Gruppe/B").path)
        XCTAssertEqual(store.pending.count, 1)
    }

    func testArchiveContentsFooterAndOverwriteProtection() throws {
        try title("a", .game)
        try title("b", .update, version: 16)
        try title("c", .dlc)
        let plan = try XCTUnwrap(WUACatalog.discover([root]).grouped().plans.first)
        let target = plan.output(in: root)
        let encoder = WUAEncoder(plan: plan, destination: target)
        let count = try encoder.run()
        var data = try Data(contentsOf: target)
        XCTAssertEqual(count, data.count)
        let digest = data.subdata(in: (count - 48)..<(count - 16))
        data.resetBytes(in: (count - 48)..<(count - 16))
        XCTAssertEqual(Data(SHA256.hash(data: data)), digest)
        XCTAssertEqual(data.suffix(8), Data([0x61,0xbf,0x3a,0x01,0x16,0x9f,0x52,0xd6]))
        let reader = try XCTUnwrap(target.withUnsafeFileSystemRepresentation { wcOpen($0) })
        defer { wcClose(reader) }
        XCTAssertTrue(wcLookup(reader, "0005000010144000_v0/code/test.rpx", false, 3))
        XCTAssertTrue(wcLookup(reader, "0005000e10144000_v16/content/part/data.bin", false, 613987))
        XCTAssertTrue(wcLookup(reader, "0005000c10144000_v0/content/empty", true, 0))
        XCTAssertFalse(wcLookup(reader, "0005000c1014e100_v0", true, 0))
        XCTAssertThrowsError(try encoder.run())
        XCTAssertNotEqual(target, plan.output(in: root))
    }

    func testRefusesLinksAndInTreeOutput() throws {
        let game = try title("game", .game)
        let plan = try XCTUnwrap(WUACatalog.discover([root]).grouped().plans.first)
        let target = plan.output(in: game.appendingPathComponent("content"))
        XCTAssertThrowsError(try WUAEncoder(plan: plan, destination: target).run())
        try FileManager.default.createSymbolicLink(at: game.appendingPathComponent("content/link"), withDestinationURL: root)
        XCTAssertThrowsError(try WUAEncoder(plan: plan, destination: plan.output(in: root)).run())
    }

    func testCancelledWriteRemovesPartialArchive() async throws {
        try title("game", .game)
        let plan = try XCTUnwrap(WUACatalog.discover([root]).grouped().plans.first)
        let encoder = WUAEncoder(plan: plan, destination: plan.output(in: root))
        let job = Task.detached { try encoder.run { _ in withUnsafeCurrentTask { $0?.cancel() } } }
        do { _ = try await job.value; XCTFail("Fehlender Abbruch") } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["game"])
    }

    func testVerifiedArchiveMovesOnlyPackedTitles() throws {
        try title("game", .game)
        try title("update", .update, version: 16)
        try title("dlc", .dlc)
        let old = try title("older", .update, version: 1)
        let plan = try XCTUnwrap(WUACatalog.discover([root]).grouped().plans.first)
        let target = plan.output(in: root)
        let bin = root.appendingPathComponent("Bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let result = try SourceCleanupJob.run(.titles(plan.titles.map(\.folder)), action: .trash({ folder in
            XCTAssertEqual(try WUAExtractor.preview(target).titles.count, 3)
            try FileManager.default.moveItem(at: folder, to: bin.appendingPathComponent(folder.lastPathComponent))
        })) {
            let bytes = try WUAEncoder(plan: plan, destination: target).run()
            return (bytes, target)
        }
        XCTAssertEqual(result.report.moved, 3)
        XCTAssertTrue(result.report.warnings.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(try WUACatalog.discover([bin]).titles.count, 3)
    }

    func testCleanupKeepsWholeGroupWithUnarchivedFilesOrNestedOutput() throws {
        let game = try title("game", .game)
        let dlc = try title("dlc", .dlc)
        let extra = dlc.appendingPathComponent("saves.dat")
        try Data([7]).write(to: extra)
        let target = root.appendingPathComponent("out.wua")
        let reject: TrashAction = { _ in XCTFail("Unexpected cleanup") }
        let result = try SourceCleanupJob.run(.titles([game, dlc]), action: .trash(reject)) {
            try Data([9]).write(to: target)
            return (0, target)
        }
        XCTAssertEqual(result.report.warnings.count, 2)
        XCTAssertEqual(try Data(contentsOf: extra), Data([7]))
        let nested = try SourceCleanupJob.run(.titles([game]), action: .trash(reject)) {
            let output = game.appendingPathComponent("out.wua")
            try Data([9]).write(to: output)
            return (0, output)
        }
        XCTAssertEqual(nested.report.warnings.count, 1)
    }

    @MainActor func testRestoreMovesArchiveOnlyWhenExtracted() async throws {
        let archive = try sampleArchive()
        let moved = root.appendingPathComponent("moved")
        let store = RestoreStore()
        store.scan([archive])
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while store.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        store.cleanup.trash = { url in try FileManager.default.moveItem(at: url, to: moved) }
        store.cleanup.mode = .trash
        store.start()
        while store.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(store.cleanup.moved, 1)
        XCTAssertEqual(store.cleanup.mode, .keep)
        let output = try XCTUnwrap(store.outputs.values.first)
        XCTAssertEqual(try WUACatalog.discover([output]).titles.count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
    }

    @MainActor func testPermanentDeletionAfterPackAndRestore() async throws {
        let game = try title("game", .game)
        try title("update", .update, version: 16)
        try title("dlc", .dlc)
        let old = try title("old", .update, version: 1)
        try Data([1]).write(to: game.appendingPathComponent(".DS_Store"))
        let plan = try XCTUnwrap(WUACatalog.discover([root]).grouped().plans.first)
        let archive = plan.output(in: root)
        let folders = plan.titles.map(\.folder)
        let result = try SourceCleanupJob.run(.titles(folders), action: .delete(Set(folders))) {
            let bytes = try WUAEncoder(plan: plan, destination: archive).run()
            return (bytes, archive)
        }
        XCTAssertEqual(result.report.warnings, [])
        XCTAssertEqual(result.report.deleted, 3)
        for folder in folders { XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        let store = RestoreStore()
        store.scan([archive])
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while store.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        store.cleanup.trash = { _ in XCTFail("Unexpected use of Trash") }
        store.cleanup.confirmDeletion = { files in
            XCTAssertEqual(files.map(\.lastPathComponent), [archive.lastPathComponent])
            return true
        }
        store.cleanup.mode = .delete
        store.start()
        while store.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(store.cleanup.deleted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
        let output = try XCTUnwrap(store.outputs.values.first)
        XCTAssertEqual(try WUACatalog.discover([output]).titles.count, 3)
    }

    func testPermanentDeletionRejectsChangesAcrossWholeGame() throws {
        let game = try title("game", .game), dlc = try title("dlc", .dlc)
        let extra = dlc.appendingPathComponent("content/part/extra")
        let output = root.appendingPathComponent("out.wua")
        let result = try SourceCleanupJob.run(.titles([game, dlc]), action: .delete([game, dlc])) {
            try Data([42]).write(to: extra)
            try Data([1]).write(to: output)
            return (0, output)
        }
        XCTAssertEqual(result.report.deleted, 0)
        XCTAssertEqual(result.report.warnings.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: game.path))
        XCTAssertEqual(try Data(contentsOf: extra), Data([42]))
    }

    func testNetworkDeletionProgressForEntireGroup() throws {
        let game = try title("game", .game)
        let dlc = try title("dlc", .dlc)
        let out = root.appendingPathComponent("out.wua")
        for i in 0..<257 {
            try Data([0]).write(to: game.appendingPathComponent("content/part/Spiel #\(i) %.bin"))
        }
        let folders = [game, dlc]
        let count = folders.reduce(0) { $0 + 1 + FileManager.default.enumerator(atPath: $1.path)!.allObjects.count }
        var events = [CleanupProgress]()
        let result = try SourceCleanupJob.run(.titles(folders), action: .delete(Set(folders)),
                                              isRemote: { _ in true }, progress: { events.append($0) }) {
            XCTAssertTrue(events.isEmpty)
            try Data([42]).write(to: out)
            return (0, out)
        }
        XCTAssertEqual(result.report.deleted, 2)
        XCTAssertTrue(result.report.warnings.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["out.wua"])
        XCTAssertEqual(try Data(contentsOf: out), Data([42]))
        XCTAssertEqual(events.first?.phase, .checking)
        XCTAssertEqual(events.last?.phase, .deleting)
        for phase in [CleanupProgress.Phase.checking, .deleting] {
            let updates = events.filter { $0.phase == phase }
            XCTAssertTrue(updates.allSatisfy { $0.total == count })
            XCTAssertEqual(updates.first?.completed, 0)
            XCTAssertTrue(updates.contains { $0.completed == 1 })
            XCTAssertEqual(updates.last?.completed, count)
            XCTAssertEqual(updates.last?.fraction, 1)
            XCTAssertTrue(zip(updates, updates.dropFirst()).allSatisfy { $0.completed < $1.completed })
        }
    }

    func testCancelledSourceCheckLeavesAllOriginals() async throws {
        let game = try title("game", .game)
        let dlc = try title("dlc", .dlc)
        let out = root.appendingPathComponent("verified.wua")
        let job = Task.detached {
            try SourceCleanupJob.run(.titles([game, dlc]), action: .delete([game, dlc]),
                                     isRemote: { _ in true }, progress: { event in
                XCTAssertEqual(event.phase, .checking)
                if event.completed == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }) {
                try Data([1]).write(to: out)
                return (0, out)
            }
        }
        let result = try await job.value
        XCTAssertEqual(result.report.deleted, 0)
        XCTAssertEqual(result.report.warnings.count, 2)
        XCTAssertEqual(try Data(contentsOf: out), Data([1]))
        XCTAssertEqual(try WUACatalog.discover([root]).titles.count, 2)
    }

    func testTrashProgressCountsOnlySelectedRoots() throws {
        let game = try title("game", .game)
        let dlc = try title("dlc", .dlc)
        let out = root.appendingPathComponent("verified.wua")
        var updates = [CleanupProgress]()
        let result = try SourceCleanupJob.run(.titles([game, dlc]), action: .trash({ _ in }),
                                              progress: { updates.append($0) }) {
            try Data([1]).write(to: out)
            return (0, out)
        }
        XCTAssertEqual(result.report.moved, 2)
        let trash = updates.filter { $0.phase == .trash }
        XCTAssertEqual(trash.map(\.completed), [0, 1, 2])
        XCTAssertTrue(trash.allSatisfy { $0.total == 2 })
        XCTAssertFalse(updates.contains { $0.phase == .deleting })
    }

    func testCancellationDrainsOnlySubmittedNetworkDeletes() async throws {
        let game = root.appendingPathComponent("game")
        let folder = game.appendingPathComponent("content")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<64 { try Data([42]).write(to: folder.appendingPathComponent("file-\(i)")) }
        let out = root.appendingPathComponent("verified.wua")
        let job = Task.detached {
            let result = try SourceCleanupJob.run(.titles([game]), action: .delete([game]),
                                                  isRemote: { _ in true }, progress: { event in
                if event.phase == .deleting && event.completed == 1 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }) {
                try Data([1]).write(to: out)
                return (0, out)
            }
            let completed = 64 - (try FileManager.default.contentsOfDirectory(atPath: folder.path)).count
            return (result.report, completed)
        }
        let (report, completed) = try await job.value
        XCTAssertTrue((1...4).contains(completed))
        XCTAssertEqual(report.deleted, 0)
        XCTAssertEqual(report.warnings.count, 1)
        XCTAssertEqual(try Data(contentsOf: out), Data([1]))
    }

    func testNetworkDeletionRechecksFileAfterPreflight() throws {
        let game = try title("game", .game)
        let victim = game.appendingPathComponent("content/part/data.bin")
        let output = root.appendingPathComponent("verified.wua")
        let result = try SourceCleanupJob.run(.titles([game]), action: .delete([game]),
                                              isRemote: { _ in true }, progress: { event in
            if event.phase == .deleting && event.completed == 0 {
                do { try Data([2]).write(to: victim) } catch { XCTFail(error.localizedDescription) }
            }
        }) {
            try Data([1]).write(to: output)
            return (0, output)
        }
        XCTAssertEqual(result.report.deleted, 0)
        XCTAssertEqual(result.report.warnings.count, 1)
        XCTAssertEqual(try Data(contentsOf: victim), Data([2]))
        XCTAssertEqual(try Data(contentsOf: output), Data([1]))
    }

    func testNetworkArchiveRoundTripMatchesSerialOutput() throws {
        let game = try title("game", .game)
        let content = game.appendingPathComponent("content")
        for index in 0..<18 {
            try Data(repeating: UInt8(index), count: index * 65537)
                .write(to: content.appendingPathComponent("sample-\(index)"))
        }
        // Exercise the non-buffered path and several full native output buffers.
        var large = Data(count: 5 * 1024 * 1024 + 19)
        large.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        try large.write(to: content.appendingPathComponent("large.bin"))
        let plan = try XCTUnwrap(WUACatalog.discover([root, game]).grouped().plans.first)
        let normal = root.appendingPathComponent("serial.wua")
        let network = root.appendingPathComponent("network.wua")
        _ = try WUAEncoder(plan: plan, destination: normal, prefetchFiles: false).run()
        _ = try WUAEncoder(plan: plan, destination: network, prefetchFiles: true).run()
        XCTAssertEqual(try Data(contentsOf: normal), try Data(contentsOf: network))
        let output = try WUAExtractor(source: network, directory: root, parallelWrites: true).run()
        let restored = try XCTUnwrap(WUACatalog.discover([output]).titles.first)
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: game.path, andPath: restored.folder.path))
    }

    func testPrefetchedVerificationDetectsModifiedInput() throws {
        let game = try title("game", .game)
        let plan = try XCTUnwrap(WUACatalog.discover([game]).grouped().plans.first)
        let output = plan.output(in: root)
        let encoder = WUAEncoder(plan: plan, destination: output, prefetchFiles: true)
        var changed = false
        XCTAssertThrowsError(try encoder.run { status in
            if status.checking && !changed {
                changed = true
                do { try Data([4, 5, 6]).write(to: game.appendingPathComponent("code/test.rpx")) }
                catch { XCTFail(error.localizedDescription) }
            }
        })
        XCTAssertTrue(changed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["game"])
    }

    func testLostReaversNoticesWithNoContentRoundTrip() throws {
        let cases = [("101F0A00", 1), ("10204F00", 2), ("10204500", 4)]
        let fm = FileManager.default
        for (key, region) in cases {
            let folder = try title(key, .game, key: key, region: region)
            try fm.removeItem(at: folder.appendingPathComponent("content"))
        }
        let selection = try WUACatalog.discover([root]).grouped()
        XCTAssertEqual(selection.notes, [])
        XCTAssertEqual(selection.plans.count, 3)
        for plan in selection.plans {
            XCTAssertFalse(plan.game.hasContentFolder)
            let destination = plan.output(in: root)
            _ = try WUAEncoder(plan: plan, destination: destination, prefetchFiles: true).run()
            XCTAssertFalse(fm.fileExists(atPath: plan.game.folder.appendingPathComponent("content").path))
            let restored = try WUAExtractor(source: destination, directory: root).run()
            let extracted = try XCTUnwrap(WUACatalog.discover([restored]).titles.first)
            XCTAssertEqual(extracted.titleID, plan.game.titleID)
            XCTAssertTrue(extracted.hasContentFolder)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: extracted.folder.appendingPathComponent("content").path), [])
            for part in ["code", "meta"] {
                XCTAssertTrue(fm.contentsEqual(atPath: plan.game.folder.appendingPathComponent(part).path,
                                               andPath: extracted.folder.appendingPathComponent(part).path))
            }
        }
    }

    func testMissingContentExceptionUsesFullIDAndRejectsLinks() throws {
        let fm = FileManager.default
        let fake = try title("LOST REAVERS NOTICE", .game, key: "1018d900")
        let update = try title("update", .update, key: "101f0a00")
        let dlc = try title("dlc", .dlc, key: "10204500")
        for folder in [fake, update, dlc] {
            try fm.removeItem(at: folder.appendingPathComponent("content"))
            XCTAssertThrowsError(try WiiTitle(folder: folder))
        }
        let notice = try title("notice", .game, key: "10204f00")
        let content = notice.appendingPathComponent("content")
        try fm.removeItem(at: content)
        try fm.createSymbolicLink(at: content, withDestinationURL: root.appendingPathComponent("missing"))
        XCTAssertThrowsError(try WiiTitle(folder: notice))
        try fm.removeItem(at: content)
        try Data([1]).write(to: content)
        XCTAssertThrowsError(try WiiTitle(folder: notice))
    }

    func testNoticeKeepsExistingContentAndRejectsDisappearance() throws {
        let folder = try title("notice", .game, key: "101f0a00")
        let plan = try XCTUnwrap(WUACatalog.discover([folder]).grouped().plans.first)
        let destination = plan.output(in: root)
        _ = try WUAEncoder(plan: plan, destination: destination).run()
        let restored = try WUAExtractor(source: destination, directory: root).run()
        let extracted = try XCTUnwrap(WUACatalog.discover([restored]).titles.first)
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: folder.path, andPath: extracted.folder.path))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("content"))
        let second = plan.output(in: root)
        XCTAssertThrowsError(try WUAEncoder(plan: plan, destination: second).run())
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }
}

extension WUATests {
    // All files live in the per-test temporary directory. Replace only mount
    // detection and the clock. The encoder, verification and cleanup are real.
    private var simulatedNAS: NASRetry {
        let volume = NASRetry.Mount(path: root.path, device: 42, remote: true)
        return NASRetry(mounts: { [volume] }, pause: {})
    }

    func testNASReconnectReopensAndVerifiesGame() async throws {
        let game = try title("game", .game)
        let script = game.appendingPathComponent("content/part/introduction.spt")
        try Data([1, 2, 3]).write(to: script)
        let plan = try XCTUnwrap(WUACatalog.discover([root]).grouped().plans.first)
        let archive = plan.output(in: root)
        var calls = 0
        let result = try await SourceCleanupJob.runWithRetry(
            .titles([game]), destination: archive, action: .delete([game]), retry: simulatedNAS,
            waiting: { wait in
                if let wait {
                    XCTAssertEqual(wait.attempt, 1)
                    XCTAssertEqual(wait.delay, 5)
                    XCTAssertTrue(FileManager.default.fileExists(atPath: script.path))
                }
            }
        ) {
            calls += 1
            if calls == 1 { throw DiskFile.failure(script, EIO) }
            let bytes = try WUAEncoder(plan: plan, destination: archive).run()
            return (bytes, archive)
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(result.report.deleted, 1)
        XCTAssertTrue(result.report.warnings.isEmpty)
        XCTAssertEqual(try WUAExtractor.preview(archive).titles.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [archive.lastPathComponent])
    }

    func testNASRetriesAreBoundedForWrappedSMBError() async throws {
        let file = root.appendingPathComponent(".temporary.part")
        let stream = AsyncStream<Int>.makeStream()
        var calls = 0
        do {
            try await simulatedNAS.run(locations: [root], waiting: { wait in
                if let wait, wait.seconds == wait.delay { stream.continuation.yield(wait.delay) }
            }) { () throws -> Void in
                calls += 1
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [
                    NSFilePathErrorKey: file.path,
                    NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET))
                ])
            }
            XCTFail("Expected failure after the last attempt")
        } catch { XCTAssertEqual((error as NSError).code, NSFileWriteUnknownError) }
        stream.continuation.finish()
        var delays = [Int]()
        for await delay in stream.stream { delays.append(delay) }
        XCTAssertEqual(delays, [5, 15, 30])
        XCTAssertEqual(calls, 4)
    }

    func testNoRetryForPermanentOrLocalErrors() async throws {
        let local = root.deletingLastPathComponent().appendingPathComponent("local.wud")
        let errors = [DiskFile.failure(root, EACCES), DiskFile.failure(root, ENOSPC),
                      DiskFile.failure(root, EEXIST), DiskFile.failure(root, ENOENT),
                      DiskFile.failure(local, EIO), ConversionError("SHA-256")]
        for issue in errors {
            var calls = 0
            do {
                try await simulatedNAS.run(locations: [root, local], waiting: { _ in XCTFail("Unexpected wait") }) {
                    () throws -> Void in
                    calls += 1
                    throw issue
                }
                XCTFail("Expected failure")
            } catch { XCTAssertEqual(error.localizedDescription, issue.message) }
            XCTAssertEqual(calls, 1)
        }
    }

    func testRetryRefusesReplacedNetworkMount() async throws {
        let path = root.path
        let changed = OSAllocatedUnfairLock(initialState: false)
        let retry = NASRetry(mounts: {
            let device: Int32 = changed.withLock { $0 ? 2 : 1 }
            return [NASRetry.Mount(path: path, device: device, remote: true)]
        }, pause: {})
        var calls = 0
        do {
            try await retry.run(locations: [root], waiting: { _ in }) { () throws -> Void in
                calls += 1
                changed.withLock { $0 = true }
                throw DiskFile.failure(root, EIO)
            }
            XCTFail("Expected failure for replaced mount")
        } catch { XCTAssertEqual((error as? ConversionError)?.io?.code, EIO) }
        XCTAssertEqual(calls, 1)
    }

    func testLocalMountIsNotRetried() async throws {
        let mounts = NASRetry.Mount.current()
        XCTAssertTrue(mounts.contains { !$0.remote && $0.contains(root) })
        let retry = NASRetry(pause: {})
        var calls = 0
        do {
            try await retry.run(locations: [root], waiting: { _ in XCTFail("Unexpected NAS wait") }) {
                () throws -> Void in
                calls += 1
                throw DiskFile.failure(root, EIO)
            }
            XCTFail("Expected local failure")
        } catch { XCTAssertEqual((error as? ConversionError)?.io?.code, EIO) }
        XCTAssertEqual(calls, 1)
    }

    func testCancelNASWaitPreservesSource() async throws {
        let input = root.appendingPathComponent("input.wua")
        try Data([42]).write(to: input)
        var retry = simulatedNAS
        retry.pause = { withUnsafeCurrentTask { $0?.cancel() } }
        let job = Task.detached { [retry] in
            var calls = 0
            do {
                _ = try await SourceCleanupJob.runWithRetry(
                    .file(input), destination: input.deletingLastPathComponent(), action: .delete([input]),
                    retry: retry, waiting: { _ in }
                ) { () throws -> (Int, URL) in
                    calls += 1
                    throw DiskFile.failure(input, ETIMEDOUT)
                }
                XCTFail("Expected cancellation")
            } catch is CancellationError {}
            return calls
        }
        let calls = try await job.value
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(try Data(contentsOf: input), Data([42]))
    }

    func testChangedOriginalDuringRetryIsNeverDeleted() async throws {
        let input = root.appendingPathComponent("original.wud")
        let output = root.appendingPathComponent("verified.wux")
        try Data([0]).write(to: input)
        var calls = 0
        let result = try await SourceCleanupJob.runWithRetry(
            .file(input), destination: output, action: .delete([input]), retry: simulatedNAS,
            waiting: { _ in }
        ) {
            calls += 1
            if calls == 1 {
                try Data([1, 2]).write(to: input)
                throw DiskFile.failure(output, ESTALE)
            }
            try Data([1]).write(to: output)
            return (0, output)
        }
        XCTAssertEqual(result.report.deleted, 0)
        XCTAssertEqual(result.report.warnings.count, 1)
        XCTAssertEqual(try Data(contentsOf: input), Data([1, 2]))
    }

    func testCleanupIOFailureDoesNotRepeatConversion() async throws {
        let input = root.appendingPathComponent("original.wud")
        let output = root.appendingPathComponent("verified.wux")
        try Data([42]).write(to: input)
        var calls = 0
        let result = try await SourceCleanupJob.runWithRetry(
            .file(input), destination: output, action: .trash({ throw DiskFile.failure($0, EIO) }),
            retry: simulatedNAS, waiting: { _ in XCTFail("Unexpected retry") }
        ) {
            calls += 1
            try Data([1]).write(to: output)
            return (0, output)
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(result.report.warnings.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
    }
}

extension WUATests {
    @MainActor private func awaitIdle(_ busy: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while busy() {
            guard ContinuousClock.now < deadline else { throw ConversionError("Zeitüberschreitung") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor func testCancelledDeletionKeepsChoiceAndRepromptsForCurrentTitles() async throws {
        try title("first", .game, key: "10144000")
        try title("second", .game, key: "10145000")
        let pack = ArchiveStore(directory: root)
        pack.scan([root])
        try await awaitIdle { pack.busy }
        let first = try XCTUnwrap(pack.pending.first)
        let second = try XCTUnwrap(pack.pending.last)
        var prompts = [[URL]]()
        pack.cleanup.mode = .delete
        pack.cleanup.confirmDeletion = { paths in
            prompts.append(paths)
            return prompts.count == 2
        }
        pack.start()
        XCTAssertFalse(pack.busy)
        XCTAssertEqual(pack.cleanup.mode, .delete)
        XCTAssertTrue(pack.outputs.isEmpty)
        XCTAssertEqual(pack.cleanup.deleted, 0)
        pack.excluded.insert(second.id)
        pack.start()
        try await awaitIdle { pack.busy }
        XCTAssertEqual(prompts, [[first.game.folder, second.game.folder], [first.game.folder]])
        XCTAssertEqual(pack.cleanup.mode, .keep)
        XCTAssertEqual(pack.cleanup.deleted, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.game.folder.path))
        let archive = try XCTUnwrap(pack.outputs[first.id])

        let unpack = RestoreStore()
        unpack.scan([archive])
        try await awaitIdle { unpack.busy }
        unpack.cleanup.mode = .delete
        unpack.cleanup.confirmDeletion = { _ in false }
        unpack.start()
        XCTAssertFalse(unpack.busy)
        XCTAssertEqual(unpack.cleanup.mode, .delete)
        XCTAssertTrue(unpack.outputs.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
        unpack.cleanup.mode = .keep
        unpack.start()
        try await awaitIdle { unpack.busy }
        XCTAssertEqual(unpack.outputs.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
    }

    @MainActor func testStopAfterCurrentArchiveIncludesCleanupAndCanResume() async throws {
        try title("first", .game, key: "10144000")
        try title("update", .update, key: "10144000", version: 16)
        try title("second", .game, key: "10145000")
        let store = ArchiveStore(directory: root)
        store.scan([root])
        try await awaitIdle { store.busy }
        XCTAssertEqual(store.pending.count, 2)
        let first = try XCTUnwrap(store.pending.first)
        let second = try XCTUnwrap(store.pending.last)
        store.cleanup.mode = .delete
        store.cleanup.confirmDeletion = { _ in true }
        store.start()
        XCTAssertEqual(store.current, first.id)
        store.cancel()
        store.cancel()
        XCTAssertTrue(store.stopping)
        XCTAssertTrue(store.busy)
        try await awaitIdle { store.busy }
        XCTAssertFalse(store.stopping)
        XCTAssertTrue(store.failures.isEmpty)
        let archive = try XCTUnwrap(store.outputs[first.id])
        XCTAssertEqual(try WUAExtractor.preview(archive).titles.count, first.titles.count)
        XCTAssertEqual(store.cleanup.deleted, first.titles.count)
        XCTAssertEqual(store.pending.map(\.id), [second.id])
        for item in first.titles { XCTAssertFalse(FileManager.default.fileExists(atPath: item.folder.path)) }
        for item in second.titles { XCTAssertTrue(FileManager.default.fileExists(atPath: item.folder.path)) }
        store.start()
        try await awaitIdle { store.busy }
        XCTAssertEqual(store.outputs.count, 2)
        XCTAssertEqual(store.outputs[first.id], archive)
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.game.folder.path))
    }

    @MainActor func testStopAfterCurrentRestoreLeavesNextArchiveWaiting() async throws {
        let a = try sampleArchive()
        let b = root.appendingPathComponent("second.wua")
        try FileManager.default.copyItem(at: a, to: b)
        let store = RestoreStore()
        store.scan([a, b])
        try await awaitIdle { store.busy }
        XCTAssertEqual(store.pending.count, 2)
        let first = try XCTUnwrap(store.pending.first)
        let second = try XCTUnwrap(store.pending.last)
        store.start()
        store.cancel()
        XCTAssertTrue(store.stopping)
        try await awaitIdle { store.busy }
        XCTAssertFalse(store.stopping)
        XCTAssertTrue(store.failures.isEmpty)
        let output = try XCTUnwrap(store.outputs[first.source])
        XCTAssertFalse(try WUACatalog.discover([output]).titles.isEmpty)
        XCTAssertEqual(store.pending.map(\.source), [second.source])
        store.start()
        try await awaitIdle { store.busy }
        XCTAssertEqual(store.outputs.count, 2)
        XCTAssertEqual(store.outputs[first.source], output)
    }

    @MainActor func testFailedCurrentArchiveDoesNotStartNextAfterStop() async throws {
        try title("first", .game, key: "10144000")
        try title("second", .game, key: "10145000")
        let store = ArchiveStore(directory: root)
        store.scan([root])
        try await awaitIdle { store.busy }
        let first = try XCTUnwrap(store.pending.first)
        try FileManager.default.removeItem(at: first.game.folder.appendingPathComponent("code/app.xml"))
        store.start()
        store.cancel()
        try await awaitIdle { store.busy }
        XCTAssertNotNil(store.failures[first.id])
        XCTAssertEqual(store.failures.count, 1)
        XCTAssertTrue(store.outputs.isEmpty)
        XCTAssertEqual(store.pending.count, 2)
        XCTAssertFalse(store.stopping)
    }

    @MainActor func testCancelScanStillStopsImmediately() async throws {
        try title("game", .game)
        let store = ArchiveStore(directory: root)
        store.scan([root])
        store.cancel()
        try await awaitIdle { store.busy }
        XCTAssertTrue(store.plans.isEmpty)
        XCTAssertFalse(store.stopping)
        XCTAssertNil(store.error)
    }
}

extension WUATests {
    @MainActor func testPackAndRestoreSavedQueuesAndPublishReceipt() async throws {
        let game = try title("one", .game)
        try title("two", .game, key: "10145000")
        let path = root.appendingPathComponent("pack.json")
        let pack = ArchiveStore(directory: root)
        pack.attach(path)
        pack.scan([root])
        try await awaitIdle { pack.busy }
        pack.cleanup.protectedRoots.insert(game)
        pack.start()
        pack.cancel()
        try await awaitIdle { pack.busy }
        pack.batch.flush()
        let newPack = ArchiveStore()
        newPack.attach(path)
        XCTAssertTrue(newPack.batch.restored)
        XCTAssertTrue(newPack.cleanup.protectedRoots.contains(game))
        XCTAssertEqual(newPack.pending.count, 1)
        XCTAssertEqual(newPack.outputs.count, 1)
        newPack.start()
        try await awaitIdle { newPack.busy }
        newPack.batch.flush()
        XCTAssertEqual(newPack.outputs.count, 2)
        let file = root.appendingPathComponent("restore.json")
        let unpack = RestoreStore()
        unpack.attach(file)
        unpack.scan(Array(newPack.outputs.values))
        try await awaitIdle { unpack.busy }
        unpack.batch.flush()
        let item = try XCTUnwrap(unpack.entries.first)
        let output = root.appendingPathComponent("recovered")
        try QueueStorage(file).published(Receipt(key: item.source.absoluteString, output: output, bytes: 0, verified: true))
        let recovered = RestoreStore()
        recovered.attach(file)
        XCTAssertEqual(recovered.outputs[item.source], output)
        XCTAssertEqual(recovered.pending.count, 1)
        XCTAssertEqual(recovered.cleanup.mode, .keep)
        XCTAssertFalse(recovered.busy)
    }

    @MainActor func testStopFromPauseFinishesOnlyCurrentArchive() async throws {
        try title("first", .game)
        try title("second", .game, key: "10145000")
        let store = ArchiveStore(directory: root)
        store.scan([root])
        try await awaitIdle { store.busy }
        store.start()
        store.batch.togglePause()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(store.outputs.isEmpty)
        store.cancel()
        try await awaitIdle { store.busy }
        XCTAssertFalse(store.batch.paused)
        XCTAssertEqual(store.outputs.count, 1)
        XCTAssertEqual(store.pending.count, 1)
    }

    func testNASWaitsForOriginalShareAndResumes() async throws {
        let expected = NASRetry.Mount(path: root.path, device: 42, remote: true, share: "NAS/Share")
        let other = NASRetry.Mount(path: root.path, device: 22, remote: true, share: "other/Share")
        let monitor = ShareMonitor(required: [expected.path: expected.share], reachable: { _ in true })
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let tables: @Sendable () -> [NASRetry.Mount] = {
            calls.withLock { n in
                n += 1
                return n == 1 ? [] : n == 2 ? [other] : [expected]
            }
        }
        let notices = OSAllocatedUnfairLock(initialState: [String]())
        try await monitor.wait(mounts: tables, checkInterval: .milliseconds(1), waiting: { notice in
            notices.withLock { $0.append(notice?.offline ?? "online") }
        })
        XCTAssertEqual(notices.withLock { $0 }, [expected.path, expected.path, "online"])
        let policy = NASRetry(monitor: monitor, mounts: { [expected] })
        XCTAssertTrue(policy.eligibleForFinalPass(DiskFile.failure(root, EIO)))
        XCTAssertFalse(policy.eligibleForFinalPass(DiskFile.failure(root, EACCES)))
    }

    func testStopWhileOfflineReturnsWithoutStartingJob() async throws {
        let control = WorkControl()
        let monitor = ShareMonitor(required: [root.path: "NAS/Game"])
        do {
            try await WorkControl.$current.withValue(control) {
                try await monitor.wait(mounts: { [] }, checkInterval: .milliseconds(1),
                                       waiting: { _ in control.stopAfterCurrent() })
            }
            XCTFail("Expected stop")
        } catch is CancellationError {}
    }
}

extension WUATests {
    @MainActor func testRepairAndRetryOnlySelectedFailedArchive() async throws {
        try title("first", .game, key: "10144000")
        try title("second", .game, key: "10145000")
        let pack = ArchiveStore(directory: root)
        pack.scan([root])
        try await awaitIdle { pack.busy }
        let first = try XCTUnwrap(pack.pending.first)
        let xml = first.game.folder.appendingPathComponent("code/app.xml")
        let original = try Data(contentsOf: xml)
        try Data([0]).write(to: xml)
        pack.start()
        pack.cancel()
        try await awaitIdle { pack.busy }
        XCTAssertEqual(pack.failures.count, 1)
        try original.write(to: xml)
        pack.start(onlyFailed: true)
        try await awaitIdle { pack.busy }
        XCTAssertEqual(pack.outputs.count, 1)
        XCTAssertNotNil(pack.outputs[first.id])
        XCTAssertTrue(pack.failures.isEmpty)
        XCTAssertEqual(pack.pending.count, 1)
        XCTAssertFalse(pack.batch.issues.isEmpty)
    }
}
