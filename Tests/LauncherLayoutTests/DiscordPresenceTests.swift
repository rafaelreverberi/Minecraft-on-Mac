import Darwin
import Foundation
import LauncherCore
import XCTest
@testable import MinecraftMacLauncher

final class DiscordPresenceTests: XCTestCase {
    func testEachGameUsesItsProjectApplicationID() {
        XCTAssertEqual(DiscordPresence(game: .dungeons2, started: .distantPast).applicationID, "1581674562876342452")
        XCTAssertEqual(DiscordPresence(game: .bedrock, started: .distantPast).applicationID, "1581675334951108638")
    }

    func testLocalDiscordFramesPublishGameDetailsAndClearActivity() throws {
        var descriptors = [Int32](repeating: -1, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors), 0)
        guard descriptors.allSatisfy({ $0 >= 0 }) else { return }
        let sender = DiscordSocket(descriptors[0])
        let receiver = DiscordSocket(descriptors[1])
        let id = DiscordPresence.applicationID(for: .dungeons2)
        XCTAssertTrue(sender.send(opcode: 0, object: ["v": 1, "client_id": id]))
        let handshake = try XCTUnwrap(receiver.receive())
        XCTAssertEqual(handshake.opcode, 0)
        XCTAssertEqual(try object(handshake.body)["client_id"] as? String, id)
        XCTAssertTrue(receiver.send(opcode: 1, object: ["evt": "READY"]))
        XCTAssertTrue(sender.waitForEvent("READY"))

        for game in GameDefinition.allCases {
            let presence = DiscordPresence(game: game, started: Date(timeIntervalSince1970: 1_800_000_000))
            let nonce = try XCTUnwrap(sender.activity(presence.activity))
            let frame = try XCTUnwrap(receiver.receive())
            let request = try object(frame.body)
            XCTAssertEqual(request["cmd"] as? String, "SET_ACTIVITY")
            XCTAssertEqual(request["nonce"] as? String, nonce)
            let args = try XCTUnwrap(request["args"] as? [String: Any])
            let activity = try XCTUnwrap(args["activity"] as? [String: Any])
            XCTAssertEqual(activity["type"] as? Int, 0)
            XCTAssertEqual(activity["details"] as? String, "on Mac")
            let assets = try XCTUnwrap(activity["assets"] as? [String: String])
            XCTAssertEqual(assets["large_image"], DiscordPresence.coverURL(for: game))
            XCTAssertEqual(assets["small_image"], "launcher")
            let button = try XCTUnwrap((activity["buttons"] as? [[String: String]])?.first)
            XCTAssertEqual(button["label"], DiscordPresence.button(for: game))
            XCTAssertEqual(button["url"], DiscordPresence.downloads.absoluteString)
            XCTAssertTrue(receiver.send(opcode: 1, object: ["cmd": "SET_ACTIVITY", "nonce": nonce]))
            XCTAssertTrue(sender.waitForActivity(nonce))
        }

        XCTAssertNotNil(sender.activity(nil))
        let clear = try object(XCTUnwrap(receiver.receive()).body)
        XCTAssertTrue((clear["args"] as? [String: Any])?["activity"] is NSNull)
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
