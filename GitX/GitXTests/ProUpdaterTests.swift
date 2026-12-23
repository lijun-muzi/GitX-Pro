import Foundation
import Testing
@testable import GitX

struct ProUpdaterTests {
    private func release(
        repository: String = "lijun-muzi/GitX-Pro",
        file: String = "GitX-Pro-v0.1.5-universal.zip",
        digest: String = String(repeating: "a", count: 64),
        prerelease: Bool = false
    ) throws -> AppReleaseInfo {
        let data = try JSONSerialization.data(withJSONObject: [
            "tag_name": "v0.1.5",
            "prerelease": prerelease,
            "html_url": "https://github.com/\(repository)/releases/tag/v0.1.5",
            "assets": [[
                "name": file, "size": 100,
                "browser_download_url": "https://github.com/\(repository)/releases/download/v0.1.5/\(file)",
                "digest": "sha256:\(digest)"
            ]]
        ])
        return try AppUpdateService.parseRelease(data: data)
    }

    @Test func acceptsOnlyPrivateForkStableBuilds() throws {
        #expect(AppUpdateService.releasesPageURL.absoluteString == "https://github.com/lijun-muzi/GitX-Pro/releases")
        #expect(AppUpdateService.expectedBundleIdentifier == "com.github.lijun-muzi.GitX-Pro")
        let valid = try release()
        #expect(valid.version == AppVersion("0.1.5"))
        #expect(!valid.isDMG)
        #expect(throws: AppUpdateError.self) { try release(repository: "zcnovice/GitX") }
        #expect(throws: AppUpdateError.self) { try release(prerelease: true) }
        #expect(throws: AppUpdateError.self) { try release(digest: "") }
        #expect(throws: AppUpdateError.self) { try release(file: "GitX-v0.1.5.dmg") }
        #expect(throws: AppUpdateError.self) { try release(file: "GitX-Pro-../out.zip") }
        #if arch(arm64)
        #expect(throws: AppUpdateError.self) { try release(file: "GitX-Pro-v0.1.5-x86_64.zip") }
        #endif
    }
}
