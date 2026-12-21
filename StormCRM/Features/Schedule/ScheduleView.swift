import SwiftUI

@MainActor
final class ScheduleViewModel: ObservableObject {
    @Published var jobs: [VisitDTO] = []
    @Published var isLoading = false
    @Published var error: String?

    private var loadGeneration = 0

    func load(api: APIClient, around date: Date = Date(), offlineSync: OfflineSyncManager? = nil) async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        error = nil
        defer { if generation == loadGeneration { isLoading = false } }

        let calendar = Calendar.current
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: date)?.start
            ?? calendar.startOfDay(for: date)
        let rangeStart = calendar.date(byAdding: .day, value: -14, to: weekStart) ?? weekStart
        guard let rangeEndDay = calendar.date(byAdding: .day, value: 20, to: weekStart),
              let rangeEnd = calendar.date(bySettingHour: 23, minute: 59, second: 59, of: rangeEndDay)
        else { return }

        if offlineSync?.isOnline == false {
            let cached = offlineSync?.cachedVisits(from: rangeStart, to: rangeEnd) ?? []
            jobs = cached
            if cached.isEmpty {
                error = "You're offline and no cached schedule is available yet."
            }
            return
        }

        do {
            let response: [VisitDTO] = try await api.get(
                path: APIPath.mobileSchedule,
                query: [
                    URLQueryItem(name: "start", value: APIDateFormatting.queryString(from: rangeStart)),
                    URLQueryItem(name: "end", value: APIDateFormatting.queryString(from: rangeEnd)),
                ]
            )
            guard generation == loadGeneration, !Task.isCancelled else { return }
            jobs = response
            offlineSync?.cacheVisits(jobs)
            offlineSync?.prefetchNearbyVisitDetails(from: jobs, api: api)
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            if let apiError = error as? APIError {
                switch apiError {
                case .unauthorized, .forbidden:
                    jobs = []; self.error = apiError.message; return
                default: break
                }
            }
            let cached = offlineSync?.cachedVisits(from: rangeStart, to: rangeEnd) ?? []
            if !cached.isEmpty {
                jobs = cached
                self.error = nil
            } else {
                self.error = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
    }

    func jobCount(on day: Date, assignedTo employeeId: String, calendar: Calendar = .current) -> Int {
        let target = calendar.startOfDay(for: day)
        return jobs.filter { job in
            guard matchesEmployee(job, employeeId) else { return false }
            guard let start = APIDateFormatting.parse(job.startAt) else { return false }
            return calendar.isDate(start, inSameDayAs: target)
        }.count
    }

    func matchesEmployee(_ job: VisitDTO, _ employeeId: String) -> Bool {
        employeeId.isEmpty || job.assignedUser?.id == employeeId || job.assignedUsers?.contains(where: { $0.id == employeeId }) == true
    }
}

/// Context for the quick "add job" sheet launched by tapping an empty slot.
struct ScheduleCreateContext: Identifiable {
    let id = UUID()
    let start: Date
    let assignedUserId: String?
}

struct ScheduleWeekStrip: View {
    @Binding var selectedDate: Date
    let weekStart: Date
    let jobCount: (Date) -> Int
    var onShiftWeek: (Int) -> Void

    private var calendar: Calendar { Calendar.current }

    private var weekDays: [Date] {
        (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button {
                    onShiftWeek(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Previous week")

                Text(weekTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(StormTheme.navy)
                    .frame(maxWidth: .infinity)

                Button {
                    onShiftWeek(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Next week")
            }
            .foregroundStyle(StormTheme.navy)

            HStack(spacing: 6) {
                ForEach(weekDays, id: \.self) { day in
                    dayButton(for: day)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
        // Swipe the week bar left/right to change weeks.
        .modifier(ScheduleHorizontalSwipe { delta in
            onShiftWeek(delta)
        })
    }

    private var weekTitle: String {
        guard let weekEnd = calendar.date(byAdding: .day, value: 6, to: weekStart) else {
            return selectedDate.formatted(.dateTime.month(.wide).year())
        }
        let startMonth = weekStart.formatted(.dateTime.month(.abbreviated))
        let endMonth = weekEnd.formatted(.dateTime.month(.abbreviated))
        let year = weekStart.formatted(.dateTime.year())
        if startMonth == endMonth {
            return "\(startMonth) \(weekStart.formatted(.dateTime.day()))–\(weekEnd.formatted(.dateTime.day())), \(year)"
        }
        return "\(startMonth) \(weekStart.formatted(.dateTime.day())) – \(endMonth) \(weekEnd.formatted(.dateTime.day())), \(year)"
    }

    @ViewBuilder
    private func dayButton(for day: Date) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selectedDate)
        let isToday = calendar.isDateInToday(day)
        let count = jobCount(day)

        Button {
            selectedDate = calendar.startOfDay(for: day)
        } label: {
            VStack(spacing: 4) {
                Text(day.formatted(.dateTime.weekday(.narrow)))
                    .font(.caption2.weight(.semibold))
                Text(day.formatted(.dateTime.day()))
                    .font(.subheadline.weight(isSelected ? .bold : .medium))
                Circle()
                    .fill(count > 0 ? (isSelected ? Color.white.opacity(0.9) : StormTheme.sky) : Color.clear)
                    .frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundStyle(isSelected ? Color.white : StormTheme.navy)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(StormTheme.brandNavy)
                } else if isToday {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(StormTheme.sky, lineWidth: 1.5)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct ScheduleView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var env: AppEnvironment
    @StateObject private var viewModel = ScheduleViewModel()

    @State private var navigationPath = NavigationPath()

    @State private var colorMode: ScheduleColorMode = .technician
    @State private var jobToEdit: VisitDTO?
    @State private var selectedDate = Calendar.current.startOfDay(for: Date())
    @State private var employees: [ScheduleEmployeeDTO] = []
    @State private var serviceAreas: [ScheduleServiceAreaDTO] = []
    @State private var selectedEmployeeId = ""
    @State private var createContext: ScheduleCreateContext?
    @State private var jobToDelete: VisitDTO?
    @State private var isDeleting = false
    @State private var showTimeOffRequest = false
    @State private var slideForward = true

    private var calendar: Calendar { Calendar.current }

    private var weekStart: Date {
        calendar.dateInterval(of: .weekOfYear, for: selectedDate)?.start
            ?? calendar.startOfDay(for: selectedDate)
    }

    private var canEditSchedule: Bool {
        // Field may self-create/reschedule; office keeps full edit.
        env.auth.user != nil
    }

    /// Office roles can view/switch between teammates' schedules; field techs see only their own.
    private var canViewOthers: Bool {
        env.auth.user.map { UserRoles.canEditVisitOfficeFields($0.role) } ?? false
    }

    private var jobsForSelectedDay: [VisitDTO] {
        let day = calendar.startOfDay(for: selectedDate)
        return viewModel.jobs
            .filter { job in
                guard viewModel.matchesEmployee(job, selectedEmployeeId) else { return false }
                guard let start = APIDateFormatting.parse(job.startAt) else { return false }
                return calendar.isDate(start, inSameDayAs: day)
            }
            .sorted {
                let left = APIDateFormatting.parse($0.startAt) ?? .distantFuture
                let right = APIDateFormatting.parse($1.startAt) ?? .distantFuture
                return left < right
            }
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            VStack(spacing: 0) {
                scheduleContent
            }
            .navigationTitle(canEditSchedule ? "Schedule" : "My Schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !calendar.isDateInToday(selectedDate) {
                        Button("Today") {
                            selectedDate = calendar.startOfDay(for: Date())
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            showTimeOffRequest = true
                        } label: {
                            Label("Time off", systemImage: "airplane")
                        }

                        if canViewOthers {
                            Menu {
                                Picker("Whose schedule", selection: $selectedEmployeeId) {
                                    Text("Everyone").tag("")
                                    ForEach(employees) { employee in
                                        Text(employee.name).tag(employee.id)
                                    }
                                }
                            } label: {
                                Label("Filter schedule", systemImage: "line.3.horizontal.decrease")
                            }
                        }
                    }
                }
            }
            .navigationDestination(for: VisitDTO.self) { job in
                VisitDetailView(visitId: job.id)
            }
            .navigationDestination(for: String.self) { visitId in
                VisitDetailView(visitId: visitId)
            }
            .customerHistoryDestinations()
            .customerDetailDestination()
            .refreshable { await reload() }
            .task { await loadInitial() }
            .onAppear { consumePendingDeepLink() }
            .onChange(of: env.selectedTab) { _, tab in
                if tab == .schedule { Task { await reload() } }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await reload() } }
            }
            .onChange(of: env.deepLinkNavigation) { _, _ in
                consumePendingDeepLink()
            }
            .onChange(of: selectedDate) { _, _ in
                Task { await viewModel.load(api: env.apiClient, around: selectedDate, offlineSync: env.offlineSync) }
            }
            .sheet(item: $jobToEdit) { job in
                ScheduleJobEditSheet(job: job) {
                    await reload()
                }
            }
            .sheet(item: $createContext) { context in
                ScheduleJobCreateSheet(
                    start: context.start,
                    defaultAssignedUserId: context.assignedUserId,
                    employees: employees
                ) {
                    await reload()
                }
            }
            .sheet(isPresented: $showTimeOffRequest) {
                TimeOffRequestSheet()
            }
            .alert("Remove job?", isPresented: Binding(
                get: { jobToDelete != nil },
                set: { if !$0 { jobToDelete = nil } }
            )) {
                Button("Cancel", role: .cancel) { jobToDelete = nil }
                Button("Remove", role: .destructive) {
                    if let job = jobToDelete { Task { await delete(job) } }
                }
            } message: {
                Text(jobToDelete.map { "This will permanently delete “\($0.title)”." } ?? "")
            }
        }
        .background(StormTheme.page.ignoresSafeArea())
    }

    // MARK: - Schedule (day) content

    @ViewBuilder
    private var scheduleContent: some View {
        VStack(spacing: 0) {
            ScheduleWeekStrip(
                selectedDate: $selectedDate,
                weekStart: weekStart,
                jobCount: { viewModel.jobCount(on: $0, assignedTo: selectedEmployeeId, calendar: calendar) }
            ) { delta in
                shiftWeek(by: delta)
            }

            Divider()

            if viewModel.isLoading && viewModel.jobs.isEmpty {
                Spacer()
                ProgressView("Loading schedule…")
                Spacer()
            } else if let error = viewModel.error, viewModel.jobs.isEmpty {
                ContentUnavailableView(
                    "Could not load schedule",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else {
                ScheduleDayTimeline(
                    jobs: jobsForSelectedDay,
                    day: calendar.startOfDay(for: selectedDate),
                    colorMode: colorMode,
                    canEdit: canEditSchedule,
                    onTapSlot: { start in
                        guard canEditSchedule else { return }
                        createContext = ScheduleCreateContext(
                            start: start,
                            assignedUserId: selectedEmployeeId.isEmpty ? nil : selectedEmployeeId
                        )
                    },
                    onEdit: { job in jobToEdit = job },
                    onDelete: { job in jobToDelete = job },
                    onShiftDay: { delta in
                        shiftDay(by: delta)
                    }
                )
                .id(selectedDate)
                .transition(.asymmetric(insertion: .move(edge: slideForward ? .trailing : .leading), removal: .move(edge: slideForward ? .leading : .trailing)))
                if canEditSchedule {
                    Text("Tap an empty time to add a job.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.vertical, 6)
                }
            }
        }.clipped()
    }

    // MARK: - Actions

    private func consumePendingDeepLink() {
        guard let navigation = env.deepLinkNavigation else { return }
        switch navigation {
        case .visit(let visitId):
            navigationPath.append(visitId)
        case .estimate(let estimateId):
            navigationPath.append(CustomerHistoryDestination.estimate(estimateId))
        case .customer:
            break
        }
        env.deepLinkNavigation = nil
    }

    private func loadInitial() async {
        await viewModel.load(api: env.apiClient, around: selectedDate, offlineSync: env.offlineSync)
        if serviceAreas.isEmpty {
            let filters = try? await env.apiClient.get(path: APIPath.scheduleFilters) as ScheduleFiltersResponse
            if canViewOthers {
                employees = filters?.employees ?? []
            }
            serviceAreas = filters?.serviceAreas ?? []
        }
        if let me = env.auth.user?.id, !canViewOthers {
            selectedEmployeeId = me
        }
    }

    private func reload() async {
        await viewModel.load(api: env.apiClient, around: selectedDate, offlineSync: env.offlineSync)
    }

    private func delete(_ job: VisitDTO) async {
        isDeleting = true
        defer { isDeleting = false; jobToDelete = nil }
        do {
            try await env.apiClient.delete(path: APIPath.visit(job.id))
            await reload()
        } catch {
            viewModel.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    private func shiftWeek(by delta: Int) {
        guard let newWeekStart = calendar.date(byAdding: .weekOfYear, value: delta, to: weekStart),
              let weekday = calendar.dateComponents([.weekday], from: selectedDate).weekday,
              let newSelected = calendar.date(bySetting: .weekday, value: weekday, of: newWeekStart)
        else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            selectedDate = calendar.startOfDay(for: newSelected)
        }
    }

    private func shiftDay(by delta: Int) {
        guard let newDate = calendar.date(byAdding: .day, value: delta, to: selectedDate) else { return }
        slideForward = delta > 0
        withAnimation(.interactiveSpring(response: 0.16, dampingFraction: 1)) {
            selectedDate = calendar.startOfDay(for: newDate)
        }
    }
}

// MARK: - Day timeline

private struct ScheduleDayTimeline: View {
    let jobs: [VisitDTO]
    let day: Date
    var colorMode: ScheduleColorMode = .technician
    var canEdit: Bool
    var onTapSlot: (Date) -> Void
    var onEdit: (VisitDTO) -> Void
    var onDelete: (VisitDTO) -> Void
    var onShiftDay: (Int) -> Void

    private let startHour = 6
    private let endHour = 21
    private let hourHeight: CGFloat = 62
    private let gutter: CGFloat = 58
    private let vPadding: CGFloat = 8

    private var calendar: Calendar { Calendar.current }
    private var hourLanes: [Int] { Array(startHour..<endHour) }
    private var contentHeight: CGFloat { CGFloat(endHour - startHour) * hourHeight + vPadding * 2 }

    /// Device timezone, matching hour labels and job-block placement (ISO times are UTC instants).
    private var scheduleTimeZone: TimeZone { .current }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { timeline in
            ScrollView {
                GeometryReader { geo in
                    let laneWidth = max(geo.size.width - gutter - 12, 60)
                    ZStack(alignment: .topLeading) {
                        ForEach(hourLanes, id: \.self) { hour in
                            hourLane(hour, laneWidth: laneWidth)
                        }
                        ForEach(jobs) { job in
                            jobBlock(job, laneWidth: laneWidth)
                        }
                        nowIndicator(at: timeline.date, width: geo.size.width)
                    }
                }
                .frame(height: contentHeight)
            }
        }
        // Swipe the day timeline left/right to change days (vertical scroll still works).
        .modifier(ScheduleHorizontalSwipe { delta in
            onShiftDay(delta)
        })
    }

    @ViewBuilder
    private func hourLane(_ hour: Int, laneWidth: CGFloat) -> some View {
        let y = vPadding + CGFloat(hour - startHour) * hourHeight
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color(.separator).opacity(0.4))
                .frame(height: 0.5)

            Text(hourLabel(hour))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: gutter - 8, alignment: .trailing)
                .offset(y: -6)

            // A Button can fire on release after the simultaneous day-swipe.
            // TapGesture cancels as soon as the finger drags, including vertical scroll.
            Rectangle().fill(Color.clear)
                .frame(width: laneWidth, height: hourHeight)
                .contentShape(Rectangle())
                .onTapGesture { createAtHour(hour) }
                .accessibilityElement()
                .accessibilityLabel("Add job at \(hourLabel(hour))")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { createAtHour(hour) }
                .allowsHitTesting(canEdit)
                .offset(x: gutter)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .offset(y: y)
    }

    private func createAtHour(_ hour: Int) {
        guard canEdit, let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) else { return }
        onTapSlot(date)
    }

    @ViewBuilder
    private func jobBlock(_ job: VisitDTO, laneWidth: CGFloat) -> some View {
        let layout = blockLayout(for: job)
        NavigationLink(value: job) {
            ScheduleTimelineBlock(job: job, colorMode: colorMode, compact: layout.height < 52)
                .frame(width: laneWidth, height: layout.height, alignment: .topLeading)
                .clipped()
        }
        .buttonStyle(.plain)
        .offset(x: gutter, y: layout.y)
        .contextMenu {
            if canEdit {
                Button { onEdit(job) } label: { Label("Edit schedule", systemImage: "calendar.badge.clock") }
                Button(role: .destructive) { onDelete(job) } label: { Label("Remove job", systemImage: "trash") }
            }
        }
    }

    @ViewBuilder
    private func nowIndicator(at now: Date, width: CGFloat) -> some View {
        if let y = nowLineY(at: now) {
            HStack(spacing: 0) {
                Circle()
                    .fill(StormTheme.coral)
                    .frame(width: 8, height: 8)
                Rectangle()
                    .fill(StormTheme.coral)
                    .frame(height: 1.5)
            }
            .frame(width: max(width - gutter + 4, 40), alignment: .leading)
            .offset(x: gutter - 4, y: y - 4)
            .allowsHitTesting(false)
            .accessibilityLabel("Current time \(now.formatted(date: .omitted, time: .shortened))")
        }
    }

    private func nowLineY(at now: Date) -> CGFloat? {
        var calendar = self.calendar
        calendar.timeZone = scheduleTimeZone
        guard calendar.isDate(now, inSameDayAs: day) else { return nil }
        let minutes = minutesFromDayStart(now)
        let visibleMinutes = CGFloat(endHour - startHour) * 60
        guard minutes >= -0.5, minutes <= visibleMinutes + 0.5 else { return nil }
        return vPadding + minutes / 60 * hourHeight
    }

    private func blockLayout(for job: VisitDTO) -> (y: CGFloat, height: CGFloat) {
        let start = APIDateFormatting.parse(job.startAt) ?? day
        let end = APIDateFormatting.parse(job.endAt) ?? start.addingTimeInterval(3600)
        let startMinutes = minutesFromDayStart(start)
        let endMinutes = minutesFromDayStart(end)
        let layout = ScheduleTimelineGeometry.block(start: Double(startMinutes), end: Double(endMinutes), visibleMinutes: Double(endHour - startHour) * 60, hourHeight: Double(hourHeight), padding: Double(vPadding))
        return (CGFloat(layout.y), CGFloat(layout.height))
    }

    private func minutesFromDayStart(_ date: Date) -> CGFloat {
        var calendar = self.calendar
        calendar.timeZone = scheduleTimeZone
        let components = calendar.dateComponents([.hour, .minute, .second], from: date)
        let minutes =
            Double(components.hour ?? 0) * 60
            + Double(components.minute ?? 0)
            + Double(components.second ?? 0) / 60
        return CGFloat(minutes - Double(startHour * 60))
    }

    private func hourLabel(_ hour: Int) -> String {
        var calendar = self.calendar
        calendar.timeZone = scheduleTimeZone
        var comps = calendar.dateComponents([.year, .month, .day], from: day)
        comps.hour = hour
        comps.minute = 0
        comps.second = 0
        let date = calendar.date(from: comps) ?? Date()
        return date.formatted(Date.FormatStyle(timeZone: scheduleTimeZone).hour())
    }
}

private struct ScheduleTimelineBlock: View {
    let job: VisitDTO
    var colorMode: ScheduleColorMode
    var compact: Bool

    private var accent: Color { ScheduleColors.accentColor(for: job, mode: colorMode) }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(accent).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(appointmentTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(StormTheme.navy)
                    .lineLimit(1)
                if !compact {
                    if job.title != job.customer?.name {
                        Text(job.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text(timeRange).font(.caption2).foregroundStyle(.secondary)
                        if let tech = job.assignedUser {
                            Text("· \(tech.name)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                } else {
                    Text(timeRange).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ScheduleColors.backgroundColor(for: job, mode: colorMode))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(accent.opacity(0.4), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var appointmentTitle: String {
        let name = job.customer?.name ?? job.title
        let city = [job.city, job.property?.city, job.customer?.city]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return city.map { "\(name) · \($0)" } ?? name
    }

    private var timeRange: String {
        let startTime = APIDateFormatting.parse(job.startAt)?.formatted(date: .omitted, time: .shortened)
            ?? APIDateFormatting.displayString(from: job.startAt)
        let endTime = APIDateFormatting.parse(job.endAt)?.formatted(date: .omitted, time: .shortened)
            ?? APIDateFormatting.displayString(from: job.endAt)
        return "\(startTime) – \(endTime)"
    }
}

struct StatusBadge: View {
    let status: String

    var body: some View {
        StormBadge(text: status.visitDisplayLabel, style: .accent)
    }
}

/// Horizontal swipe that ignores mostly-vertical drags so timeline scrolling still works.
/// Swipe left → `+1` (next), swipe right → `-1` (previous).
private struct ScheduleHorizontalSwipe: ViewModifier {
    var onSwipe: (Int) -> Void

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 15, coordinateSpace: .local)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard max(abs(dx), abs(value.predictedEndTranslation.width)) > 45, abs(dx) > abs(dy) * 1.4 else { return }
                    onSwipe(dx < 0 ? 1 : -1)
                }
        )
    }
}
