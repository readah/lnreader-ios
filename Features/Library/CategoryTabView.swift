// The category rail reflects the SwiftData query exactly. Only the unscoped
// All tab is synthetic; names, ordering and update actions belong to Category.
import SwiftData
import SwiftUI

struct CategoryTabView: View {
    let categories: [Category]
    @Binding var selectedCategory: Category?
    var isUpdating = false
    var onUpdate: (Category) -> Void = { _ in }
    var onToggleUpdates: (Category) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var categoryIndicator

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .bottom, spacing: 17) {
                tab(categories.contains(where: { $0.name.localizedCaseInsensitiveCompare("All") == .orderedSame })
                    ? "All titles" : "All", selected: selectedCategory == nil) { selectedCategory = nil }
                    .accessibilityLabel("All titles")
                ForEach(categories) { category in
                    tab(category.name, selected: selectedCategory?.id == category.id,
                        excluded: CategoryFlags.isExcluded(category.flags)) { selectedCategory = category }
                        .appContextMenu { actionsMenu(for: category) }
                        .accessibilityAction(named: Text("Update category")) {
                            if !isUpdating { onUpdate(category) }
                        }
                        .accessibilityAction(named: Text(CategoryFlags.isExcluded(category.flags)
                            ? "Include in updates" : "Exclude from updates")) { onToggleUpdates(category) }
                }
            }
            .padding(.horizontal, 20)
            // Only the small rail animates. Selection must never animate the
            // whole shelf's SwiftData projection or its retained Metal layout.
            .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: selectedCategory?.persistentModelID)
        }
        .scrollIndicators(.hidden)
        .background(alignment: .bottom) {
            Rectangle().fill(AppTheme.subtleBorder).frame(height: 1).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Library categories")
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

    private func tab(_ title: String, selected: Bool, excluded: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).font(Typography.body.weight(selected ? .semibold : .medium))
                if excluded {
                    AppIcon(systemName: "pause.circle", size: 13, relativeTo: .footnote)
                        .accessibilityLabel("Excluded from updates")
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(selected ? AppTheme.foreground : AppTheme.mutedForeground)
            .frame(minWidth: 44, minHeight: 44)
            .overlay(alignment: .bottom) {
                if selected {
                    if reduceMotion {
                        Rectangle().fill(AppTheme.selectionAccent).frame(height: 2)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    } else {
                        Rectangle().fill(AppTheme.selectionAccent).frame(height: 2)
                            .matchedGeometryEffect(id: "category-selection", in: categoryIndicator)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPlainButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
