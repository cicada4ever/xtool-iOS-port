import SwiftUI

struct AppDetailsSection: View {
    @Binding var appName: String
    @Binding var versionMajor: Int
    @Binding var versionMinor: Int
    @Binding var versionPatch: Int

    let isDisabled: Bool

    @State private var isShowingVersionPicker = false
    @State private var draftMajor = 1
    @State private var draftMinor = 0
    @State private var draftPatch = 0

    private var formattedVersion: String {
        "V\\(versionMajor).\\(versionMinor).\\(versionPatch)"
    }

    var body: some View {
        Section("Application Details") {
            HStack(spacing: 12) {
                Text("Name")
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                TextField("Application name", text: $appName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 190)
                    .disabled(isDisabled)
            }

            Button(action: beginVersionSelection) {
                HStack {
                    Text("Version")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(formattedVersion)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .accessibilityHint("Choose the major, minor, and patch version numbers.")
        }
        .sheet(isPresented: $isShowingVersionPicker) {
            versionPickerSheet
        }
    }

    private func beginVersionSelection() {
        draftMajor = versionMajor
        draftMinor = versionMinor
        draftPatch = versionPatch
        isShowingVersionPicker = true
    }

    private var versionPickerSheet: some View {
        NavigationStack {
            HStack(spacing: 0) {
                versionWheel("Major", selection: $draftMajor)
                versionWheel("Minor", selection: $draftMinor)
                versionWheel("Patch", selection: $draftPatch)
            }
            .padding(.horizontal, 6)
            .navigationTitle("Version")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        isShowingVersionPicker = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        versionMajor = draftMajor
                        versionMinor = draftMinor
                        versionPatch = draftPatch
                        isShowingVersionPicker = false
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel("Confirm version")
                }
            }
        }
        .presentationDetents([.height(340)])
    }

    private func versionWheel(_ title: String, selection: Binding<Int>) -> some View {
        VStack(spacing: 0) {
            Text(title.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Picker(title, selection: selection) {
                ForEach(0...100, id: \\.self) { value in
                    Text("\\(value)").tag(value)
                }
            }
            .labelsHidden()
            .pickerStyle(.wheel)
            .frame(maxWidth: .infinity)
            .clipped()
        }
        .frame(maxWidth: .infinity)
    }
}
