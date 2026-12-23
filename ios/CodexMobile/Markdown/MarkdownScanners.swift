// Adapted from Multigravity. See ../../Multigravity-LICENSE.txt.
import Foundation

nonisolated enum LaTeXDocumentConverter {
    public nonisolated static let topLevelMathEnvNames: Set<String> = [
        "equation", "equation*",
        "align", "align*", "aligned",
        "alignat", "alignat*", "alignedat",
        "gather", "gather*", "gathered",
        "multline", "multline*",
        "flalign", "flalign*",
        "eqnarray", "eqnarray*",
        "subequations", "split",
        "cases", "dcases", "rcases",
        "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix"
    ]
    public nonisolated static func matchTopLevelMathEnvOpen(_ trimmed: String) -> String? {
        guard trimmed.hasPrefix(#"\begin{"#) else { return nil }
        let afterOpen = trimmed.index(trimmed.startIndex, offsetBy: 7)
        guard let closeBrace = trimmed[afterOpen...].firstIndex(of: "}") else { return nil }
        let envName = trimmed[afterOpen..<closeBrace].trimmingCharacters(in: .whitespaces)
        return topLevelMathEnvNames.contains(envName) ? envName : nil
    }

    public nonisolated static func countMathEnvDelta(in line: String, envName: String) -> Int {
        guard !line.isEmpty, !envName.isEmpty, line.contains(envName) else { return 0 }
        let openToken = "\\begin{\(envName)}"
        let closeToken = "\\end{\(envName)}"
        var delta = 0
        var searchStart = line.startIndex
        while let r = line.range(of: openToken, range: searchStart..<line.endIndex) {
            delta += 1
            searchStart = r.upperBound
        }
        searchStart = line.startIndex
        while let r = line.range(of: closeToken, range: searchStart..<line.endIndex) {
            delta -= 1
            searchStart = r.upperBound
        }
        return delta
    }
}

nonisolated enum MarkdownContentView {
    public nonisolated static func splitCodeSpans(in text: String) -> [(content: String, isCode: Bool)] {
        guard text.contains("`") else {
            return [(content: text, isCode: false)]
        }

        var segments: [(content: String, isCode: Bool)] = []
        let chars = Array(text)
        var i = 0
        var lastIdx = 0

        while i < chars.count {
            if chars[i] == "`" {
                let tickStart = i
                while i < chars.count && chars[i] == "`" {
                    i += 1
                }
                let tickLen = i - tickStart

                var closeFound = false
                var j = i
                while j < chars.count {
                    if chars[j] == "`" {
                        let cStart = j
                        while j < chars.count && chars[j] == "`" {
                            j += 1
                        }
                        if (j - cStart) == tickLen {
                            closeFound = true
                            if tickStart > lastIdx {
                                segments.append((String(chars[lastIdx..<tickStart]), false))
                            }
                            segments.append((String(chars[tickStart..<j]), true))
                            i = j
                            lastIdx = j
                            break
                        }
                    } else {
                        j += 1
                    }
                }
                if !closeFound {
                    i = tickStart + tickLen
                }
            } else {
                i += 1
            }
        }
        if lastIdx < chars.count {
            segments.append((String(chars[lastIdx..<chars.count]), false))
        }
        return segments
    }

    public nonisolated static func codeSpanIndexSet(in text: String) -> IndexSet {
        guard text.contains("`") else { return IndexSet() }
        var occupied = IndexSet()
        var loc = 0
        for seg in splitCodeSpans(in: text) {
            let len = (seg.content as NSString).length
            if seg.isCode && len > 0 {
                occupied.insert(integersIn: loc ..< (loc + len))
            }
            loc += len
        }
        return occupied
    }
}
