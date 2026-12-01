import GitDeckCore
import SwiftUI

/// Calls its closure at most once. Modal continuations must resume exactly once.
@MainActor
final class Once<T> {
    private var fn: ((T) -> Void)?
    init(_ fn: @escaping (T) -> Void) { self.fn = fn }
    func callAsFunction(_ value: T) {
        let f = fn
        fn = nil
        f?(value)
    }
}

struct ConfirmButton: Identifiable {
    let id = UUID()
    let label: String
    var destructive = false
}

struct ConfirmRequest: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let buttons: [ConfirmButton]
    var showsCancel = true
    let resume: Once<Int?>
}

struct PromptField: Identifiable {
    enum Kind { case text, toggle, choice([String]), path }
    let id = UUID()
    let label: String
    var placeholder = ""
    var initial = ""
    var kind = Kind.text
}

struct PromptRequest: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let fields: [PromptField]
    let confirmLabel: String
    let resume: Once<[String]?>
}

enum RefPick {
    case ref(GitRef)
    case create(String)
}

struct RefPickerRequest: Identifiable {
    let id = UUID()
    let title: String
    let refs: [GitRef]
    let allowCreate: Bool
    let resume: Once<RefPick?>
}

extension AppState {
    /// Shows a dialog with the given buttons (plus Cancel). Returns the chosen button index, or nil.
    func choose(_ title: String, _ message: String, buttons: [ConfirmButton]) async -> Int? {
        confirmRequest?.resume(nil)
        return await withCheckedContinuation { cont in
            confirmRequest = ConfirmRequest(title: title, message: message, buttons: buttons,
                                            resume: Once { cont.resume(returning: $0) })
        }
    }

    /// An alert with just an OK button.
    func showMessage(_ title: String, _ message: String) async {
        confirmRequest?.resume(nil)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            confirmRequest = ConfirmRequest(title: title, message: message, buttons: [ConfirmButton(label: "OK")], showsCancel: false,
                                            resume: Once { _ in cont.resume() })
        }
    }

    func confirm(_ title: String, _ message: String, _ label: String, destructive: Bool = false) async -> Bool {
        await choose(title, message, buttons: [ConfirmButton(label: label, destructive: destructive)]) == 0
    }

    /// Shows a form. Returns one string per field ("true"/"false" for toggles), or nil when cancelled.
    func prompt(_ title: String, _ message: String = "", fields: [PromptField], confirm: String = "OK") async -> [String]? {
        if !debugAnswers.isEmpty { return debugAnswers.removeFirst() }
        promptRequest?.resume(nil)
        return await withCheckedContinuation { cont in
            promptRequest = PromptRequest(title: title, message: message, fields: fields, confirmLabel: confirm,
                                          resume: Once { cont.resume(returning: $0) })
        }
    }

    func promptText(_ title: String, _ message: String = "", label: String, placeholder: String = "",
                    initial: String = "", confirm: String = "OK") async -> String? {
        guard let values = await prompt(title, message, fields: [PromptField(label: label, placeholder: placeholder, initial: initial)],
                                        confirm: confirm) else { return nil }
        let value = values[0].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    func pickRef(_ title: String, refs: [GitRef], allowCreate: Bool = false) async -> RefPick? {
        refPickerRequest?.resume(nil)
        return await withCheckedContinuation { cont in
            refPickerRequest = RefPickerRequest(title: title, refs: refs, allowCreate: allowCreate,
                                                resume: Once { cont.resume(returning: $0) })
        }
    }
}

// MARK: - Views

struct ModalPresenter: ViewModifier {
    @Environment(AppState.self) private var app

    func body(content: Content) -> some View {
        @Bindable var app = app
        content
            .alert(app.confirmRequest?.title ?? "", isPresented: Binding(
                get: { app.confirmRequest != nil },
                set: { if !$0 { app.confirmRequest?.resume(nil); app.confirmRequest = nil } }
            ), presenting: app.confirmRequest) { req in
                ForEach(Array(req.buttons.enumerated()), id: \.element.id) { idx, button in
                    Button(button.label, role: button.destructive ? .destructive : nil) {
                        req.resume(idx)
                        app.confirmRequest = nil
                    }
                }
                if req.showsCancel {
                    Button("Cancel", role: .cancel) {
                        req.resume(nil)
                        app.confirmRequest = nil
                    }
                }
            } message: { req in
                Text(req.message)
            }
            .sheet(item: $app.promptRequest, onDismiss: { }) { req in
                PromptSheet(request: req) { values in
                    req.resume(values)
                    app.promptRequest = nil
                }
            }
            .sheet(item: $app.refPickerRequest) { req in
                RefPickerSheet(request: req) { pick in
                    req.resume(pick)
                    app.refPickerRequest = nil
                }
            }
    }
}

struct PromptSheet: View {
    let request: PromptRequest
    let finish: ([String]?) -> Void
    @State private var values: [String] = []
    @FocusState private var focused: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.title).font(.headline)
            if !request.message.isEmpty {
                Text(request.message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if values.count == request.fields.count {
                Form {
                    ForEach(Array(request.fields.enumerated()), id: \.element.id) { idx, field in
                        fieldView(field, idx)
                    }
                }
                .formStyle(.columns)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { finish(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(request.confirmLabel) { finish(values) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 440)
        .onAppear {
            values = request.fields.map(\.initial)
            focused = request.fields.firstIndex { if case .text = $0.kind { return true }; if case .path = $0.kind { return true }; return false }
        }
        .onDisappear { finish(nil) }
    }

    @ViewBuilder
    private func fieldView(_ field: PromptField, _ idx: Int) -> some View {
        switch field.kind {
        case .text:
            TextField(field.label, text: $values[idx], prompt: Text(field.placeholder))
                .focused($focused, equals: idx)
                .textFieldStyle(.roundedBorder)
        case .path:
            HStack {
                TextField(field.label, text: $values[idx], prompt: Text(field.placeholder))
                    .focused($focused, equals: idx)
                    .textFieldStyle(.roundedBorder)
                Button("Choose…") {
                    let panel = NSSavePanel()
                    panel.canCreateDirectories = true
                    panel.nameFieldStringValue = (values[idx] as NSString).lastPathComponent
                    panel.directoryURL = URL(fileURLWithPath: (values[idx] as NSString).deletingLastPathComponent)
                    if panel.runModal() == .OK, let url = panel.url { values[idx] = url.path }
                }
            }
        case .toggle:
            Toggle(field.label, isOn: Binding(get: { values[idx] == "true" }, set: { values[idx] = $0 ? "true" : "false" }))
        case .choice(let options):
            Picker(field.label, selection: $values[idx]) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
        }
    }
}

struct RefPickerSheet: View {
    let request: RefPickerRequest
    let finish: (RefPick?) -> Void
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var searchFocused: Bool

    private enum Row: Identifiable {
        case create(String)
        case ref(GitRef)
        var id: String {
            switch self {
            case .create(let n): "create:" + n
            case .ref(let r): r.fullName
            }
        }
    }

    private var rows: [Row] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var result: [Row] = []
        if request.allowCreate, !q.isEmpty, !request.refs.contains(where: { $0.kind == .local && $0.name == q }) {
            result.append(.create(q.replacingOccurrences(of: " ", with: "-")))
        }
        let ql = q.lowercased()
        let matches = request.refs.filter { ql.isEmpty || $0.name.lowercased().contains(ql) }
        result += matches.prefix(400).map { .ref($0) }
        return result
    }

    var body: some View {
        let rows = self.rows
        VStack(alignment: .leading, spacing: 8) {
            Text(request.title).font(.headline)
            TextField("Search branches and tags", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit { pick(rows, highlighted) }
                .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, rows.count - 1); return .handled }
                .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                .onChange(of: query) { highlighted = 0 }
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                        rowView(row)
                            .padding(.vertical, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .listRowBackground(idx == highlighted ? Color.accentColor.opacity(0.25) : Color.clear)
                            .onTapGesture { pick(rows, idx) }
                            .id(idx)
                    }
                }
                .listStyle(.plain)
                .onChange(of: highlighted) { proxy.scrollTo(highlighted) }
            }
            HStack {
                Text("↑↓ to move, Return to choose").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { finish(nil) }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 520, height: 460)
        .onAppear { searchFocused = true }
        .onDisappear { finish(nil) }
    }

    private func pick(_ rows: [Row], _ idx: Int) {
        guard rows.indices.contains(idx) else { return }
        switch rows[idx] {
        case .create(let name): finish(.create(name))
        case .ref(let ref): finish(.ref(ref))
        }
    }

    @ViewBuilder
    private func rowView(_ row: Row) -> some View {
        switch row {
        case .create(let name):
            Label("Create new branch \"\(name)\"", systemImage: "plus")
        case .ref(let ref):
            HStack {
                Image(systemName: ref.kind == .tag ? "tag" : ref.kind == .remote ? "cloud" : "arrow.triangle.branch")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(ref.name).fontWeight(ref.isHead ? .semibold : .regular)
                if ref.isHead { Text("current").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text(ref.subject).lineLimit(1).font(.caption).foregroundStyle(.secondary).frame(maxWidth: 220, alignment: .trailing)
                Text(String(ref.hash.prefix(7))).font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
        }
    }
}
