import ChatCore
import SwiftUI

struct SchedulesView: View {
    @ObservedObject var chat: ChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var actionID: UUID?
    @State private var frequency = Frequency.once
    @State private var weekday = 2
    @State private var clock = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var once = Date()
    @State private var quick = false
    @State private var error: String?
    @State private var now = Date()
    @State private var current: ScheduleState?

    private enum Frequency: String, CaseIterable, Identifiable {
        case once = "Once", daily = "Daily", weekly = "Weekly"
        var id: Self { self }
    }

    private struct ScheduleState {
        let id: UUID
        let worker: DigestTicket.Status
        let latest: Date?
        let readsFailed: Bool

        var armed: Bool { worker == .starting || worker == .running }
    }

    private var available: [DigestAction] {
        let ids = Set(chat.sources.map(\.id))
        return chat.digestActions.filter { $0.sourceIDs.isSubset(of: ids) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Schedules").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if creating {
                form
            } else {
                scheduleList
            }
            if let error { Text(verbatim: error).foregroundStyle(.orange) }
        }
        .padding(22)
        .frame(width: 620, height: 510)
        .task {
            while !Task.isCancelled {
                refresh()
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }

    private var scheduleList: some View {
        Group {
            if let ticket = chat.digest, let current, current.id == ticket.id {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: ticket.action.name).font(.headline)
                    Text(scheduleDescription(ticket.timing))
                    Text(verbatim: ticket.action.sourceSummary(in: chat.sources)).foregroundStyle(.secondary)
                    if !ticket.timing.repeats && current.latest != nil {
                        Text("Completed · No next run").font(.headline)
                    } else if current.worker == .stopped {
                        Text("Stopped · No next run").font(.headline)
                    } else if current.readsFailed {
                        Text("Needs attention · Could not verify saved results").font(.headline)
                    } else if current.armed, let next = ticket.nextRun(now: now, latest: current.latest) {
                        Text(current.worker == .starting ? "Starting…" : "Scheduled").font(.headline)
                        Text("Next run \(formatted(next, zoneID: ticket.timing.zoneID))" + (next <= now ? " · Due now" : ""))
                        if current.worker == .running {
                            Text("Running in background. You can quit localGPT.").foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Needs attention · No next run").font(.headline)
                        Text(ticket.nextRun(now: now, latest: current.latest) == nil && !ticket.timing.repeats
                             ? "The scheduled time passed without a result."
                             : "The worker is no longer running. Create a new schedule to continue.")
                            .foregroundStyle(.secondary)
                    }
                    if current.armed {
                        Button("Stop Schedule") { act { try chat.stopDigest() } }
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            } else {
                Text("No schedules yet.").foregroundStyle(.secondary)
            }
            if !chat.previousDigests.isEmpty {
                List(chat.previousDigests) { ticket in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: ticket.action.name).font(.headline)
                        Text(scheduleDescription(ticket.timing) + " · Ended")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Spacer()
            }
            if current?.armed == true {
                Text("One schedule can be active at a time.").foregroundStyle(.secondary)
            } else if available.isEmpty {
                Text("Save a digest with available notes in Digest first.").foregroundStyle(.secondary)
            }
            Button("New Schedule") {
                let moment = Date()
                let suggested = moment.addingTimeInterval(5 * 60)
                once = Calendar.current.dateInterval(of: .minute, for: suggested)?.start ?? suggested
                actionID = available.first?.id
                creating = true
                error = nil
            }.disabled(available.isEmpty || current?.armed == true)
        }
    }

    private var form: some View {
        let timing = timing(at: now)
        return VStack(alignment: .leading, spacing: 16) {
            Picker("Action", selection: $actionID) {
                ForEach(available) { action in Text(verbatim: action.name).tag(Optional(action.id)) }
            }
            Picker("Repeat", selection: $frequency) {
                ForEach(Frequency.allCases) { option in Text(option.rawValue).tag(option) }
            }.pickerStyle(.segmented)
            switch frequency {
            case .once:
                Toggle("Run in 20 seconds after saving", isOn: $quick)
                if !quick {
                    DatePicker("Run at", selection: $once, displayedComponents: [.date, .hourAndMinute])
                }
            case .daily, .weekly:
                if frequency == .weekly {
                    Picker("Day", selection: $weekday) {
                        ForEach(Array(Calendar.current.weekdaySymbols.enumerated()), id: \.offset) { offset, day in
                            Text(day).tag(offset + 1)
                        }
                    }
                }
                DatePicker("Time", selection: $clock, displayedComponents: .hourAndMinute)
            }
            if let next = timing.next(after: now) {
                Text(frequency == .once && quick
                     ? "Next run 20 seconds after saving"
                     : "Next run \(formatted(next, zoneID: timing.zoneID))").font(.headline)
            } else {
                Text("Choose a time in the future.").foregroundStyle(.orange)
            }
            Text("Time zone \(timing.zoneID)").foregroundStyle(.secondary)
            Text("Keep this Mac signed in. A run can catch up within one hour after sleep.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            HStack {
                Button("Cancel") { creating = false; error = nil }
                Spacer()
                Button("Save Schedule") {
                    guard let actionID else { return }
                    act {
                        let moment = Date()
                        try chat.scheduleDigest(actionID: actionID, timing: self.timing(at: moment), now: moment)
                        creating = false
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(actionID == nil || timing.next(after: now) == nil)
            }
        }
    }

    private func timing(at now: Date) -> ScheduleTiming {
        let calendar = Calendar.current
        let zone = calendar.timeZone.identifier
        let hour = calendar.component(.hour, from: clock)
        let minute = calendar.component(.minute, from: clock)
        switch frequency {
        case .once: return .once(at: quick ? now.addingTimeInterval(20) : once, zoneID: zone)
        case .daily: return .daily(hour: hour, minute: minute, zoneID: zone)
        case .weekly: return .weekly(weekday: weekday, hour: hour, minute: minute, zoneID: zone)
        }
    }

    private func refresh() {
        now = Date()
        guard let ticket = chat.digest else { current = nil; return }
        let worker = ticket.status
        do { current = ScheduleState(id: ticket.id, worker: worker, latest: try ticket.reports().first?.due, readsFailed: false) }
        catch { current = ScheduleState(id: ticket.id, worker: worker, latest: nil, readsFailed: true) }
    }

    private func act(_ operation: () throws -> Void) {
        do { try operation(); error = nil }
        catch { self.error = error.localizedDescription }
        refresh()
    }
}

