import Foundation

/// Validation and deterministic spoken-text extraction for `webxdc-native` `html` v1 cards.
enum HtmlCardModel {
    nonisolated static let viewportWidthPx: CGFloat = 360
    nonisolated static let minAspectRatio: Double = 0.5
    nonisolated static let maxAspectRatio: Double = 3.0
    nonisolated static let maxHtmlBytes = 65_536
    nonisolated static let maxEntries = 64
    nonisolated static let maxTotalUncompressedBytes = 524_288
    nonisolated static let maxSpokenCodePoints = 2_000
    nonisolated static let scheme = "digues-html-card"

    struct ValidatedPackage: Sendable {
        let aspectRatio: Double
        let cardHtml: Data
        let spokenText: String
        let archive: StickerPackArchive
    }

    nonisolated static func reservedHeight(forWidth width: CGFloat, aspectRatio: Double) -> CGFloat {
        let clamped = min(max(aspectRatio, minAspectRatio), maxAspectRatio)
        return (width / clamped).rounded()
    }

    nonisolated static func isValidArchivePath(_ name: String) -> Bool {
        guard !name.isEmpty,
            !name.contains("\0"),
            !name.contains("\\"),
            !name.hasPrefix("/"),
            !name.hasSuffix("/")
        else { return false }
        let lowered = name.lowercased()
        guard !lowered.contains("%2f"), !lowered.contains("%5c") else { return false }
        for segment in name.split(separator: "/", omittingEmptySubsequences: false) {
            if segment.isEmpty || segment == "." || segment == ".." {
                return false
            }
        }
        return true
    }

    nonisolated static func loadPackage(fromFile file: String, aspectRatio: Double) -> ValidatedPackage? {
        guard aspectRatio.isFinite, aspectRatio >= minAspectRatio, aspectRatio <= maxAspectRatio else {
            return nil
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: file), options: .alwaysMapped),
            let archive = StickerPackArchive(data, maxEntries: maxEntries),
            !archive.entries.isEmpty
        else { return nil }

        var totalBytes = 0
        for (name, entry) in archive.entries {
            guard isValidArchivePath(name), entry.size >= 0 else { return nil }
            totalBytes += entry.size
            if totalBytes > maxTotalUncompressedBytes { return nil }
        }

        guard let cardHtml = archive.read("card.html", limit: maxHtmlBytes),
            let htmlText = String(data: cardHtml, encoding: .utf8)
        else { return nil }

        let spoken = extractSpokenText(from: htmlText)
        return ValidatedPackage(
            aspectRatio: aspectRatio,
            cardHtml: cardHtml,
            spokenText: spoken,
            archive: archive
        )
    }

    /// Deterministic spoken-text extraction per `webxdc-native/spec/types/html/v1.md` §4.
    nonisolated static func extractSpokenText(from html: String) -> String {
        guard !html.isEmpty else { return "" }
        let withoutComments =
            html
            .replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
            .replacingOccurrences(of: "<!doctype\\b[^>]*>", with: "", options: [.regularExpression, .caseInsensitive])

        guard
            let tokenRe = try? NSRegularExpression(
                pattern: "<(\\/?)([a-zA-Z][a-zA-Z0-9:-]*)([^>]*)>|([^<]+)"
            )
        else { return "" }

        let skipSubtree: Set<String> = ["head", "script", "style", "template", "noscript"]
        let voidTags: Set<String> = [
            "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
        ]
        let blockTags: Set<String> = [
            "address", "article", "aside", "blockquote", "br", "caption", "dd", "details", "dialog",
            "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3",
            "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre", "section", "summary",
            "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul",
        ]

        let ns = withoutComments as NSString
        let matches = tokenRe.matches(in: withoutComments, range: NSRange(location: 0, length: ns.length))
        var chunks: [String] = []
        var skipStack: [String] = []
        var svgDepth = 0
        var inSvgTitle = false

        for m in matches {
            let textRange = m.range(at: 4)
            if textRange.location != NSNotFound {
                if skipStack.isEmpty && (svgDepth == 0 || inSvgTitle) {
                    chunks.append(decodeEntities(ns.substring(with: textRange)))
                }
                continue
            }

            let isClose = ns.substring(with: m.range(at: 1)) == "/"
            let tag = ns.substring(with: m.range(at: 2)).lowercased()
            let rawAttrs = ns.substring(with: m.range(at: 3))
            let selfClosing = rawAttrs.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/") || voidTags.contains(tag)

            if isClose {
                if skipStack.last == tag { skipStack.removeLast() }
                if tag == "svg", svgDepth > 0 { svgDepth -= 1 }
                if tag == "title", inSvgTitle {
                    inSvgTitle = false
                    if skipStack.isEmpty { chunks.append("\n") }
                }
                if skipStack.isEmpty && blockTags.contains(tag) {
                    chunks.append("\n")
                }
                continue
            }

            if !skipStack.isEmpty {
                if !selfClosing && skipStack.last == tag { skipStack.append(tag) }
                continue
            }

            let attrs = parseAttributes(rawAttrs)
            let hidden =
                skipSubtree.contains(tag)
                || attrs["hidden"] != nil
                || attrs["aria-hidden"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
                || hasDisplayNone(attrs["style"])

            if hidden {
                if !selfClosing { skipStack.append(tag) }
                continue
            }

            if tag == "svg", !selfClosing {
                svgDepth += 1
                continue
            }
            if svgDepth > 0, tag == "title", !selfClosing {
                inSvgTitle = true
                chunks.append("\n")
                continue
            }
            if tag == "img", let alt = attrs["alt"]?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty {
                chunks.append(" \(alt) ")
                continue
            }
            if blockTags.contains(tag) {
                chunks.append("\n")
            }
        }

        let joined = chunks.joined()
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let normalized =
            joined
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                line.replacingOccurrences(of: "[ \\t\\u{000C}\\u{000B}]+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        guard
            let cleaned = WebxdcTextSanitizer.sanitize(
                normalized,
                minCodePoints: 0,
                maxCodePoints: Int.max,
                multiline: true
            )
        else { return "" }

        if cleaned.unicodeScalars.count <= maxSpokenCodePoints {
            return cleaned
        }
        return String(cleaned.unicodeScalars.prefix(maxSpokenCodePoints))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func parseAttributes(_ raw: String) -> [String: String] {
        guard !raw.isEmpty,
            let re = try? NSRegularExpression(
                pattern: "([a-zA-Z_:][-a-zA-Z0-9_:.]*)(?:\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'=<>`]+)))?"
            )
        else { return [:] }
        let ns = raw as NSString
        var out: [String: String] = [:]
        for m in re.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1)).lowercased()
            let val: String
            if m.range(at: 2).location != NSNotFound {
                val = ns.substring(with: m.range(at: 2))
            } else if m.range(at: 3).location != NSNotFound {
                val = ns.substring(with: m.range(at: 3))
            } else if m.range(at: 4).location != NSNotFound {
                val = ns.substring(with: m.range(at: 4))
            } else {
                val = ""
            }
            out[name] = decodeEntities(val)
        }
        return out
    }

    private nonisolated static func hasDisplayNone(_ style: String?) -> Bool {
        guard let style, !style.isEmpty else { return false }
        return style.range(
            of: "(?:^|;)\\s*display\\s*:\\s*none(?:\\s*!important)?\\s*(?:;|$)",
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private nonisolated static func decodeEntities(_ text: String) -> String {
        guard text.contains("&"),
            let re = try? NSRegularExpression(pattern: "&(#x[0-9a-fA-F]+|#\\d+|[a-zA-Z]+);")
        else { return text }
        let ns = text as NSString
        var result = ""
        var cursor = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            let full = ns.substring(with: m.range)
            let ent = ns.substring(with: m.range(at: 1)).lowercased()
            switch ent {
            case "amp": result += "&"
            case "lt": result += "<"
            case "gt": result += ">"
            case "quot": result += "\""
            case "apos", "#39": result += "'"
            case "nbsp": result += " "
            default:
                if ent.hasPrefix("#x"), let cp = UInt32(ent.dropFirst(2), radix: 16), let scalar = UnicodeScalar(cp) {
                    result.unicodeScalars.append(scalar)
                } else if ent.hasPrefix("#"), let cp = UInt32(ent.dropFirst(1), radix: 10), let scalar = UnicodeScalar(cp) {
                    result.unicodeScalars.append(scalar)
                } else {
                    result += full
                }
            }
            cursor = m.range.location + m.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }
}
