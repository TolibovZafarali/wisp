import SwiftUI

extension WispStyle {
    enum Typography {
        static let title: CGFloat = 40
        static let document: CGFloat = 18
        static let section = Font.title2.bold()
        static let search = Font.body
        static let detail = Font.subheadline
        static let tab = Font.caption.weight(.medium)
    }

    enum Space {
        static let page: CGFloat = 22
        static let headerTop: CGFloat = 14
        static let headerBottom: CGFloat = 20
        static let sectionTop: CGFloat = 30
        static let sectionBottom: CGFloat = 4
        static let rowInset: CGFloat = 15
        static let minimumRowInset: CGFloat = 7
        static let thumbnailGap: CGFloat = 16
        static let textGap: CGFloat = 5
        static let fieldInset: CGFloat = 14
        static let fieldGap: CGFloat = 10
        static let barGap: CGFloat = 12
        static let barInset: CGFloat = 12
        static let tabGap: CGFloat = 4
    }

    enum Icon {
        static let search: CGFloat = 20
        static let document = CGSize(width: 44, height: 56)
        static let tab: CGFloat = 23
        static let scan: CGFloat = 31
    }

    static let minimumTap: CGFloat = 44
    static let fieldHeight: CGFloat = 52
    static let barHeight: CGFloat = 68
}

extension View {
    func wispCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .wispSurface()
    }
}

struct WispBadge: View {
    let symbol: String
    init(_ symbol: String) { self.symbol = symbol }

    var body: some View {
        Image(systemName: symbol).font(.system(size: 28, weight: .medium))
            .frame(width: 72, height: 72)
            .background(WispStyle.surface, in: Circle())
            .accessibilityHidden(true)
    }
}
