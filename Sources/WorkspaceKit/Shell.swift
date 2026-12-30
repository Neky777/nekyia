import Foundation

package enum Shell {
    package static func environment(_ inherited: [String: String], home: String, program: String) -> [String: String] {
        var env = inherited
        for name in ["COLUMNS", "LINES", "PWD", "OLDPWD", "SHLVL", "TERM_SESSION_ID"] {
            env.removeValue(forKey: name)
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = program
        env["PROMPT"] = "%F{115}❯%f "
        if env["LANG"]?.isEmpty != false { env["LANG"] = "en_US.UTF-8" }
        // Finder launches the app without the PATH built by a login shell.
        var paths = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        paths += (env["PATH"] ?? "").split(separator: ":").map(String.init)
        paths += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        env["PATH"] = paths.filter { $0.hasPrefix("/") && seen.insert($0).inserted }.joined(separator: ":")
        return env
    }
}
