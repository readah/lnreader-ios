// EntryInfoSection.swift
// Expandable description and genre tags.
//
// Author, status and source are in the header, so they are not repeated here.

import SwiftUI

struct EntryInfoSection: View {
    let summary: String?
    let genres: [String]
    @Binding var showFullDescription: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let summary, !summary.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Synopsis")
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(summary)
                        .font(.subheadline)
                        .lineLimit(showFullDescription ? nil : 3)
                        .foregroundStyle(AppTheme.mutedForeground)

                    Button(showFullDescription ? "Show less" : "Read more") {
                        withAnimation { showFullDescription.toggle() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.foreground)
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
                }
            }

            if !genres.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(genres, id: \.self) { genre in
                            Text(genre)
                                .font(.caption)
                                .foregroundStyle(AppTheme.mutedForeground)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .overlay {
                                    Capsule().strokeBorder(AppTheme.subtleBorder, lineWidth: 1)
                                }
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.bottom, 18)
    }
}
