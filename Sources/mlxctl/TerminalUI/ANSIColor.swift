import Foundation
import Darwin

public enum ANSIColor: String, Sendable {
    case black = "\u{001B}[30m"
    case red = "\u{001B}[31m"
    case green = "\u{001B}[32m"
    case yellow = "\u{001B}[33m"
    case blue = "\u{001B}[34m"
    case magenta = "\u{001B}[35m"
    case cyan = "\u{001B}[36m"
    case white = "\u{001B}[37m"
    case gray = "\u{001B}[90m"
    case reset = "\u{001B}[0m"
    case bold = "\u{001B}[1m"
    case dim = "\u{001B}[2m"
    case italic = "\u{001B}[3m"
    case underline = "\u{001B}[4m"

    public static var isColorSupported: Bool {
        if ProcessInfo.processInfo.environment["NO_COLOR"] != nil {
            return false
        }
        return isatty(STDOUT_FILENO) != 0
    }

    public static func colorize(_ text: String, color: ANSIColor, bold: Bool = false) -> String {
        guard isColorSupported else { return text }
        let boldPrefix = bold ? ANSIColor.bold.rawValue : ""
        return "\(boldPrefix)\(color.rawValue)\(text)\(ANSIColor.reset.rawValue)"
    }

    public static func bold(_ text: String) -> String {
        guard isColorSupported else { return text }
        return "\(ANSIColor.bold.rawValue)\(text)\(ANSIColor.reset.rawValue)"
    }

    public static func dim(_ text: String) -> String {
        guard isColorSupported else { return text }
        return "\(ANSIColor.dim.rawValue)\(text)\(ANSIColor.reset.rawValue)"
    }

    public static func hideCursor() {
        guard isatty(STDOUT_FILENO) != 0 else { return }
        print("\u{001B}[?25l", terminator: "")
        fflush(stdout)
    }

    public static func showCursor() {
        guard isatty(STDOUT_FILENO) != 0 else { return }
        print("\u{001B}[?25h", terminator: "")
        fflush(stdout)
    }

    public static func clearLine() {
        guard isatty(STDOUT_FILENO) != 0 else { return }
        print("\u{001B}[2K\r", terminator: "")
        fflush(stdout)
    }

    public static func clearScreen() {
        guard isatty(STDOUT_FILENO) != 0 else { return }
        print("\u{001B}[2J\u{001B}[H", terminator: "")
        fflush(stdout)
    }

    public static func terminalWidth() -> Int {
        var ws = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0 {
            return Int(ws.ws_col)
        }
        return 80
    }
}
