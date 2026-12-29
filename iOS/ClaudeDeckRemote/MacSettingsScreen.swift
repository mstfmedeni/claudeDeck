import SwiftUI

/// Settings › Mac › Mac Settings: the paired Mac's Settings, category by category, as the Mac
/// describes them (RemoteSettings.swift). Changes go to the Mac at once; it answers with the
/// refreshed settings. Hosts with `RemoteSnapshot.Feature.settings`.
struct MacSettingsScreen: View {
    @Environment(RemoteStore.self) private var store

    var body: some View {
        List {
            if let form = store.macSettings {
                ForEach(form.categories) { category in
                    NavigationLink {
                        MacSettingsCategoryScreen(categoryID: category.id)
                    } label: {
                        Label {
                            Text(verbatim: category.title)
                        } icon: {
                            MacSettingsIcon(symbol: category.symbol, tint: category.tint)
                        }
                    }
                }
            }
        }
        .overlay {
            if store.macSettings == nil {
                if store.connection == .connected {
                    ProgressView()
                } else {
                    ContentUnavailableView("Not Connected", systemImage: "desktopcomputer.trianglebadge.exclamationmark",
                                           description: Text("The Mac's settings show once it's connected."))
                }
            }
        }
        .navigationTitle("Mac Settings")
        .task(id: store.connection == .connected) { if store.connection == .connected { store.loadMacSettings() } }
        .refreshable { store.loadMacSettings() }
        .macSettingsErrorAlert()
    }
}

/// One category's sections (General, Sessions…).
struct MacSettingsCategoryScreen: View {
    @Environment(RemoteStore.self) private var store
    let categoryID: String

    var body: some View {
        let category = store.macSettings?.category(categoryID)
        Form {
            if let category {
                ForEach(Array(category.sections.enumerated()), id: \.offset) { _, section in
                    Section {
                        ForEach(section.items) { MacSettingRow(item: $0) }
                    } header: {
                        if let title = section.title { Text(verbatim: title) }
                    } footer: {
                        if let footer = section.footer { Text(verbatim: footer) }
                    }
                }
            }
        }
        .overlay {
            if category == nil { ProgressView() }
        }
        .navigationTitle(category?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task { store.loadMacSettings() }
        .refreshable { store.loadMacSettings() }
        .macSettingsErrorAlert()
    }
}

/// A rounded, tinted square behind a category's symbol, like the Mac's Settings sidebar.
private struct MacSettingsIcon: View {
    let symbol: String
    let tint: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Self.color(tint).gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    static func color(_ name: String) -> Color {
        switch name {
        case "blue": .blue
        case "green": .green
        case "orange": .orange
        case "red": .red
        case "purple": .purple
        case "indigo": .indigo
        case "pink": .pink
        case "teal": .teal
        case "mint": .mint
        case "cyan": .cyan
        case "brown": .brown
        default: .gray
        }
    }
}

/// One setting, drawn from its control kind.
private struct MacSettingRow: View {
    @Environment(RemoteStore.self) private var store
    let item: RemoteSettingItem
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            control
            if let caption = item.caption, !caption.isEmpty {
                Text(verbatim: caption).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .disabled(!item.enabled)
        .opacity(item.enabled ? 1 : 0.45)
    }

    @ViewBuilder
    private var control: some View {
        switch item.control {
        case .toggle(let on):
            Toggle(isOn: Binding(get: { on }, set: { send(.bool($0)) })) { title }
        case .stepper(let value, let min, let max, let step):
            Stepper {
                title.monospacedDigit()
            } onIncrement: {
                if value < max { send(.number(Swift.min(value + step, max))) }
            } onDecrement: {
                if value > min { send(.number(Swift.max(value - step, min))) }
            }
        case .choice(let selected, let options):
            Picker(selection: Binding(get: { selected }, set: { send(.string($0)) })) {
                ForEach(options) { Text(verbatim: $0.title).tag($0.id) }
            } label: { title }
            .pickerStyle(.menu)
        case .text(let value, let placeholder):
            MacSettingTextField(title: item.title, value: value, placeholder: placeholder, multiline: item.multiline == true) { send(.string($0)) }
        case .number(let value, let placeholder):
            MacSettingTextField(title: item.title, value: Self.format(value), placeholder: placeholder, numeric: true) { text in
                if let number = Double(text.replacingOccurrences(of: ",", with: ".")) { send(.number(number)) }
            }
        case .info(let value):
            LabeledContent {
                Text(verbatim: value).multilineTextAlignment(.trailing).textSelection(.enabled)
            } label: { title }
        case .action(let destructive, let confirm):
            Button(role: destructive ? .destructive : nil) {
                if confirm != nil { confirming = true } else { send(.action) }
            } label: { title }
            .confirmationDialog(Text(verbatim: confirm ?? ""), isPresented: $confirming, titleVisibility: .visible) {
                Button(role: destructive ? .destructive : nil) { send(.action) } label: { title }
            }
        case .note:
            Text(verbatim: item.title).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var title: Text { Text(verbatim: item.title) }

    private func send(_ value: RemoteSettingValue) {
        if !store.setMacSetting(item.id, value) {
            store.macSettingsError = String(localized: "The Mac isn't connected.")
        }
    }

    static func format(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
    }
}

/// Free text or a number: edited here, sent when editing ends (Return or Save).
private struct MacSettingTextField: View {
    let title: String
    let value: String
    let placeholder: String?
    var numeric = false
    /// Several lines (Return adds a line; Save sends it).
    var multiline = false
    let commit: (String) -> Void
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
            HStack {
                TextField(text: Binding(get: { draft ?? value }, set: { draft = $0 }), prompt: placeholder.map { Text(verbatim: $0) },
                          axis: multiline ? .vertical : .horizontal) {
                    Text(verbatim: title)
                }
                .lineLimit(multiline ? 3...12 : 1...1)
                .keyboardType(numeric ? .decimalPad : .default)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)
                if let draft, draft != value {
                    Button("Save", action: save).buttonStyle(.borderless)
                }
            }
        }
        .onChange(of: value) { _, _ in if !focused { draft = nil } }
    }

    private func save() {
        guard let text = draft, text != value else { return }
        commit(text)
        draft = nil
        focused = false
    }
}

private extension View {
    /// The Mac's reason when it didn't make a change.
    func macSettingsErrorAlert() -> some View {
        modifier(MacSettingsErrorAlert())
    }
}

private struct MacSettingsErrorAlert: ViewModifier {
    @Environment(RemoteStore.self) private var store

    func body(content: Content) -> some View {
        @Bindable var store = store
        content.alert(Text("Not Changed"), isPresented: Binding(get: { store.macSettingsError != nil }, set: { if !$0 { store.macSettingsError = nil } })) {
            Button("OK", role: .cancel) { store.macSettingsError = nil }
        } message: {
            Text(verbatim: store.macSettingsError ?? "")
        }
    }
}
