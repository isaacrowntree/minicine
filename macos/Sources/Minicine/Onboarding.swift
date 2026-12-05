import SwiftUI

/// First launch: ask where the videos live instead of assuming.
struct OnboardingView: View {
    @Environment(Library.self) private var lib
    @State private var chosen: [URL] = []
    @State private var appeared = false

    private var suggestions: [URL] {
        ["Downloads", "Movies"].map { Paths.home.appending(path: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) && !chosen.contains($0.standardizedFileURL) }
    }

    var body: some View {
        ZStack {
            Color.bg
            BackdropView()
            Ellipse().fill(Color.accent.opacity(0.16)).frame(width: 900, height: 500).blur(radius: 140).offset(y: -160)
            Ellipse().fill(Color(red: 0.7, green: 0.15, blue: 0.16).opacity(0.22)).frame(width: 700, height: 420).blur(radius: 140).offset(x: -260, y: 160)
            VStack(spacing: 26) {
                Text("MINICINE").font(.system(size: 30, weight: .heavy)).tracking(7).foregroundStyle(Color.accent)
                VStack(spacing: 10) {
                    Text("Where do your videos live?").font(.system(size: 34, weight: .bold)).tracking(-0.5).foregroundStyle(.white)
                    Text("Minicine shows the films and shows in the folders you choose, including their subfolders. You can change them any time in Settings.")
                        .font(.system(size: 15)).foregroundStyle(Color.dim).multilineTextAlignment(.center).frame(maxWidth: 480)
                }
                VStack(spacing: 8) {
                    ForEach(chosen, id: \.self) { url in
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill").foregroundStyle(Color.accent)
                            Text(url.path.replacingOccurrences(of: Paths.home.path, with: "~")).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.dim)
                                .modifier(Pressable { withAnimation(Motion.snappy) { chosen.removeAll { $0 == url } } })
                                .help("Remove")
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                        .transition(.scale(scale: 0.95).combined(with: .opacity))
                    }
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { url in
                            Label(url.lastPathComponent, systemImage: "plus")
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(Color.white.opacity(0.08), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
                                .modifier(Pressable { withAnimation(Motion.snappy) { chosen.append(url.standardizedFileURL) } })
                        }
                        Label("Choose Folders…", systemImage: "folder.badge.plus")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Color.white.opacity(0.14), in: Capsule())
                            .modifier(Pressable {
                                let picked = FolderPanel.pick().map(\.standardizedFileURL).filter { !chosen.contains($0) }
                                withAnimation(Motion.snappy) { chosen += picked }
                            })
                    }
                    .padding(.top, chosen.isEmpty ? 0 : 6)
                }
                .frame(width: 480)
                HStack(spacing: 12) {
                    Pill(label: "Not now") { withAnimation(Motion.spring) { lib.finishOnboarding(with: []) } }
                    Pill(label: chosen.isEmpty ? "Continue" : "Show my videos", icon: "arrow.right", primary: true) {
                        withAnimation(Motion.spring) { lib.finishOnboarding(with: chosen) }
                    }
                    .opacity(chosen.isEmpty ? 0.4 : 1)
                    .allowsHitTesting(!chosen.isEmpty)
                }
                .padding(.top, 6)
            }
            .padding(40)
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 14)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onAppear { withAnimation(Motion.spring.delay(0.1)) { appeared = true } }
    }
}
