import SwiftUI

struct BottomNavigation: View {
    enum Item: String, CaseIterable {
        case home = "Home"
        case folders = "Folders"
        case favorites = "Favorites"

        var symbol: String {
            switch self {
            case .home: "house"
            case .folders: "folder"
            case .favorites: "star"
            }
        }
    }

    let selection: Item
    let onSelect: (Item) -> Void
    let onScan: () -> Void
    @Namespace private var activeTab

    var body: some View {
        HStack(spacing: WispStyle.Space.barGap) {
            HStack(spacing: 0) {
                ForEach(Item.allCases, id: \.self) { item in
                    tab(item).matchedGeometryEffect(id: item, in: activeTab)
                }
            }
            .background {
                Capsule().fill(WispStyle.paper)
                    .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                    .padding(.vertical, 5)
                    .matchedGeometryEffect(id: selection, in: activeTab, isSource: false)
                    .allowsHitTesting(false)
            }
            .wispAnimation(.navigation, value: selection)
            .padding(.horizontal, 5)
            .background(WispStyle.surface, in: Capsule())

            Button(action: onScan) {
                Image(systemName: "doc.viewfinder")
                    .font(.system(size: WispStyle.Icon.scan, weight: .medium))
                    .foregroundStyle(WispStyle.paper)
                    .frame(width: WispStyle.barHeight, height: WispStyle.barHeight)
                    .background(WispStyle.ink, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel("Scan document")
            .accessibilityIdentifier("scan")
        }
        .buttonStyle(.wispPress)
        .padding(.vertical, WispStyle.Space.barInset)
    }

    private func tab(_ item: Item) -> some View {
        let selected = selection == item
        return Button {
            onSelect(item)
        } label: {
            VStack(spacing: WispStyle.Space.tabGap) {
                Image(systemName: item.symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .font(.system(size: WispStyle.Icon.tab, weight: .medium))
                    .frame(height: WispStyle.Icon.tab + 2)
                Text(item.rawValue)
                    .font(WispStyle.Typography.tab)
                    .fontWeight(selected ? .bold : .medium)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: WispStyle.barHeight)
            .foregroundStyle(selected ? WispStyle.ink : WispStyle.secondary)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("navigation.\(item.rawValue.lowercased())")
    }
}
