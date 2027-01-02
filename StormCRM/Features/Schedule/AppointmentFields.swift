import SwiftUI
import UIKit

struct AppointmentTimes: View {
    @Binding var start: Date
    @Binding var end: Date

    var body: some View {
        Section("Times") {
            row("Start", date: Binding(get: { start }, set: { day in
                start = AppointmentTime.onDay(day, time: start)
                end = AppointmentTime.onDay(day, time: end)
            }), time: Binding(get: { start }, set: { time in
                start = AppointmentTime.onDay(start, time: time)
                end = AppointmentTime.defaultEnd(start)
            }))
            row("End", date: $end, time: Binding(get: { end }, set: { time in
                end = AppointmentTime.onDay(end, time: time)
            }))
        }
    }

    private func row(_ label: String, date: Binding<Date>, time: Binding<Date>) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(label).fixedSize()
                Spacer()
                controls(label, date: date, time: time)
            }
            VStack(alignment: .leading) {
                Text(label)
                controls(label, date: date, time: time)
            }
        }
    }

    @ViewBuilder private func controls(_ label: String, date: Binding<Date>, time: Binding<Date>) -> some View {
        DatePicker(label + " date", selection: date, displayedComponents: .date)
            .labelsHidden().fixedSize()
        QuarterHourPicker(value: time, label: label + " time").fixedSize()
    }
}

/// Scope the interval to appointments so unrelated date pickers keep their own precision.
private struct QuarterHourPicker: UIViewRepresentable {
    @Binding var value: Date
    let label: String

    func makeUIView(context: Context) -> UIDatePicker {
        let picker = UIDatePicker()
        picker.datePickerMode = .time
        picker.preferredDatePickerStyle = .compact
        picker.minuteInterval = 15
        picker.roundsToMinuteInterval = false
        picker.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return picker
    }

    func updateUIView(_ picker: UIDatePicker, context: Context) {
        context.coordinator.value = $value
        picker.accessibilityLabel = label
        if picker.date != value { picker.setDate(value, animated: false) }
    }

    func makeCoordinator() -> Coordinator { Coordinator($value) }

    final class Coordinator: NSObject {
        var value: Binding<Date>
        init(_ value: Binding<Date>) { self.value = value }
        @objc func changed(_ picker: UIDatePicker) {
            value.wrappedValue = picker.date
        }
    }
}

struct AppointmentTechnician: View {
    let employees: [ScheduleEmployeeDTO]
    @Binding var selection: String

    var body: some View {
        Menu {
            Picker("Technician", selection: $selection) {
                Text("Unassigned").tag("")
                ForEach(employees) { Text($0.name).tag($0.id) }
            }
        } label: {
            HStack {
                Text("Technician")
                Spacer()
                if let person = employees.first(where: { $0.id == selection }) {
                    NamedColorChip(person: person.namedColor).id(person.id)
                } else {
                    Text("Unassigned").foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }.foregroundStyle(.primary)
        }
    }
}
