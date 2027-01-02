// Adapted from Multigravity's LatexCodeBlockView.swift. See ../../Multigravity-LICENSE.txt.
import SwiftUI
import UIKit

/// Interactive fenced LaTeX / TeX code block card aligned 1:1 with MermaidDiagramView & CodePanel.
/// - Pure math formulas default to rendered KaTeX with a compact header toggle (`公式` | `代码`);
///   if KaTeX rejects the syntax, it silently falls back to highlighted source with no error banner.
/// - LaTeX documents containing math default to syntax-highlighted code with a compact toggle (`代码` | `预览`).
struct LatexCodeBlockView: View {
    enum BlockMode: Hashable {
        case rendered
        case code
    }

    let lang: String
    let code: String
    let kind: LaTeXDocumentConverter.LatexCodeBlockKind
    let bodyScale: CGFloat
    let codeScale: CGFloat
    let isStreaming: Bool
    var openDocument: ((DocumentReference) -> Void)? = nil
    var openImage: ((DocumentReference) -> Void)? = nil
    var depth: Int = 0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isShareExport) private var isShareExport
    @Environment(\.markdownAvailableWidth) private var markdownAvailableWidth

    @State private var viewMode: BlockMode
    @State private var rendered: RenderedMathFormula? = nil
    @State private var formulaFailed: Bool = false
    @State private var isCopied: Bool = false

    init(
        lang: String,
        code: String,
        kind: LaTeXDocumentConverter.LatexCodeBlockKind,
        bodyScale: CGFloat = 1.0,
        codeScale: CGFloat = 1.0,
        isStreaming: Bool = false,
        openDocument: ((DocumentReference) -> Void)? = nil,
        openImage: ((DocumentReference) -> Void)? = nil,
        depth: Int = 0
    ) {
        self.lang = lang
        self.code = code
        self.kind = kind
        self.bodyScale = bodyScale
        self.codeScale = codeScale
        self.isStreaming = isStreaming
        self.openDocument = openDocument
        self.openImage = openImage
        self.depth = depth
        if case .pureFormula = kind {
            self._viewMode = State(initialValue: .rendered)
        } else {
            self._viewMode = State(initialValue: .code)
        }
    }

    private var pureFormulaLatex: String? {
        if case .pureFormula(let latex) = kind { return latex }
        return nil
    }

    private var isPureFormula: Bool {
        pureFormulaLatex != nil
    }

    private var fontSize: CGFloat {
        15.5 * bodyScale
    }

    private var effectiveIsDark: Bool {
        colorScheme == .dark
    }

    private var renderTaskKey: String {
        "\(pureFormulaLatex ?? "")|\(fontSize)|\(effectiveIsDark)"
    }

    var body: some View {
        let style = CodeLanguageStyle.resolve(lang.isEmpty ? "latex" : lang)
        let activeFormula: RenderedMathFormula? = {
            guard let latex = pureFormulaLatex else { return nil }
            return rendered ?? KaTeXRenderEngine.shared.cached(
                latex: latex,
                displayMode: true,
                fontSize: fontSize,
                isDark: effectiveIsDark,
                includeDisk: isShareExport
            )
        }()

        VStack(alignment: .leading, spacing: 0) {
            // Header Bar (aligned with MermaidDiagramView & ChatMarkdown.codePanel)
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: style.icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(style.accent)
                    Text(style.displayName)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(style.accent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: 4)

                if !isShareExport {
                    if !(isPureFormula && formulaFailed) {
                        let tabs: [(mode: BlockMode, title: String)] = isPureFormula
                            ? [(.rendered, String(localized: "公式")), (.code, String(localized: "代码"))]
                            : [(.code, String(localized: "代码")), (.rendered, String(localized: "预览"))]
                        HStack(spacing: 2) {
                            ForEach(tabs, id: \.mode) { tab in
                                Button(action: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        viewMode = tab.mode
                                    }
                                }) {
                                    Text(tab.title)
                                        .font(.system(size: 11, weight: viewMode == tab.mode ? .semibold : .regular))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 3)
                                        .background(viewMode == tab.mode ? Color(uiColor: .systemBackground) : Color.clear)
                                        .foregroundStyle(viewMode == tab.mode ? Color.primary : Color.secondary)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .shadow(color: viewMode == tab.mode ? Color.black.opacity(0.08) : Color.clear, radius: 1, y: 0.5)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2)
                        .background(Color(uiColor: .quaternarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                    }

                    Button(action: {
                        let formatted = code.hasSuffix("\n") ? code : "\(code)\n"
                        UIPasteboard.general.string = formatted
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        CopiedHUD.show(String(localized: "已复制代码"))
                        withAnimation { isCopied = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            isCopied = false
                        }
                    }) {
                        HStack(spacing: 3) {
                            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 10))
                            Text(isCopied ? String(localized: "已复制") : String(localized: "复制"))
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(isCopied ? Color.indigo : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("复制代码")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(uiColor: .tertiarySystemBackground).opacity(0.85))

            Divider().opacity(0.4)

            if viewMode == .rendered && !(isPureFormula && formulaFailed) {
                if let latex = pureFormulaLatex {
                    formulaBody(latex: latex, activeFormula: activeFormula)
                } else {
                    let previewMd = LaTeXDocumentConverter.toMarkdown(code)
                    ChatMarkdown(
                        source: previewMd,
                        streaming: false,
                        openDocument: openDocument,
                        openImage: openImage,
                        depth: depth + 1
                    )
                    .environment(\.markdownAvailableWidth, markdownAvailableWidth.map { max($0 - 24, 160) })
                    .padding(12)
                }
            } else {
                highlightedCodeBody
            }
        }
        .background(Color(uiColor: .tertiarySystemBackground).opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(effectiveIsDark ? 0.12 : 0.08), lineWidth: 0.7)
        )
        .task(id: renderTaskKey) {
            guard let latex = pureFormulaLatex, !isShareExport else { return }
            if let hit = KaTeXRenderEngine.shared.cached(
                latex: latex,
                displayMode: true,
                fontSize: fontSize,
                isDark: effectiveIsDark
            ) {
                rendered = hit
                formulaFailed = false
                return
            }
            if isStreaming {
                try? await Task.sleep(nanoseconds: 260_000_000)
                guard !Task.isCancelled else { return }
            }
            let result = await KaTeXRenderEngine.shared.render(
                latex: latex,
                displayMode: true,
                fontSize: fontSize,
                isDark: effectiveIsDark
            )
            guard !Task.isCancelled else { return }
            rendered = result
            if result == nil {
                formulaFailed = true
                viewMode = .code
            }
        }
    }

    @ViewBuilder
    private func formulaBody(latex: String, activeFormula: RenderedMathFormula?) -> some View {
        Group {
            if let formula = activeFormula {
                if isShareExport {
                    Image(uiImage: formula.image)
                        .interpolation(.high)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: formula.width, maxHeight: formula.height)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    ViewThatFits(in: .horizontal) {
                        Image(uiImage: formula.image)
                            .interpolation(.high)
                            .resizable()
                            .frame(width: formula.width, height: formula.height)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 2)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Image(uiImage: formula.image)
                                .interpolation(.high)
                                .resizable()
                                .frame(width: formula.width, height: formula.height)
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 2)
                        }
                    }
                }
            } else {
                let fallbackText = MathSymbolProcessor.cleanMathExpression(
                    latex.replacingOccurrences(of: #"\\\\"#, with: "\n")
                )
                ViewThatFits(in: .horizontal) {
                    Text(fallbackText)
                        .font(.system(size: 15.5 * bodyScale, design: .serif))
                        .foregroundStyle(.primary)
                        .lineSpacing(4)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, alignment: .center)
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(fallbackText)
                            .font(.system(size: 15.5 * bodyScale, design: .serif))
                            .foregroundStyle(.primary)
                            .lineSpacing(4)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(.horizontal, 14)
                    }
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var highlightedCodeBody: some View {
        let highlighted = CodeSyntaxHighlighter.highlight(
            code: code,
            language: lang.isEmpty ? "latex" : lang,
            isDark: effectiveIsDark,
            isStreaming: isStreaming
        )
        ExportAwareHorizontalScroll {
            Text(highlighted)
                .font(.system(size: 12.5 * codeScale, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .padding(12)
        }
        .environment(\.layoutDirection, .leftToRight)
        .fixedSize(horizontal: false, vertical: true)
    }
}
