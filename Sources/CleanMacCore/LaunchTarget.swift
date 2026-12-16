import Foundation

/// Finds what a startup item really runs. "/bin/sh /Users/Shared/.x/run.sh" starts an Apple-signed
/// shell, so judging the program alone would miss the script that does the work.
enum LaunchTarget: Equatable {
    /// The program itself.
    case program
    /// A script file handed to an interpreter.
    case script(String)
    /// Code passed on the command line, as with `sh -c`.
    case inline(String)

    private enum Family { case shell, python, perl, ruby, node, osascript, other }

    private static func family(of program: String) -> Family? {
        let name = (program as NSString).lastPathComponent.lowercased()
        if ["sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish"].contains(name) { return .shell }
        if name == "osascript" { return .osascript }
        if ["php", "tclsh", "lua"].contains(name) { return .other }
        // Versioned names such as python3.12 count too.
        let versioned: [(String, Family)] = [("python", .python), ("perl", .perl), ("ruby", .ruby), ("node", .node)]
        return versioned.first { name.range(of: "^\($0.0)[0-9.]*$", options: .regularExpression) != nil }?.1
    }

    /// `arguments` leaves out the program's own name.
    static func resolve(program: String, arguments: [String]) -> LaunchTarget {
        if (program as NSString).lastPathComponent == "env" {
            // "env -i NAME=value command args" runs the command.
            var rest = arguments[...]
            while let first = rest.first, first.hasPrefix("-") || first.contains("=") {
                // These take their value as the next argument.
                rest = rest.dropFirst(["-u", "-P", "-C"].contains(first) ? 2 : 1)
            }
            guard let command = rest.first else { return .program }
            let inner = resolve(program: command, arguments: Array(rest.dropFirst()))
            return inner == .program && command.hasPrefix("/") ? .script(command) : inner
        }
        guard let family = family(of: program) else { return .program }

        let inlineOption: String
        let optionsWithValue: Set<String>
        switch family {
        case .shell: (inlineOption, optionsWithValue) = ("^-[A-Za-z]*c[A-Za-z]*$", ["-o", "+o", "-O", "+O"])
        case .python: (inlineOption, optionsWithValue) = ("^-[A-Za-z]*c$", ["-W", "-X"])
        case .perl: (inlineOption, optionsWithValue) = ("^-[A-Za-z]*[eE]$", [])
        case .ruby: (inlineOption, optionsWithValue) = ("^-[A-Za-z]*e$", ["-r", "-I"])
        case .node: (inlineOption, optionsWithValue) = ("^(-e|-p|-pe|--eval|--print)$", ["-r", "--require", "--import"])
        case .osascript: (inlineOption, optionsWithValue) = ("^-e$", ["-l"])
        case .other: (inlineOption, optionsWithValue) = ("^-[re]$", [])
        }

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            let next = index + 1 < arguments.count ? arguments[index + 1] : nil
            if argument.range(of: inlineOption, options: .regularExpression) != nil {
                return next.map { .inline($0) } ?? .program
            }
            // "python -m module" names no file.
            if family == .python, argument == "-m" { return .program }
            if argument == "--" { return next.map { .script($0) } ?? .program }
            if optionsWithValue.contains(argument) { index += 2; continue }
            if argument.hasPrefix("-") || argument.hasPrefix("+") { index += 1; continue }
            return .script(argument)
        }
        return .program
    }

    /// Paths mentioned in inline code. Output redirections are left out, since logging to /tmp is ordinary.
    static func paths(in code: String) -> [String] {
        code.replacingOccurrences(of: #"[0-9&]?>{1,2}&?\s*[^\s;|&]+"#, with: " ", options: .regularExpression)
            .components(separatedBy: CharacterSet(charactersIn: " \t\n\"'`;|&()<>=,"))
            .filter { path in ["/", "~/", "$HOME/", "${HOME}/"].contains { path.hasPrefix($0) } }
    }
}
