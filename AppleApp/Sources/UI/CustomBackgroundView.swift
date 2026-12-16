import SwiftUI
import PhotosUI

/// The custom background behind the app shell. Sits under every tab (and the
/// Mac window's split view) and never takes touches.
struct AppBackgroundView: View {
    @State private var store = AppBackgroundStore.shared

    var body: some View {
        GeometryReader { geometry in
            if let data = store.imageData, let image = Self.platformImage(data) {
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .blur(radius: CGFloat(store.blur))
                    .opacity(store.opacity)
                    .scaleEffect(store.blur > 0 ? 1.08 : 1)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            } else {
                Color.clear
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static func platformImage(_ data: Data) -> Image? {
        #if os(iOS)
        guard let image = UIImage(data: data) else { return nil }
        return Image(uiImage: image)
        #else
        guard let image = NSImage(data: data) else { return nil }
        return Image(nsImage: image)
        #endif
    }
}

/// Appearance → Custom Background: pick a photo, tune how much of it shows
/// through, and remove it again.
struct CustomBackgroundSettingsView: View {
    @State private var store = AppBackgroundStore.shared
    @State private var pickerItem: PhotosPickerItem?
    @State private var picking = false
    @State private var loadError: String?

    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                if let data = store.imageData, let image = previewImage(data) {
                    image
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, minHeight: 170, maxHeight: 210)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text("No Custom Background")
                            .font(.headline)
                        Text("Choose a picture to show behind BitChord.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
                }
            }

            Section {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label(store.hasImage ? "Choose Another Image" : "Choose Image", systemImage: "photo")
                }
                if store.hasImage {
                    Button("Remove Custom Background", systemImage: "trash", role: .destructive) {
                        store.clearImage()
                    }
                }
            }

            if store.hasImage {
                Section("Display") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Opacity")
                            Spacer()
                            Text("\(Int((store.opacity * 100).rounded()))%")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $store.opacity, in: 0.05...1.0, step: 0.05)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Blur")
                            Spacer()
                            Text("\(Int(store.blur.rounded())) pt")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $store.blur, in: 0...40, step: 1)
                    }
                }
                Section {
                    Text("The picture sits behind every page. Pages that draw their own opaque material may cover it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let loadError {
                Section {
                    Text(loadError).font(.footnote).foregroundStyle(.red)
                }
            }
        }
        #if os(iOS)
        .navigationTitle("Custom Background")
        .navigationBarTitleDisplayMode(.inline)
        #else
        .navigationTitle("Custom Background")
        #endif
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            picking = true
            loadError = nil
            Task { @MainActor in
                defer {
                    picking = false
                    pickerItem = nil
                }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else {
                        loadError = "That image couldn't be read."
                        return
                    }
                    store.setImage(from: data)
                } catch {
                    loadError = error.localizedDescription
                }
            }
        }
        .overlay {
            if picking {
                ProgressView("Loading image…")
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private func previewImage(_ data: Data) -> Image? {
        #if os(iOS)
        guard let image = UIImage(data: data) else { return nil }
        return Image(uiImage: image)
        #else
        guard let image = NSImage(data: data) else { return nil }
        return Image(nsImage: image)
        #endif
    }
}
