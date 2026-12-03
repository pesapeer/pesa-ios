import XCTest
@testable import PesaCheckoutCore

final class DeviceIDTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("pesa-device-id-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testTheSameIdIsReadBackOnTheNextLaunch() throws {
        let first = try XCTUnwrap(DeviceID.load(in: directory))
        XCTAssertNotNil(UUID(uuidString: first))
        XCTAssertEqual(DeviceID.load(in: directory), first)
    }

    func testAFileThatIsNotAnIdIsReplaced() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "not an id".write(to: directory.appendingPathComponent("device-id"), atomically: true, encoding: .utf8)
        let id = try XCTUnwrap(DeviceID.load(in: directory))
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(DeviceID.load(in: directory), id)
    }

    func testAnIdThatCannotBeKeptIsNotSent() throws {
        try "a file where the directory should be".write(to: directory, atomically: true, encoding: .utf8)
        XCTAssertNil(DeviceID.load(in: directory))
    }

    func testNoDirectoryMeansNoId() {
        XCTAssertNil(DeviceID.load(in: nil))
    }
}
