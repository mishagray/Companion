import Foundation
import Testing

@testable import Companion

struct ServerSidecarSettingsTests {
    @Test func decodesSettingsSavedBeforeHeadersHelperFields() throws {
        let json = #"{"roots":[{"uri":"file:///tmp/a","name":"a"}],"useOAuth":true,"oauthClientID":"abc"}"#

        let settings = try JSONDecoder().decode(
            ServerSidecarSettings.self, from: Data(json.utf8))

        #expect(settings.roots.count == 1)
        #expect(settings.useOAuth == true)
        #expect(settings.oauthClientID == "abc")
        #expect(settings.headersHelperWorkingDirectory == nil)
        #expect(settings.headersHelperEnvironment == nil)
        #expect(settings.headersHelperRemovesCredentialVariables == nil)
    }

    @Test func headersHelperFieldsRoundTrip() throws {
        var settings = ServerSidecarSettings()
        settings.headersHelperWorkingDirectory = "/work"
        settings.headersHelperEnvironment = ["CLAUDE_PLUGIN_ROOT": "/p"]
        settings.headersHelperRemovesCredentialVariables = true

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ServerSidecarSettings.self, from: data)

        #expect(decoded == settings)
    }
}
