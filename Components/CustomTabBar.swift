// CustomTabBar.swift
// Custom Liquid Glass UITabBar wrapper supporting icon-only multi-colored active
// vectors and monochrome outline inactive vectors.

import SwiftUI
import UIKit

/// The app's destinations, images and labels are fixed. Build that chrome once;
/// progress notifications and keyboard changes only need to reconcile selection.
struct CustomTabBar: UIViewRepresentable {
    @Binding var selection: AppTab
    var onReselect: ((AppTab) -> Void)?

    func makeUIView(context: Context) -> UITabBar {
        let tabBar = UITabBar()
        tabBar.delegate = context.coordinator
        tabBar.unselectedItemTintColor = UIColor.label.withAlphaComponent(0.75)

        let items = AppTab.allCases.enumerated().map { index, tab -> UITabBarItem in
            let item = UITabBarItem(
                title: nil,
                image: tab.inactiveImage,
                selectedImage: tab.activeImage
            )
            item.tag = index
            item.accessibilityLabel = tab.title
            return item
        }
        tabBar.items = items

        if let initialIndex = AppTab.allCases.firstIndex(of: selection),
           items.indices.contains(initialIndex) {
            tabBar.selectedItem = items[initialIndex]
        }

        return tabBar
    }

    func updateUIView(_ uiView: UITabBar, context: Context) {
        context.coordinator.parent = self

        if let labelIndex = AppTab.allCases.firstIndex(of: selection),
           uiView.selectedItem?.tag != labelIndex,
           let items = uiView.items,
           items.indices.contains(labelIndex) {
            uiView.selectedItem = items[labelIndex]
        }

    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITabBar, context: Context) -> CGSize? {
        let intrinsic = uiView.intrinsicContentSize
        let width = proposal.width ?? intrinsic.width
        let height = intrinsic.height > 0 ? intrinsic.height : 49
        return CGSize(width: width, height: height)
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
            guard AppTab.allCases.indices.contains(item.tag) else { return }
            let tapped = AppTab.allCases[item.tag]
            Haptics.shared.selection()
            if parent.selection == tapped {
                parent.onReselect?(tapped)
            } else {
                parent.selection = tapped
            }
        }
    }
}
