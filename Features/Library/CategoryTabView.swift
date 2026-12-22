// CategoryTabView.swift
// Horizontal scrolling category filter pills with Liquid Glass styling.

import SwiftData
import SwiftUI

struct CategoryTabView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let categories: [Category]
    @Binding var selectedCategory: Category?
    var isUpdating = false
    var onUpdate: (Category) -> Void = { _ in }
    var onToggleUpdates: (Category) -> Void = { _ in }
    @Namespace private var glassIDs
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            AppGlassEffectContainer(spacing: 8) {
              // Without a stack the container lays its pills out vertically.
              HStack(spacing: 8) {
                categoryPill(
                    title: "All",
                    isSelected: selectedCategory == nil
                ) {
                    selectedCategory = nil
                }
                .glassEffectID("all", in: glassIDs)

                ForEach(categories) { category in
                    categoryPill(
                        title: category.name,
                        isSelected: selectedCategory?.id == category.id,
                        isExcluded: CategoryFlags.isExcluded(category.flags)
                    ) {
                        selectedCategory = category
                    }
                    .appContextMenu { actionsMenu(for: category) }
                    .glassEffectID(category.id, in: glassIDs)
                }
              }
              // One capsule for the entire rail. A highlight drawn *inside*
              // each separate glass button would disappear in the gap.
              .overlayPreferenceValue(CategorySelectionBounds.self) { anchor in
                  GeometryReader { proxy in
                      if let anchor {
                          let rect = proxy[anchor]
                          Capsule()
                              .fill(Color.primary.opacity(0.14))
                              .frame(width: rect.width, height: rect.height)
                              .position(x: rect.midX, y: rect.midY)
                              .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.12),
                                         value: rect)
                      }
                  }
                  .allowsHitTesting(false)
                  .accessibilityHidden(true)
              }
              .padding(.horizontal)
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func actionsMenu(for category: Category) -> some View {
        let excluded = CategoryFlags.isExcluded(category.flags)
        AppMenuButton("Update this category", systemImage: "arrow.clockwise") { onUpdate(category) }
            .disabled(isUpdating)
        Button(
            excluded ? "Include in library updates" : "Exclude from library updates",
            systemImage: excluded ? "arrow.triangle.2.circlepath" : "pause.circle"
        ) { onToggleUpdates(category) }
    }

    @ViewBuilder
    private func categoryPill(
        title: String,
        isSelected: Bool,
        isExcluded: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            if !isSelected { action() }
        } label: {
            HStack(spacing: 4) {
                // Reserve the selected width so neighboring chips do not
                // shuffle when a different title becomes semibold.
                ZStack {
                    Text(title).fontWeight(.semibold).hidden().accessibilityHidden(true)
                    Text(title).fontWeight(isSelected ? .semibold : .regular)
                }
                if isExcluded {
                    AppIcon(systemName: "pause.circle", size: 13, relativeTo: .footnote)
                        .accessibilityLabel("Excluded from updates")
                }
            }
                .font(Typography.caption)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
        .appGlassEffect(.regular.interactive(), in: .capsule)
        .anchorPreference(key: CategorySelectionBounds.self, value: .bounds) {
            isSelected ? $0 : nil
        }
        .contentShape(.capsule)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct CategorySelectionBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}
