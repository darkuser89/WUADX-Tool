import Foundation
import CryptoKit
import XCTest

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
