import SwiftUI

// The projects' colours. A tint is identity (a project's mark, its orbit); status colours are Leash's functional ones,
// so "waiting on you" looks the same everywhere in the app.

extension ProjectTint {
    var color: Color {
        switch self {
        case .indigo: Color(palette: PaletteColor(light: 0x4B50E6, dark: 0x8088FF))
        case .cyan: Color(palette: PaletteColor(light: 0x0A8FB0, dark: 0x4FD8EE))
        case .mint: Color(palette: PaletteColor(light: 0x128A6B, dark: 0x4FE0B4))
        case .amber: Color(palette: PaletteColor(light: 0xB86A00, dark: 0xFFC04D))
        case .coral: Color(palette: PaletteColor(light: 0xD1493A, dark: 0xFF8A73))
        case .magenta: Color(palette: PaletteColor(light: 0xB8298A, dark: 0xFF7AC6))
        }
    }
}

extension ProjectTaskStatus {
    var color: Color {
        switch self {
        case .working: Theme.running
        case .waitingOnYou: Theme.attention
        case .readyForReview: Theme.accent
        case .done: Theme.success
        }
    }
}

extension ProjectTone {
    var color: Color {
        switch self {
        case .neutral: Theme.textPrimary
        case .good: Theme.success
        case .attention: Theme.attention
        case .bad: Theme.danger
        }
    }
}
