import NotifyCore
import SwiftUI
import UIKit

/// 消された知らせは、アプリが終了していても裏で起動して届く。そのため起動の最初に通知の受け口を設定する。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MainActor.assumeIsolated {
            NotifyStore.shared.launched(application.applicationState == .background ? "裏で起こされた" : "前面")
        }
        return true
    }
}

@main
struct NotifyProbeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup { NotifyView(store: NotifyStore.shared) }
            .onChange(of: phase) { _, newPhase in
                if newPhase == .active { NotifyStore.shared.compareWithDelivered(reason: "アプリを開いた") }
            }
    }
}

private struct NotifyView: View {
    @ObservedObject var store: NotifyStore

    var body: some View {
        NavigationStack {
            Form {
                Section("1. 準備") {
                    Button("通知を許可する") { store.requestPermission() }
                    Text("通知の許可: \(store.authorization)")
                    Text("Mi Fitness の通知の設定で、このアプリ（回答）をバンドに出す対象に入れてください。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("2. 選択肢の通知を出す") {
                    ForEach(NotifyStore.samples) { sample in
                        Button("\(sample.id)：\(sample.text)") { store.post(sample) }
                    }
                    Text("出したら iPhone をロックするかアプリを閉じ、バンドで選択肢の通知を 1 件だけ消してください。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("3. 結果") {
                    if store.questions.isEmpty { Text("まだ出していません").foregroundStyle(.secondary) }
                    ForEach(store.questions, id: \.id) { question in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(status(question)).font(.headline)
                            Text(question.text).font(.footnote).lineLimit(1)
                            ForEach(question.dismissals, id: \.index) { dismissal in
                                Text("\(ChoiceNotifications.marks[dismissal.index]) 消えた "
                                     + NotifyStore.seconds(dismissal.at.timeIntervalSince(question.postedAt)) + " 後"
                                     + (dismissal.source == .dismissAction ? "（知らせ）" : "（見比べ）"))
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("表示中の通知と見比べる") { store.compareWithDelivered(reason: "ボタン") }
                    Button("全部消す", role: .destructive) { store.clearAll() }
                }
                Section {
                    ForEach(Array(store.lines.suffix(60).reversed().enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption2.monospaced())
                    }
                } header: {
                    Text("記録")
                } footer: {
                    Text("「ファイル」→ 回答 → notifyprobe.log")
                }
            }
            .navigationTitle("回答（通知の試験）")
        }
    }

    private func status(_ question: ChoiceQuestion) -> String {
        switch question.decided {
        case .answered(let index)?: return "答え: \(ChoiceNotifications.marks[index]) \(question.choices[index])"
        case .clearedAll?: return "すべて消去（答えにしない）"
        case .ambiguous(let missing)?: return "決められない: " + missing.map { ChoiceNotifications.marks[$0] }.joined(separator: ",")
        case nil: return question.dismissals.isEmpty ? "回答待ち" : "様子見中"
        }
    }
}
