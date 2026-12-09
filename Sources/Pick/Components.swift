import SwiftUI

// Shared measures and text tones (Studio Matte: see Theme.swift for the palette).

enum Layout {
    /// Inner margin of panels and sheets.
    static let gutter: CGFloat = 20
    /// Inspector margin.
    static let inset: CGFloat = 14
}

/// Colour of texts and symbols: the given tone in the active window, `quiet` when inactive or disabled.
struct Tone: ViewModifier {
    @Environment(\.controlActiveState) private var state
    @Environment(\.isEnabled) private var isEnabled
    let color: Color

    func body(content: Content) -> some View {
        content.foregroundStyle(!isEnabled || state == .inactive ? (color == .quiet ? Color.white.opacity(0.3) : Color.quiet) : color)
    }
}

extension View {
    func tone(_ color: Color) -> some View { modifier(Tone(color: color)) }
}
