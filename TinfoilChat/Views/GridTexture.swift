//
//  GridTexture.swift
//  TinfoilChat
//

import SwiftUI

struct GridTexture: View {
    let isDarkMode: Bool
    var tinted = false
    @Environment(\.accent) private var accent
    @Environment(\.verticalBarEdge) private var verticalBarEdge
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        Canvas { context, size in
            let spacing = Constants.UI.TextureGrid.spacing
            let lineWidth = Constants.UI.TextureGrid.lineWidth
            let lineColor = tinted
                ? accent.highlight.opacity(Constants.UI.TextureGrid.tintedOpacity)
                : (isDarkMode ? Color.white : Color.black).opacity(Constants.UI.TextureGrid.opacity)
            var path = Path()

            var x = firstColumn(width: size.width, spacing: spacing, lineWidth: lineWidth)
            while x <= size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += spacing
            }

            var y = (size.height / 2 - spacing / 2)
                .truncatingRemainder(dividingBy: spacing)
            while y <= size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += spacing
            }

            context.stroke(
                path,
                with: .color(lineColor),
                lineWidth: lineWidth
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Where the first column's line is drawn. The columns are centered,
    /// but beside a vertical bar, as on iPhone Duo, they end on a line
    /// along the bar so no row's line runs past the last column.
    private func firstColumn(width: CGFloat, spacing: CGFloat, lineWidth: CGFloat) -> CGFloat {
        guard let verticalBarEdge else {
            return (width / 2 - spacing / 2).truncatingRemainder(dividingBy: spacing)
        }
        // The canvas draws left to right whatever the layout direction.
        let isBarOnRight = (verticalBarEdge == .trailing) == (layoutDirection == .leftToRight)
        guard isBarOnRight else { return lineWidth / 2 }
        return (width - lineWidth / 2).truncatingRemainder(dividingBy: spacing)
    }
}
