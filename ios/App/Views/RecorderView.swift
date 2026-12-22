import NavCore
import SwiftUI

/// "left" in blue and "right" in orange, as on the listening page, so the side is never missed.
func sideColored(_ text: String) -> AttributedString {
    var s = AttributedString(text)
    for (word, color) in [("left", Color.blue), ("right", Color.orange)] {
        var from = s.startIndex
        while let r = s[from...].range(of: word, options: .caseInsensitive) {
            s[r].foregroundColor = color
            s[r].font = .body.bold()
            from = r.upperBound
        }
    }
    return s
}

private func group(_ key: String) -> String {
    switch key.split(separator: ".").first {
    case "man": return "Directions"
    case "dist": return "Distances"
    case "sys": return "System lines"
    case "conn": return "Connecting words"
    case "letter": return "Letters"
    default: return "Numbers"
    }
}

struct RecorderView: View {
    let store: VoicePackStore
    @State private var confirmDelete = false
    private var rec: VoiceRecorder { store.recorder }

    var body: some View {
        List {
            Section {
                ProgressView(value: Double(rec.progress.recordedCount), total: Double(RecordingProgress.order.count)) {
                    Text("\(rec.progress.recordedCount) of \(RecordingProgress.order.count) recorded")
                }
                roomRow
                if let next = rec.progress.nextKey {
                    NavigationLink("\(rec.progress.recordedCount == 0 ? "Start" : "Continue") recording", value: SettingsPage.take(next))
                        .disabled(rec.room == nil || rec.room?.verdict == .noisy)
                }
                if rec.micDenied { Text("Microphone access is off. Turn it on in the Settings app under Freeman Nav.").foregroundStyle(.red).font(.footnote) }
            } footer: {
                Text("Hold the phone about a foot away, in a quiet room, and speak at an even pace. Progress is saved after every phrase. Recordings stay on this phone and aren't backed up.")
            }

            Section("Finish") {
                NavigationLink("Check left and right", value: SettingsPage.sideCheck)
                    .disabled(!rec.progress.isComplete)
                Toggle("Speed up 12% (pitch kept)", isOn: Binding(get: { rec.progress.speedUp }, set: { rec.setSpeedUp($0) }))
                if case .building(let done) = rec.state {
                    ProgressView(value: done) { Text("Building…") }
                } else {
                    Button("Build and use my voice") { Task { await rec.build(into: store) } }
                        .buttonStyle(.primary)
                        .disabled(!rec.blockers.isEmpty || rec.state != .idle)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                ForEach(rec.blockers.prefix(5), id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                if rec.blockers.count > 5 { Text("… and \(rec.blockers.count - 5) more").font(.footnote).foregroundStyle(.secondary) }
                if rec.hasExport {
                    ShareLink(item: rec.exportURL) { Label("Export my voice pack", systemImage: "square.and.arrow.up") }
                }
                if let m = rec.message { Text(m).font(.footnote) }
            }

            ForEach(["Directions", "Distances", "System lines", "Connecting words", "Letters", "Numbers"], id: \.self) { g in
                Section(g) {
                    ForEach(RecordingProgress.order.filter { group($0.key) == g }, id: \.key) { t in
                        NavigationLink(value: SettingsPage.take(t.key)) {
                            HStack {
                                Text(sideColored(t.text))
                                Spacer()
                                if let take = rec.take(t.key) {
                                    Image(systemName: take.warnings.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundStyle(take.warnings.isEmpty ? Theme.signGreen : .orange)
                                }
                            }
                        }
                        .disabled(rec.room == nil)
                    }
                }
            }

            Section {
                Button("Delete all recordings", role: .destructive) { confirmDelete = true }
                    .disabled(rec.progress.takes.isEmpty)
            }
        }
        .navigationTitle("Record a Voice Pack")
        .confirmationDialog("Delete all \(rec.progress.recordedCount) recordings?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { rec.deleteAll() }
        } message: { Text("The voice pack you're using now stays.") }
    }

    @ViewBuilder private var roomRow: some View {
        if rec.state == .checkingRoom {
            HStack { Text("Listening to the room… stay quiet"); Spacer(); ProgressView() }
        } else if let room = rec.room {
            VStack(alignment: .leading, spacing: 4) {
                switch room.verdict {
                case .quiet: Label("The room is quiet.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .acceptable: Label("Some background noise. It will work, but a quieter room is better.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                case .noisy: Label("Too noisy to record. Turn off fans, music and the TV, or find a quieter room.", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                }
                Text(String(format: "Background: %.0f dBFS", room.noiseFloorDB)).font(.caption).foregroundStyle(.secondary)
                Button("Check again") { Task { await rec.checkRoom() } }.buttonStyle(.borderless)
            }
        } else {
            Button("Check the room (3 seconds of quiet)") { Task { await rec.checkRoom() } }
        }
    }
}

/// One phrase: record, play back, re-record, move on.
struct TakeView: View {
    let rec: VoiceRecorder
    @State var key: String

    private var index: Int { RecordingProgress.order.firstIndex { $0.key == key } ?? 0 }
    private var token: PhraseToken { RecordingProgress.order[index] }
    private var isRecording: Bool { rec.state == .recording(key) }

    var body: some View {
        VStack(spacing: Theme.Space.xl) {
            VStack(spacing: Theme.Space.s) {
                Text("\(group(key)) · \(index + 1) of \(RecordingProgress.order.count)")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                ProgressView(value: Double(index + 1), total: Double(RecordingProgress.order.count)).tint(Theme.signGreen)
            }
            Text(sideColored(token.text))
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: 140)
                .padding(Theme.Space.l)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .accessibilityLabel("Say: \(token.text)")

            Button {
                Task { if isRecording { await rec.stopRecording() } else { await rec.startRecording(key) } }
            } label: {
                ZStack {
                    Circle().stroke(Color.red.opacity(0.35), lineWidth: 5).frame(width: 96, height: 96)
                    RoundedRectangle(cornerRadius: isRecording ? 10 : 40, style: .continuous)
                        .fill(Color.red)
                        .frame(width: isRecording ? 40 : 80, height: isRecording ? 40 : 80)
                        .animation(.snappy(duration: 0.25), value: isRecording)
                }
                .frame(width: 104, height: 104)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!(rec.state == .idle || isRecording))
            .accessibilityLabel(isRecording ? "Stop recording" : (rec.take(key) == nil ? "Record" : "Record again"))

            Text(isRecording ? "Recording… tap to stop" : rec.state == .analyzing ? "Checking the take…" : rec.take(key) == nil ? "Tap to record" : "Recorded. Tap to record again.")
                .font(.subheadline).foregroundStyle(.secondary)

            if let take = rec.take(key) {
                Button(rec.state == .playing ? "Stop" : String(format: "Play back (%.1f s)", take.seconds)) {
                    rec.state == .playing ? rec.stopPlaying() : rec.play(key)
                }
                .buttonStyle(.secondary(Theme.signGreen))
                .disabled(!(rec.state == .idle || rec.state == .playing))
            }

            VStack(alignment: .leading, spacing: Theme.Space.s) {
                ForEach(rec.lastWarnings[key] ?? rec.take(key)?.warnings ?? [], id: \.self) { w in
                    Label(w.message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                }
                if case .wrongSide(let heard)? = rec.take(key)?.sideCheck {
                    Label("Speech recognition heard “\(heard)”. Record it again.", systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.callout)
                }
                if let m = rec.message { Text(m).font(.footnote) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)
            HStack {
                Button { move(-1) } label: { Label("Previous", systemImage: "chevron.left") }.disabled(index == 0)
                Spacer()
                Button { move(1) } label: { Label("Next", systemImage: "chevron.right").labelStyle(TrailingIcon()) }
                    .disabled(index + 1 >= RecordingProgress.order.count)
            }
            .buttonStyle(.secondary)
            .disabled(rec.state != .idle)
        }
        .padding(Theme.Space.l)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { rec.stopPlaying() }
    }

    private func move(_ by: Int) {
        rec.stopPlaying()
        key = RecordingProgress.order[index + by].key
    }
}

/// Before the pack can be used: hear every left, right, keep and exit phrase and confirm it.
struct SideCheckView: View {
    let rec: VoiceRecorder

    var body: some View {
        List {
            Section {
                ForEach(RecordingProgress.sideKeys, id: \.self) { key in
                    let text = RecordingProgress.order.first { $0.key == key }?.text ?? key
                    if let take = rec.take(key) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(sideColored(text)).font(.headline)
                                Spacer()
                                if take.confirmed { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            }
                            recognition(take.sideCheck)
                            HStack {
                                Button("Play") { rec.play(key) }.disabled(rec.state != .idle)
                                Spacer()
                                Button("Wrong", role: .destructive) { rec.reject(key) }
                                Button("Correct") { rec.confirm(key) }
                                    .disabled(take.confirmed || isWrongSide(take.sideCheck))
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Text(sideColored(text) + AttributedString(": record it again")).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Play each one and tap Correct only if it says exactly the words shown, with the right side. Wrong deletes the take so you can record it again.")
            }
        }
        .navigationTitle("Left and Right")
        .task { await rec.checkUncheckedSides() }
    }

    private func isWrongSide(_ c: SideCheck?) -> Bool { if case .wrongSide? = c { return true } else { return false } }

    @ViewBuilder private func recognition(_ c: SideCheck?) -> some View {
        switch c {
        case .ok?: Label("Speech recognition agrees", systemImage: "waveform").font(.caption).foregroundStyle(.green)
        case .wrongSide(let heard)?: Label("Heard “\(heard)”. Record it again.", systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.red)
        case .sideNotHeard(let heard)?: Label("Heard “\(heard.isEmpty ? "nothing clear" : heard)”. Listen carefully.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.yellow)
        case .unavailable?: Label("Speech recognition isn't available; your listening decides.", systemImage: "ear").font(.caption).foregroundStyle(.secondary)
        case nil: Label("Checking with speech recognition…", systemImage: "hourglass").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.title; configuration.icon }
    }
}
