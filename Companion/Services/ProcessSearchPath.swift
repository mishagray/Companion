import Foundation

/// The `PATH` Companion gives the processes it starts.
///
/// Apps started from Finder or the Dock don't inherit the login shell's `PATH`,
/// so Companion adds the usual package-manager and toolchain locations.
enum ProcessSearchPath {
    static func value(homeDirectory: String) -> String {
        [
            "/opt/homebrew/opt/postgresql@17/bin",
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/opt/homebrew/opt/asdf/libexec/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
            "/usr/local/sbin",
            "/opt/local/bin",
            "/opt/local/sbin",
            "\(homeDirectory)/.local/bin",
            "\(homeDirectory)/.cargo/bin",
            "\(homeDirectory)/.asdf/shims",
            "\(homeDirectory)/.pyenv/shims",
            "\(homeDirectory)/.rbenv/shims",
            "\(homeDirectory)/.bun/bin",
        ].joined(separator: ":")
    }
}
