// Adapted from Multigravity's MarkdownContentView+Blocks and +Images.
// See ../../Multigravity-LICENSE.txt.
import SwiftUI

extension EnvironmentValues {
    @Entry var isShareExport = false
    @Entry var markdownAvailableWidth: CGFloat? = nil
}

struct ExportAwareHorizontalScroll<Content: View>: View {
    @Environment(\.isShareExport) private var isShareExport
    @ViewBuilder let content: () -> Content

    var body: some View {
        if isShareExport {
            content()
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                content()
            }
        }
    }
}

private final class StreamingTableWidthLock {
    var lockedWidths: [CGFloat] = []

    func apply(computed: [CGFloat], isStreaming: Bool) -> [CGFloat] {
        guard isStreaming else {
            lockedWidths.removeAll(keepingCapacity: true)
            return computed
        }
        if lockedWidths.count != computed.count {
            lockedWidths = computed
            return computed
        }
        var merged = computed
        for i in 0..<computed.count {
            if lockedWidths[i] > merged[i] {
                merged[i] = lockedWidths[i]
            } else {
                lockedWidths[i] = merged[i]
            }
        }
        return merged
    }
}

/// 表格：按内容自适应列宽并支持横向滚动，不强行压缩列宽。
/// 短列保持单行完整显示；长文本列按舒适阅读宽度自动换行，总宽超出容器时交由外层横向滚动。
/// 通过 `markdownAvailableWidth` 环境值在首帧同步提供准确宽度，避免 LazyVStack 懒加载挂载后二次排版引发高度跳变。
struct MarkdownAutoTable<Content: View>: View {
    @Environment(\.isShareExport) private var isShareExport
    @Environment(\.markdownAvailableWidth) private var envAvailableWidth
    let columnCount: Int
    let hasHeader: Bool
    var isStreaming: Bool = false
    @ViewBuilder let content: () -> Content
    @State private var measuredWidth: CGFloat = 0
    @State private var widthLock = StreamingTableWidthLock()

    private var effectiveWidth: CGFloat {
        measuredWidth > 0 ? measuredWidth : (envAvailableWidth ?? 0)
    }

    var body: some View {
        ExportAwareHorizontalScroll {
            AutoTableLayout(
                columnCount: columnCount,
                hasHeader: hasHeader,
                availableWidth: effectiveWidth,
                isShareExport: isShareExport,
                isStreaming: isStreaming,
                widthLock: widthLock
            ) {
                content()
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width.rounded()
        } action: { newWidth in
            guard newWidth > 0 else { return }
            let current = measuredWidth > 0 ? measuredWidth : (envAvailableWidth ?? 0)
            let hasEnvWidth = (envAvailableWidth ?? 0) > 0
            let threshold: CGFloat = isStreaming ? 8.0 : (hasEnvWidth ? 4.0 : 1.5)
            if abs(current - newWidth) > threshold {
                DispatchQueue.main.async {
                    let liveCurrent = measuredWidth > 0 ? measuredWidth : (envAvailableWidth ?? 0)
                    if abs(liveCurrent - newWidth) > threshold {
                        measuredWidth = newWidth
                    }
                }
            }
        }
    }
}

private struct AutoTableLayout: Layout {
    let columnCount: Int
    let hasHeader: Bool
    let availableWidth: CGFloat
    let isShareExport: Bool
    let isStreaming: Bool
    let widthLock: StreamingTableWidthLock

    private func defaultCap(for column: Int, limit: CGFloat) -> CGFloat {
        switch columnCount {
        case 1:
            return max(limit, 260)
        case 2:
            return column == 0 ? 180 : 320
        default:
            return 260
        }
    }

    private func columnWidths(_ subviews: Subviews, limit: CGFloat) -> [CGFloat] {
        var maxW = [CGFloat](repeating: 44, count: columnCount)
        var headerW = [CGFloat](repeating: 0, count: columnCount)

        let totalRows = (subviews.count + columnCount - 1) / columnCount
        let shouldSampleRows = !isShareExport && totalRows > 24
        if shouldSampleRows {
            // Sample header + first 16 data rows + last 8 rows to avoid O(totalCells) unbounded
            // single-line intrinsic scans on massive 80+ row tables during first-frame layout.
            let headRowLimit = min(totalRows, hasHeader ? 17 : 16)
            let tailRowStart = max(headRowLimit, totalRows - 8)
            for r in 0..<headRowLimit {
                for c in 0..<columnCount {
                    let i = r * columnCount + c
                    guard i < subviews.count else { break }
                    let singleW = ceil(subviews[i].sizeThatFits(.unspecified).width)
                    maxW[c] = max(maxW[c], singleW)
                    if hasHeader && i < columnCount {
                        headerW[c] = singleW
                    }
                }
            }
            for r in tailRowStart..<totalRows {
                for c in 0..<columnCount {
                    let i = r * columnCount + c
                    guard i < subviews.count else { break }
                    let singleW = ceil(subviews[i].sizeThatFits(.unspecified).width)
                    maxW[c] = max(maxW[c], singleW)
                }
            }
        } else {
            for (i, v) in subviews.enumerated() {
                let c = i % columnCount
                let singleW = ceil(v.sizeThatFits(.unspecified).width)
                maxW[c] = max(maxW[c], singleW)
                if hasHeader && i < columnCount {
                    headerW[c] = singleW
                }
            }
        }

        let sumMax = maxW.reduce(0, +)
        if limit > 0 && sumMax <= limit {
            return widthLock.apply(computed: maxW, isStreaming: isStreaming)
        }

        var widths = (0..<columnCount).map { c -> CGFloat in
            let cap = max(defaultCap(for: c, limit: limit), min(headerW[c], 280))
            return min(maxW[c], cap)
        }

        let sumWidths = widths.reduce(0, +)
        if limit > 0 && sumWidths < limit {
            let extraNeeded = (0..<columnCount).reduce(CGFloat(0)) { $0 + (maxW[$1] - widths[$1]) }
            if extraNeeded > 0 {
                let grow = min(1.0, (limit - sumWidths) / extraNeeded)
                for c in 0..<columnCount where maxW[c] > widths[c] {
                    widths[c] = floor(widths[c] + (maxW[c] - widths[c]) * grow)
                }
            }
        } else if isShareExport && limit > 0 && sumWidths > limit {
            let floors = (0..<columnCount).map { c in
                min(maxW[c], max(min(headerW[c], 120), 64))
            }
            let sumFloors = floors.reduce(0, +)
            if sumFloors >= limit {
                return Array(repeating: limit / CGFloat(columnCount), count: columnCount)
            }
            let t = (limit - sumFloors) / (sumWidths - sumFloors)
            widths = (0..<columnCount).map { c in
                floor(floors[c] + (widths[c] - floors[c]) * t)
            }
        }

        return widthLock.apply(computed: widths, isStreaming: isStreaming)
    }

    private func containerLimit(for proposal: ProposedViewSize) -> CGFloat {
        if isShareExport, let w = proposal.width, w.isFinite, w > 0 {
            return w
        }
        if availableWidth > 0 {
            return availableWidth
        }
        if let w = proposal.width, w.isFinite, w > 0 {
            return w
        }
        return 320
    }

    private func rowHeights(_ subviews: Subviews, widths: [CGFloat]) -> [CGFloat] {
        let rows = (subviews.count + columnCount - 1) / columnCount
        return (0..<rows).map { r in
            (0..<columnCount).compactMap { c -> CGFloat? in
                let i = r * columnCount + c
                guard i < subviews.count else { return nil }
                return ceil(subviews[i].sizeThatFits(ProposedViewSize(width: widths[c], height: nil)).height)
            }.max() ?? 0
        }
    }

    struct Cache {
        var limit: CGFloat = -1
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
        var totalSize: CGSize = .zero
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.limit = -1
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard columnCount > 0, !subviews.isEmpty else { return .zero }
        let limit = containerLimit(for: proposal)
        if abs(cache.limit - limit) < 0.5 && cache.widths.count == columnCount && !cache.heights.isEmpty {
            return cache.totalSize
        }
        let widths = columnWidths(subviews, limit: limit)
        let heights = rowHeights(subviews, widths: widths)
        let totalSize = CGSize(width: widths.reduce(0, +), height: heights.reduce(0, +))
        cache.limit = limit
        cache.widths = widths
        cache.heights = heights
        cache.totalSize = totalSize
        return totalSize
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard columnCount > 0, !subviews.isEmpty else { return }
        let limit = containerLimit(for: proposal)
        let widths: [CGFloat]
        let heights: [CGFloat]
        if abs(cache.limit - limit) < 0.5 && cache.widths.count == columnCount && !cache.heights.isEmpty {
            widths = cache.widths
            heights = cache.heights
        } else {
            widths = columnWidths(subviews, limit: limit)
            heights = rowHeights(subviews, widths: widths)
            cache.limit = limit
            cache.widths = widths
            cache.heights = heights
            cache.totalSize = CGSize(width: widths.reduce(0, +), height: heights.reduce(0, +))
        }
        var y = bounds.minY
        for (r, h) in heights.enumerated() {
            var x = bounds.minX
            for c in 0..<columnCount {
                let i = r * columnCount + c
                if i < subviews.count {
                    subviews[i].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: widths[c], height: h))
                }
                x += widths[c]
            }
            y += h
        }
    }
}
