import KaraokeCore
import SwiftUI

/// Sân khấu chữ: dòng đang hát ở giữa với màu chạy theo từng từ, hai dòng kế tiếp mờ bên dưới.
struct LyricsStage: View {
    let lines: [LyricLine]
    let time: Double
    @Environment(\.verticalSizeClass) private var verticalSize

    private var isCompact: Bool { verticalSize == .compact }

    var body: some View {
        let index = LyricClock.lineIndex(in: lines, at: time) ?? 0
        VStack(spacing: isCompact ? 14 : 28) {
            countdown
            if lines.indices.contains(index) {
                SungLine(line: lines[index], time: time, size: isCompact ? 34 : 38)
                    .id(index)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
            }
            ForEach(upcoming(after: index), id: \.self) { next in
                Text(lines[next].text)
                    .font(.system(size: isCompact ? 20 : 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.dim.opacity(next == index + 1 ? 0.9 : 0.5))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .animation(.easeOut(duration: 0.25), value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lines.indices.contains(index) ? lines[index].text : "Chưa có lời")
    }

    private func upcoming(after index: Int) -> [Int] {
        ((index + 1)..<(index + (isCompact ? 2 : 3))).filter(lines.indices.contains)
    }

    private var countdown: some View {
        let remaining = LyricClock.countdown(in: lines, at: time) ?? 0
        return HStack(spacing: 10) {
            ForEach(0..<3, id: \.self) { dot in
                Circle().fill(Theme.accent).frame(width: 10, height: 10).opacity(dot < remaining ? 1 : 0)
            }
        }
        .frame(height: 12)
    }
}

private struct SungLine: View {
    let line: LyricLine
    let time: Double
    let size: CGFloat

    var body: some View {
        FlowLayout(spacing: size * 0.26, lineSpacing: size * 0.2) {
            ForEach(Array(line.words.enumerated()), id: \.offset) { _, word in
                SungWord(text: word.text, progress: LyricClock.progress(of: word, at: time))
            }
        }
        .font(.system(size: size, weight: .bold, design: .rounded))
    }
}

private struct SungWord: View {
    let text: String
    let progress: Double

    var body: some View {
        Text(text)
            .foregroundStyle(Theme.text)
            .overlay {
                Text(text)
                    .foregroundStyle(Theme.accent)
                    .mask(alignment: .leading) {
                        GeometryReader { Rectangle().frame(width: $0.size.width * progress) }
                    }
            }
            .fixedSize()
    }
}

/// Xếp từ thành hàng, tự xuống dòng và canh giữa.
struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = self.rows(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(width: bounds.width, subviews: subviews) {
            var x = bounds.midX - row.width / 2
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extended = rows[rows.count - 1].width + (rows[rows.count - 1].items.isEmpty ? 0 : spacing) + size.width
            if extended > width, !rows[rows.count - 1].items.isEmpty { rows.append(Row()) }
            let last = rows.count - 1
            rows[last].width += (rows[last].items.isEmpty ? 0 : spacing) + size.width
            rows[last].items.append(index)
            rows[last].height = max(rows[last].height, size.height)
        }
        return rows
    }
}
