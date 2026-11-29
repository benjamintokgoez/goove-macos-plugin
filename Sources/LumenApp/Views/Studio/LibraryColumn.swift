import LumenCore
import SwiftUI

/// Left column: everything you can start from. One click shows it.
struct LibraryColumn: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var studio: StudioModel
    @State private var renaming: LumenScene?
    @State private var newName = ""

    private let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                lastLook
                section("For the moment", SceneLibrary.moments)
                section("Moving", SceneLibrary.moving)
                yourScenes
            }
            .padding(12)
        }
        .alert("Rename scene", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let scene = renaming, !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                    model.updateConfig { c in
                        if let i = c.scenes.firstIndex(where: { $0.id == scene.id }) { c.scenes[i].name = newName }
                    }
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    @ViewBuilder private var lastLook: some View {
        if let last = model.memory.last, last.scene != model.snapshot?.scene {
            Button { model.restoreLastLook(); if !studio.live { studio.discardPreview() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.uturn.backward.circle.fill").font(.title3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Bring back my last look").font(.caption.weight(.semibold))
                        Text(last.name == "Manual" ? "Your own adjustment" : last.name)
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.14)))
            }
            .buttonStyle(.plain)
        }
    }

    private func section(_ title: String, _ items: [LibraryLook]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(title)
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(items) { item in
                    LookTile(name: item.name, symbol: item.symbol, colors: swatches(item),
                             selected: studio.item?.id == item.id) { studio.use(item) }
                        .help(item.note)
                }
            }
        }
    }

    private func swatches(_ item: LibraryLook) -> [Color] {
        if let motion = item.motion { return motion.palette.map { Color($0.approxRGB) } }
        return item.states.map { Color($0.color.approxRGB) }
    }

    private var yourScenes: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel("Your scenes")
            ForEach(model.config.scenes) { scene in
                Button { studio.use(scene) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: scene.symbol).frame(width: 18)
                        Text(scene.name).lineLimit(1)
                        if scene.motion != nil {
                            Image(systemName: "waveform.path").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.callout)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7)
                        .fill(Color.primary.opacity(studio.item == nil && studio.title == scene.name ? 0.13 : 0.04)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Rename…") { newName = scene.name; renaming = scene }
                    Button("Replace with what's in the editor") { model.replaceScene(scene.id, with: studio.look) }
                        .disabled(model.config.lamps.isEmpty)
                    Divider()
                    Button(model.sceneIsInUse(scene.id) ? "Delete (used by an automation)" : "Delete", role: .destructive) {
                        model.deleteScene(scene.id)
                    }
                    .disabled(model.sceneIsInUse(scene.id))
                }
            }
            Text("Right-click a scene to rename, update or delete it.")
                .font(.caption2).foregroundStyle(.secondary).padding(.top, 2)
        }
    }
}

struct LookTile: View {
    var name: String
    var symbol: String
    var colors: [Color]
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 15)).frame(height: 18)
                Text(name).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                LinearGradient(colors: colors.count > 1 ? colors : [colors.first ?? .gray, colors.first ?? .gray],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(height: 4).clipShape(Capsule())
            }
            .padding(.horizontal, 7).padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(selected ? 0.13 : 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
