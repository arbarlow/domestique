import DQCore
import SwiftUI

/// "Rename…" for a workspace: the name the sidebar shows and its git branch. The worktree folder keeps
/// its name, so agents and the run dock carry on undisturbed.
struct RenameWorkspaceSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let workspace: Workspace

    @State private var title = ""
    @State private var branch = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var titleFocused: Bool

    private var branchBlocker: String? { app.branchRenameBlocker(workspace) }
    private var trimmedBranch: String { branch.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !saving && !trimmedBranch.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Rename workspace").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                field("Name", hint: "Leave empty to name it after its chats again.") {
                    TextField(workspace.name.capitalized, text: $title)
                        .textFieldStyle(.plain)
                        .font(Theme.ui)
                        .focused($titleFocused)
                        .onSubmit(save)
                        .modifier(SheetField())
                }
                field(
                    "Branch",
                    hint: branchBlocker
                        ?? "Renames the local branch. If it was pushed, the next push creates the new name on the remote."
                ) {
                    TextField(workspace.branch, text: $branch)
                        .textFieldStyle(.plain)
                        .font(Theme.mono)
                        .disabled(branchBlocker != nil)
                        .foregroundStyle(branchBlocker != nil ? Theme.text3 : Theme.text)
                        .onSubmit(save)
                        .modifier(SheetField())
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(Theme.small)
                        .foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            Hairline()
            HStack(spacing: 10) {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.soft)
                    .keyboardShortcut(.cancelAction)
                Button("Rename", action: save)
                    .buttonStyle(.softProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
        }
        .frame(width: 440)
        .background(Theme.canvas)
        .onAppear {
            title = workspace.title ?? ""
            branch = workspace.branch
            titleFocused = true
        }
    }

    private func field<C: View>(_ label: String, hint: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Theme.smallMedium).foregroundStyle(Theme.text2)
            content()
            Text(hint).font(Theme.tiny).foregroundStyle(Theme.text3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save() {
        guard canSave else { return }
        saving = true
        error = nil
        Task {
            let failure = await app.rename(workspace, title: title, branch: branch)
            saving = false
            if let failure { error = failure } else { dismiss() }
        }
    }
}

private struct SheetField: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.border, lineWidth: 0.5))
    }
}
