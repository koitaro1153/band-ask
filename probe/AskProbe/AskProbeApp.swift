import AskCore
import SwiftUI
import TurnBitMotoBand
import UniformTypeIdentifiers

@main
struct AskProbeApp: App {
    @StateObject private var controller = AskController()

    var body: some Scene {
        WindowGroup { AskView(controller: controller) }
    }
}

private struct AskView: View {
    @ObservedObject var controller: AskController
    @State private var importing = false
    @State private var folder: SelectedFolder?
    @State private var text = AskSamples.all[0].text
    @State private var choices = AskSamples.all[0].choices + Array(repeating: "", count: 4 - AskSamples.all[0].choices.count)

    var body: some View {
        NavigationStack {
            Form {
                keySection
                connectionSection
                questionSection
                resultSection
                logSection
            }
            .navigationTitle("AskProbe")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url): folder = SelectedFolder(url: url)
                case .failure: controller.reportKeyFailure(.unreadable)
                }
            }
            .sheet(item: $folder) { selection in
                KeyImportView(folder: selection.url, controller: controller)
            }
        }
    }

    private var keySection: some View {
        Section("1. 鍵") {
            Label(controller.hasKey ? "登録済み" : "未登録", systemImage: controller.hasKey ? "key.fill" : "key")
            if let notice = controller.keyNotice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            Button("Mi Fitness のフォルダを選ぶ") { importing = true }
                .disabled(controller.phase.isBusy || controller.phase == .ready)
            Text("「このiPhone内」→「Mi Fitness」を選びます。鍵は人に見せたり送ったりしないでください。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var connectionSection: some View {
        Section("2. 接続") {
            HStack {
                if controller.phase.isBusy { ProgressView().padding(.trailing, 4) }
                Text(controller.phase.label)
            }
            if controller.phase == .ready || controller.phase.isBusy {
                Button("切る（Mi Fitness に戻す）", role: .destructive) { controller.disconnect() }
                    .disabled(controller.phase == .closing)
            } else {
                Button("つなぐ") { controller.connect() }.disabled(!controller.hasKey)
            }
            Text("つないでいる間は Mi Fitness の同期が失敗します。試験が終わったら「切る」を押してください。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var questionSection: some View {
        Section("3. 質問") {
            Menu("見本から選ぶ") {
                ForEach(AskSamples.all) { sample in
                    Button(sample.title) {
                        text = sample.text
                        choices = sample.choices + Array(repeating: "", count: 4 - sample.choices.count)
                    }
                }
            }
            TextField("質問", text: $text, axis: .vertical).lineLimit(2...6)
            Text("\(text.utf16.count) / \(AskProtocol.maxQuestion) 字").font(.caption).foregroundStyle(.secondary)
            ForEach(0..<4, id: \.self) { index in
                TextField("選択肢 \(AskProtocol.marks[index])" + (index < 2 ? "" : "（空なら使わない）"), text: $choices[index])
            }
            Button("バンドへ送る") { controller.ask(text: text, choices: choices) }
                .disabled(controller.phase != .ready)
            Button("答えていない最新の質問を取り消す") { controller.cancelLatest() }
                .disabled(controller.phase != .ready)
            Button(controller.lengthRunning ? "長さの試験中…" : "長さの試験（100〜400字）") { controller.runLengthTest() }
                .disabled(controller.phase != .ready || controller.lengthRunning)
        }
    }

    private var resultSection: some View {
        Section("4. 結果") {
            if controller.traces.isEmpty { Text("まだ送っていません").foregroundStyle(.secondary) }
            ForEach(controller.traces, id: \.question.id) { trace in
                VStack(alignment: .leading, spacing: 2) {
                    Text(trace.answerText.map { "答え: " + $0 } ?? (trace.shownAt == nil ? "送信済み" : "表示済み・回答待ち"))
                        .font(.headline)
                    Text(trace.question.text).lineLimit(2).font(.footnote)
                    Text(trace.summary).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var logSection: some View {
        Section {
            ForEach(Array(controller.lines.suffix(40).reversed().enumerated()), id: \.offset) { _, line in
                Text(line).font(.caption2.monospaced())
            }
        } header: {
            Text("記録")
        } footer: {
            if let name = controller.logFileName { Text("「ファイル」→ AskProbe → \(name)") }
        }
    }
}

private struct SelectedFolder: Identifiable {
    let url: URL
    var id: URL { url }
}

/// Mi Fitness の登録情報から機器を選んで鍵を保存する。
private struct KeyImportView: View {
    let folder: URL
    let controller: AskController
    @Environment(\.dismiss) private var dismiss
    @State private var devices: [MiFitnessKeyLoader.Device] = []
    @State private var failure: MiFitnessKeyLoader.Failure?

    var body: some View {
        NavigationStack {
            List {
                if let failure {
                    Text(failure.localizedDescription)
                } else if devices.isEmpty {
                    ProgressView("登録情報を読み込み中")
                } else {
                    ForEach(devices.indices, id: \.self) { index in
                        let device = devices[index]
                        Button {
                            controller.installKey(device.key, deviceName: device.name)
                            dismiss()
                        } label: {
                            HStack {
                                Text(device.name)
                                Spacer()
                                Text("•••• " + device.keySuffix).monospaced()
                            }
                        }
                    }
                }
            }
            .navigationTitle("保存する機器を選ぶ")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
            }
        }
        .task {
            let url = folder
            let result = await Task.detached(priority: .userInitiated) {
                Result { try MiFitnessKeyLoader.load(from: url) }
            }.value
            switch result {
            case .success(let found): devices = found
            case .failure(let error):
                let reason = error as? MiFitnessKeyLoader.Failure ?? .unreadable
                failure = reason
                controller.reportKeyFailure(reason)
            }
        }
    }
}
