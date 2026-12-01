import CryptoKit
import Foundation
import Testing
@testable import SweepCore

struct UpdatesTests {
    @Test func parsesAndComparesVersions() throws {
        #expect(SemVer("v0.1.0")?.description == "0.1.0")
        #expect(SemVer("1.2")?.description == "1.2.0")
        #expect(SemVer("1.2.3-beta.1")?.description == "1.2.3")
        #expect(SemVer("abc") == nil)
        #expect(SemVer("1..2") == nil)
        #expect(SemVer("1.2.3.4") == nil)
        let a = try #require(SemVer("0.9.9")), b = try #require(SemVer("0.10.0")), c = try #require(SemVer("1.0.0"))
        #expect(a < b && b < c)
        #expect(SemVer("v1.0") == SemVer("1.0.0"))
    }

    @Test func parsesLatestRelease() throws {
        let json = """
        {"tag_name":"v0.2.0","body":"notes","html_url":"https://github.com/o/r/releases/tag/v0.2.0",
         "draft":false,"prerelease":false,"published_at":"2026-12-01T09:00:00Z",
         "assets":[
          {"name":"Sweep-0.2.0.dmg","browser_download_url":"https://example.com/Sweep-0.2.0.dmg"},
          {"name":"Sweep-0.2.0.dmg.sig","browser_download_url":"https://example.com/Sweep-0.2.0.dmg.sig"}]}
        """
        let r = try #require(try Updates.parseRelease(Data(json.utf8)))
        #expect(r.version == SemVer("0.2.0"))
        #expect(r.dmgURL.lastPathComponent == "Sweep-0.2.0.dmg")
        #expect(r.signatureURL?.lastPathComponent == "Sweep-0.2.0.dmg.sig")
        #expect(r.publishedAt != nil)
    }

    @Test func ignoresPrereleasesAndReleasesWithoutDMG() throws {
        let pre = """
        {"tag_name":"v0.3.0","html_url":"https://x","prerelease":true,
         "assets":[{"name":"Sweep-0.3.0.dmg","browser_download_url":"https://x/a.dmg"}]}
        """
        #expect(try Updates.parseRelease(Data(pre.utf8)) == nil)
        let noDMG = """
        {"tag_name":"v0.3.0","html_url":"https://x","assets":[{"name":"notes.txt","browser_download_url":"https://x/n"}]}
        """
        #expect(try Updates.parseRelease(Data(noDMG.utf8)) == nil)
    }

    @Test func verifiesEd25519Signatures() {
        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        let data = Data("Sweep-0.2.0.dmg contents".utf8)
        let sig = (try! key.signature(for: data)).base64EncodedString()

        #expect(Updates.verify(data: data, signatureBase64: sig + "\n", publicKeyBase64: pub))
        #expect(!Updates.verify(data: data + Data([0]), signatureBase64: sig, publicKeyBase64: pub))
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        #expect(!Updates.verify(data: data, signatureBase64: sig, publicKeyBase64: other))
        #expect(!Updates.verify(data: data, signatureBase64: "not base64", publicKeyBase64: pub))
    }
}
