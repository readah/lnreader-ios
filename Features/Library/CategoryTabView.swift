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
    @Namespace private var selectionIndicator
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
              // The transaction belongs only to the chip rail, never to the
              // collection it filters. Retargeting mid-flight keeps one pill.
              .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.12),
                         value: selectedCategory?.persistentModelID)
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
                .background {
                    if isSelected {
                        let tint = Capsule().fill(Color.primary.opacity(0.18))
                        if reduceMotion { tint }
                        else { tint.matchedGeometryEffect(id: "active", in: selectionIndicator) }
                    }
                }
        }
        .appGlassEffect(.regular.interactive(), in: .capsule)
        .contentShape(.capsule)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
