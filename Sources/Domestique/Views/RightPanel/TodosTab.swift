import ServerKit
import SwiftUI

/// The workspace's to-do list. Agents keep it current through their Domestique tools (todo_set,
/// todo_start, todo_done…); the user can tick items off, add, edit and remove them, and the agent
/// sees those changes the next time it reads the list.
struct TodosTab: View {
    let model: WorkspaceModel
    @State private var draft = ""
    @State private var editing: String?
    @State private var editText = ""
    @FocusState private var addFocused: Bool

    private var todos: [Proto_Todo] { model.todos }
    private var done: Int { todos.filter { $0.status == .done }.count }

    var body: some View {
        VStack(spacing: 0) {
            if todos.isEmpty {
                PanelMessage(
                    text: "No to-dos yet",
                    detail: "Agents plan multi-step work here and tick items off as they go. You can add items too.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        summary
                        ForEach(todos, id: \.id) { todo in
                            row(todo)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
            }
            Hairline()
            addField
        }
    }

    private var summary: some View {
        HStack(spacing: 8) {
            Text("\(done) of \(todos.count) done")
                .font(Theme.ui)
                .foregroundStyle(Theme.text2)
            Spacer()
            ProgressView(value: Double(done), total: Double(max(todos.count, 1)))
                .progressViewStyle(.linear)
                .tint(Theme.text3)
                .frame(width: 90)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
    }

    @ViewBuilder private func row(_ todo: Proto_Todo) -> some View {
        let active = todo.status == .inProgress
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Button {
                setStatus(todo, todo.status == .done ? .pending : .done)
            } label: {
                statusIcon(todo.status)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
            .help(todo.status == .done ? "Mark as not done" : "Mark as done")
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }

            VStack(alignment: .leading, spacing: 2) {
                if editing == todo.id {
                    TextField("", text: $editText)
                        .textFieldStyle(.plain)
                        .font(Theme.ui)
                        .onSubmit { commitEdit(todo) }
                        .onExitCommand { editing = nil }
                } else {
                    Text(todo.content)
                        .font(active ? Theme.uiMedium : Theme.ui)
                        .foregroundStyle(todo.status == .done ? Theme.text3 : Theme.text)
                        .strikethrough(todo.status == .done, color: Theme.text3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .onTapGesture(count: 2) { startEditing(todo) }
                }
                if !todo.note.isEmpty {
                    Text(todo.note)
                        .font(Theme.small)
                        .foregroundStyle(todo.status == .blocked ? Theme.warning : Theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if active {
                Text("Working on")
                    .font(Theme.tiny)
                    .foregroundStyle(Theme.text2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Theme.rowRadius).fill(active ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .contextMenu {
            Button("Edit") { startEditing(todo) }
            Divider()
            if todo.status != .pending { Button("Mark as not started") { setStatus(todo, .pending) } }
            if todo.status != .inProgress { Button("Mark as in progress") { setStatus(todo, .inProgress) } }
            if todo.status != .done { Button("Mark as done") { setStatus(todo, .done) } }
            if todo.status != .blocked { Button("Mark as blocked") { setStatus(todo, .blocked) } }
            Divider()
            Button("Delete", role: .destructive) { model.saveTodos(todos.filter { $0.id != todo.id }) }
            if done > 0 {
                Button("Clear finished") { model.saveTodos(todos.filter { $0.status != .done }) }
            }
        }
    }

    @ViewBuilder private func statusIcon(_ status: Proto_TodoStatus) -> some View {
        switch status {
        case .inProgress:
            Spinner(size: 11)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Theme.text3)
        case .blocked:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 13))
                .foregroundStyle(Theme.warning)
        default:
            Image(systemName: "circle")
                .font(.system(size: 13))
                .foregroundStyle(Theme.text3)
        }
    }

    private var addField: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.text3)
            TextField("Add a to-do", text: $draft)
                .textFieldStyle(.plain)
                .font(Theme.ui)
                .focused($addFocused)
                .onSubmit(add)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
    }

    private func add() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var todo = Proto_Todo()
        todo.content = text
        todo.status = .pending
        model.saveTodos(todos + [todo])
        draft = ""
        addFocused = true
    }

    private func setStatus(_ todo: Proto_Todo, _ status: Proto_TodoStatus) {
        model.saveTodos(todos.map { t in
            guard t.id == todo.id else { return t }
            var t = t
            t.status = status
            return t
        })
    }

    private func startEditing(_ todo: Proto_Todo) {
        editText = todo.content
        editing = todo.id
    }

    private func commitEdit(_ todo: Proto_Todo) {
        let text = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = nil
        guard !text.isEmpty, text != todo.content else { return }
        model.saveTodos(todos.map { t in
            guard t.id == todo.id else { return t }
            var t = t
            t.content = text
            return t
        })
    }
}
