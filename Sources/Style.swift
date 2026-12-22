import SwiftUI

extension ThemeColor {
    var color: Color { Color(red: red, green: green, blue: blue) }

    init(_ color: Color) {
        var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil)
        self.init(red: red, green: green, blue: blue)
    }
}

struct Backdrop: View {
    @AppStorage("theme") private var theme = ThemeColor.standard

    var body: some View {
        LinearGradient(colors: [theme.color.opacity(0.6), theme.color.opacity(0.3), theme.color.opacity(0.1)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .background(Color(.systemBackground))
            .ignoresSafeArea()
    }
}

extension View {
    func card() -> some View {
        padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }

    func onBackdrop() -> some View {
        scrollContentBackground(.hidden).background(Backdrop())
    }

    /// Lets the backdrop show through list rows.
    func clearRows() -> some View {
        listRowBackground(Rectangle().fill(.ultraThinMaterial))
    }
}

/// A white symbol on a colored tile, like the rows in the Settings app.
struct SymbolTile: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(color.gradient, in: .rect(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}
