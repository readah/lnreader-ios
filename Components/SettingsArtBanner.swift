// SettingsArtBanner.swift
// Full-bleed collapsible hero artwork header for Settings screens.
// Expands edge-to-edge under the status bar at scroll top, stretches on pull-down,
// and smoothly compresses, blurs, and fades into a compact header bar on scroll.

import SwiftUI

private struct SettingsHeroScreenModifier: ViewModifier {
    let title: String
    let imageName: String
    let heroHeight: CGFloat

    @State private var scrollOffset: CGFloat = 0
    @State private var topSafeArea: CGFloat = 59
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Height of the compact header bar once fully collapsed (status bar + nav bar).
    private var collapsedHeight: CGFloat {
        topSafeArea + 48
    }

    /// Distance the user scrolls to transition from full hero to collapsed bar.
    private var collapseRange: CGFloat {
        max(1, heroHeight - collapsedHeight)
    }

    /// 0 at rest / overscroll, 1 when fully collapsed.
    private var progress: CGFloat {
        min(1, max(0, scrollOffset / collapseRange))
    }

    /// Extra vertical stretch when pulling down past the top.
    private var overscroll: CGFloat {
        max(0, -scrollOffset)
    }

    /// Spacer height added above scroll content (below the nav bar safe area).
    private var contentTopMargin: CGFloat {
        max(0, heroHeight - collapsedHeight + 8)
    }

    func body(content: Content) -> some View {
        let currentHeight = max(collapsedHeight, heroHeight - scrollOffset) + (scrollOffset < 0 ? 0 : 0)
        let displayHeight = scrollOffset < 0 ? (heroHeight + overscroll) : currentHeight
        let isDark = colorScheme == .dark
        let baseSurface = isDark ? Color(red: 20 / 255, green: 20 / 255, blue: 22 / 255) : Color(uiColor: .systemGroupedBackground)

        content
            .contentMargins(.top, contentTopMargin, for: .scrollContent)
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, offset in
                scrollOffset = offset
            }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            if proxy.safeAreaInsets.top > 0 { topSafeArea = proxy.safeAreaInsets.top }
                        }
                        .onChange(of: proxy.safeAreaInsets.top) { _, newTop in
                            if newTop > 0 { topSafeArea = newTop }
                        }
                }
            }
            .overlay(alignment: .top) {
                ZStack(alignment: .bottomLeading) {
                    // Full-bleed hero artwork (edge-to-edge, extends under status bar)
                    Image(imageName)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity)
                        .frame(height: displayHeight)
                        .scaleEffect(1.0 + (overscroll / max(heroHeight, 1)) * 0.08, anchor: .center)
                        .blur(radius: reduceMotion ? 0 : progress * 16)
                        .opacity(Double(1.0 - progress * 0.92))
                        .clipped()

                    // Subtle top scrim for status bar & back button legibility
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.42 * Double(1.0 - progress)),
                            Color.black.opacity(0.14 * Double(1.0 - progress)),
                            .clear
                        ],
                        startPoint: .top,
                        endPoint: .center
                    )

                    // Bottom gradient blending artwork into the page & making hero title pop
                    LinearGradient(
                        colors: [
                            .clear,
                            Color.black.opacity(0.28 * Double(1.0 - progress)),
                            Color.black.opacity(0.62 * Double(1.0 - progress))
                        ],
                        startPoint: .center,
                        endPoint: .bottom
                    )

                    // Opaque / frosted surface fades in as hero collapses
                    Rectangle()
                        .fill(baseSurface.opacity(Double(min(1, progress * 1.15))))
                        .overlay {
                            Rectangle()
                                .fill(.ultraThinMaterial)
                                .opacity(Double(progress * 0.45))
                        }

                    // Bottom hairline when collapsed
                    if progress > 0.85 {
                        Rectangle()
                            .fill(AppTheme.hairline.opacity(Double((progress - 0.85) / 0.15) * 0.6))
                            .frame(height: 0.5)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }

                    // Expanded hero title at bottom-left (fades out as nav title takes over)
                    Text(title)
                        .font(.system(size: 30, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                        .opacity(Double(max(0, 1.0 - progress * 1.6)))
                        .offset(y: -progress * 10)
                }
                .frame(maxWidth: .infinity)
                .frame(height: displayHeight)
                .clipped()
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .appNavigationTitle(progress > 0.65 ? title : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

extension View {
    /// Settings screen with a full-bleed collapsible hero artwork header at the top.
    func settingsScreen(_ title: String, heroImage: String, heroHeight: CGFloat = 295) -> some View {
        modifier(SettingsHeroScreenModifier(title: title, imageName: heroImage, heroHeight: heroHeight))
    }
}

/// Legacy placeholder kept only if referenced directly; prefer `.settingsScreen(_:heroImage:)`.
struct SettingsArtBanner: View {
    let imageName: String
    var height: CGFloat = 136
    var body: some View { EmptyView() }
}
