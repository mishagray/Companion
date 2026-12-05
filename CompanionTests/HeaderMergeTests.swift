import Testing

@testable import Companion

struct HeaderMergeTests {
    @Test func staticHeadersOnly() {
        let result = HeaderMerge.requestHeaders(
            staticHeaders: ["X": "1"], helper: nil, bearerToken: nil)
        #expect(result == ["X": "1"])
    }

    @Test func helperOverridesStaticCaseInsensitively() {
        let result = HeaderMerge.requestHeaders(
            staticHeaders: ["Authorization": "placeholder", "X-Team": "a"],
            helper: ["authorization": "Bearer t", "x-team": "b", "x-mcp-uri": "u"],
            bearerToken: nil)
        #expect(result == ["authorization": "Bearer t", "x-team": "b", "x-mcp-uri": "u"])
    }

    @Test func bearerAddedOnlyWithoutAuthorization() {
        #expect(
            HeaderMerge.requestHeaders(staticHeaders: [:], helper: nil, bearerToken: "tok")
                == ["Authorization": "Bearer tok"])
        #expect(
            HeaderMerge.requestHeaders(
                staticHeaders: ["authorization": "Basic z"], helper: nil, bearerToken: "tok")
                == ["authorization": "Basic z"])
    }

    @Test func helperAuthorizationBeatsBearer() {
        let result = HeaderMerge.requestHeaders(
            staticHeaders: [:], helper: ["Authorization": "Bearer h"], bearerToken: "tok")
        #expect(result == ["Authorization": "Bearer h"])
    }

    @Test func emptyHelperBehavesLikeNil() {
        let result = HeaderMerge.requestHeaders(
            staticHeaders: ["X": "1"], helper: [:], bearerToken: nil)
        #expect(result == ["X": "1"])
    }
}
