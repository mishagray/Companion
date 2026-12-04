import Testing

@testable import Companion

struct ShellQuotingTests {
    @Test func safeStringsAreUnchanged() {
        #expect(ShellQuoting.quote("npx") == "npx")
        #expect(ShellQuoting.quote("--root=/opt/a-b_c.d:1,2@3%4+5") == "--root=/opt/a-b_c.d:1,2@3%4+5")
    }

    @Test func specialCharactersAreSingleQuoted() {
        #expect(ShellQuoting.quote("a b") == "'a b'")
        #expect(ShellQuoting.quote("a&b") == "'a&b'")
        #expect(ShellQuoting.quote("$HOME") == "'$HOME'")
        #expect(ShellQuoting.quote("a;b|c") == "'a;b|c'")
    }

    @Test func embeddedSingleQuotesAreEscaped() {
        #expect(ShellQuoting.quote("it's") == #"'it'\''s'"#)
    }

    @Test func emptyStringBecomesEmptyQuotes() {
        #expect(ShellQuoting.quote("") == "''")
    }
}
