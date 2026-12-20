import SwiftUI

struct MaterialsView: View {
    @ObservedObject var model: MeetingModel
    @Environment(\.dismiss) private var dismiss
    @State private var importRole = "reference"
    @State private var preview: BackgroundDocument?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("背景资料").font(.title2); Spacer(); Button("完成") { dismiss() }.disabled(model.importing) }
            Text("添加资料会保存到这台电脑。只有勾选的内容会在生成回答时发送给 OpenAI；移除条目不会删除原文件。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Picker("回答场景", selection: Binding(get: { model.materials.mode }, set: { mode in model.changeMaterials { try model.materials.setMode(mode) } })) {
                    ForEach(BackgroundMode.allCases) { mode in Text(mode.title).tag(mode) }
                }.frame(width: 285)
                Spacer()
                Text("已勾选 \(model.materials.selected.count) 份 · \(model.materials.selectedChars) / 160000 字符")
                    .font(.caption).foregroundStyle(model.materials.selectedChars > MaterialsStore.limit ? .red : .secondary)
            }
            HStack {
                Picker("新资料身份", selection: $importRole) { Text("参考文献 / 他人的工作").tag("reference"); Text("自己的研究 / 经历").tag("self") }.frame(width: 300)
                Button("添加资料…") { model.importDocuments(role: importRole) }.buttonStyle(.borderedProminent).tint(.teal)
                Button("恢复内置资料") { model.changeMaterials { try model.materials.restore() } }
            }.disabled(model.importing)
            Text("支持 PDF、TXT、Markdown。单文件 ≤ 8 MB，PDF ≤ 100 页；扫描版需先识别文字。勾选内容合计 ≤ 16 万字符。").font(.caption).foregroundStyle(.secondary)
            if !model.importProgress.isEmpty { HStack { if model.importing { ProgressView().controlSize(.small) }; Text(model.importProgress).font(.caption).foregroundStyle(.secondary) } }
            if !model.libraryError.isEmpty { ScrollView { Text(model.libraryError).font(.caption).foregroundStyle(.red).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 70) }
            if model.materials.selectedChars > MaterialsStore.limit { Text("勾选文字超限，请取消部分勾选后再回答；资料不会自动截断。").font(.caption).foregroundStyle(.red) }
            List {
                if model.materials.docs.isEmpty { Text("还没有资料。点击“添加资料…”或“恢复内置资料”。").foregroundStyle(.secondary) }
                ForEach(model.materials.docs) { doc in
                    MaterialRow(model: model, doc: doc, preview: { preview = doc }).padding(.vertical, 5)
                }
            }.frame(height: 325).disabled(model.importing)
            Text("请检查预览中的公式、表格和符号。切换资料或场景后，旧记录保留，但不再用作新回答的上下文。转写仍针对英文语音。").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(width: 870).interactiveDismissDisabled(model.importing)
         .sheet(item: $preview) { doc in
             VStack(alignment: .leading, spacing: 14) {
                 HStack { Text(doc.name).font(.title3).lineLimit(2); Spacer(); Button("关闭") { preview = nil } }
                 Text("以下是实际保存并用于回答的提取文字；请核对关键公式和数值。").font(.caption).foregroundStyle(.secondary)
                 ScrollView { Text(doc.text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
             }.padding(22).frame(width: 790, height: 560)
         }
    }
}
private struct MaterialRow: View {
    @ObservedObject var model: MeetingModel
    let doc: BackgroundDocument
    let preview: () -> Void
    @State private var renaming = false
    @State private var name = ""
    private func update(_ change: (inout BackgroundDocument) -> Void) {
        var next = doc; change(&next); model.changeMaterials { try model.materials.update(next) }
    }
    var body: some View {
        HStack(spacing: 12) {
            Toggle("启用", isOn: Binding(get: { doc.enabled }, set: { value in update { $0.enabled = value } })).labelsHidden().toggleStyle(.checkbox).help("启用 " + doc.name)
            VStack(alignment: .leading, spacing: 5) {
                Text(doc.name).lineLimit(1).help(doc.name)
                Text((doc.pages > 0 ? "\(doc.pages) 页 · " : "") + "\(doc.chars) 字符" + (doc.kind == "builtin" ? " · 内置" : "")).font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Picker("身份", selection: Binding(get: { doc.role }, set: { value in update { $0.role = value } })) {
                Text("自己的研究 / 经历").tag("self"); Text("参考文献 / 他人的工作").tag("reference")
            }.labelsHidden().frame(width: 175)
            Button("预览", action: preview)
            Button("改名") { name = doc.name; renaming = true }
            Button("移除") { model.changeMaterials { try model.materials.remove(doc.id) } }
        }.font(.system(size: 12))
         .alert("资料名称", isPresented: $renaming) {
             TextField("名称", text: $name)
             Button("保存") { update { $0.name = name.trimmingCharacters(in: .whitespacesAndNewlines) } }
             Button("取消", role: .cancel) {}
         }
    }
}
