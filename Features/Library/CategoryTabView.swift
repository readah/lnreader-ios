// Compact horizontal category rail. Native context menus retain all update
// actions and VoiceOver; no snapshot overlay or double inset above Blood rows.
import SwiftData
import SwiftUI

struct CategoryTabView: View {
    let categories: [Category]
    @Binding var selectedCategory: Category?
    var isUpdating = false
    var onUpdate: (Category) -> Void = { _ in }
    var onToggleUpdates: (Category) -> Void = { _ in }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                categoryPill("All", selected: selectedCategory == nil) {
                    selectedCategory = nil
                }
                ForEach(categories) { category in
                    categoryPill(category.name, selected: selectedCategory?.id == category.id,
                                 excluded: CategoryFlags.isExcluded(category.flags)) {
                        selectedCategory = category
                    }
                    .appContextMenu { actionsMenu(for: category) }
                    .accessibilityAction(named: Text("Update category")) {
                        if !isUpdating { onUpdate(category) }
                    }
                    .accessibilityAction(named: Text(CategoryFlags.isExcluded(category.flags)
                        ? "Include in updates" : "Exclude from updates")) {
                        onToggleUpdates(category)
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private func actionsMenu(for category: Category) -> some View {
        let excluded = CategoryFlags.isExcluded(category.flags)
        AppMenuButton("Update this category", systemImage: "arrow.clockwise") { onUpdate(category) }
            .disabled(isUpdating)
        Button(excluded ? "Include in library updates" : "Exclude from library updates",
               systemImage: excluded ? "arrow.triangle.2.circlepath" : "pause.circle") {
            onToggleUpdates(category)
        }
    }

    private func categoryPill(_ title: String, selected: Bool, excluded: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).font(.subheadline.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
                if excluded {
                    AppIcon(systemName: "pause.circle", size: 13, relativeTo: .footnote)
                        .accessibilityLabel("Excluded from updates")
                }
            }
            .foregroundStyle(selected ? AppTheme.selectionAccent : AppTheme.foreground)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(selected ? AppTheme.selectionSurface : AppTheme.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(AppTheme.subtleBorder, lineWidth: 1).allowsHitTesting(false)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
