import SwiftUI

/// Decorative artwork shared by the welcome screen and the Mac setup sidebar.
struct VaultArtwork: View {
    private let violet = Color(red: 0.48, green: 0.43, blue: 0.91)
    private let ink = Color(red: 0.13, green: 0.12, blue: 0.22)

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / 320, proxy.size.height / 260)
            artwork.scaleEffect(scale)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(320 / 260, contentMode: .fit)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var artwork: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [violet.opacity(0.18), violet.opacity(0)],
                                          center: .center, startRadius: 25, endRadius: 150))
                .frame(width: 300, height: 300)
            Ellipse().fill(violet.opacity(0.28)).frame(width: 164, height: 15)
                .blur(radius: 12).offset(y: 96)

            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(violet)
                    .frame(width: 90, height: 58).offset(x: -52, y: -34)
                RoundedRectangle(cornerRadius: 16)
                    .fill(LinearGradient(colors: [violet, ink], startPoint: .top, endPoint: .bottomTrailing))
                    .frame(width: 194, height: 120).offset(y: 12)
                sheet(isFront: false).rotationEffect(.degrees(-12)).offset(x: -20, y: -27)
                sheet(isFront: true).rotationEffect(.degrees(8)).offset(x: 17, y: -31)
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.83, green: 0.82, blue: 1),
                                                   Color(red: 0.66, green: 0.63, blue: 0.99), violet],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.4)))
                    .frame(width: 206, height: 108)
                    .rotation3DEffect(.degrees(-12), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
                    .shadow(color: ink.opacity(0.1), radius: 6, y: -2)
                    .offset(y: 33)
                Circle()
                    .fill(LinearGradient(colors: [.white, Color(white: 0.95)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 57, height: 57)
                    .shadow(color: ink.opacity(0.12), radius: 1, y: 2)
                    .shadow(color: ink.opacity(0.16), radius: 9, y: 5)
                    .overlay {
                        Image(systemName: "lock.fill").font(.system(size: 24, weight: .medium))
                            .foregroundStyle(ink)
                    }.offset(y: 30)
            }
            .rotationEffect(.degrees(-5)).offset(y: 9)

            Image(systemName: "sparkle").font(.system(size: 22)).foregroundStyle(violet).offset(x: 116, y: -61)
            Image(systemName: "sparkle").font(.system(size: 11)).foregroundStyle(violet.opacity(0.7)).offset(x: 132, y: -78)
            Image(systemName: "sparkle").font(.system(size: 15)).foregroundStyle(violet.opacity(0.8)).offset(x: -127, y: 38)
        }
        .frame(width: 320, height: 260)
    }

    private func sheet(isFront: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5).fill(violet.opacity(0.2))
                    .frame(width: 24, height: 24)
                    .overlay {
                        Image(systemName: isFront ? "person.fill" : "doc.text.fill")
                            .font(.system(size: 14)).foregroundStyle(violet)
                    }
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(ink.opacity(0.57)).frame(width: 55, height: 5)
                    Capsule().fill(ink.opacity(0.17)).frame(width: 36, height: 4)
                }
            }
            ForEach(0..<3) { line in
                Capsule().fill(ink.opacity(0.12)).frame(width: line == 2 ? 68 : 100, height: 4)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 132, height: 142)
        .background(isFront ? Color.white : Color(red: 0.94, green: 0.93, blue: 1), in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: ink.opacity(0.13), radius: 9, y: 3)
    }
}
