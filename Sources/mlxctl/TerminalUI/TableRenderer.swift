import Foundation

public struct TableRenderer: Sendable {
    public init() {}

    public static func render(headers: [String], rows: [[String]]) -> String {
        guard !headers.isEmpty else { return "" }

        var colWidths = headers.map { $0.count }
        for row in rows {
            for (idx, cell) in row.enumerated() {
                if idx < colWidths.count {
                    colWidths[idx] = max(colWidths[idx], cell.count)
                }
            }
        }

        func pad(_ text: String, width: Int) -> String {
            if text.count >= width {
                return text
            }
            return text + String(repeating: " ", count: width - text.count)
        }

        var output: [String] = []

        // Header
        let headerLine = headers.enumerated().map { idx, header in
            pad(header, width: colWidths[idx])
        }.joined(separator: "   ")
        output.append(ANSIColor.bold(headerLine))

        // Divider
        let totalWidth = colWidths.reduce(0, +) + (headers.count - 1) * 3
        let divider = String(repeating: "-", count: min(totalWidth, ANSIColor.terminalWidth()))
        output.append(ANSIColor.dim(divider))

        // Rows
        for row in rows {
            let line = row.enumerated().map { idx, cell in
                let width = idx < colWidths.count ? colWidths[idx] : cell.count
                return pad(cell, width: width)
            }.joined(separator: "   ")
            output.append(line)
        }

        return output.joined(separator: "\n")
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var size = Double(bytes)
        var unitIndex = 0
        while size >= 1024.0 && unitIndex < units.count - 1 {
            size /= 1024.0
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(Int(size)) B"
        }
        return String(format: "%.1f %@", size, units[unitIndex])
    }

    public static func formatDate(_ isoString: String?) -> String {
        guard let isoString = isoString, !isoString.isEmpty else { return "-" }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = formatter.date(from: isoString)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime]
            date = formatter.date(from: isoString)
        }
        guard let date = date else { return isoString }

        let displayFormatter = DateFormatter()
        displayFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        return displayFormatter.string(from: date)
    }
}
