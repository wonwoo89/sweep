import CryptoKit
import Foundation

/// `major.minor.patch` version. A leading `v` and any `-prerelease` / `+build` suffix are ignored.
public struct SemVer: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init?(_ string: String) {
        var s = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        if let cut = s.firstIndex(where: { $0 == "-" || $0 == "+" }) { s = String(s[..<cut]) }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...3).contains(parts.count), parts.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
        let n = parts.compactMap { $0 } + Array(repeating: 0, count: 3 - parts.count)
        (major, minor, patch) = (n[0], n[1], n[2])
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (a: SemVer, b: SemVer) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
}

/// A published GitHub release that carries a Sweep DMG.
public struct ReleaseInfo: Sendable, Equatable {
    public let version: SemVer
    public let tag: String
    public let notes: String
    public let pageURL: URL
    public let dmgURL: URL
    /// `<dmg>.sig`: base64 Ed25519 signature over the DMG bytes.
    public let signatureURL: URL?
    public let publishedAt: Date?

    public init(version: SemVer, tag: String, notes: String, pageURL: URL, dmgURL: URL,
                signatureURL: URL?, publishedAt: Date?) {
        self.version = version
        self.tag = tag
        self.notes = notes
        self.pageURL = pageURL
        self.dmgURL = dmgURL
        self.signatureURL = signatureURL
        self.publishedAt = publishedAt
    }
}

public enum UpdateError: Error, LocalizedError {
    case http(Int)
    case missingSignature
    case badSignature
    case badPackage(String)
    case install(String)

    public var errorDescription: String? {
        switch self {
        case .http(let code): "업데이트 서버 응답 오류 (HTTP \(code))"
        case .missingSignature: "릴리스에 서명 파일이 없어 설치하지 않았습니다."
        case .badSignature: "서명이 맞지 않아 설치하지 않았습니다. 파일이 변조되었을 수 있습니다."
        case .badPackage(let m): "업데이트 파일이 올바르지 않습니다: \(m)"
        case .install(let m): m
        }
    }
}

public enum Updates {
    /// Parses a GitHub `releases/latest` response. Returns nil for drafts, prereleases,
    /// tags that aren't versions, and releases without a Sweep DMG.
    public static func parseRelease(_ data: Data) throws -> ReleaseInfo? {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        struct Release: Decodable {
            let tag_name: String
            let body: String?
            let html_url: URL
            let draft: Bool?
            let prerelease: Bool?
            let published_at: String?
            let assets: [Asset]
        }
        let r = try JSONDecoder().decode(Release.self, from: data)
        guard r.draft != true, r.prerelease != true, let version = SemVer(r.tag_name),
              let dmg = r.assets.first(where: { $0.name.hasPrefix("Sweep") && $0.name.hasSuffix(".dmg") })
        else { return nil }
        let sig = r.assets.first { $0.name == dmg.name + ".sig" }
        return ReleaseInfo(version: version, tag: r.tag_name, notes: r.body ?? "", pageURL: r.html_url,
                           dmgURL: dmg.browser_download_url, signatureURL: sig?.browser_download_url,
                           publishedAt: r.published_at.flatMap { ISO8601DateFormatter().date(from: $0) })
    }

    /// Fetches the latest non-prerelease release of `repo` (`owner/name`).
    public static func fetchLatest(repo: String, session: URLSession = .shared) async throws -> ReleaseInfo? {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Sweep-Updater", forHTTPHeaderField: "User-Agent")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 20
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil } // no releases yet
        guard code == 200 else { throw UpdateError.http(code) }
        return try parseRelease(data)
    }

    /// Checks a base64 Ed25519 signature over `data` against a base64 raw public key.
    public static func verify(data: Data, signatureBase64: String, publicKeyBase64: String) -> Bool {
        guard let sig = Data(base64Encoded: signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let raw = Data(base64Encoded: publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
        else { return false }
        return key.isValidSignature(sig, for: data)
    }
}
