// AppearanceSettingsView.swift
// How much of a book's own colour the detail screens use.

import SwiftUI

struct AppearanceSettingsView: View {
    @AppStorage(AppearanceTint.enabledKey) private var tintDetails = false
    @AppStorage(AppearanceTint.strengthKey) private var strength = AppearanceTint.defaultStrength
    @AppStorage(IconPack.storageKey) private var iconPack = IconPack.swiftIcons.rawValue
    @AppStorage(MinimalMode.enabledKey) private var minimalMode = false
    @AppStorage(AppColorScheme.key) private var appColorScheme = AppColorScheme.dark
    @AppStorage(ChromeAppearance.noLiquidGlassKey) private var noLiquidGlass = ChromeAppearance.defaultNoLiquidGlass
    @AppStorage(ChromeAppearance.systemFormsKey) private var systemForms = ChromeAppearance.defaultSystemForms
    @AppStorage(RevealMotion.enabledKey) private var springUnblurMotion = false

    var body: some View {
        AppForm {
            Section {
                AppPicker("Appearance", selection: $appColorScheme) {
                    ForEach(AppColorScheme.allCases) { scheme in
                        Text(scheme.title).tag(scheme)
                    }
                }
                Toggle("Neutral controls", isOn: $noLiquidGlass)
                Toggle("Use iOS default forms", isOn: $systemForms)
            } header: {
                Text("Interface")
            } footer: {
                Text("Neutral controls use solid panels and fine borders. Turn them off to use the system's Liquid Glass on native controls. The Blood renderer and its dock keep the app theme. Accessibility text sizes and VoiceOver use native forms.")
            }

            Section {
                Toggle("Spring & unblur motion", isOn: $springUnblurMotion)
                AppearanceMotionPreview()
            } header: {
                Text("Motion")
            } footer: {
                Text("Custom popups and controls settle into place and sharpen into focus. Includes onboarding and switching library modes. Standard iOS navigation, tabs and sheets keep their own transitions. Respects Reduce Motion.")
            }

            Section {
                AppPicker("Icon Pack", selection: $iconPack) {
                    ForEach(IconPack.allCases) { pack in
                        Text(pack.displayName).tag(pack.rawValue)
                    }
                }
                .tint(AppTheme.accent)
            } header: {
                Text("Icons")
            }

            Section {
                Toggle("Cover backdrop & tint", isOn: $tintDetails)
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Backdrop intensity") {
                        Text("\(Int((strength * 100).rounded()))%")
                            .monospacedDigit()
                    }
                    AppSlider(value: $strength, in: 0.0...1.0, step: 0.05) {
                        Text("Backdrop intensity")
                    }
                    .tint(AppTheme.accent)
                }
                .padding(.vertical, 4)
                .disabled(!tintDetails)
            } header: {
                Text("Detail screens")
            }

            Section {
                Toggle("Minimal Mode", isOn: $minimalMode)
            } header: {
                Text("Library")
            } footer: {
                Text("The library becomes a full-screen shelf and the tab bar is hidden. Swipe the library's title to enter it, and the title inside to leave.")
            }
        }
        .settingsScreen("Appearance", heroImage: "settings_art_appearance")
    }


}
