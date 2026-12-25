import NotifyCore
import SwiftUI
import UIKit

/// 消された知らせは、アプリが終了していても裏で起動して届く。そのため起動の最初に通知の受け口を設定する。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MainActor.assumeIsolated {
            NotifyStore.shared.launched(application.applicationState == .background ? "裏で起こされた" : "前面")
            // 答えが決まったら Gate に送れるよう、待ち受けの部品を先に用意する（送り損ねた答えも読み込む）
            _ = GateStandby.shared
        }
        return true
    }
}

@main
struct NotifyProbeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup { NotifyView(store: NotifyStore.shared, standby: GateStandby.shared) }
            .onChange(of: phase) { _, newPhase in
                if newPhase == .active {
                    NotifyStore.shared.compareWithDelivered(reason: "アプリを開いた")
                    // 10 分の枠が残っていれば見張りを続ける
                    NotifyStore.shared.startWatching()
                    Task { await GateStandby.shared.deliver() }
                }
            }
    }
}

private struct NotifyView: View {
    @ObservedObject var store: NotifyStore
    @ObservedObject var standby: GateStandby

    var body: some View {
        NavigationStack {
            Form {
                Section("1. 準備") {
                    Button("通知を許可する") { store.requestPermission() }
                    Text("通知の許可: \(store.authorization)")
                    Button("位置の許可（見張り用）") { store.requestLocationPermission() }
                    Text("位置の許可: \(store.locationAuthorization)")
                    Text("質問を出してから最大 10 分、裏で動き続けて 3 秒ごとに通知を見比べます。位置は使わず、記録も送信もしません。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("Mi Fitness の通知の設定で、このアプリ（回答）をバンドに出す対象に入れてください。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    TextField("https://（サーバー名）.ts.net:8445", text: $standby.urlText)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(standby.enabled)
                    Toggle("待ち受け", isOn: Binding(get: { standby.enabled },
                                                   set: { $0 ? standby.start() : standby.stop() }))
                    if let started = standby.startedAt {
                        Text("開始 \(started.formatted(date: .omitted, time: .shortened))、"
                             + "\(started.addingTimeInterval(StandbyPlan.maxDuration).formatted(date: .omitted, time: .shortened)) に自動でオフ")
                            .font(.footnote)
                    }
                    if let last = standby.lastPollAt {
                        Text("最後に Gate を確認 \(last.formatted(date: .omitted, time: .standard))").font(.footnote)
                    }
                    if standby.pendingDeliveries > 0 {
                        Text("送り直し待ちの答え \(standby.pendingDeliveries) 件").font(.footnote).foregroundStyle(.orange)
                    }
                    if let problem = standby.problem {
                        Text(problem).font(.footnote).foregroundStyle(.red)
                    }
                } header: {
                    Text("2. 待ち受け（Gate）")
                } footer: {
                    Text("オンの間（最大 8 時間）は裏で動き続け、5 秒ごとに Gate の答えていないカードを確認します。"
                         + "許可・完了報告・選択肢 2〜4 個のカードをバンドに出します（見た目のカードと 5 個以上の選択肢は Gate の画面で）。"
                         + "iPhone の Tailscale をオンにしてください。")
                }
                Section("3. 見本で試す") {
                    ForEach(NotifyStore.samples) { sample in
                        Button("\(sample.id)：\(sample.text)") { store.post(sample) }
                    }
                    Text("出したら iPhone をロックするかアプリを閉じ、バンドで選択肢の通知を 1 件だけ消してください。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("4. 結果") {
                    HStack {
                        Text(store.watching ? "見張り中（3 秒ごと）" : "見張りなし")
                        Spacer()
                        if store.watching { Button("止める") { store.stopWatching() } }
                    }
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
