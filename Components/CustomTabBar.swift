// CustomTabBar.swift
// Custom Liquid Glass UITabBar wrapper supporting icon-only multi-colored active
// vectors and monochrome outline inactive vectors.

import SwiftUI
import UIKit

/// Descriptor for a single item in `CustomTabBar`.
struct TabLabel<Value: Hashable> {
    let value: Value
    let activeSymbol: UIImage?
    let inActiveSymbol: UIImage?
    var accessibilityLabel: String? = nil
    var badgeString: String? = nil
}

@resultBuilder
enum TabLabelBuilder<Value: Hashable> {
    static func buildBlock(_ components: [TabLabel<Value>]...) -> [TabLabel<Value>] {
        components.flatMap { $0 }
    }

    static func buildExpression(_ expression: TabLabel<Value>) -> [TabLabel<Value>] {
        [expression]
    }

    static func buildArray(_ components: [[TabLabel<Value>]]) -> [TabLabel<Value>] {
        components.flatMap { $0 }
    }

    static func buildOptional(_ component: [TabLabel<Value>]?) -> [TabLabel<Value>] {
        component ?? []
    }

    static func buildEither(first component: [TabLabel<Value>]) -> [TabLabel<Value>] {
        component
    }

    static func buildEither(second component: [TabLabel<Value>]) -> [TabLabel<Value>] {
        component
    }
}

/// Icon-only floating `UITabBar` that adopts iOS 26 Liquid Glass while rendering
/// custom original-color active vectors and template outline inactive vectors.
struct CustomTabBar<Value: Hashable>: UIViewRepresentable {
    @Binding var selection: Value
    var onReselect: ((Value) -> Void)?
    let labels: [TabLabel<Value>]

    init(
        selection: Binding<Value>,
        onReselect: ((Value) -> Void)? = nil,
        @TabLabelBuilder<Value> labels: () -> [TabLabel<Value>]
    ) {
        self._selection = selection
        self.onReselect = onReselect
        self.labels = labels()
    }

    func makeUIView(context: Context) -> UITabBar {
        let tabBar = UITabBar()
        tabBar.delegate = context.coordinator
        tabBar.unselectedItemTintColor = UIColor.label.withAlphaComponent(0.75)

        let items = labels.enumerated().map { index, label -> UITabBarItem in
            let item = UITabBarItem(
                title: nil,
                image: label.inActiveSymbol?.withRenderingMode(.alwaysTemplate),
                selectedImage: label.activeSymbol?.withRenderingMode(.alwaysOriginal)
            )
            item.tag = index
            item.badgeValue = label.badgeString
            item.accessibilityLabel = label.accessibilityLabel
            return item
        }
        tabBar.items = items

        if let initialIndex = labels.firstIndex(where: { $0.value == selection }),
           items.indices.contains(initialIndex) {
            tabBar.selectedItem = items[initialIndex]
        }

        return tabBar
    }

    func updateUIView(_ uiView: UITabBar, context: Context) {
        context.coordinator.parent = self

        if let labelIndex = labels.firstIndex(where: { $0.value == selection }),
           uiView.selectedItem?.tag != labelIndex,
           let items = uiView.items,
           items.indices.contains(labelIndex) {
            uiView.selectedItem = items[labelIndex]
        }

        updateLabel(uiView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITabBar, context: Context) -> CGSize? {
        let intrinsic = uiView.intrinsicContentSize
        let width = proposal.width ?? intrinsic.width
        let height = intrinsic.height > 0 ? intrinsic.height : 49
        return CGSize(width: width, height: height)
    }

    private func updateLabel(_ tabBar: UITabBar) {
        guard let items = tabBar.items else { return }
        for (index, item) in items.enumerated() {
            if labels.indices.contains(index) {
                let label = labels[index]
                item.title = nil
                item.badgeValue = label.badgeString
                item.selectedImage = label.activeSymbol?.withRenderingMode(.alwaysOriginal)
                item.image = label.inActiveSymbol?.withRenderingMode(.alwaysTemplate)
                item.accessibilityLabel = label.accessibilityLabel
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, UITabBarDelegate {
        var parent: CustomTabBar

        init(parent: CustomTabBar) {
            self.parent = parent
        }

        func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
            guard parent.labels.indices.contains(item.tag) else { return }
            let tapped = parent.labels[item.tag].value
            Haptics.shared.selection()
            if parent.selection == tapped {
                parent.onReselect?(tapped)
            } else {
                parent.selection = tapped
            }
        }
    }
}
