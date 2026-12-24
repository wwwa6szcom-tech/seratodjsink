import SwiftUI

/// Compact, contrast-adaptive style tag shared by all recommendation surfaces.
struct SongGenreBadge: View {
    let value: String
    let source: String?
    var body: some View {
        Text(value)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.primary)
            .lineLimit(1)
            .padding(.horizontal,5).padding(.vertical,2)
            .background(Color.primary.opacity(0.08),in:Capsule())
            .help(source ?? value)
    }
}
