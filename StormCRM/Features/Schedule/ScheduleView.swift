import SwiftUI

@MainActor
final class ScheduleViewModel: ObservableObject {
    @Published private(set) var days: [Date: [VisitDTO]] = [:]

    private func index(_ jobs: [VisitDTO]) {
        var seen = Set<String>()
        let calendar = Calendar.current
        var grouped: [Date: [VisitDTO]] = [:]
        for job in jobs where seen.insert(job.id).inserted {
            guard let start = APIDateFormatting.parse(job.startAt) else { continue }
            grouped[calendar.startOfDay(for: start), default: []].append(job)
        }
        days = grouped
    }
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
        let rangeStart = weekStart
        guard !Task.isCancelled, let rangeEnd = calendar.date(byAdding: .day, value: 7, to: weekStart) else { return }

        if offlineSync?.isOnline == false {
            let cached = offlineSync?.cachedVisits(from: rangeStart, to: rangeEnd) ?? []
            index(cached)
            if cached.isEmpty {
                error = "No saved schedule."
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
            index(response)
            let window = OfflineVisitWindow.range()
            let nearby = days.filter { $0.key >= window.start && $0.key <= window.end }.flatMap(\.value)
            if !nearby.isEmpty {
                offlineSync?.cacheVisits(nearby)
                offlineSync?.prefetchNearbyVisitDetails(from: nearby, api: api)
            }
        } catch {
            guard generation == loadGeneration, !Task.isCancelled else { return }
            if let apiError = error as? APIError {
                switch apiError {
                case .unauthorized, .forbidden:
                    days = [:]; self.error = apiError.message; return
                default: break
                }
            }
            let cached = offlineSync?.cachedVisits(from: rangeStart, to: rangeEnd) ?? []
            if !cached.isEmpty {
                index(cached)
                self.error = nil
            } else {
                self.error = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
    }

    func jobCount(on day: Date, assignedTo employeeId: String, calendar: Calendar = .current) -> Int {
        let target = calendar.startOfDay(for: day)
        return days[target]?.filter { matchesEmployee($0, employeeId) }.count ?? 0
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
    @Namespace private var highlight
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
            withAnimation(.snappy(duration: 0.26)) { selectedDate = calendar.startOfDay(for: day) }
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
                        .matchedGeometryEffect(id: "selected", in: highlight)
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

    @State private var movingForward = true
    @State private var jobToEdit: VisitDTO?
    @State private var selectedDate = Calendar.current.startOfDay(for: Date())
    @State private var employees: [ScheduleEmployeeDTO] = []
    @State private var serviceAreas: [ScheduleServiceAreaDTO] = []
    @State private var selectedEmployeeId = ""
    @State private var createContext: ScheduleCreateContext?
    @State private var jobToDelete: VisitDTO?
    @State private var isDeleting = false
    @State private var showTimeOffRequest = false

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
        return (viewModel.days[day] ?? []).filter { viewModel.matchesEmployee($0, selectedEmployeeId) }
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
                            selectDay(Date())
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
                if tab == .schedule && !viewModel.days.isEmpty { Task { await reload() } }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active && env.selectedTab == .schedule { Task { await reload() } }
            }
            .onChange(of: env.deepLinkNavigation) { _, _ in
                consumePendingDeepLink()
            }
            .task(id: weekStart) {
                // SwiftUI cancels the sleep or URLSession request on the next week change.
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                await reload()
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
                selectedDate: Binding(get: { selectedDate }, set: { selectDay($0) }),
                weekStart: weekStart,
                jobCount: { viewModel.jobCount(on: $0, assignedTo: selectedEmployeeId, calendar: calendar) }
            ) { delta in
                shiftWeek(by: delta)
            }

            Divider()

            if viewModel.isLoading && jobsForSelectedDay.isEmpty {
                Spacer()
                ProgressView("Loading schedule…")
                Spacer()
            } else if let error = viewModel.error, jobsForSelectedDay.isEmpty {
                ContentUnavailableView(
                    "Could not load schedule",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else {
                ScheduleDayTimeline(
                    columns: ScheduleColumn.make(jobsForSelectedDay, filter: selectedEmployeeId, split: canViewOthers, viewerId: env.auth.user?.id),
                    day: calendar.startOfDay(for: selectedDate),
                    movingForward: movingForward,
                    canEdit: canEditSchedule,
                    onTapSlot: { start, technician in
                        guard canEditSchedule else { return }
                        createContext = ScheduleCreateContext(
                            start: start,
                            assignedUserId: canViewOthers ? (technician ?? (selectedEmployeeId.isEmpty ? nil : selectedEmployeeId)) : env.auth.user?.id
                        )
                    },
                    onEdit: { job in jobToEdit = job },
                    onDelete: { job in jobToDelete = job },
                    onShiftDay: { delta in
                        shiftDay(by: delta)
                    }
                )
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
        if serviceAreas.isEmpty {
            let filters = try? await env.apiClient.get(path: APIPath.scheduleFilters) as ScheduleFiltersResponse
            if canViewOthers {
                employees = filters?.employees ?? []
            }
            serviceAreas = filters?.serviceAreas ?? []
        }
        // Field responses already include only permitted jobs, including crew assignments.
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
        shiftDay(by: 7 * delta)
    }

    private func shiftDay(by delta: Int) {
        guard let newDate = calendar.date(byAdding: .day, value: delta, to: selectedDate) else { return }
        selectDay(newDate)
    }

    private func selectDay(_ date: Date) {
        let target = calendar.startOfDay(for: date)
        guard target != selectedDate else { return }
        movingForward = target > selectedDate
        selectedDate = target
    }
}

// MARK: - Day timeline

private struct ScheduleDayTimeline: View {
    let columns: [ScheduleColumn]
    let day: Date
    let movingForward: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: .smooth(duration: 0.18))) private var drag: CGFloat = 0
    var canEdit: Bool
    var onTapSlot: (Date, String?) -> Void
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
        GeometryReader { geo in
            let available = max(60, geo.size.width - gutter)
            let width = max(available / CGFloat(columns.count), columns.count > 1 ? 155 : 60)
            let overflow = width * CGFloat(columns.count) > available + 0.5
            ScrollView {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(hourLanes, id: \.self) { hour in
                            Text(hourLabel(hour)).font(.caption2).foregroundStyle(.secondary)
                                .frame(width: gutter - 6, height: hourHeight, alignment: .topTrailing)
                        }
                    }.padding(.top, 34).frame(width: gutter)
                    ScrollView(.horizontal) {
                        ZStack(alignment: .topLeading) {
                            LazyHStack(alignment: .top, spacing: 0) {
                                ForEach(columns) { column in
                                    lane(column, width: width)
                                }
                            }
                            .id(day)
                            .offset(x: drag)
                            .transition(reduceMotion ? .opacity : .push(from: movingForward ? .trailing : .leading))
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .frame(height: contentHeight + 34)
                }
                .overlay(alignment: .topLeading) {
                    if calendar.isDateInToday(day) {
                        TimelineView(.periodic(from: .now, by: 60)) { timeline in
                            nowIndicator(at: timeline.date, width: geo.size.width)
                        }.offset(y: 34).allowsHitTesting(false)
                    }
                }
            }
            .coordinateSpace(name: "scheduleVertical")
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .updating($drag) { value, offset, _ in
                        guard !reduceMotion, !overflow || value.startLocation.x < gutter,
                              abs(value.translation.width) > abs(value.translation.height) * 1.4 else { return }
                        offset = max(-available, min(available, value.translation.width)) * 0.6
                    }
                    .onEnded { value in
                        // Wide days reserve the lanes for panning. Swipe the hour gutter to change days.
                        guard !overflow || value.startLocation.x < gutter else { return }
                        let dx = value.translation.width
                        guard abs(dx) > abs(value.translation.height) * 1.4,
                              max(abs(dx), abs(value.predictedEndTranslation.width)) > 48 else { return }
                        let duration = max(0.14, 0.34 - min(1, Double(abs(value.velocity.width)) / 1600) * 0.20)
                        withAnimation(reduceMotion ? nil : .snappy(duration: duration)) {
                            onShiftDay(dx < 0 ? 1 : -1)
                        }
                    }
            )
            .accessibilityAction(named: "Previous day") { onShiftDay(-1) }
            .accessibilityAction(named: "Next day") { onShiftDay(1) }
        }
    }

    private func lane(_ column: ScheduleColumn, width: CGFloat) -> some View {
        let accent = Color(hex: column.color) ?? Color(hex: "#64748B") ?? .gray
        return VStack(spacing: 0) {
            Text(column.name)
                .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(ScheduleColors.headerText(on: accent))
                .padding(.horizontal, 4)
                .frame(width: width, height: 34)
                .background(column.name.isEmpty ? Color(.systemBackground) : accent)
                .overlay(alignment: .trailing) { Divider() }
                .visualEffect { content, geometry in
                    // Keep the label inside its horizontal lane and pin it only on the vertical axis.
                    content.offset(y: max(0, -geometry.frame(in: .named("scheduleVertical")).minY))
                }
                .zIndex(1)
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ForEach(hourLanes, id: \.self) { hour in
                        Rectangle().fill(Color.clear).frame(width: width, height: hourHeight)
                            .overlay(alignment: .top) { Divider() }
                            .contentShape(Rectangle())
                            .onTapGesture { createAtHour(hour, column.technician) }
                            .accessibilityElement()
                            .accessibilityLabel("Add job for \(column.name) at \(hourLabel(hour))")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { createAtHour(hour, column.technician) }
                            .allowsHitTesting(canEdit)
                    }
                }.padding(.vertical, vPadding)
                ForEach(column.items) { item in
                    let slot = width / CGFloat(item.count)
                    jobBlock(item.job, accent: accent, laneWidth: max(1, slot - 3))
                        .offset(x: CGFloat(item.index) * slot)
                }
            }
            .overlay(alignment: .leading) { Divider() }
        }.frame(width: width)
    }

    private func createAtHour(_ hour: Int, _ technician: String?) {
        guard canEdit, let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) else { return }
        onTapSlot(date, technician)
    }

    @ViewBuilder
    private func jobBlock(_ job: VisitDTO, accent: Color, laneWidth: CGFloat) -> some View {
        let layout = blockLayout(for: job)
        NavigationLink(value: job) {
            ScheduleTimelineBlock(job: job, accent: accent, compact: layout.height < 52)
                .frame(width: laneWidth, height: layout.height, alignment: .topLeading)
                .clipped()
        }
        .buttonStyle(.plain)
        .offset(y: layout.y)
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
    let accent: Color
    var compact: Bool
    private var completed: Bool { job.status == "COMPLETED" }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(accent.opacity(completed ? 0.4 : 1)).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(completed ? "✓ " + appointmentTitle : appointmentTitle)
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
        .background(accent.opacity(completed ? 0.08 : 0.24))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(accent.opacity(completed ? 0.2 : 0.55), lineWidth: 1))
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

private struct ScheduleColumn: Identifiable {
    struct Item: Identifiable {
        let job: VisitDTO
        let index: Int
        let count: Int
        var id: String { job.id }
    }

    let id: String
    let name: String
    let technician: String?
    let color: String?
    let items: [Item]

    static func make(_ jobs: [VisitDTO], filter: String, split: Bool, viewerId: String? = nil) -> [Self] {
        var groups: [String: [VisitDTO]] = [:]
        var names: [String: String] = [:]
        var colors: [String: String] = [:]
        for job in jobs {
            let people = (job.assignedUsers ?? []) + [job.assignedUser].compactMap { $0 }
            var seen = Set<String>()
            for person in people where split && (filter.isEmpty || filter == person.id) && seen.insert(person.id).inserted {
                names[person.id] = person.name
                if let color = person.color { colors[person.id] = color }
                groups[person.id, default: []].append(job)
            }
            if seen.isEmpty {
                let key = split ? "crew:" + (job.crew?.id ?? "") : "mine"
                if split {
                    colors[key] = job.crew?.color
                } else if let color = people.first(where: { $0.id == viewerId })?.color {
                    colors[key] = color
                } else if colors[key] == nil {
                    colors[key] = job.assignedUser?.color ?? job.crew?.color
                }
                names[key] = split ? (job.crew?.name ?? "Unassigned") : "My schedule"
                groups[key, default: []].append(job)
            }
        }
        if groups.isEmpty { return [Self(id: "empty", name: "", technician: nil, color: nil, items: [])] }
        return groups.map { key, visits in
            let ordered = visits.compactMap { job -> (VisitDTO, Date, Date)? in
                guard let start = APIDateFormatting.parse(job.startAt) else { return nil }
                return (job, start, APIDateFormatting.parse(job.endAt) ?? start.addingTimeInterval(3600))
            }.sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1 }
            let slots = ScheduleTimelineGeometry.slots(ordered.map { ($0.1, $0.2) })
            let items = zip(ordered, slots).map { Item(job: $0.0.0, index: $0.1.index, count: $0.1.count) }
            return Self(id: key, name: names[key] ?? "", technician: split && !key.hasPrefix("crew:") ? key : nil, color: colors[key], items: items)
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
}
