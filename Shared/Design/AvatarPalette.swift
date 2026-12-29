import Foundation
import SwiftUI

// MARK: - Palette & Initials

public enum DiguesAvatarPalette {
    /// Saved Messages and a shown archive.
    public static let blueGradient: (top: Color, bottom: Color) = (
        Color(hex: 0x72D5FD),
        Color(hex: 0x2A9EF1)
    )

    public static let accentSystemGradient: (top: Color, bottom: Color) = (
        Color(hex: 0x9A4AD6),
        Color(hex: 0xB5309A)
    )

    public static let contactRequestsGradient: (top: Color, bottom: Color) = (
        Color(hex: 0xFFCD6A),
        Color(hex: 0xFFA85C)
    )

    public static let deletedAccountGradient: (top: Color, bottom: Color) = (
        Color(hex: 0xCDCDCD),
        Color(hex: 0xB1B1B1)
    )

    public static let archivedInactiveLightGradient: (top: Color, bottom: Color) = (
        Color(hex: 0xDEDEE5),
        Color(hex: 0xC5C6CC)
    )

    public static let archivedInactiveDarkGradient: (top: Color, bottom: Color) = (
        Color(hex: 0x666666),
        Color(hex: 0x666666)
    )

    private static let neutralPeerGradient: (top: Color, bottom: Color) = (
        Color(hex: 0x9E9EA6),
        Color(hex: 0x75757E)
    )

    /// Deterministic gradient pair spread around OKLCh using the golden angle (safe for `Int.min`).
    public static func gradient(for id: Int) -> (top: Color, bottom: Color) {
        gradient(forHueDegrees: fallbackHue(for: id))
    }

    /// A person's key has the same colour in contact, chat and message records, even when their local IDs differ.
    static func gradient(for id: Int, coreColor: String?) -> (top: Color, bottom: Color) {
        guard let hex = parseCoreHex(coreColor) else { return gradient(for: id) }
        guard let hue = oklchHue(of: hex) else { return neutralPeerGradient }
        return gradient(forHueDegrees: hue)
    }

    /// Continuous OKLCh gradient with >= 4.0:1 white contrast on the bottom stop across all 360 degrees.
    nonisolated static func gradientHex(forHueDegrees hue: Double) -> (top: UInt32, bottom: UInt32) {
        let normalized = normalizeHue(hue)
        let top = oklchHex(lightness: 0.69, maxChroma: 0.14, hueDegrees: normalizeHue(normalized - 8))
        let bottom = oklchHex(lightness: 0.56, maxChroma: 0.16, hueDegrees: normalized)
        return (top, bottom)
    }

    static func gradient(forHueDegrees hue: Double) -> (top: Color, bottom: Color) {
        let hex = gradientHex(forHueDegrees: hue)
        return (Color(hex: hex.top), Color(hex: hex.bottom))
    }

    /// Base sender-name hex for a resolved OKLCh hue; callers still apply minimum contrast against the bubble fill.
    nonisolated static func senderNameHex(forHueDegrees hue: Double, isDark: Bool) -> UInt32 {
        oklchHex(lightness: isDark ? 0.76 : 0.50, maxChroma: isDark ? 0.15 : 0.17, hueDegrees: normalizeHue(hue))
    }

    nonisolated static func fallbackHue(for id: Int) -> Double {
        let goldenAngle = 137.50776405003785
        return normalizeHue(Double(id.magnitude) * goldenAngle)
    }

    nonisolated static func parseCoreHex(_ coreColor: String?) -> UInt32? {
        guard let coreColor else { return nil }
        let trimmed = coreColor.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n\r"))
        guard trimmed.count == 6 else { return nil }
        return UInt32(trimmed, radix: 16)
    }

    nonisolated static func oklchHue(of hex: UInt32) -> Double? {
        func toLinear(_ byte: UInt32) -> Double {
            let c = Double(byte & 0xFF) / 255.0
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let r = toLinear(hex >> 16)
        let g = toLinear(hex >> 8)
        let b = toLinear(hex)
        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
        let lRoot = cbrt(l)
        let mRoot = cbrt(m)
        let sRoot = cbrt(s)
        let a = 1.9779984951 * lRoot - 2.4285922050 * mRoot + 0.4505937099 * sRoot
        let bLab = 0.0259040371 * lRoot + 0.7827717662 * mRoot - 0.8086757660 * sRoot
        guard hypot(a, bLab) >= 0.004 else { return nil }
        return normalizeHue(atan2(bLab, a) * 180.0 / .pi)
    }

    nonisolated static func oklchHex(lightness: Double, maxChroma: Double, hueDegrees: Double) -> UInt32 {
        let radians = normalizeHue(hueDegrees) * .pi / 180.0
        let cosH = cos(radians)
        let sinH = sin(radians)

        func linearRGB(chroma: Double) -> (Double, Double, Double) {
            let a = chroma * cosH
            let b = chroma * sinH
            let lRoot = lightness + 0.3963377774 * a + 0.2158037573 * b
            let mRoot = lightness - 0.1055613458 * a - 0.0638541728 * b
            let sRoot = lightness - 0.0894841775 * a - 1.2914855480 * b
            let l = lRoot * lRoot * lRoot
            let m = mRoot * mRoot * mRoot
            let s = sRoot * sRoot * sRoot
            return (
                4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
            )
        }

        func inGamut(_ rgb: (Double, Double, Double)) -> Bool {
            rgb.0 >= 0 && rgb.0 <= 1 && rgb.1 >= 0 && rgb.1 <= 1 && rgb.2 >= 0 && rgb.2 <= 1
        }

        var lo = 0.0
        var hi = maxChroma
        if inGamut(linearRGB(chroma: hi)) {
            lo = hi
        } else {
            for _ in 0..<16 {
                let mid = (lo + hi) * 0.5
                if inGamut(linearRGB(chroma: mid)) {
                    lo = mid
                } else {
                    hi = mid
                }
            }
        }

        func toByte(_ c: Double) -> UInt32 {
            let clamped = min(1, max(0, c))
            let srgb = clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
            return UInt32((min(1, max(0, srgb)) * 255.0).rounded())
        }

        let rgb = linearRGB(chroma: lo)
        return (toByte(rgb.0) << 16) | (toByte(rgb.1) << 8) | toByte(rgb.2)
    }

    nonisolated static func normalizeHue(_ degrees: Double) -> Double {
        let mod = degrees.truncatingRemainder(dividingBy: 360.0)
        return mod < 0 ? mod + 360.0 : mod
    }

    nonisolated static func angularDistance(_ a: Double, _ b: Double) -> Double {
        let diff = abs(normalizeHue(a) - normalizeHue(b))
        return min(diff, 360.0 - diff)
    }

    /// Digits and `#` are emoji scalars too; they only count with a presentation selector or keycap.
    nonisolated static func isEmojiCharacter(_ character: Character) -> Bool {
        guard let first = character.unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && character.unicodeScalars.count > 1)
    }

    /// Extracts 1-2 semantic initials (splitting on whitespace, `_ . - + /`, and CamelCase transitions).
    public nonisolated static func initials(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let cleaned = String(trimmed.drop(while: { !isMeaningfulInitialCharacter($0) }))
        let baseSource = cleaned.isEmpty ? trimmed : cleaned
        // Strip the domain of bare email addresses (`alice@example.org` -> `alice`) so `.org` never becomes an initial.
        let source: String
        if !baseSource.contains(where: \.isWhitespace), let atIndex = baseSource.firstIndex(of: "@"),
            atIndex > baseSource.startIndex
        {
            source = String(baseSource[..<atIndex])
        } else {
            source = baseSource
        }
        guard let firstChar = source.first else { return "" }

        // An emoji initial stands alone so two bitmaps never crowd a small circle.
        if isEmojiCharacter(firstChar) { return String(firstChar) }
        if isSingleInitialScript(firstChar) { return safeUppercased(firstChar) }

        let words = semanticWords(in: source)
        let letterWords = words.filter { word in
            guard let first = word.first else { return false }
            return !isEmojiCharacter(first) && first.unicodeScalars.contains(where: \.properties.isAlphabetic)
        }

        if letterWords.count >= 2, let first = letterWords.first?.first, let last = letterWords.last?.first {
            return safeUppercased(first) + safeUppercased(last)
        }
        if let first = letterWords.first?.first {
            return safeUppercased(first)
        }
        return safeUppercased(firstChar)
    }

    private nonisolated static func isMeaningfulInitialCharacter(_ character: Character) -> Bool {
        if isEmojiCharacter(character) { return true }
        return character.unicodeScalars.contains { $0.properties.isAlphabetic || $0.properties.numericType != nil }
    }

    private nonisolated static func isSeparator(_ character: Character) -> Bool {
        if character.isWhitespace { return true }
        return character == "_" || character == "." || character == "-" || character == "+" || character == "/"
    }

    private nonisolated static func semanticWords(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previousWasLowercase = false

        for char in text {
            if isSeparator(char) {
                if !current.isEmpty {
                    words.append(current)
                    current = ""
                }
                previousWasLowercase = false
                continue
            }
            let isUpper = char.unicodeScalars.contains(where: \.properties.isUppercase)
            let isLower = char.unicodeScalars.contains(where: \.properties.isLowercase)
            if previousWasLowercase && isUpper && !current.isEmpty {
                words.append(current)
                current = String(char)
            } else {
                current.append(char)
            }
            previousWasLowercase = isLower
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    /// Keep CJK, Hangul, Arabic and Hebrew names at a single glyph so they neither overcrowd nor ligate.
    private nonisolated static func isSingleInitialScript(_ character: Character) -> Bool {
        for scalar in character.unicodeScalars {
            switch scalar.value {
            case 0x0590...0x05FF,  // Hebrew
                0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF,  // Arabic
                0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF,  // Hangul
                0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:  // Kana & CJK
                return true
            default:
                continue
            }
        }
        return false
    }

    /// Avoid multi-character uppercase expansions such as `ß` -> `SS`.
    private nonisolated static func safeUppercased(_ character: Character) -> String {
        let single = String(character)
        let upper = single.uppercased()
        return upper.count == 1 ? upper : single
    }
}

// MARK: - Group Anti-Collision Palette

/// Resolves per-group OKLCh hues in two passes: non-colliding members keep their preferred hue first,
/// then only colliding members move into the largest open angular gaps.
struct GroupAvatarPalette: Hashable, Sendable {
    struct Member: Hashable, Sendable {
        let id: Int
        let coreColor: String?
        let displayName: String?

        init(id: Int, coreColor: String?, displayName: String? = nil) {
            self.id = id
            self.coreColor = coreColor
            self.displayName = displayName
        }
    }

    private struct QuoteKey: Hashable, Sendable {
        let displayName: String
        let coreHex: UInt32?
    }

    private let huesByContactId: [Int: Double]
    private let huesByQuoteKey: [QuoteKey: Double]

    var isEmpty: Bool { huesByContactId.isEmpty }

    init() {
        self.huesByContactId = [:]
        self.huesByQuoteKey = [:]
    }

    /// Current `members` take priority over `fallbackSenders` (past members still visible in history).
    init(members: [Member], fallbackSenders: [Member] = []) {
        var seen: Set<Int> = []
        var ordered: [Member] = []
        for list in [members, fallbackSenders] {
            let uniqueSorted =
                list
                .filter { $0.id > 9 && seen.insert($0.id).inserted }
                .sorted { $0.id < $1.id }
            ordered.append(contentsOf: uniqueSorted)
        }
        guard !ordered.isEmpty else {
            self.huesByContactId = [:]
            self.huesByQuoteKey = [:]
            return
        }

        let minSeparation = min(42.0, max(10.0, floor(360.0 / Double(ordered.count)) - 1.0))
        var assigned: [Double] = []
        var resolved: [Int: Double] = [:]
        resolved.reserveCapacity(ordered.count)
        var colliding: [(member: Member, preferred: Double)] = []

        // Pass 1: keep every member whose preferred hue does not collide with an already locked member.
        for member in ordered {
            // Core never emits achromatic colours; any grey fallback still gets a distinct golden-angle hue inside a group.
            let preferred: Double =
                DiguesAvatarPalette.parseCoreHex(member.coreColor)
                .flatMap(DiguesAvatarPalette.oklchHue(of:))
                ?? DiguesAvatarPalette.fallbackHue(for: member.id)
            let collides = assigned.contains { DiguesAvatarPalette.angularDistance($0, preferred) < minSeparation }
            if !collides {
                assigned.append(preferred)
                resolved[member.id] = preferred
            } else {
                colliding.append((member, preferred))
            }
        }

        // Pass 2: place only the colliding members into the midpoint of the largest open angular gap.
        for entry in colliding {
            let sortedHues = assigned.sorted()
            var bestGap = -1.0
            var bestMid = entry.preferred
            for index in sortedHues.indices {
                let start = sortedHues[index]
                let end = index + 1 < sortedHues.count ? sortedHues[index + 1] : sortedHues[0] + 360.0
                let gap = end - start
                if gap > bestGap {
                    bestGap = gap
                    bestMid = DiguesAvatarPalette.normalizeHue(start + gap * 0.5)
                }
            }
            assigned.append(bestMid)
            resolved[entry.member.id] = bestMid
        }

        var quoteMap: [QuoteKey: Double] = [:]
        var ambiguousKeys: Set<QuoteKey> = []
        for member in ordered {
            guard let name = member.displayName, !name.isEmpty, let hue = resolved[member.id] else { continue }
            let key = QuoteKey(displayName: name, coreHex: DiguesAvatarPalette.parseCoreHex(member.coreColor))
            if quoteMap[key] != nil {
                ambiguousKeys.insert(key)
            } else {
                quoteMap[key] = hue
            }
        }
        for key in ambiguousKeys { quoteMap.removeValue(forKey: key) }

        self.huesByContactId = resolved
        self.huesByQuoteKey = quoteMap
    }

    func hue(for contactId: Int) -> Double? {
        huesByContactId[contactId]
    }

    func hue(forDisplayName displayName: String?, coreColor: String?) -> Double? {
        guard let displayName, !displayName.isEmpty else { return nil }
        return huesByQuoteKey[QuoteKey(displayName: displayName, coreHex: DiguesAvatarPalette.parseCoreHex(coreColor))]
    }
}

extension EnvironmentValues {
    @Entry var groupAvatarPalette = GroupAvatarPalette()
}

// MARK: - Style

public enum DiguesAvatarStyle: Sendable, Hashable {
    case peer(id: Int)
    case deviceMessages
    case savedMessages
    case contactRequests
    case archived(isActive: Bool)
    case deletedAccount
    case symbol(systemName: String, top: Color, bottom: Color)
    /// Initials on a gradient other than the one the id picks.
    case initials(top: Color, bottom: Color)
}
