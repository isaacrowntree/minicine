import SwiftUI

/// While the first scan runs: the page's own shape (banner, rows of cards) in soft placeholders that pulse, like the
/// Apple TV app. Real cards then appear in the same places, so nothing jumps. No spinner, no "Loading…".
struct SkeletonHome: View {
    let width: CGFloat
    let heroHeight: CGFloat
    let pad: CGFloat
    let cardW: CGFloat
    let gap: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = false

    var body: some View {
        let cards = max(1, Int((width - pad) / (cardW + gap)) + 1)
        VStack(alignment: .leading, spacing: 0) {
            // Banner: a dim wash with the title, overview and buttons where the real ones go.
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [Color.panel, Color.bg], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 14) {
                    block(width: min(420, width * 0.32), height: 46, radius: 8)
                    block(width: min(300, width * 0.24), height: 13)
                    VStack(alignment: .leading, spacing: 8) {
                        block(width: min(520, width * 0.4), height: 12)
                        block(width: min(460, width * 0.35), height: 12)
                    }
                    HStack(spacing: 12) {
                        block(width: 112, height: 38, radius: 19)
                        block(width: 112, height: 38, radius: 19)
                    }
                    .padding(.top, 6)
                }
                .padding(.horizontal, pad)
                .padding(.bottom, 100)
            }
            .frame(height: heroHeight)
            VStack(alignment: .leading, spacing: 0) { ForEach(0..<3, id: \.self) { r in
                VStack(alignment: .leading, spacing: 8) {
                    block(width: [170, 130, 150][r], height: 17).padding(.horizontal, pad)
                    HStack(spacing: gap) {
                        ForEach(0..<cards, id: \.self) { c in
                            VStack(alignment: .leading, spacing: 6) {
                                RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.055))
                                    .frame(width: cardW, height: cardW * 9 / 16)
                                block(width: cardW * [0.6, 0.45, 0.7, 0.5][(r + c) % 4], height: 10)
                            }
                            // A slow wave across each row rather than everything blinking at once.
                            .opacity(lit ? 1 : 0.45)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 1.1).repeatForever().delay(Double(c) * 0.12 + Double(r) * 0.2), value: lit)
                        }
                    }
                    .padding(.horizontal, pad)
                    .padding(.vertical, 12)
                }
                .padding(.bottom, 22)
            } }
            .padding(.top, -60)
        }
        .frame(width: width, alignment: .leading)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading your library")
        .onAppear { lit = true }
    }

    private func block(width: CGFloat, height: CGFloat, radius: CGFloat = 4) -> some View {
        RoundedRectangle(cornerRadius: radius).fill(.white.opacity(0.07)).frame(width: width, height: height)
    }
}

/// Nothing to show: one symbol, a headline, a sentence and one action, centred.
struct EmptyMessage<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(Color.accent)
                .frame(width: 88, height: 88)
                .background(Color.accent.opacity(0.1), in: Circle())
                .overlay(Circle().strokeBorder(Color.accent.opacity(0.18)))
                .padding(.bottom, 22)
            Text(title).font(.system(size: 24, weight: .bold)).multilineTextAlignment(.center)
            Text(message)
                .font(.system(size: 14)).foregroundStyle(Color.dim)
                .multilineTextAlignment(.center).lineSpacing(3)
                .frame(maxWidth: 420)
                .padding(.top, 8)
            HStack(spacing: 12) { actions }.padding(.top, 24)
        }
        .frame(maxWidth: .infinity)
        .transition(.opacity)
    }
}
