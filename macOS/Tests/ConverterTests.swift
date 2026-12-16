import Foundation
import XCTest

final class ConverterTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testExactWUXLayout() throws {
        let block = Data(repeating: 0xA7, count: 32768)
        let second = Data(repeating: 0x54, count: 32768)
        try (block + second + block).write(to: url("a.wud"))
        let size = try Converter(source: url("a.wud"), destination: url("a.wux")).run()
        XCTAssertEqual(size, 98304)
        var expected = Data([
            0x57,0x55,0x58,0x30,0x2e,0xd0,0x99,0x10,
            0,0x80,0,0,0,0,0,0, 0,0x80,1,0,0,0,0,0,
            0,0,0,0,0,0,0,0, 0,0,0,0,1,0,0,0,0,0,0,0
        ])
        expected.count = 32768
        XCTAssertEqual(try Data(contentsOf: url("a.wux")), expected + block + second)
    }

    func testUnalignedRoundTrip() throws {
        let original = Data((0..<(1024 * 1024 + 51)).map { UInt8(truncatingIfNeeded: $0) })
        try original.write(to: url("Übung 01.wud"))
        var phases = [Update.Phase]()
        _ = try Converter(source: url("Übung 01.wud"), destination: url("b.wux")).run { phases.append($0.phase) }
        XCTAssertEqual(phases.last, .verify)
        _ = try Converter(source: url("b.wux"), destination: url("b.wud"), verify: false).run {
            XCTAssertEqual($0.phase, .decompress)
        }
        XCTAssertEqual(try Data(contentsOf: url("b.wud")), original)
        XCTAssertEqual(try Data(contentsOf: url("b.wux")).suffix(32768 - 51), Data(count: 32768 - 51))
    }

    func testNonstandardBlockSizeAndReordering() throws {
        var fixture = Data([0x57,0x55,0x58,0x30,0x2e,0xd0,0x99,0x10,0,1])
        fixture.count = 16
        fixture.append(contentsOf: [1,2])
        fixture.count = 32
        fixture.append(contentsOf: [1,0,0,0,0,0,0,0,1,0,0,0])
        fixture.count = 256
        fixture.append(Data(count: 256))
        fixture.append(Data(repeating: 5, count: 256))
        try fixture.write(to: url("c.wux"))
        _ = try Converter(source: url("c.wux"), destination: url("c.wud")).run()
        XCTAssertEqual(try Data(contentsOf: url("c.wud")), Data(repeating: 5, count: 256) + Data(count: 256) + Data([5]))
    }

    func testRejectsCorruptFiles() throws {
        var fixture = Data(WUX.header(length: 64000))
        fixture.count = 65536
        for offset in [0, 7, 11, 23, 24, 32, 36] {
            var bad = fixture
            bad[offset] = 0xff
            try bad.write(to: url("bad.wux"))
            XCTAssertThrowsError(try DiscImage(url("bad.wux")), "Offset \(offset)")
        }
        for size in [0, 31, 32, 65535] {
            try fixture.prefix(size).write(to: url("bad.wux"))
            XCTAssertThrowsError(try DiscImage(url("bad.wux")))
        }
    }

    func testNoOverwriteEvenDuringPublish() throws {
        let contents = Data(repeating: 4, count: 65536)
        try contents.write(to: url("d.wud"))
        let target = url("d.wux")
        let job = Converter(source: url("d.wud"), destination: target)
        XCTAssertThrowsError(try job.run { update in
            if update.phase == .verify && update.completed == 0 {
                do { try contents.write(to: target) } catch { XCTFail(error.localizedDescription) }
            }
        })
        XCTAssertThrowsError(try job.run())
        XCTAssertEqual(try Data(contentsOf: target), contents)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
    }

    func testCancellationCleansUp() async throws {
        try Data(count: 262144).write(to: url("e.wud"))
        let job = Converter(source: url("e.wud"), destination: url("e.wux"))
        let task = Task.detached {
            try job.run { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        do {
            _ = try await task.value
            XCTFail("Fehlender Abbruch")
        } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["e.wud"])
    }

    func testVerificationDetectsModifiedSource() throws {
        let original = url("f.wud")
        try Data(count: 65536).write(to: original)
        let handle = try FileHandle(forWritingTo: original)
        defer { try? handle.close() }
        XCTAssertThrowsError(try Converter(source: original, destination: url("f.wux")).run { update in
            if update.phase == .verify && update.completed == 0 {
                do { try handle.write(contentsOf: Data([1])) } catch { XCTFail(error.localizedDescription) }
            }
        })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["f.wud"])
    }

    func testNetworkPublishFileAndFolder() throws {
        let data = Data(repeating: 17, count: 65537)
        let temp = url(".file.part"), output = url("Spiel ’94 [JPN].wua")
        try data.write(to: temp)
        try DiskFile.publishWithReservation(temp, to: output)
        XCTAssertEqual(try Data(contentsOf: output), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))

        let staging = url(".folder.part"), destination = url("Spiel [Game]")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        try data.write(to: staging.appendingPathComponent("content.bin"))
        try DiskFile.publishWithReservation(staging, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("content.bin")), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    }

    func testNetworkPublishPreservesExistingNamesAndLinks() throws {
        let temp = url(".file.part"), output = url("game.wua"), link = url("alias.wua")
        try Data([1]).write(to: temp)
        try Data([2]).write(to: output)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: output)
        for target in [output, link] {
            XCTAssertThrowsError(try DiskFile.publishWithReservation(temp, to: target))
        }
        XCTAssertEqual(try Data(contentsOf: output), Data([2]))
        XCTAssertEqual(try Data(contentsOf: temp), Data([1]))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), output.path)
        let staging = url(".folder.part"), destination = url("existing")
        for directory in [staging, destination] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        XCTAssertThrowsError(try DiskFile.publishWithReservation(staging, to: destination))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    }

    func testNetworkPublishFailureOnlyRemovesEmptyReservation() throws {
        let staging = url(".folder.part")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        let child = staging.appendingPathComponent("reserved")
        // A directory cannot be moved into itself. Force rename to fail after mkdir.
        XCTAssertThrowsError(try DiskFile.publishWithReservation(staging, to: child))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
    }

    func testSectorBatchesAcrossRepeatsAndPartialReads() throws {
        let block = WUX.sectorSize
        var data = Data()
        let order = Array(0..<63) + [2, 63, 2, 2, 2] + Array(64..<137) + Array(repeating: 135, count: 70)
        for n in order { data.append(Data(repeating: UInt8(n), count: block)) }
        data.append(Data([12, 13, 14]))
        try data.write(to: url("test.wud"))
        _ = try Converter(source: url("test.wud"), destination: url("packed.wux")).run()
        let packed = try DiscImage(url("packed.wux"))
        XCTAssertEqual(packed.info.diskBytes, 139 * block)
        var slice = Data(count: data.count - 11)
        try slice.withUnsafeMutableBytes { try packed.read(into: $0, at: 11) }
        XCTAssertEqual(slice, data.dropFirst(11))
        _ = try Converter(source: url("packed.wux"), destination: url("restored.wud")).run()
        XCTAssertEqual(try Data(contentsOf: url("restored.wud")), data)
    }
}
