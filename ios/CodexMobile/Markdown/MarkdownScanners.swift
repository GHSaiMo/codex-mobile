// Adapted from Multigravity. See ../../Multigravity-LICENSE.txt.
import Foundation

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
