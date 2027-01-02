import PhotosUI
import SwiftUI
import AVFoundation

struct InboxHubView: View {
    @EnvironmentObject private var env: AppEnvironment
    @ObservedObject private var push = PushNotificationManager.shared
    @State private var scope: InboxScope = .customers
    @State private var folder: InboxFolder = .open
    @State private var navigationPath = NavigationPath()
    @State private var showCompose = false

    private var isField: Bool {
        env.auth.user.map { UserRoles.isFieldRole($0.role) } ?? false
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            InboxListView(scope: scope, useFieldSmsWindow: isField && scope == .customers, folder: folder)
                .navigationTitle("Messages")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if isField {
                            NavigationLink {
                                MissedTransfersView()
                            } label: {
                                Image(systemName: "phone.arrow.down.left")
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showCompose = true
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                        .disabled(!env.offlineSync.isOnline)
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if !isField {
                        VStack(spacing: 0) {
                        Picker("Inbox", selection: $scope) {
                            ForEach(InboxScope.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .background(StormTheme.page)
                        if scope == .customers {
                            Picker("Customer inbox", selection: $folder) {
                                ForEach(InboxFolder.allCases) { item in Text(item.title).tag(item) }
                            }
                            .pickerStyle(.segmented)
                            .padding(.horizontal)
                            .padding(.bottom, 8)
                            .background(StormTheme.page)
                        }
                        }
                    }
                }
                .navigationDestination(for: String.self) { conversationId in
                    SmsConversationView(conversationId: conversationId, scope: scope)
                }
                .navigationDestination(for: InboxCustomerNavigation.self) { customer in
                    NewSmsConversationView(
                        scope: .customers,
                        initialContact: InboxContactDTO(
                            id: customer.customerId,
                            name: customer.name,
                            phone: customer.phone,
                            email: nil
                        )
                    ) { conversationId in
                        navigationPath = NavigationPath()
                        navigationPath.append(conversationId)
                    }
                }
                .sheet(isPresented: $showCompose) {
                    NavigationStack {
                        NewSmsConversationView(scope: scope) { conversationId in
                            showCompose = false
                            navigationPath.append(conversationId)
                        }
                    }
                }
                .onChange(of: push.pendingConversationId) { _, conversationId in
                    guard let conversationId else { return }
                    scope = .customers
                    navigationPath.append(conversationId)
                    push.pendingConversationId = nil
                }
                .onChange(of: env.pendingInboxConversationId) { _, conversationId in
                    guard let conversationId else { return }
                    scope = .customers
                    navigationPath.append(conversationId)
                    env.pendingInboxConversationId = nil
                }
                .onChange(of: env.pendingInboxCustomer) { _, customer in
                    guard let customer else { return }
                    scope = .customers
                    navigationPath.append(customer)
                    env.pendingInboxCustomer = nil
                }
        }
    }
}

struct InboxListView: View {
    @ObservedObject private var network = NetworkReachability.shared
    @EnvironmentObject private var env: AppEnvironment
    let scope: InboxScope
    var useFieldSmsWindow: Bool = false
    var folder: InboxFolder = .open
    @StateObject private var viewModel = InboxListViewModel()

    var body: some View {
        Group {
            if viewModel.isLoading && viewModel.conversations.isEmpty {
                ProgressView("Loading messages…")
            } else if let error = viewModel.error {
                ContentUnavailableView(
                    "Could not load messages",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else if viewModel.conversations.isEmpty {
                ContentUnavailableView("No conversations", systemImage: "message")
            } else {
                List(viewModel.conversations) { conversation in
                    NavigationLink(value: conversation.id) {
                        InboxConversationRow(conversation: conversation)
                    }
                }
                .listStyle(.plain)
            }
        }
        .refreshable {
            await viewModel.load(api: env.apiClient, scope: scope, useFieldSmsWindow: useFieldSmsWindow, folder: folder)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("stormcrm.inboxReadUpdated"))) { _ in
            Task { await viewModel.load(api: env.apiClient, scope: scope, useFieldSmsWindow: useFieldSmsWindow, folder: folder) }
        }
        .task(id: "\(network.isOnline)-\(scope.rawValue)-\(useFieldSmsWindow)-\(folder.rawValue)") {
            repeat {
                await viewModel.load(api: env.apiClient, scope: scope, useFieldSmsWindow: useFieldSmsWindow, folder: folder)
                guard network.isOnline else { break }
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            } while !Task.isCancelled
        }
    }
}

struct InboxConversationRow: View {
    let conversation: ConversationDTO

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if conversation.appearsUnread {
                    Circle().fill(Color.accentColor).frame(width: 9, height: 9)
                        .accessibilityLabel("Unread")
                }
                Text(conversation.displayTitle)
                    .font(.system(.body, weight: conversation.appearsUnread ? .bold : .regular))
                    .lineLimit(1)
                Spacer()
                if let lastMessageAt = conversation.lastMessageAt {
                    Text(relativeDate(lastMessageAt))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Text(conversation.appearsUnread ? "Unread" : "Read")
                    .font(.caption.weight(conversation.appearsUnread ? .semibold : .regular))
                    .foregroundStyle(conversation.appearsUnread ? Color.accentColor : Color.secondary)
                if let count = conversation.unreadCount, count > 0 { Text("\(count) new").font(.caption).foregroundStyle(Color.accentColor) }
            }
            if let preview = conversation.previewText, !preview.isEmpty {
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let phone = conversation.participantPhone,
               conversation.customer?.name != nil,
               phone != conversation.displayTitle {
                Text(phone)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }

    private func relativeDate(_ iso: String) -> String {
        guard let date = APIDateFormatting.parse(iso) else {
            return APIDateFormatting.displayString(from: iso)
        }
        return date.formatted(.relative(presentation: .named))
    }
}

struct SmsConversationView: View {
    @ObservedObject private var network = NetworkReachability.shared
    @EnvironmentObject private var env: AppEnvironment
    let conversationId: String
    let scope: InboxScope
    @StateObject private var viewModel = SmsConversationViewModel()
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showCamera = false
    @StateObject private var audio = RecordingPlayback()
    @State private var calls: [CustomerCall] = []
    @State private var timeline: [ThreadEvent] = []

    private var customerId: String? {
        scope == .customers ? viewModel.conversation?.customer?.id : nil
    }

    private func updateTimeline(_ messages: [MessageDTO]) {
        let events = messages.map(ThreadEvent.message) + calls.map(ThreadEvent.call)
        timeline = events.map { ($0, APIDateFormatting.parse($0.timestamp) ?? Date.distantPast) }
            .sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    /// When false, the user has scrolled up to read history — don't yank them to the latest message.
    @State private var isPinnedToBottom = true
    @State private var viewportHeight: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(timeline) { event in
                        switch event {
                        case .message(let message):
                            SmsMessageBubble(message: message).id(event.id)
                        case .call(let call):
                            CallRow(call: call, audio: audio)
                                .padding(.horizontal, 12)
                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                                .id(event.id)
                        }
                    }
                    GeometryReader { geometry in
                        Color.clear.preference(key: SmsThreadBottomPreference.self, value: geometry.frame(in: .named("smsViewport")).maxY)
                    }.frame(height: 0)
                }
                .padding()
            }
            .coordinateSpace(name: "smsViewport")
            .background(GeometryReader { geometry in Color.clear.onAppear { viewportHeight = geometry.size.height }.onChange(of: geometry.size.height) { _, height in viewportHeight = height } })
            .onPreferenceChange(SmsThreadBottomPreference.self) { bottom in isPinnedToBottom = bottom <= viewportHeight + 48 }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onReceive(viewModel.$messages) { messages in
                updateTimeline(messages)
            }
            .task(id: customerId) {
                calls = []
                audio.stop()
                updateTimeline(viewModel.messages)
                guard let id = customerId else { return }
                let response: CustomerCallsResponse? = try? await env.apiClient.get(
                    path: APIPath.customer(id) + "/calls", query: [URLQueryItem(name: "linkedOnly", value: "true")])
                guard !Task.isCancelled, id == customerId else { return }
                calls = response?.calls ?? []
                updateTimeline(viewModel.messages)
            }
            .onChange(of: timeline.last?.id) { oldId, newId in
                guard let newId, newId != oldId else { return }
                // First load (oldId == nil) or user is already at the bottom.
                guard oldId == nil || isPinnedToBottom else { return }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(newId, anchor: .bottom)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            messageComposer.disabled(!network.isOnline)
        }
        .navigationTitle(viewModel.conversation?.displayTitle ?? "Messages")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let phone = callPhone {
                    Button {
                        Task {
                            audio.stop()
                            await env.voice.call(
                                phone: phone,
                                customerId: viewModel.conversation?.customer?.id
                            )
                        }
                    } label: {
                        Image(systemName: "phone.fill")
                    }
                    .accessibilityLabel("Call")
                    .disabled(!network.isOnline)
                }
            }
        }
        .task(id: network.isOnline) {
            viewModel.stopPolling()
            await viewModel.load(api: env.apiClient, conversationId: conversationId)
            guard network.isOnline, !Task.isCancelled else { return }
            viewModel.startPolling(api: env.apiClient, conversationId: conversationId)
        }
        .onDisappear { viewModel.stopPolling(); audio.stop() }
        .sheet(isPresented: $showCamera) {
            CameraImagePicker { image in
                Task {
                    guard let data = image.attachmentJPEGData() else { return }
                    await viewModel.uploadAttachment(
                        api: env.apiClient,
                        data: data,
                        fileName: "photo-\(Int(Date().timeIntervalSince1970)).jpg",
                        mimeType: "image/jpeg"
                    )
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: photoItems) { _, items in
            Task { await importPhotos(items, api: env.apiClient) }
        }
    }

    private var callPhone: String? {
        let candidates = [
            viewModel.conversation?.participantPhone,
            viewModel.conversation?.customer?.phone,
        ]
        return candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    private var messageComposer: some View {
        VStack(spacing: 0) {
            if !viewModel.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(viewModel.attachments) { attachment in
                            OutboxAttachmentChip(attachment: attachment) {
                                viewModel.removeAttachment(attachment)
                            }
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.top, 8)
            }

            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    showCamera = true
                } label: {
                    Image(systemName: "camera")
                        .font(.title3)
                        .padding(8)
                }
                .disabled(viewModel.isUploading)

                PhotosPicker(selection: $photoItems, maxSelectionCount: 5, matching: .any(of: [.images, .videos])) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.title3)
                        .padding(8)
                }
                .disabled(viewModel.isUploading)

                TextField("Message", text: $viewModel.draft, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)

                Button {
                    Task {
                        isPinnedToBottom = true
                        await viewModel.send(api: env.apiClient, conversationId: conversationId, scope: scope)
                    }
                } label: {
                    if viewModel.isSending {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                    }
                }
                .disabled(viewModel.isSending || viewModel.isUploading ||
                          (viewModel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && viewModel.attachments.isEmpty))
            }
            .padding()

            if let error = viewModel.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }
        }
        .background(StormTheme.page)
    }

    private func importPhotos(_ items: [PhotosPickerItem], api: APIClient) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "application/octet-stream"
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                await viewModel.uploadAttachment(api: api, data: data, fileName: "attachment.\(ext)", mimeType: mime)
            }
        }
        photoItems = []
    }
}

struct SmsMessageBubble: View {
    let message: MessageDTO

    var body: some View {
        HStack(alignment: .bottom) {
            if message.isOutbound { Spacer(minLength: 48) }
            VStack(alignment: message.isOutbound ? .trailing : .leading, spacing: 4) {
                if message.isOutbound, let senderName = message.sender?.name, !senderName.isEmpty {
                    Text(senderName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    if let media = message.media, !media.isEmpty {
                        MessageMediaGalleryView(media: media)
                    }
                    if let body = message.body, !body.isEmpty, body != "[Media message]" {
                        Text(body)
                            .foregroundStyle(bubbleForeground)
                    }
                }
                .padding(10)
                .background(bubbleBackground)
                .overlay {
                    if !message.isOutbound {
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(StormTheme.ice, lineWidth: 1)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14))
                HStack(spacing: 6) {
                    Text(APIDateFormatting.displayString(from: message.displayDate))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if message.isOutbound, let status = message.deliveryStatus, !status.isEmpty {
                        Text(status.capitalized)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            if !message.isOutbound { Spacer(minLength: 48) }
        }
    }

    private var bubbleBackground: Color {
        message.isOutbound ? StormTheme.brandNavy : Color(.systemBackground)
    }

    private var bubbleForeground: Color {
        message.isOutbound ? .white : StormTheme.navy
    }
}

struct NewSmsConversationView: View {
    @EnvironmentObject private var env: AppEnvironment
    let scope: InboxScope
    var initialContact: InboxContactDTO?
    let onSent: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = NewSmsConversationViewModel()
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showCamera = false

    var body: some View {
        Form {
            Section("Recipient") {
                TextField(scope == .customers ? "Search customers" : "Search team", text: $viewModel.searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { Task { await viewModel.search(api: env.apiClient, scope: scope) } }

                if viewModel.isSearching {
                    ProgressView()
                }

                if scope == .customers {
                    ForEach(viewModel.customerResults) { customer in
                        Button {
                            viewModel.selectedCustomer = customer
                            viewModel.selectedEmployee = nil
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(customer.name)
                                    if let phone = customer.phone {
                                        Text(phone).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if viewModel.selectedCustomer?.id == customer.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(StormTheme.coral)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    ForEach(viewModel.employeeResults) { employee in
                        Button {
                            viewModel.selectedEmployee = employee
                            viewModel.selectedCustomer = nil
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(employee.name)
                                    if let phone = employee.phone {
                                        Text(phone).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if viewModel.selectedEmployee?.id == employee.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(StormTheme.coral)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section("Message") {
                TextField("Type a message", text: $viewModel.draft, axis: .vertical)
                    .lineLimit(3...6)

                if !viewModel.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(viewModel.attachments) { attachment in
                                OutboxAttachmentChip(attachment: attachment) {
                                    viewModel.attachments.removeAll { $0.id == attachment.id }
                                }
                            }
                        }
                    }
                }

                HStack(spacing: 16) {
                    Button {
                        showCamera = true
                    } label: {
                        Label("Take photo", systemImage: "camera")
                    }
                    .disabled(viewModel.isUploading)

                    PhotosPicker(selection: $photoItems, maxSelectionCount: 5, matching: .any(of: [.images, .videos])) {
                        Label("Photo library", systemImage: "photo.on.rectangle")
                    }
                    .disabled(viewModel.isUploading)
                }
            }

            if let error = viewModel.error {
                Section {
                    Text(error).foregroundStyle(.red).font(.caption)
                }
            }
        }
        .navigationTitle("New message")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Send") {
                    Task {
                        if let conversationId = await viewModel.send(api: env.apiClient, scope: scope) {
                            onSent(conversationId)
                        }
                    }
                }
                .disabled(viewModel.isSending || viewModel.isUploading)
            }
        }
        .onAppear {
            if scope == .customers, let contact = initialContact {
                viewModel.selectedCustomer = contact
                viewModel.searchText = contact.name
            }
        }
        .onChange(of: viewModel.searchText) { _, text in
            guard text.count >= 2 else { return }
            Task { await viewModel.search(api: env.apiClient, scope: scope) }
        }
        .sheet(isPresented: $showCamera) {
            CameraImagePicker { image in
                Task {
                    guard let data = image.attachmentJPEGData() else { return }
                    await viewModel.uploadAttachment(
                        api: env.apiClient,
                        data: data,
                        fileName: "photo-\(Int(Date().timeIntervalSince1970)).jpg",
                        mimeType: "image/jpeg"
                    )
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: photoItems) { _, items in
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        let mime = item.supportedContentTypes.first?.preferredMIMEType ?? "application/octet-stream"
                        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                        await viewModel.uploadAttachment(
                            api: env.apiClient,
                            data: data,
                            fileName: "attachment.\(ext)",
                            mimeType: mime
                        )
                    }
                }
                photoItems = []
            }
        }
    }
}

struct OutboxAttachmentChip: View {
    let attachment: PendingOutboxAttachment
    let onRemove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let preview = attachment.previewImage {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFill()
                } else if attachment.mimeType.hasPrefix("video/") {
                    ZStack {
                        StormTheme.ice.opacity(0.4)
                        Image(systemName: "video.fill")
                    }
                } else {
                    ZStack {
                        StormTheme.ice.opacity(0.4)
                        Image(systemName: "doc.fill")
                    }
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.white, .black.opacity(0.6))
            }
            .offset(x: 6, y: -6)
        }
    }
}

typealias MessagesHubView = InboxHubView

private struct SmsThreadBottomPreference: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private enum ThreadEvent: Identifiable {
    case message(MessageDTO)
    case call(CustomerCall)

    var id: String {
        switch self {
        case .message(let value): return value.id
        case .call(let value): return "call-" + value.id
        }
    }

    var timestamp: String {
        switch self {
        case .message(let value): return value.displayDate
        case .call(let value): return value.startedAt
        }
    }
}

private struct CustomerCallsResponse: Decodable {
    let calls: [CustomerCall]
}

private struct CustomerCall: Identifiable, Decodable {
    let id: String
    let startedAt: String
    let direction: String
    let status: String
    let hasRecording: Bool
    let transcript: String?
}

struct CustomerCallHistory: View {
    let customerId: String
    @EnvironmentObject private var env: AppEnvironment
    @State private var calls: [CustomerCall] = []
    @State private var loading = true
    @State private var error: String?
    @StateObject private var audio = RecordingPlayback()

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if loading {
                ProgressView()
            } else if calls.isEmpty && error == nil {
                Text("No calls").foregroundStyle(.secondary)
            }
            ForEach(calls) { call in
                CallRow(call: call, audio: audio)
            }
        }
        .navigationTitle("Call history")
        .task(id: customerId) { await load() }
        .refreshable { await load() }
        .onDisappear { audio.stop() }
    }

    private func load() async {
        audio.stop()
        error = nil
        defer { loading = false }
        do {
            let response: CustomerCallsResponse = try await env.apiClient.get(path: APIPath.customer(customerId) + "/calls")
            guard !Task.isCancelled else { return }
            calls = response.calls
        } catch {
            calls = []
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

}

private struct CallRow: View {
    @EnvironmentObject private var env: AppEnvironment
    let call: CustomerCall
    @ObservedObject var audio: RecordingPlayback

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(call.direction == "INBOUND" ? "Incoming call" : "Outgoing call").font(.headline)
            Text(APIDateFormatting.displayString(from: call.startedAt) + " · " + call.status)
                .font(.caption).foregroundStyle(.secondary)
            if call.hasRecording {
                if audio.selected == call.id, audio.pending == nil {
                    RecordingControls(audio: audio, clock: audio.clock)
                } else {
                    Button {
                        if audio.pending == call.id { audio.stop() } else { audio.play(call, api: env.apiClient) }
                    } label: {
                        if audio.pending == call.id { ProgressView().accessibilityLabel("Cancel download") }
                        else { Label("Play recording", systemImage: "play.fill") }
                    }
                    .buttonStyle(.borderless)
                }
            }
            if let (id, message) = audio.error, id == call.id { Text(message).foregroundStyle(.red) }
            if let transcript = call.transcript, !transcript.isEmpty {
                DisclosureGroup("Transcript") {
                    Text(transcript).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            }
        }.padding(.vertical, 4)
    }
}

private struct RecordingControls: View {
    @ObservedObject var audio: RecordingPlayback
    @ObservedObject var clock: RecordingClock
    @State private var scrub: Double?

    var body: some View {
        HStack(spacing: 10) {
            Button(action: audio.toggle) {
                Image(systemName: audio.playing ? "pause.fill" : "play.fill")
                    .frame(width: 32, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(audio.playing ? "Pause recording" : "Play recording")
            Slider(value: Binding(get: { scrub ?? audio.position }, set: { value in
                if scrub == nil { audio.seek(value) } else { scrub = value }
            }), in: 0...max(0.01, audio.duration), onEditingChanged: { editing in
                if editing { scrub = audio.position }
                else if let target = scrub { audio.seek(target); scrub = nil }
            })
            .accessibilityLabel("Recording position")
            .accessibilityValue(RecordingTime.format(scrub ?? audio.position))
            Text("−" + RecordingTime.format(audio.duration - (scrub ?? audio.position)))
                .font(.caption.monospacedDigit()).fixedSize()
                .accessibilityLabel(RecordingTime.format(audio.duration - (scrub ?? audio.position)) + " remaining")
        }
    }
}

@MainActor
private final class RecordingPlayback: ObservableObject {
    @Published var error: (String, String)?
    private var player: AVAudioPlayer?
    @Published private(set) var selected: String?
    @Published private(set) var pending: String?
    @Published private(set) var playing = false
    let clock = RecordingClock()
    var position: Double { clock.position }
    var duration: Double { player?.duration ?? 0 }
    private var playback: Task<Void, Never>?

    func stop() {
        playback?.cancel()
        player?.stop()
        player = nil
        pending = nil
        selected = nil
        playing = false
        clock.position = 0
    }

    func seek(_ value: Double) {
        guard let player else { return }
        let target = min(duration, max(0, value))
        if target == duration { player.pause(); playing = false }
        player.currentTime = target
        clock.position = target
    }

    func toggle() {
        guard let player else { return }
        if playing {
            player.pause()
            playing = false
        } else {
            if position >= duration { seek(0) }
            playing = player.play()
        }
    }

    func play(_ call: CustomerCall, api: APIClient) {
        stop()
        error = nil
        selected = call.id
        pending = call.id
        playback = Task { [weak self] in
            do {
                let data = try await api.getData(path: "/api/voice/calls/history/\(call.id)/recording")
                try Task.checkCancellation()
                let audio = try AVAudioPlayer(data: data)
                guard self != nil, audio.duration > 0, audio.play() else { throw APIError.server("Playback unavailable") }
                self?.player = audio
                self?.playing = true
                self?.pending = nil
                while self != nil {
                    try await Task.sleep(for: .milliseconds(200))
                    guard self?.playing == true else { continue }
                    if audio.isPlaying { self?.clock.position = audio.currentTime }
                    else {
                        self?.playing = false
                        self?.clock.position = audio.currentTime > 0 ? audio.currentTime : audio.duration
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.stop()
                self?.error = (call.id, "Could not play recording. " + error.localizedDescription)
            }
        }
    }
}

// Progress ticks only invalidate the active row's controls.
@MainActor private final class RecordingClock: ObservableObject {
    @Published var position: Double = 0
}
