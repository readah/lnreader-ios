// LibraryToolbar.swift
// Least to most likely used, left to right: importing a book is rare, a random
// pick is occasional, the options sheet is the one people reach for. No
// one-item overflow menu: Import is a real action, so it gets its own button.

import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct LibraryToolbar: AppToolbarContent {
    /// Filters on, or a per-category sort / layout override: the options
    /// button reads as "something is shaping this list".
    var isCustomised = false
    /// A novel-only library has nothing a random manga button can open.
    var hasManga = true
    /// The candidate pass is running; stop a second tap stacking two pushes.
    var isPickingRandom = false
    var canRefresh = false
    var isUpdating = false
    var onRefresh: () -> Void = {}
    var onShowOptions: () -> Void = {}
    var onImport: () -> Void
    var onOpenRandom: () -> Void

    var native: some ToolbarContent { content.native }
    var regions: Set<AppToolbarRegion> { content.regions }
    func classic(in region: AppToolbarRegion) -> some View { content.classic(in: region) }

    private var content: some AppToolbarContent {
        AppToolbarItemGroup(placement: .primaryAction) {
            Button(action: onImport) {
                AppIcon(systemName: "square.and.arrow.down", size: 17, relativeTo: .body)
            }
            .accessibilityLabel("Import EPUB or PDF")

            if hasManga {
                Button(action: onOpenRandom) {
                    AppIcon(systemName: "dice", size: 17, relativeTo: .body)
                }
                .disabled(isPickingRandom)
                .accessibilityLabel("Open random unread manga")
            }

            Button(action: onRefresh) {
                if isUpdating {
                    ProgressView().controlSize(.small)
                } else {
                    AppIcon(systemName: "arrow.clockwise", size: 17, relativeTo: .body)
                }
            }
            .disabled(!canRefresh)
            .accessibilityLabel(isUpdating ? "Refreshing library" : "Refresh library")

            Button(action: onShowOptions) {
                // The accent is plain white in dark mode, so tinting the icon
                // cannot show "on". The filled variant of the symbol does.
                AppIcon(systemName: isCustomised
                      ? "line.3.horizontal.decrease.circle.fill"
                      : "line.3.horizontal.decrease", size: 17)
            }
            .accessibilityLabel("Library options: filter, sort and display")
            .accessibilityValue(isCustomised ? "Customised" : "")
        }
    }
}

extension View {
    func localBookImporter(isPresented: Binding<Bool>) -> some View {
        modifier(LocalBookImporter(isPresented: isPresented))
    }
}

private struct LocalBookImporter: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(\.modelContext) private var modelContext
    @State private var activeImports = 0
    @State private var pickedURLs: [URL]?
    @State private var notice = ""
    @State private var succeeded = false
    @State private var showNotice = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if activeImports > 0 {
                    ProgressView("Importing book…")
                        .padding(12)
                        .background(.regularMaterial, in: .rect(cornerRadius: 14))
                        .allowsHitTesting(false)
                }
            }
            // The same copy-mode Files picker used for backup imports. Publish
            // the selected URL before dismissing; only start the worker (or
            // present an error) after the system sheet has finished closing.
            .appSheet(isPresented: $isPresented, systemBackground: true, onDismiss: importPicked) {
                CopyDocumentPicker(types: [.epub, .pdf]) { urls in
                    pickedURLs = urls
                    isPresented = false
                }
                .ignoresSafeArea()
            }
            .appAlert(succeeded ? "Book imported" : "Import Error", isPresented: $showNotice) {
                Button("OK", role: .cancel) {}
            } message: { Text(notice) }
    }

    private func importPicked() {
        guard let urls = pickedURLs else { return } // Cancel or swipe down.
        pickedURLs = nil
        guard let url = urls.first else {
            succeeded = false
            notice = "Files did not provide the selected document. Download it and try again."
            showNotice = true
            return
        }
        let container = modelContext.container
        activeImports += 1
        Task {
            defer { activeImports -= 1 }
            do {
                let title = try await LocalBookManager.importSelection(at: url, container: container)
                succeeded = true
                notice = "“\(title)” was saved to your library."
            } catch {
                succeeded = false
                if error is EPUBBookImport.Failure || error is MiniZIP.Failure || error is TTSError {
                    notice = error.localizedDescription
                } else {
                    notice = "The file could not be read or saved. Download it in Files and try again."
                }
            }
            showNotice = true
        }
    }
}
