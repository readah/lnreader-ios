// EntryInfoSection.swift
// Expandable description and genre tags.
//
// Author, status and source are in the header, so they are not repeated here.

import SwiftUI

struct EntryInfoSection: View {
    let summary: String?
    let genres: [String]
    @Binding var showFullDescription: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let summary, !summary.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(summary)
                        .font(.subheadline)
                        .lineSpacing(2)
                        .lineLimit(showFullDescription ? nil : 3)
                        .foregroundStyle(AppTheme.mutedForeground)

                    Button(showFullDescription ? "Show less" : "Read more") {
                        withAnimation(AppMotion.gentle(reduceMotion: reduceMotion)) { showFullDescription.toggle() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.selectionAccent)
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
                    .frame(minHeight: 44, alignment: .leading)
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
                                .background(AppTheme.panel, in: .rect(cornerRadius: 4))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4).strokeBorder(AppTheme.subtleBorder)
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
