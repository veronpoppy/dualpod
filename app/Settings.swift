// Settings window: the things you set once (which HomePod is left, Mac speaker offset, language).
// The menu bar keeps only what you use every day: picking outputs and their volume.
import AVFoundation
import AppKit
import SwiftUI

let leftFile = wantFile.deletingLastPathComponent().appendingPathComponent("left")
let syncFile = wantFile.deletingLastPathComponent().appendingPathComponent("mac-sync-ms")
let bufferFile = wantFile.deletingLastPathComponent().appendingPathComponent("buffer-ms")
let glowFile = wantFile.deletingLastPathComponent().appendingPathComponent("glow")
// 安靜幾分鐘就先斷開喇叭（燈會熄），有聲音再自動連回；0＝不斷開。規則同 stereo.sh 的 idle_limit_s：0–240 的整數，其他當 5
let idleFile = wantFile.deletingLastPathComponent().appendingPathComponent("idle-min")
let idleDefault = 5
func readIdle() -> Int {
    let v = readGlowFile(idleFile).filter { $0 != " " && $0 != "\n" }
    guard !v.isEmpty, v.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(v), (0...240).contains(n) else { return idleDefault }
    return n
}
// Equalizer, five bands (80 Hz, 250 Hz, 1 kHz, 4 kHz, 12 kHz) in dB, -12…12 each; the service checks it and the stream picks it up within a moment
let eqFile = wantFile.deletingLastPathComponent().appendingPathComponent("eq")
func parseEq(_ raw: String) -> [Int] {
    let g = raw.split(whereSeparator: { $0 == " " || $0 == "\n" }).compactMap { Int($0) }
    guard (g.count == 3 || g.count == 5), g.allSatisfy({ (-12...12).contains($0) }) else { return [0, 0, 0, 0, 0] }
    return g.count == 5 ? g : [g[0], 0, g[1], 0, g[2]]  // an older three-band setting
}
let eqPresets: [(en: String, zh: String, gains: [Int])] = [
    ("Flat", "原音", [0, 0, 0, 0, 0]),
    // 小喇叭（HomePod mini）的起點：降一點 250 Hz 去悶，比拉高低音省音量
    ("Music", "聽音樂", [2, -1, 0, 1, 1]),
    ("Movies & Podcasts", "影片／Podcast", [0, -1, 2, 1, 0]),
    ("Late Night", "夜間小聲", [-3, -1, 1, 0, -1]),
    ("Bass Boost", "加強低音", [4, 2, 0, 0, 0]),
    ("Bright", "明亮", [0, 0, 0, 2, 3]),
]
struct EqPreset: Codable, Equatable { var name: String; var gains: [Int] }
let alignRestoreFile = wantFile.deletingLastPathComponent().appendingPathComponent("align-restore")

let bufferRange = 120...500
let bufferDefault = 200
/// 預設的緩衝選項，App 與選單標題共用這張表
var bufferPresets: [(ms: Int, label: String)] {
    [(120, t("Low latency (120 ms)", "低延遲（120 ms）")),
     (bufferDefault, t("Standard (200 ms, default)", "標準（200 ms，預設）")),
     (500, t("Stable (500 ms)", "穩定（500 ms）"))]
}
/// 和 stereo.sh 的 <120-500> 同一條規則：只收純數字，其餘（含空檔、超出範圍）都用預設
func parseBuffer(_ s: String) -> Int {
    guard !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(s), bufferRange.contains(n) else { return bufferDefault }
    return n
}
/// 和 serve 的 `read_user buffer-ms | tr -d ' \n'` 讀法一樣（不跟隨 symlink、非阻塞、前 64 bytes），App 顯示的才會是服務實際用的值
func readBuffer() -> Int { parseBuffer(readGlowFile(bufferFile).filter { $0 != " " && $0 != "\n" }) }
/// Picker 的值：預設選項用它的毫秒數，其他數值是 0（自訂）
func bufferChoiceFor(_ ms: Int) -> Int { bufferPresets.contains { $0.ms == ms } ? ms : 0 }

func readSetting(_ url: URL) -> String {
    ((try? String(contentsOf: url, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}
/// 和 helper 的 read_user 一樣讀 glow 檔：不跟隨 symlink、非阻塞、只讀前 64 bytes；空白與換行由 parseGlow 去掉，其他字元（tab、CR）不去，所以兩邊對同一個檔判斷一致
func readGlowFile(_ url: URL = glowFile) -> String {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return "" }
    defer { close(fd) }
    var buf = [UInt8](repeating: 0, count: 64)
    let n = read(fd, &buf, 64)
    return n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : ""
}
@discardableResult
func writeSetting(_ url: URL, _ text: String) -> Bool {
    do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (text + "\n").write(to: url, atomically: true, encoding: .utf8)
        return true
    } catch {
        NSSound.beep()  // nothing changed on screen either, so the user can just try again
        return false
    }
}

/// Sound Glow colors. The names and colors must match GLOW_PRESETS in stereo.sh: the app only writes the name,
/// the service turns it into the colors, and the swatches here are just for display.
/// parseGlow below must accept exactly what glow_colors in stereo.sh accepts.
let glowPresets: [(name: String, en: String, zh: String, hex: [String])] = [
    ("warm", "Warm", "暖色", ["FF2D2D", "FF8C00", "FFD400"]),
    ("cool", "Cool", "冷色", ["1E40FF", "8A2BE2", "00B4FF"]),
    ("aurora", "Aurora", "極光", ["00C853", "00E5C0", "7CFC00"]),
    ("candy", "Candy", "糖果", ["FF4FA3", "B14CFF", "4CC9FF"]),
]
/// 規則同 stereo.sh 的 glow_colors：去掉空白與換行，preset 名稱要在表內，custom 是 1 到 3 個 #RRGGBB；其他一律當 off
func parseGlow(_ raw: String) -> String {
    let v = raw.filter { $0 != " " && $0 != "\n" }
    if v.hasPrefix("preset:"), glowPresets.contains(where: { "preset:" + $0.name == v }) { return v }
    if v.range(of: "^custom:#[0-9A-Fa-f]{6}(,#[0-9A-Fa-f]{6}){0,2}\\z", options: .regularExpression) != nil { return v }
    return "off"
}
extension Color {
    init(hex: String) {
        let v = UInt32(hex, radix: 16) ?? 0
        self.init(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return String(format: "%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}

/// 推薦配色：以第一個顏色為主，轉色相配出其他顏色。HomePod 看起來只取色相，所以靠色相拉開，不靠深淺
func hueShift(_ hex: String, _ deg: Double) -> String {
    let c = NSColor(Color(hex: hex)).usingColorSpace(.sRGB) ?? .white
    var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
    var nh = (h + CGFloat(deg / 360)).truncatingRemainder(dividingBy: 1)
    if nh < 0 { nh += 1 }
    // 白、灰、黑轉色相不會變，給它足夠的彩度和亮度才看得出差別
    return Color(nsColor: NSColor(hue: nh, saturation: max(s, 0.6), brightness: max(b, 0.6), alpha: 1)).hexString
}
let glowSuggestions: [(en: String, zh: String, degs: [Double])] = [
    ("Similar", "相近色", [30, -30]),
    ("Contrast", "互補色", [180]),
    ("Split", "分裂互補", [150, 210]),
    ("Triad", "三色平均", [120, 240]),
]
func suggestedColors(_ base: String, _ degs: [Double]) -> [String] { [base] + degs.map { hueShift(base, $0) } }

final class SettingsModel: ObservableObject {
    // The service reads both files when it (re)starts the stream and restarts on change
    @Published var left = readSetting(leftFile)  // a speaker id; the service falls back to the first of the pair
    @Published var playing: [String] = []  // speakers playing now (not the Mac), sorted by id
    @Published var switching = false  // outputs picked in the menu, the service isn't there yet
    @Published var names: [String: String] = [:]
    @Published var sync = Int(readSetting(syncFile)) ?? 0 {  // what the field shows
        didSet {
            if sync != max(-100, min(100, sync)) { sync = max(-100, min(100, sync)) }
            if sync != appliedSync, !aligning { syncStatus = "" }  // "Saved" or "Done" is about the old value
        }
    }
    @Published var appliedSync = Int(readSetting(syncFile)) ?? 0  // what's saved for the service
    @Published var appliedBuffer = readBuffer()  // what's saved for the service
    @Published var bufferChoice = bufferChoiceFor(readBuffer())  // 0 = Custom
    @Published var customBuffer = readBuffer()  // what the Custom field shows; not clamped, so a bad entry stays visible instead of turning into 120
    @Published var canAlign = false  // the Mac and at least one HomePod are playing
    @Published var aligning = false
    @Published var syncStatus = ""
    @Published var helper = "ok"  // "missing", "outdated", "stopped", "ok"
    @Published var helperBusy = false
    @Published var lang = langSetting { didSet { langSetting = lang; onLangChange() } }
    @Published var autoUpdateCheck = UserDefaults.standard.object(forKey: "checkUpdates") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoUpdateCheck, forKey: "checkUpdates") }
    }
    @Published var update = UpdateState.idle { didSet { onUpdateChange() } }
    @Published var foundTag: String? { didSet { onUpdateChange() } }  // newest release seen; stays while checking again
    var onUpdateChange: () -> Void = {}
    /// "off", "preset:<name>" or "custom:#RRGGBB"; the service reads it when playback starts and when it changes
    // Menu switches (UserDefaults): moving one HomePod of the pair moves the other; volume keys move every speaker
    @Published var linkPair = UserDefaults.standard.object(forKey: "linkPair") as? Bool ?? false {
        didSet { UserDefaults.standard.set(linkPair, forKey: "linkPair") }
    }
    @Published var keysControlAll = UserDefaults.standard.object(forKey: "keysControlAll") as? Bool ?? false {
        didSet { UserDefaults.standard.set(keysControlAll, forKey: "keysControlAll") }
    }
    @Published private(set) var eq = parseEq(readSetting(eqFile))
    /// What the preset menu shows: "b:<index>" a built-in, "u:<name>" one the user saved, "custom" the last hand-set values.
    /// Only `eq` goes to the service; the rest is the app's own bookkeeping in UserDefaults.
    @Published private(set) var eqSelection = UserDefaults.standard.string(forKey: "eqSelection") ?? ""
    @Published private(set) var userEqPresets: [EqPreset] = {
        guard let d = UserDefaults.standard.data(forKey: "eqUserPresets"),
              let list = try? JSONDecoder().decode([EqPreset].self, from: d) else { return [] }
        return list.filter { $0.gains.count == 5 }
    }()
    /// The hand-set values stay here while another preset plays, so picking Custom brings them back
    @Published private(set) var customEq = parseEq(UserDefaults.standard.string(forKey: "eqCustom") ?? "")

    /// A slider moved: whatever was picked, this is now Custom (a saved preset changes only when saved again)
    func setEq(_ band: Int, _ db: Int) {
        var g = eq
        g[band] = max(-12, min(12, db))
        guard writeEq(g) else { return }
        customEq = g
        UserDefaults.standard.set(g.map(String.init).joined(separator: " "), forKey: "eqCustom")
        selectEq("custom", apply: false)
    }
    @discardableResult
    private func writeEq(_ g: [Int]) -> Bool {
        guard g != eq else { return true }
        if writeSetting(eqFile, g.map(String.init).joined(separator: " ")) { eq = g; return true }
        return false
    }
    func eqGains(_ tag: String) -> [Int]? {
        if tag == "custom" { return customEq }
        if tag.hasPrefix("b:"), let i = Int(tag.dropFirst(2)), eqPresets.indices.contains(i) { return eqPresets[i].gains }
        if tag.hasPrefix("u:") { return userEqPresets.first { "u:" + $0.name == tag }?.gains }
        return nil
    }
    func selectEq(_ tag: String, apply: Bool = true) {
        guard let g = eqGains(tag) else { return }
        if apply, !writeEq(g) { return }
        eqSelection = tag
        UserDefaults.standard.set(tag, forKey: "eqSelection")
    }
    /// Same name again overwrites that preset
    func saveEqPreset(_ rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let i = userEqPresets.firstIndex(where: { $0.name == name }) { userEqPresets[i].gains = eq }
        else { userEqPresets.append(EqPreset(name: name, gains: eq)) }
        storeUserPresets()
        selectEq("u:" + name, apply: false)
    }
    func deleteEqPreset(_ name: String) {
        userEqPresets.removeAll { $0.name == name }
        storeUserPresets()
        if eqSelection == "u:" + name {  // the sound doesn't change; it just has no name any more
            customEq = eq
            UserDefaults.standard.set(eq.map(String.init).joined(separator: " "), forKey: "eqCustom")
            selectEq("custom", apply: false)
        }
    }
    private func storeUserPresets() {
        if let d = try? JSONEncoder().encode(userEqPresets) { UserDefaults.standard.set(d, forKey: "eqUserPresets") }
    }
    /// First run, or the picked preset is gone: name what's playing now
    private func settleEqSelection() {
        if eqGains(eqSelection) == eq { return }
        if let i = eqPresets.firstIndex(where: { $0.gains == eq }) { selectEq("b:\(i)", apply: false); return }
        customEq = eq
        UserDefaults.standard.set(eq.map(String.init).joined(separator: " "), forKey: "eqCustom")
        selectEq("custom", apply: false)
    }
    @Published private(set) var glow = parseGlow(readGlowFile())
    @Published private(set) var idleMinutes = readIdle()
    func setIdle(_ m: Int) { if writeSetting(idleFile, String(m)) { idleMinutes = m } }
    /// Saves first and updates the UI only if that worked, so a failed write leaves the old state and picking again retries
    func setGlow(_ v: String) {
        if writeSetting(glowFile, v) { glow = v; if v.hasPrefix("custom:#") { lastCustom = v } }
    }
    /// 切去預設色再切回來時，自訂色要還在
    private(set) var lastCustom: String?
    /// 設定視窗每次出現都重讀，外部改了檔（例如手動編輯）才會反映出來
    func reloadBuffer() { appliedBuffer = readBuffer(); bufferChoice = bufferChoiceFor(appliedBuffer); customBuffer = appliedBuffer }
    func reloadGlow() {
        idleMinutes = readIdle()
        glow = parseGlow(readGlowFile())
        if glow.hasPrefix("custom:#") { lastCustom = glow }
    }
    init() {
        if glow.hasPrefix("custom:#") { lastCustom = glow }
        settleEqSelection()
    }
    private var glowBeforeOff = "preset:warm"
    var glowOn: Bool { glow != "off" }
    func setGlowOn(_ on: Bool) {
        if on { setGlow(glowBeforeOff) } else if glowOn { glowBeforeOff = glow; setGlow("off") }
    }
    /// 自訂的 1 到 3 個顏色（RRGGBB，不含 #）；還沒自訂過是空的
    var customColors: [String] {
        guard let c = lastCustom else { return [] }
        return c.dropFirst(7).split(separator: ",").map { String($0.dropFirst()) }
    }
    func setCustomColors(_ hex: [String]) {
        let list = Array(hex.prefix(3))
        guard !list.isEmpty else { return }
        setGlow("custom:" + list.map { "#" + $0 }.joined(separator: ","))
    }
    func setCustomColor(_ i: Int, _ hex: String) {
        var list = customColors.isEmpty ? ["FFFFFF"] : customColors
        if list.indices.contains(i) { list[i] = hex } else if list.count < 3 { list.append(hex) }
        setCustomColors(list)
    }
    var onLangChange: () -> Void = {}
    var pair: [String] { playing.count == 2 ? playing : [] }
    var pairReady: Bool { pair.count == 2 && !switching }
    var leftID: String { pair.contains(left) ? left : pair.first ?? "" }
    var rightID: String { pair.first { $0 != leftID } ?? "" }
    func name(_ id: String) -> String { names[id] ?? id }

    func swap() {
        let r = rightID
        if !r.isEmpty, writeSetting(leftFile, r) { left = r }
    }
    func applySync() {
        if writeSetting(syncFile, String(sync)) {
            appliedSync = sync
            syncStatus = t("Saved. The speakers reconnect for a few seconds.", "已儲存，喇叭會重新連線幾秒。")
        }
    }
    func revertSync() { sync = appliedSync }
    /// A preset writes at once; Custom only reveals the field. A failed write keeps the old choice
    func chooseBuffer(_ c: Int) {
        if c == 0 { bufferChoice = 0; customBuffer = appliedBuffer } else if writeSetting(bufferFile, String(c)) { appliedBuffer = c; bufferChoice = c }
    }
    func applyBuffer() {
        guard bufferRange.contains(customBuffer), customBuffer != appliedBuffer else { return }  // 同值也寫檔會讓服務重啟串流
        if writeSetting(bufferFile, String(customBuffer)) { appliedBuffer = customBuffer; bufferChoice = bufferChoiceFor(customBuffer) }
    }
    func revertBuffer() { customBuffer = appliedBuffer }
}

/// Plays a soft chime on the left channel, then a higher one on the right, through the normal system
/// output, so it takes the same path as everything else and comes out of whichever HomePod has that channel.
final class ChannelTest {
    private var players: [AVAudioPlayer] = []

    /// A small bell: two notes a third apart, a few milliseconds of fade-in, a gentle decay,
    /// and a quiet octave partial for warmth. Mono 16-bit WAV in memory.
    static func chime(_ notes: [Double], fs: Double = 44100, seconds: Double = 1.2) -> Data {
        let n = Int(fs * seconds)
        var pcm = [Int16](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / fs
            var x = 0.0
            for (k, f) in notes.enumerated() {
                let start = Double(k) * 0.07  // the upper note rolls in just after the lower one
                guard t >= start else { continue }
                let u = t - start
                let env = min(1, u / 0.005) * exp(-u / 0.32)
                x += env * (sin(2 * .pi * f * u) + 0.22 * sin(4 * .pi * f * u) * exp(-u / 0.12))
            }
            pcm[i] = Int16(max(-1, min(1, x * 0.22)) * 32767)
        }
        return wav(pcm, fs: fs)
    }

    static func wav(_ pcm: [Int16], fs: Double) -> Data {
        let n = pcm.count
        var d = Data()
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + n * 2).littleEndian)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16).littleEndian)
        put(UInt16(1).littleEndian); put(UInt16(1).littleEndian)
        put(UInt32(fs).littleEndian); put(UInt32(fs * 2).littleEndian)
        put(UInt16(2).littleEndian); put(UInt16(16).littleEndian)
        d.append(contentsOf: Array("data".utf8)); put(UInt32(n * 2).littleEndian)
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    /// One channel: left is A4 + C#5, right a third higher (E5 + G#5), so the two sides also sound different.
    func play(right: Bool) {
        guard let p = try? AVAudioPlayer(data: Self.chime(right ? [659.26, 830.61] : [440.0, 554.37])) else { NSSound.beep(); return }
        p.pan = right ? 1 : -1
        players = [p]
        p.play()
    }
}

/// The two Settings panes. Audio is what people come for; General holds the rarely touched upkeep.
struct AudioPane: View {
    @ObservedObject var model: SettingsModel
    let playChannel: (_ right: Bool) -> Void
    let autoAlign: () -> Void
    let installHelper: () -> Void
    let openMenu: () -> Void

    var body: some View {
        let _ = model.lang  // t() reads the global language; this makes the view redraw when it changes
        Form {
            if model.helper != "ok" {
                Section { HelperProblem(model: model, install: installHelper) }
            }
            Section {
                if model.pair.count == 2 {
                    pairDiagram
                } else {
                    LabeledContent {
                        Button(t("Show Speakers", "打開喇叭選單"), action: openMenu)
                    } label: {
                        Text(model.switching ? t("Switching speakers…", "正在切換喇叭…")
                             : model.playing.count == 1
                             ? t("Playing on \(model.name(model.playing[0])) only", "目前只播 \(model.name(model.playing[0]))")
                             : t("No speakers selected", "還沒選喇叭"))
                        Text(t("Select two speakers to play left and right.", "勾選兩台喇叭，就能分左右聲道。"))
                    }
                }
            } header: {
                Text(t("Stereo Pair", "左右聲道"))
            } footer: {
                if model.pair.count == 2 {
                    Text(model.switching ? t("The speakers are reconnecting.", "喇叭重新連線中。")
                         : t("Click a speaker to hear a chime from it. If it comes from the wrong side, swap them; the speakers reconnect for a few seconds.",
                             "點喇叭會從它那一邊響一聲。方向不對就按中間交換，喇叭會重新連線幾秒。"))
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                LabeledContent(t("Offset", "時間差")) {
                    HStack(spacing: 4) {
                        TextField(t("Offset", "時間差"), value: $model.sync, format: .number)
                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 52)
                        Text("ms").foregroundStyle(.secondary)
                        Stepper(t("Offset", "時間差"), value: $model.sync, in: -100...100).labelsHidden()
                    }
                    .disabled(model.aligning)  // auto-align writes this value when it finishes
                }
                if model.sync != model.appliedSync {
                    LabeledContent {
                        HStack {
                            Button(t("Revert", "還原"), action: model.revertSync)
                            Button(t("Apply", "套用")) {
                                // a click doesn't take focus, so the field may still hold typed text: commit it first
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                DispatchQueue.main.async { model.applySync() }
                            }
                            .keyboardShortcut(.defaultAction)
                        }
                        .disabled(model.aligning)  // a write now would restart the stream mid-measurement
                    } label: {
                        Text(t("Not applied", "尚未套用"))
                        Text(t("The speakers reconnect for a few seconds.", "套用時喇叭會重新連線幾秒。"))
                    }
                }
                LabeledContent {
                    Button(t("Align Automatically…", "自動對齊…"), action: autoAlign)
                        .disabled(!model.canAlign || model.aligning)
                } label: {
                    Text(t("Hear an echo?", "聽到回音？"))
                    Text(model.canAlign || model.aligning
                         ? t("Uses the microphone for about a minute. Keep the room quiet.", "會用麥克風錄約一分鐘，請保持安靜。")
                         : t("Select This Mac and a HomePod to use it.", "要同時勾選這台 Mac 和一台 HomePod 才能用。"))
                }
                if !model.syncStatus.isEmpty {
                    HStack(spacing: 6) {
                        if model.aligning { ProgressView().controlSize(.small) }
                        Text(model.syncStatus).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(t("This Mac's Speakers", "這台 Mac 的喇叭"))
            } footer: {
                Text(model.sync == 0 ? t("The Mac plays together with the HomePods.", "Mac 和 HomePod 同時播。")
                     : model.sync < 0 ? t("The Mac plays \(-model.sync) ms earlier than the HomePods.", "Mac 比 HomePod 早 \(-model.sync) ms 播。")
                     : t("The Mac plays \(model.sync) ms later than the HomePods.", "Mac 比 HomePod 晚 \(model.sync) ms 播。"))
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker(t("Preset", "檔位"), selection: Binding(get: { model.bufferChoice }, set: model.chooseBuffer)) {
                    ForEach(bufferPresets, id: \.ms) { Text($0.label).tag($0.ms) }
                    Text(t("Custom", "自訂")).tag(0)
                }
                .disabled(model.aligning)  // 選預設檔會立刻寫檔、重啟串流，量測中不能動
                if model.bufferChoice == 0 {
                    LabeledContent(t("Custom value", "自訂值")) {
                        HStack(spacing: 4) {
                            TextField(t("Custom value", "自訂值"), value: $model.customBuffer, format: .number)
                                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 52)
                            Text("ms").foregroundStyle(.secondary)
                            Stepper(t("Custom value", "自訂值"), value: $model.customBuffer, in: bufferRange).labelsHidden()
                        }
                    }
                    if model.customBuffer != model.appliedBuffer {
                        LabeledContent {
                            HStack {
                                Button(t("Revert", "還原"), action: model.revertBuffer)
                                Button(t("Apply", "套用")) {
                                    NSApp.keyWindow?.makeFirstResponder(nil)  // commit typed text first, as for the offset
                                    DispatchQueue.main.async { model.applyBuffer() }
                                }
                                .keyboardShortcut(.defaultAction)
                            }
                            .disabled(model.aligning || !bufferRange.contains(model.customBuffer))  // a write now would restart the stream mid-measurement
                        } label: {
                            Text(bufferRange.contains(model.customBuffer) ? t("Not applied", "尚未套用")
                                 : t("Enter 120–500 ms", "請輸入 120–500 ms"))
                        }
                    }
                }
            } header: {
                Text(t("Buffer", "緩衝"))
            } footer: {
                Text(t("A larger buffer can reduce audio dropouts but increases latency. If you hear dropouts, increase the buffer. The speakers reconnect for a few seconds when it changes.",
                       "較大的緩衝可降低斷音機率，但會增加延遲。若出現斷音，請增加緩衝。變更時喇叭會重新連線幾秒。"))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Like the Home app's stereo pair screen: the left speaker on the left, the right one on the right.
    private var pairDiagram: some View {
        HStack(spacing: 20) {
            speaker(model.leftID, right: false)
            Button(action: model.swap) {
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 14, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(.quaternary))
            }
            .buttonStyle(.plain)
            .help(t("Swap Left and Right", "交換左右"))
            .accessibilityLabel(t("Swap Left and Right", "交換左右"))
            speaker(model.rightID, right: true)
        }
        .disabled(!model.pairReady)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func speaker(_ id: String, right: Bool) -> some View {
        Button { playChannel(right) } label: {
            VStack(spacing: 6) {
                Image(systemName: "homepodmini.fill").font(.system(size: 26))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(Color.accentColor.opacity(0.12)))
                Text(model.name(id)).lineLimit(1).truncationMode(.middle)
                Text(right ? t("Right", "右") : t("Left", "左")).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 130)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(t("Play a chime on this side", "在這一邊響一聲"))
        .accessibilityLabel((right ? t("Right: ", "右聲道：") : t("Left: ", "左聲道：")) + model.name(id))
        .accessibilityHint(t("Plays a chime", "播放測試音"))
    }
}

/// 光暈控制的是燈不是聲音，所以自成一頁。
struct GlowPane: View {
    @ObservedObject var model: SettingsModel
    @State private var colorBridge = ColorPanelBridge()

    var body: some View {
        let _ = model.lang
        Form {
            Section {
                Toggle(isOn: Binding(get: { model.glowOn }, set: { if !$0 { closeColorPanel() }; model.setGlowOn($0) })) {
                    Text(t("Light up the HomePods", "讓 HomePod 亮光暈"))
                    Text(t("Colors the light on top while streaming.", "串流時讓頂端的燈亮出顏色。"))
                }
                if model.glowOn {
                    glowChoices
                }
            } header: {
                Text(t("Sound Glow", "聲波光暈"))
            } footer: {
                Text(t("Needs HomePod software 27.2 and Sound Glow turned on in the Home app. A new color shows after a few seconds; turning it off while playing reconnects once (sound pauses for a few seconds).",
                       "需要 HomePod 軟體 27.2，並在「家庭」App 開啟聲波光暈。換顏色要等幾秒才會變；播放中關掉會自動重新連線一次，聲音中斷約 3–5 秒。"))
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker(t("Disconnect after", "安靜多久就斷開"), selection: Binding(get: { model.idleMinutes }, set: model.setIdle)) {
                    Text(t("Never", "不斷開")).tag(0)
                    ForEach([1, 5, 15, 30, 60], id: \.self) { m in
                        Text(m == idleDefault ? t("\(m) min (default)", "\(m) 分鐘（預設）") : t("\(m) min", "\(m) 分鐘")).tag(m)
                    }
                    if ![0, 1, 5, 15, 30, 60].contains(model.idleMinutes) {
                        Text(t("\(model.idleMinutes) min", "\(model.idleMinutes) 分鐘")).tag(model.idleMinutes)
                    }
                }
            } header: {
                Text(t("When Nothing Is Playing", "沒有聲音時"))
            } footer: {
                Text(t("While the Mac is silent the HomePods still get a stream, so their light stays on. After this long the speakers disconnect and the light goes out; they reconnect by themselves when sound starts. The first few seconds play on this Mac meanwhile.",
                       "Mac 沒出聲時 DualPod 仍在送訊號，HomePod 的燈會一直亮。安靜超過這段時間就先斷開喇叭、燈會熄；一有聲音會自己連回來，連線那幾秒先從這台 Mac 出聲。"))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.reloadGlow() }
    }

    private var glowChoices: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(glowPresets, id: \.name) { p in
                    glowItem(label: t(p.en, p.zh), selected: model.glow == "preset:" + p.name) {
                        HStack(spacing: 0) { ForEach(p.hex, id: \.self) { Color(hex: $0) } }
                    } action: { closeColorPanel(); model.setGlow("preset:" + p.name) }
                }
                customItem
            }
            .frame(maxWidth: .infinity)
            if model.glow.hasPrefix("custom:#") { customEditor }
        }
        .padding(.vertical, 4)
    }

    /// 第五顆色票：沒自訂過是彩虹＋加號，自訂過就顯示自己的 1 到 3 色。
    /// 不用 ColorPicker：它是固定的膠囊按鈕，放不進圓形色票。
    private var customItem: some View {
        let selected = model.glow.hasPrefix("custom:#")
        let colors = model.customColors
        return glowItem(label: t("Custom", "自訂"), selected: selected) {
            if colors.isEmpty {
                AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)
                    .overlay(Image(systemName: "plus").font(.system(size: 16, weight: .bold)).foregroundStyle(.white).shadow(radius: 2))
            } else {
                HStack(spacing: 0) { ForEach(Array(colors.enumerated()), id: \.offset) { Color(hex: $0.element) } }
            }
        } action: {
            if let c = model.lastCustom, !selected { model.setGlow(c) }
            else if !selected { model.setCustomColors(["FFFFFF"]); openColorPanel(0) }
            else { openColorPanel(0) }
        }
        .help(selected ? t("Click to change the first color", "點一下改第一個顏色") : t("Pick your own colors", "自己選顏色"))
    }

    /// 選了自訂才出現：逐色修改、加減顏色、套用推薦配色（套用後每色仍可再改）
    private var customEditor: some View {
        let colors = model.customColors
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(t("Colors", "顏色")).frame(width: 64, alignment: .leading)
                ForEach(Array(colors.enumerated()), id: \.offset) { i, hex in
                    Color(hex: hex).frame(width: 30, height: 30).clipShape(Circle())
                        .overlay(Circle().strokeBorder(editIndex == i && colorPanelOpen ? Color.accentColor : Color.primary.opacity(0.15),
                                                       lineWidth: editIndex == i && colorPanelOpen ? 3 : 1))
                        .overlay(alignment: .topTrailing) {
                            if colors.count > 1 {
                                Button { remove(i) } label: {
                                    Image(systemName: "xmark.circle.fill").font(.system(size: 13))
                                        .symbolRenderingMode(.palette).foregroundStyle(.white, .gray)
                                }
                                .buttonStyle(.plain).offset(x: 5, y: -5)
                                .help(t("Remove this color", "移除這個顏色"))
                            }
                        }
                        .contentShape(Circle())
                        .onTapGesture { openColorPanel(i) }
                        .help(t("Click to change", "點一下改顏色"))
                        .accessibilityLabel(t("Color \(i + 1)", "第 \(i + 1) 色"))
                }
                if colors.count < 3 {
                    Button {
                        let base = colors.first ?? "FFFFFF"
                        model.setCustomColor(colors.count, hueShift(base, colors.count == 1 ? 30 : -30))
                    } label: {
                        Image(systemName: "plus").frame(width: 30, height: 30)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3])))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(t("Add a color (up to 3)", "加一個顏色（最多 3 個）"))
                }
            }
            HStack(alignment: .top, spacing: 10) {
                Text(t("Suggested", "推薦配色")).frame(width: 64, alignment: .leading).padding(.top, 4)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        ForEach(glowSuggestions, id: \.zh) { g in
                            let set = suggestedColors(colors.first ?? "FFFFFF", g.degs)
                            Button { model.setCustomColors(set); syncPanel() } label: {
                                VStack(spacing: 3) {
                                    HStack(spacing: 0) { ForEach(Array(set.enumerated()), id: \.offset) { Color(hex: $0.element) } }
                                        .frame(width: 56, height: 18).clipShape(Capsule())
                                        .overlay(Capsule().strokeBorder(set == colors ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: set == colors ? 2 : 1))
                                    Text(t(g.en, g.zh)).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text(t("Based on the first color. You can still change each color after.", "依第一個顏色配出其他色，套用後每色仍可再改。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    @State private var editIndex = 0
    @State private var colorPanelOpen = false

    private func remove(_ i: Int) {
        var list = model.customColors
        guard list.count > 1, list.indices.contains(i) else { return }
        list.remove(at: i)
        model.setCustomColors(list)
        if editIndex >= list.count { editIndex = list.count - 1 }
        syncPanel()
    }

    /// 換了配色後，開著的調色盤要跟著顯示目前在改的那一色
    private func syncPanel() {
        guard colorPanelOpen, NSColorPanel.shared.isVisible else { colorPanelOpen = false; return }
        let colors = model.customColors
        if editIndex >= colors.count { editIndex = max(0, colors.count - 1) }
        if colors.indices.contains(editIndex) { setPanelColor(colors[editIndex]) }
    }

    /// 程式設定面板顏色時會觸發 action，先拔掉回呼避免寫回
    private func setPanelColor(_ hex: String) {
        let panel = NSColorPanel.shared
        let cb = colorBridge.onChange
        colorBridge.onChange = { _ in }
        panel.color = NSColor(Color(hex: hex))
        colorBridge.onChange = cb
    }

    private func closeColorPanel() {
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.orderOut(nil)
        colorPanelOpen = false
    }

    private func openColorPanel(_ i: Int) {
        // 面板的回呼只在選了自訂時才寫檔，所以先選起來；寫入失敗就不開
        if !model.glow.hasPrefix("custom:#") {
            model.setCustomColors(model.customColors.isEmpty ? ["FFFFFF"] : model.customColors)
            guard model.glow.hasPrefix("custom:#") else { return }
        }
        let colors = model.customColors
        guard colors.indices.contains(i) else { return }
        editIndex = i
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.setTarget(nil)
        setPanelColor(colors[i])
        colorBridge.onChange = { c in
            guard model.glow.hasPrefix("custom:#") else { return }
            model.setCustomColor(editIndex, Color(nsColor: c).hexString)
        }
        panel.setTarget(colorBridge)
        panel.setAction(#selector(ColorPanelBridge.changed(_:)))
        panel.orderFront(nil)
        colorPanelOpen = true
    }

    private func glowItem<Swatch: View>(label: String, selected: Bool, @ViewBuilder swatch: () -> Swatch, action: @escaping () -> Void) -> some View {
        VStack(spacing: 6) {
            swatch().frame(width: 44, height: 44).clipShape(Circle())
                .overlay(Circle().strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 3 : 1))
                .contentShape(Circle())
                .onTapGesture(perform: action)
            Text(label).font(.caption).foregroundStyle(selected ? .primary : .secondary)
        }
        .frame(width: 70)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// NSColorPanel 只認 target/action，這裡把它轉成閉包。
final class ColorPanelBridge: NSObject {
    var onChange: (NSColor) -> Void = { _ in }
    @objc func changed(_ p: NSColorPanel) { onChange(p.color) }
}

/// Shown on the Audio pane too: nothing plays until the helper is fixed, so it can't hide on the other pane.
struct HelperProblem: View {
    @ObservedObject var model: SettingsModel
    let install: () -> Void
    var body: some View {
        LabeledContent {
            Button(model.helper == "missing" ? t("Install…", "安裝…")
                   : model.helper == "outdated" ? t("Update…", "更新…") : t("Reinstall…", "重新安裝…"), action: install)
                .disabled(model.helperBusy)
        } label: {
            Label(model.helper == "missing" ? t("Background helper isn't installed", "背景服務還沒安裝")
                  : model.helper == "outdated" ? t("Background helper update available", "背景服務有新版本")
                  : t("Background helper stopped", "背景服務停止了"),
                  systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
            Text(model.helper == "outdated"
                 ? t("It may still play. Update to get this version's fixes. Needs your administrator password.", "可能還能播放，更新後才有這一版的修正。需要管理員密碼。")
                 : t("Speakers can't play until it's fixed. Needs your administrator password.", "修好之前喇叭不會出聲，需要管理員密碼。"))
        }
    }
}

struct GeneralPane: View {
    @ObservedObject var model: SettingsModel
    let openLogs: () -> Void
    let copyDiagnostics: () -> Void
    let checkUpdate: () -> Void
    let openUpdate: () -> Void
    let installHelper: () -> Void
    let uninstallHelper: () -> Void
    @State private var showDetails = false

    private var updateStatus: String {
        switch model.update {
        case .idle: return ""
        case .checking: return t("Checking…", "檢查中…")
        case .upToDate: return t("You have the latest version.", "已經是最新版。")
        case .failed: return t("Couldn't check. Try again later.", "無法檢查，請稍後再試。")
        case .available(let tag): return t("Version \(tag.hasPrefix("v") ? String(tag.dropFirst()) : tag) is available.",
                                           "有新版本 \(tag.hasPrefix("v") ? String(tag.dropFirst()) : tag)。")
        }
    }

    var body: some View {
        let _ = model.lang
        Form {
            Section {
                Picker(t("Language", "語言"), selection: $model.lang) {
                    Text(t("Follow System", "跟隨系統")).tag(Lang.system)
                    Text("English").tag(Lang.en)
                    Text("中文").tag(Lang.zh)
                }
            }
            Section {
                if model.helper == "ok" {
                    LabeledContent {
                        Menu(t("Manage", "管理")) {
                            Button(t("Reinstall…", "重新安裝…"), action: installHelper)
                            Button(t("Remove…", "移除…"), role: .destructive, action: uninstallHelper)
                        }
                        .fixedSize()
                        .disabled(model.helperBusy)
                    } label: {
                        Text(t("Background helper", "背景服務"))
                        Text(t("Running", "執行中"))
                    }
                } else {
                    HelperProblem(model: model, install: installHelper)
                    if model.helper != "missing" {
                        LabeledContent(t("Remove the helper", "移除背景服務")) {
                            Button(t("Remove…", "移除…"), action: uninstallHelper).disabled(model.helperBusy)
                        }
                    }
                }
            } footer: {
                Text(t("It streams the Mac's sound to the speakers. Installing, updating, and removing it need your administrator password.",
                       "負責把 Mac 的聲音送到喇叭。安裝、更新、移除都要輸入管理員密碼。"))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(t("Check for updates automatically", "自動檢查更新"), isOn: $model.autoUpdateCheck)
                LabeledContent {
                    HStack {
                        if model.foundTag != nil {
                            Button(t("Open Download Page", "打開下載頁"), action: openUpdate)
                        }
                        Button(t("Check Now", "立即檢查"), action: checkUpdate).disabled(model.update == .checking)
                    }
                } label: {
                    Text(t("Version ", "版本 ") + appVersion)
                    if !updateStatus.isEmpty { Text(updateStatus) }
                }
            } header: {
                Text(t("Updates", "更新"))
            } footer: {
                Text(t("DualPod only asks GitHub for the latest version number. It doesn't download or install anything.",
                       "只會向 GitHub 查最新的版本號，不會自動下載或安裝。"))
                    .foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button(t("Open Log Folder", "打開 log 資料夾"), action: openLogs)
                    Button(t("Copy Diagnostics", "複製診斷資訊"), action: copyDiagnostics)
                }
                DisclosureGroup(t("What's in the diagnostics", "診斷資訊包含什麼"), isExpanded: $showDetails) {
                    Text(t("Plain text for reporting a problem: recent sessions and events. IP addresses, device IDs, .local host names, your home folder, and the names of speakers found now are replaced by placeholders. Check it once more before sending.",
                           "回報問題用的純文字：最近幾段播放與事件。IP、裝置 ID、.local 結尾的主機名稱、你的家目錄、目前找到的喇叭名稱會換成代號，送出前請自己再看一次。"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text(t("Troubleshooting", "疑難排解"))
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
