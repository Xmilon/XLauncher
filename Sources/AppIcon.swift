import SwiftUI

struct AppIcon: View {
    let app: IPAApp
    var size: CGFloat = 68

    var body: some View {
        content.frame(width: size, height: size).clipped().accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        if let image = app.icon.flatMap({ UIImage(contentsOfFile: $0.path) }) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Text(app.name.prefix(1).uppercased())
                .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(color.gradient)
        }
    }

    private var color: Color {
        let palette: [Color] = [.blue, .purple, .pink, .teal, .green, .orange]
        return palette[app.name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % palette.count]
    }
}
