// Build a specialist of your own from instructions and tools.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

/// Builds an owner-defined specialist from one reviewed role and a subset of that role's tools.
/// Palette items show their meaning and support both click and drag for accessibility.
struct CustomAgentBuilder: View {
    @EnvironmentObject var store: Store
    let tools: JSON
    @State private var name = ""
    @State private var details = ""
    @State private var role = ""
    @State private var selected = Set<String>()
    @State private var roleTarget = false
    @State private var toolTarget = false
    @State private var newRoleName = ""
    @State private var newRoleDetails = ""
    @State private var reviewedRole = ""
    @State private var roleTools = Set<String>()
    @State private var inspected: Instruction?
    @State private var deleting: JSON?                      // a custom role or agent

    var body: some View {
        let roleNames = tools["roles"].arr.map { $0["role"].s }
        let available = Set(tools["roles"].arr.first { $0["role"].s == role }?["available"].strings ?? [])
        VStack(spacing: 14) {
        Card(title: "Create a role") {
            Text("Name a reusable role, describe it, and limit it to tools from one reviewed role. It can never expand that role's safety boundary.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Role name", text: $newRoleName).textFieldStyle(.roundedBorder)
                TextField("Role responsibility", text: $newRoleDetails).textFieldStyle(.roundedBorder)
            }
            Picker("Reviewed role", selection: $reviewedRole) {
                Text("Choose a role").tag("")
                ForEach(["research", "planning", "engineer", "qa", "release"], id: \.self) { r in Text(label(r)).tag(r) }
            }
            let reviewTools = Set(tools["roles"].arr.first { $0["role"].s == reviewedRole }?["available"].strings ?? [])
            if !reviewedRole.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(reviewTools.sorted(), id: \.self) { tool in
                        PaletteItem(name: tool, description: tools["descriptions"][tool].s, selected: roleTools.contains(tool)) { inspectTool(tool) }
                            .pressable(selected: roleTools.contains(tool)) { if roleTools.contains(tool) { roleTools.remove(tool) } else { roleTools.insert(tool) } }
                            .accessibilityAction(named: "Show instructions") { inspectTool(tool) }
                    }
                }
            }
            HStack { Spacer(); Button("Create role") { createRole() }.buttonStyle(Pill(primary: true))
                .disabled(newRoleName.trimmed.isEmpty || newRoleDetails.trimmed.isEmpty || reviewedRole.isEmpty || roleTools.isEmpty) }
            if !tools["custom_roles"].arr.isEmpty {
                Divider(); Text("Your roles").font(.callout.weight(.semibold))
                ForEach(tools["custom_roles"].arr, id: \.description) { r in
                    HStack { VStack(alignment: .leading, spacing: 2) {
                        Text(r["name"].s).font(.callout.weight(.semibold)); Text(r["description"].s).font(.caption).foregroundStyle(Theme.muted)
                        Text("Based on \(label(r["base_role"].s)) · \(r["tools"].strings.joined(separator: ", "))").font(.caption2).foregroundStyle(Theme.muted)
                    }; Spacer(); Button { deleting = r } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        .help("Delete this custom role").accessibilityLabel("Delete role \(r["name"].s)") }
                }
            }
        }
        Card(title: "Create your own agent") {
            Text("Name the agent and assign it one built-in or custom role, then select the capabilities it needs.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Agent name", text: $name).textFieldStyle(.roundedBorder)
                TextField("What this agent is responsible for", text: $details).textFieldStyle(.roundedBorder)
            }
            Text("Roles").font(.callout.weight(.semibold))
            FlowLayout(spacing: 8) {
                ForEach(roleNames, id: \.self) { r in
                    PaletteItem(name: roleName(r), description: roleDescription(r), selected: role == r) { inspectRole(r) }
                        .draggable("role|\(r)").pressable(selected: role == r) { chooseRole(r) }
                        .accessibilityAction(named: "Show instructions") { inspectRole(r) }
                }
            }
            dropBox(title: role.isEmpty ? "Drop a role here" : label(role),
                    description: role.isEmpty ? "The role sets the agent's purpose and maximum safe tool set." : roleDescription(role),
                    targeted: roleTarget)
                .dropDestination(for: String.self) { values, _ in
                    guard let value = values.first, value.hasPrefix("role|") else { return false }
                    chooseRole(String(value.dropFirst(5))); return true
                } isTargeted: { roleTarget = $0 }

            if !role.isEmpty {
                Text("Tools available to this role").font(.callout.weight(.semibold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 8)], spacing: 8) {
                    ForEach(available.sorted(), id: \.self) { tool in
                        PaletteItem(name: tool, description: tools["descriptions"][tool].s, selected: selected.contains(tool)) { inspectTool(tool) }
                            .draggable("tool|\(tool)").pressable(selected: selected.contains(tool)) { toggle(tool) }
                            .accessibilityAction(named: "Show instructions") { inspectTool(tool) }
                    }
                }
                dropBox(title: selected.isEmpty ? "Drop tools here" : selected.sorted().joined(separator: ", "),
                        description: selected.isEmpty ? "Add only the capabilities this agent needs." : "\(selected.count) tool\(selected.count == 1 ? "" : "s") selected. Click a selected tool above to remove it.",
                        targeted: toolTarget)
                    .dropDestination(for: String.self) { values, _ in
                        let added = values.compactMap { $0.hasPrefix("tool|") ? String($0.dropFirst(5)) : nil }.filter { available.contains($0) }
                        selected.formUnion(added); return !added.isEmpty
                    } isTargeted: { toolTarget = $0 }
            }
            HStack {
                Button("Create agent") { create() }.buttonStyle(Pill(primary: true))
                    .disabled(name.trimmed.isEmpty || details.trimmed.isEmpty || role.isEmpty || selected.isEmpty)
                Spacer()
            }
            if !tools["custom_agents"].arr.isEmpty {
                Divider()
                Text("Your agents").font(.callout.weight(.semibold))
                ForEach(tools["custom_agents"].arr, id: \.description) { agent in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(agent["name"].s).font(.callout.weight(.semibold))
                            Text(agent["description"].s).font(.caption).foregroundStyle(Theme.muted)
                            Text("\(roleName(agent["base_role"].s)) · \(agent["tools"].strings.joined(separator: ", "))")
                                .font(.caption2).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button { deleting = agent } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("Delete this custom agent").accessibilityLabel("Delete agent \(agent["name"].s)")
                    }
                }
            }
        }
        .sheet(item: $inspected) { item in
            VStack(alignment: .leading, spacing: 12) {
                HStack { Text(item.title).font(.headline); Spacer(); Button("Done") { inspected = nil } }
                Text(item.kind).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                ScrollView { Text(item.text).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            }.padding(20).frame(width: 620, height: 420)
        }
        .confirmationDialog("Delete \(deleting?["name"].s ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let d = deleting { remove(d) }; deleting = nil }
        } message: { Text("This cannot be undone. A role that an agent still uses is kept.") }
        }
    }

    func dropBox(title: String, description: String, targeted: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.semibold)).foregroundStyle(Theme.text)
            Text(description).font(.caption).foregroundStyle(Theme.muted)
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(targeted ? Theme.accent.opacity(0.18) : Theme.raised.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(targeted ? Theme.accent : Theme.line))
    }
    func chooseRole(_ value: String) { if role != value { role = value; selected = [] } }
    func createRole() {
        let (name, details, base, tools) = (newRoleName, newRoleDetails, reviewedRole, roleTools.sorted())
        store.act({ AppState.change("Created custom role \(name.trimmed)") {
            _ = try MCPServer.saveCustomRole(name: name, description: details, baseRole: base, tools: tools)
        } }) { if $0["ok"].truthy { newRoleName = ""; newRoleDetails = ""; reviewedRole = ""; roleTools = [] } }
    }
    func toggle(_ tool: String) { if selected.contains(tool) { selected.remove(tool) } else { selected.insert(tool) } }
    func create() {
        let (title, purpose, base, tools) = (name, details, role, selected.sorted())
        store.act({ AppState.change("Created custom agent \(title.trimmed)") {
            _ = try MCPServer.saveCustomAgent(name: title, description: purpose, baseRole: base, tools: tools)
        } }) { if $0["ok"].truthy { name = ""; details = ""; role = ""; selected = [] } }
    }
    func remove(_ d: JSON) {
        let id = d["id"].s, isRole = tools["custom_roles"].arr.contains { $0["id"].s == id }
        store.act { AppState.change("Deleted \(isRole ? "role" : "agent") \(d["name"].s)") {
            if isRole { try MCPServer.deleteCustomRole(id) } else { try MCPServer.deleteCustomAgent(id) }
        } }
    }
    func label(_ value: String) -> String { value.replacingOccurrences(of: "_", with: " ").capitalized }
    func roleName(_ value: String) -> String { tools["custom_roles"].arr.first { $0["id"].s == value }?["name"].s ?? label(value) }
    func roleDescription(_ value: String) -> String { tools["custom_roles"].arr.first { $0["id"].s == value }?["description"].s ?? tools["role_descriptions"][value].s }
    func inspectTool(_ value: String) { inspected = Instruction(title: value, kind: "Tool instructions", text: tools["tool_instructions"][value].s) }
    func inspectRole(_ value: String) {
        if let custom = tools["custom_roles"].arr.first(where: { $0["id"].s == value }) {
            let base = custom["base_role"].s
            inspected = Instruction(title: custom["name"].s, kind: "Custom role instructions", text: custom["description"].s + "\n\nReviewed-role instructions:\n" + tools["role_instructions"][base].s)
        } else { inspected = Instruction(title: label(value), kind: "Role instructions", text: tools["role_instructions"][value].s) }
    }
}

private struct Instruction: Identifiable {
    let title: String, kind: String, text: String
    var id: String { kind + title }
}

struct PaletteItem: View {
    let name: String, description: String, selected: Bool
    let inspect: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
                Spacer(minLength: 6)
                Button(action: inspect) { Image(systemName: "info.circle") }.buttonStyle(.borderless).font(.caption).foregroundStyle(Theme.muted).help("Show the instructions")
            }
            Text(description).font(.caption2).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Theme.accent.opacity(0.2) : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? Theme.accent : Theme.line))
            .help(description)
    }
}
