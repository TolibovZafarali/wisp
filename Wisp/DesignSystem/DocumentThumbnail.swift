import SwiftUI

struct DocumentThumbnail: View {
    let kind: Document.Kind

    var body: some View {
        Canvas { context, size in
            // Draw each miniature on the same 44 by 56 point page.
            context.scaleBy(x: size.width / 44, y: size.height / 56)
            let page = Page(context: context)
            page.outline()
            switch kind {
            case .insurance: page.insurance()
            case .lease: page.lease()
            case .payStub: page.payStub()
            case .taxReturn: page.taxReturn()
            case .utilityBill: page.utilityBill()
            case .file: break
            }
        }
        .frame(width: WispStyle.Icon.document.width, height: WispStyle.Icon.document.height)
        .accessibilityHidden(true)
    }
}

private struct Page {
    let context: GraphicsContext
    private let ink = GraphicsContext.Shading.color(WispStyle.ink)

    func outline() {
        let sheet = Path(roundedRect: CGRect(x: 0.5, y: 0.5, width: 43, height: 55), cornerRadius: 4)
        context.fill(sheet, with: .color(WispStyle.paper))
        context.stroke(sheet, with: .color(WispStyle.separator), lineWidth: 1)
    }

    func insurance() {
        symbol("car.fill", in: CGRect(x: 5, y: 6, width: 14, height: 10))
        line(23, 7, 16, weight: 2)
        line(23, 12, 12)
        line(5, 20, 34, weight: 1.5)
        lines(at: 25, widths: [13, 10, 14], x: 5)
        lines(at: 25, widths: [15, 13, 11], x: 24)
        lines(at: 41, widths: [34, 28, 19])
    }

    func lease() {
        symbol("house.fill", in: CGRect(x: 5, y: 5, width: 11, height: 10))
        line(19, 7, 20, weight: 2)
        line(19, 12, 15)
        lines(at: 20, widths: [34, 32, 34, 24])
        lines(at: 38, widths: [34, 28])
        var signature = Path()
        signature.move(to: CGPoint(x: 23, y: 50))
        signature.addCurve(to: CGPoint(x: 29, y: 50), control1: CGPoint(x: 34, y: 39), control2: CGPoint(x: 25, y: 54))
        signature.addCurve(to: CGPoint(x: 39, y: 48), control1: CGPoint(x: 36, y: 44), control2: CGPoint(x: 30, y: 51))
        context.stroke(signature, with: ink, lineWidth: 0.9)
    }

    func payStub() {
        line(5, 6, 18, weight: 2.5)
        line(5, 12, 13)
        symbol("dollarsign", in: CGRect(x: 32, y: 5, width: 6, height: 10))
        line(5, 19, 34, weight: 2)
        for y: CGFloat in [24, 28, 32, 36] {
            line(5, y, 11)
            line(21, y, 5)
            line(31, y, 8)
        }
        line(5, 41, 34)
        line(5, 46, 12, weight: 2)
        line(27, 46, 12, weight: 2)
    }

    func taxReturn() {
        let heading = Text("1040").font(.system(size: 8, weight: .heavy)).foregroundColor(WispStyle.ink)
        context.draw(heading, at: CGPoint(x: 4, y: 9), anchor: .leading)
        line(28, 6, 11, weight: 1.5)
        line(28, 11, 9)
        line(5, 16, 34, weight: 1.5)
        for y: CGFloat in [21, 27, 33, 39, 45] {
            line(5, y, 3, weight: 1.5)
            line(11, y, 12)
            line(5, y + 3, 34, weight: 0.5)
        }
        line(27, 17, 0.7, weight: 31)
        line(38.5, 17, 0.5, weight: 31)
    }

    func utilityBill() {
        symbol("bolt.fill", in: CGRect(x: 6, y: 5, width: 9, height: 13))
        line(19, 7, 20, weight: 2)
        line(19, 12, 14)
        lines(at: 22, widths: [34, 27])
        for (index, height) in [6, 9, 7, 11, 13, 8, 10, 6, 8].enumerated() {
            line(5 + CGFloat(index) * 4, 44 - CGFloat(height), 2, weight: CGFloat(height))
        }
        line(5, 48, 34)
    }

    private func symbol(_ name: String, in rect: CGRect) {
        var image = context.resolve(Image(systemName: name))
        image.shading = ink
        context.draw(image, in: rect)
    }

    private func lines(at top: CGFloat, widths: [CGFloat], x: CGFloat = 5) {
        for (index, width) in widths.enumerated() {
            line(x, top + CGFloat(index) * 4, width)
        }
    }

    private func line(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, weight: CGFloat = 1) {
        let bar = CGRect(x: x, y: y, width: width, height: weight)
        context.fill(Path(roundedRect: bar, cornerRadius: min(width, weight) / 2),
                     with: weight > 1 ? ink : .color(WispStyle.secondary))
    }
}
