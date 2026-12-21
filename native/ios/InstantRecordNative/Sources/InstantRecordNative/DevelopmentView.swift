#if DEBUG
import SwiftUI

/// What is wrong with the Ruby, over the screen that could last be drawn.
/// The next good save takes it away.
private struct DevelopmentTrouble: View {
    @ObservedObject var host: AppHost
    @State private var hidden = ""

    var body: some View {
        // The same mistake made again is said again.
        VStack(spacing: 0) { card }.onChange(of: host.trouble) { _, now in
            if !hidden.isEmpty, now != hidden { hidden = "" }
        }
    }

    @ViewBuilder private var card: some View {
        // Never nothing, so that it goes on watching.
        Color.clear.frame(height: 0)
        if let trouble = host.trouble, trouble != hidden {
            let lines = trouble.components(separatedBy: "\n")
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Development", systemImage: "hammer.fill").font(.caption.weight(.semibold))
                    Spacer()
                    Button("Hide") { hidden = trouble }.font(.caption.weight(.semibold)).accessibilityIdentifier("development-hide")
                }
                Text(lines[0]).font(.system(.footnote, design: .monospaced).weight(.semibold)).lineLimit(8)
                if lines.count > 1 {
                    Text(lines.dropFirst().joined(separator: "\n")).font(.system(.caption, design: .monospaced)).lineLimit(8).opacity(0.85)
                }
            }
            .accessibilityIdentifier("development-trouble")
            .foregroundStyle(.white)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.62, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 14))
            .padding(12)
        }
    }
}

extension View {
    @ViewBuilder func developmentTrouble(_ host: AppHost?) -> some View {
        if let host {
            overlay(alignment: .bottom) { DevelopmentTrouble(host: host) }
        } else {
            self
        }
    }
}
#endif
