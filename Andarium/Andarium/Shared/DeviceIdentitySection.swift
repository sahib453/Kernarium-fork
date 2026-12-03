// SPDX-License-Identifier: GPL-2.0-or-later

import SwiftUI

/// "Device identity" on Home, after Root: the model, brand, manufacturer and
/// device name this Android reports, with Edit opening the sheet that changes
/// them. Values apply at the next start; Home shows only while Android is
/// stopped. Shown only where the release carries root, which applies them.
struct DeviceIdentitySection: View {
    @Environment(AppModel.self) private var model
    @State private var identity = DeviceIdentity()
    @State private var editing = false

    var body: some View {
        if model.guest != nil, model.rootAvailable, let directory = DeviceIdentity.directory {
            HomeSection(title: "Device identity") {
                SystemRow(
                    symbol: "iphone.gen3", title: summaryTitle, subtitle: summarySubtitle,
                    button: SystemRowButton(
                        title: SystemRowButton.edit, identifier: "home-device-identity-edit",
                        accessibilityName: String(localized: "Edit device identity"),
                        isEnabled: model.busy == nil,
                        action: { editing = true }))
            } footer: {
                SectionNote(String(localized: "What this Android tells apps it is. Changes apply at the next start. An Android with its own identity starts with Magisk; apps get root only while Root is on."))
            }
            .id("device-identity")
            .onAppear { identity = DeviceIdentity.load(from: directory) }
            .sheet(isPresented: $editing) {
                DeviceIdentitySheet(identity: identity) { saved in
                    do {
                        try saved.save(to: directory)
                        identity = DeviceIdentity.load(from: directory)
                    } catch {
                        model.alert = AppAlert(
                            title: String(localized: "The device identity could not be saved"),
                            message: error.localizedDescription)
                    }
                }
            }
        }
    }

    private var summaryTitle: String {
        identity.model.isEmpty ? DeviceIdentity.stock.model : identity.model
    }

    private var summarySubtitle: String {
        if identity.isEmpty { return String(localized: "The image's own") }
        let brand = identity.brand.isEmpty ? DeviceIdentity.stock.brand : identity.brand
        let maker = identity.manufacturer.isEmpty ? DeviceIdentity.stock.manufacturer : identity.manufacturer
        var parts = ["\(brand) · \(maker)"]
        if !identity.deviceName.isEmpty { parts.append("“\(identity.deviceName)”") }
        return parts.joined(separator: " · ")
    }
}

/// The sheet that edits one Android's device identity.
struct DeviceIdentitySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var identity: DeviceIdentity
    let save: (DeviceIdentity) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Menu {
                        ForEach(DeviceIdentity.presets) { preset in
                            Button(preset.name) {
                                identity.model = preset.identity.model
                                identity.brand = preset.identity.brand
                                identity.manufacturer = preset.identity.manufacturer
                            }
                        }
                    } label: {
                        Label("Fill from a preset", systemImage: "wand.and.stars")
                    }
                }
                Section {
                    field("Model", text: $identity.model, placeholder: DeviceIdentity.stock.model)
                    field("Brand", text: $identity.brand, placeholder: DeviceIdentity.stock.brand)
                    field("Manufacturer", text: $identity.manufacturer, placeholder: DeviceIdentity.stock.manufacturer)
                } header: {
                    Text("What apps read")
                } footer: {
                    Text("Build.MODEL, BRAND and MANUFACTURER. Empty keeps the image's value.")
                }
                Section {
                    field("Device name", text: $identity.deviceName, placeholder: String(localized: "Android's own"))
                } footer: {
                    Text("The name Android shows on the network. Set again at every start while it is filled.")
                }
                if !identity.isValid {
                    Section {
                        Label("Use up to 40 letters, numbers, spaces and . - _ ( ) + ,", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                Section {
                    Button("Reset to the Image’s Own", role: .destructive) { identity = DeviceIdentity() }
                        .disabled(identity.isEmpty)
                }
            }
            .navigationTitle("Device identity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(identity)
                        dismiss()
                    }
                    .disabled(!identity.isValid)
                }
            }
        }
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, placeholder: String) -> some View {
        LabeledContent(title) {
            TextField(placeholder, text: text)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }
}
