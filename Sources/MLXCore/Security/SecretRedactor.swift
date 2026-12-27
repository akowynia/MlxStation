import Foundation

public enum SecretRedactor {
    public static let defaultMaxLength = 4096

    private static let patterns: [(regex: NSRegularExpression, replacement: String)] = {
        let specs: [(String, String, NSRegularExpression.Options)] = [
            (#"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{6,}"#, "Bearer ***REDACTED***", []),
            (#"\bsk-[A-Za-z0-9_-]{8,}"#, "sk-***REDACTED***", []),
            (#"\bhf_[A-Za-z0-9]{8,}"#, "hf_***REDACTED***", []),
            (#"\bghp_[A-Za-z0-9]{8,}"#, "ghp_***REDACTED***", []),
            (#"\bgithub_pat_[A-Za-z0-9_]{8,}"#, "github_pat_***REDACTED***", []),
            (#"\bmlxs_(?:adm|inf|sess)_[A-Za-z0-9_-]{6,}"#, "mlxs_***REDACTED***", []),
            (#"\bAKIA[0-9A-Z]{16}\b"#, "AKIA***REDACTED***", []),
            (#"("?(?:password|passwd|secret|api_?key|access_?token|refresh_?token|auth_?token|private_?key|authorization)"?\s*:\s*)"([^"]*)""#, "$1\"***REDACTED***\"", [.caseInsensitive]),
            (#"(\b(?:password|passwd|secret|api_?key|access_?token|refresh_?token|token|authorization)\s*=\s*)([^\s,;\"']+)"#, "$1***REDACTED***", [.caseInsensitive])
        ]
        return specs.compactMap { pattern, replacement, options in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                return nil
            }
            return (regex: regex, replacement: replacement)
        }
    }()

    /// Redacts credentials, bearer tokens, API keys, and sensitive key/value pairs before auditing or logging.
    public static func redact(_ input: String, maxLength: Int = defaultMaxLength) -> String {
        guard !input.isEmpty else { return input }
        var output = input
        for entry in patterns {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = entry.regex.stringByReplacingMatches(in: output, options: [], range: range, withTemplate: entry.replacement)
        }
        if maxLength > 0 && output.count > maxLength {
            return String(output.prefix(maxLength)) + "...[truncated]"
        }
        return output
    }
}
