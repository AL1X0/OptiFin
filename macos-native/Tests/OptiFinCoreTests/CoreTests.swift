import XCTest
@testable import OptiFinCore

final class ServerAddressTests: XCTestCase {
    func testCandidatesWithoutScheme() {
        let urls = ServerAddress.candidates("  jellyfin.maison/ ")
        XCTAssertEqual(urls.map(\.absoluteString), [
            "https://jellyfin.maison",
            "http://jellyfin.maison",
            "http://jellyfin.maison:8096",
        ])
    }

    func testExplicitPortSkipsDefault() {
        let urls = ServerAddress.candidates("192.168.1.20:8920")
        XCTAssertEqual(urls.count, 2)
        XCTAssertTrue(urls.allSatisfy { $0.port == 8920 })
    }

    func testUnsupportedSchemes() {
        XCTAssertTrue(ServerAddress.candidates("").isEmpty)
        XCTAssertTrue(ServerAddress.candidates("ftp://serveur").isEmpty)
    }

    func testVersions() {
        XCTAssertTrue(ServerAddress.isSupportedVersion("10.9.0"))
        XCTAssertTrue(ServerAddress.isSupportedVersion("10.10.7"))
        XCTAssertFalse(ServerAddress.isSupportedVersion("10.8.13"))
    }

    func testDiscoveryParse() {
        let data = Data(#"{"Address":"http://192.168.1.20:8096","Id":"abc","Name":"Maison"}"#.utf8)
        let server = ServerDiscovery.parse(data)
        XCTAssertEqual(server?.name, "Maison")
        XCTAssertEqual(server?.address.port, 8096)
        XCTAssertNil(ServerDiscovery.parse(Data("pas du json".utf8)))
    }
}

final class JSONTests: XCTestCase {
    func testImageTagsKeepTheirKeys() throws {
        let json = Data(#"{"Id":"m1","Name":"Film","ImageTags":{"Primary":"p","Logo":"l"},"BackdropImageTags":["b"]}"#.utf8)
        let prepared = try JellyfinJSON.camelize(json)
        let dto = try JellyfinJSON.decoder.decode(BaseItemDto.self, from: prepared)
        XCTAssertEqual(dto.imageTags?["Primary"], "p")
        XCTAssertEqual(dto.imageTags?["Logo"], "l")
        let item = MediaMapper.fromDto(dto)
        XCTAssertEqual(item.primary?.tag, "p")
        XCTAssertEqual(item.logo?.tag, "l")
    }

    func testAuthorizationHeader() {
        let identity = ClientIdentity(clientName: "OptiFin", deviceName: "Mac de Léa", deviceId: "dev-1", version: "1.0.0")
        let header = identity.authorizationHeader(token: "secret")
        XCTAssertTrue(header.contains("Token=\"secret\""))
        XCTAssertFalse(identity.authorizationHeader(token: nil).contains("Token"))
    }

    func testLogRedactsSecrets() {
        let text = AppLog.redact(#"Token="abc" api_key=123&x=1 "AccessToken":"zz""#)
        XCTAssertFalse(text.contains("abc"))
        XCTAssertFalse(text.contains("123"))
        XCTAssertFalse(text.contains("zz"))
    }
}

final class PlaybackTests: XCTestCase {
    func testCutDetection() {
        let film: TimeInterval = 7200
        XCTAssertTrue(PlaybackCut.isCut(position: 3600, duration: film))
        XCTAssertFalse(PlaybackCut.isCut(position: film - 30, duration: film))
        XCTAssertTrue(PlaybackCut.canRecover(position: 3601, recoveredAt: nil))
        XCTAssertFalse(PlaybackCut.canRecover(position: 3601, recoveredAt: 3600))
    }

    func testDirectPlayStripsAPIKey() {
        let cleaned = PlaybackService.withoutAPIKey("/Videos/1/stream?api_key=secret&static=true")
        XCTAssertFalse(cleaned.lowercased().contains("api_key"))
        XCTAssertTrue(cleaned.contains("static=true"))
    }

    func testAdjacentEpisodes() {
        let items = ["e1", "e2", "e3"].map { id -> BaseItemDto in
            var dto = BaseItemDto(id: id)
            dto.name = id
            dto.type = "Episode"
            return dto
        }
        let adjacent = MediaRepository.pickAdjacent(items, currentId: "e2")
        XCTAssertEqual(adjacent.previous?.id, "e1")
        XCTAssertEqual(adjacent.next?.id, "e3")
    }
}

final class FormatTests: XCTestCase {
    func testClockAndBadges() {
        XCTAssertEqual(MediaFormat.clock(65), "1:05")
        let streams = [
            StreamSummary(isVideo: true, codec: "hevc", width: 3840, height: 1600, videoRange: .dolbyVision),
            StreamSummary(isVideo: false, codec: "truehd", channels: 8, spatial: .atmos),
        ]
        XCTAssertEqual(QualityBadges.of(streams), ["4K", "Dolby Vision", "Atmos", "7.1"])
    }

    func testFrenchPlaceholders() {
        L.isEnglish = false
        XCTAssertEqual(L.f("Ajouts récents · {0}", "Séries"), "Ajouts récents · Séries")
        XCTAssertEqual(L.f("{0} saison", 1), "1 saison")
        L.isEnglish = true
        XCTAssertEqual(L.f("Ajouts récents · {0}", "Shows"), "Recently added · Shows")
        L.isEnglish = false
    }
}
