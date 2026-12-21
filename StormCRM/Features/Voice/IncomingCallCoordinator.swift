import Foundation

#if canImport(TwilioVoice) && canImport(PushKit) && canImport(CallKit)
import PushKit
import CallKit
import AVFoundation
import TwilioVoice

/// Owns the full incoming-call pipeline on iOS:
///  1. PushKit registers a VoIP token and hands it to Twilio so calls can wake the app.
///  2. When a call comes in, iOS delivers a VoIP push -> Twilio produces a `CallInvite`.
///  3. We immediately report the call to CallKit (required within the push run loop) so the
///     native incoming-call UI rings, including on the lock screen when the app is closed.
///  4. Answering/declining flows through CallKit and is applied to the Twilio call/invite.
///
/// Created on the main queue so all delegate callbacks land on the main thread.
/// Main-thread confined (PushKit queue is `.main`; CallKit delegate queue is nil/main).
final class IncomingCallCoordinator: NSObject, @unchecked Sendable {
    static let shared = IncomingCallCoordinator()

    private let pushRegistry = PKPushRegistry(queue: .main)
    private let callKitProvider: CXProvider
    private let callKitController = CXCallController()
    private let audioDevice = DefaultAudioDevice()
    private var ringbackPlayer: AVAudioPlayer?
    private var outgoingRinging = false
    private var callAudioActive = false

    @MainActor private var voipDeviceToken: Data?
    @MainActor private let tokenSource = VoiceRegistrationTokenSource()
    private var isConfigured = false
    @MainActor private var registeredAccessToken: String?
    @MainActor private var registrationGeneration = 0
    @MainActor private var registrationTask: Task<Void, Never>?

    private var incomingDisplayLabel: String?
    private var activeCallInvite: CallInvite?
    private var activeCall: Call?
    private var activeCallUUID: UUID?
    private var userInitiatedEnd = false

    // Outbound-call state (calls the tech places from the app, routed through CallKit so the
    // audio session activates the same way it does for incoming calls).
    private var isOutgoingCall = false
    private var outgoingHandleLabel: String?
    private var pendingOutgoingConnect: (accessToken: String, params: [String: String])?

    /// Called (on the main thread) when a call connects, with the remote label and whether it was
    /// an incoming call.
    var onCallAccepted: ((_ label: String?, _ isIncoming: Bool) -> Void)?
    /// Called (on the main thread) when the active call/invite ends for any reason.
    var onCallEnded: (() -> Void)?
    /// Called (on the main thread) when a call fails before or during connection.
    var onCallFailed: ((String) -> Void)?
    /// Called (on the main thread) after Twilio VoIP registration succeeds or fails.
    var onVoIPRegistrationUpdated: ((_ succeeded: Bool, _ message: String?) -> Void)?

    override init() {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = false
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.phoneNumber, .generic]
        callKitProvider = CXProvider(configuration: configuration)
        super.init()
        callKitProvider.setDelegate(self, queue: nil)
        audioDevice.isEnabled = false
        // Route Twilio audio through the CallKit-managed session.
        TwilioVoiceSDK.audioDevice = audioDevice
    }

    // MARK: - Lifecycle

    /// Register the PushKit delegate as early as possible (app launch). This must happen before a
    /// VoIP push is delivered so we can report the incoming call to CallKit on a cold launch.
    /// Safe to call without an authenticated session.
    func configure() {
        guard !isConfigured else { return }
        isConfigured = true
        pushRegistry.delegate = self
        pushRegistry.desiredPushTypes = [.voIP]
    }

    /// Provide the Twilio access-token source and register this device for incoming calls.
    /// `accessTokenProvider` returns a fresh token (issued with a Push Credential grant).
    @MainActor func start(accessTokenProvider: @escaping @MainActor () async -> String?) {
        configure()
        tokenSource.replace(with: accessTokenProvider)
        refreshRegistration()
    }

    /// Stop receiving incoming calls (e.g. on logout) and unregister the VoIP token from Twilio.
    @MainActor func stop() async {
        let previousTokenProvider = tokenSource.clear()
        registrationGeneration += 1
        // Finish any old registration before a different company's identity can register.
        await registrationTask?.value
        registrationTask = nil
        // Unregister while the old account is still selected, using a fresh token
        // if the original registration token has already expired.
        let unregisterToken = await previousTokenProvider?() ?? registeredAccessToken
        if let token = unregisterToken, let deviceToken = voipDeviceToken {
            await unregisterFromTwilio(token: token, deviceToken: deviceToken)
        }
        registeredAccessToken = nil
    }

    /// Refresh the Twilio registration with a new access token (call after token refresh).
    func refreshRegistration() {
        Task { @MainActor in self.queueRegistration() }
    }

    @MainActor private func queueRegistration() {
        guard tokenSource.isConfigured else { return }
        let previous = registrationTask
        registrationTask = Task {
            await previous?.value
            await self.registerWithTwilio()
        }
    }

    // MARK: - Twilio registration

    @MainActor private func registerWithTwilio() async {
        let generation = registrationGeneration
        guard let voipDeviceToken else {
            await notifyVoIPRegistration(succeeded: false, message: "Waiting for VoIP push token from iOS")
            return
        }
        let suppliedToken = await tokenSource.token()
        guard generation == registrationGeneration else { return }
        guard let token = suppliedToken else {
            await notifyVoIPRegistration(succeeded: false, message: "Voice token unavailable for registration")
            return
        }
        guard generation == registrationGeneration else { return }

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                TwilioVoiceSDK.register(accessToken: token, deviceToken: voipDeviceToken) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
            registeredAccessToken = token
            guard generation == registrationGeneration else { return }
            await notifyVoIPRegistration(succeeded: true, message: nil)
        } catch {
            guard generation == registrationGeneration else { return }
            print("Twilio VoIP register failed:", error.localizedDescription)
            await notifyVoIPRegistration(succeeded: false, message: error.localizedDescription)
        }
    }

    private func unregisterFromTwilio(token: String, deviceToken: Data) async {
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                TwilioVoiceSDK.unregister(accessToken: token, deviceToken: deviceToken) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        } catch {
            print("Twilio VoIP unregister failed:", error.localizedDescription)
        }
    }

    private func notifyVoIPRegistration(succeeded: Bool, message: String?) async {
        let callback = onVoIPRegistrationUpdated
        await MainActor.run {
            callback?(succeeded, message)
        }
    }

    // MARK: - CallKit reporting

    private func reportIncomingCall(from: String, displayName: String, uuid: UUID) {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: from.hasPrefix("+") ? .phoneNumber : .generic, value: from)
        update.localizedCallerName = displayName
        update.hasVideo = false
        update.supportsDTMF = true
        update.supportsHolding = false
        let onFailed = onCallFailed
        callKitProvider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            if let error {
                print("CallKit reportNewIncomingCall failed:", error.localizedDescription)
                onFailed?(error.localizedDescription)
                self?.clearActiveCallState()
            }
        }
    }

    private func endCallKitCall(_ uuid: UUID) {
        let endAction = CXEndCallAction(call: uuid)
        callKitController.request(CXTransaction(action: endAction)) { error in
            if let error {
                print("CallKit end request failed:", error.localizedDescription)
            }
        }
    }

    /// Called by the softphone UI ("End" button) so CallKit and Twilio stay in sync.
    func endActiveCallFromUI() {
        if let uuid = activeCallUUID {
            endCallKitCall(uuid)
        }
    }

    // MARK: - Outbound calls

    /// Place an outbound call through CallKit. Routing outbound calls through the same CallKit +
    /// audio-device pipeline as incoming calls is what activates the audio session (via
    /// `provider(_:didActivate:)`), so the Twilio call can reach the connected state instead of
    /// hanging in "Connecting…", and the End/Mute controls stay in sync.
    func startOutgoingCall(handleLabel: String, accessToken: String, params: [String: String]) {
        guard !hasActiveCall else {
            onCallFailed?("A call is already ringing or active")
            return
        }
        configure()

        let uuid = UUID()
        activeCallUUID = uuid
        isOutgoingCall = true
        outgoingHandleLabel = handleLabel
        pendingOutgoingConnect = (accessToken, params)

        let handle = CXHandle(type: .generic, value: handleLabel)
        let startAction = CXStartCallAction(call: uuid, handle: handle)
        startAction.isVideo = false
        let onFailed = onCallFailed
        callKitController.request(CXTransaction(action: startAction)) { [weak self] error in
            if let error {
                print("CallKit start call failed:", error.localizedDescription)
                onFailed?(error.localizedDescription)
                self?.clearActiveCallState()
            }
        }
    }

    /// Whether an incoming call is currently ringing or connected.
    var hasActiveCall: Bool { activeCall != nil || activeCallInvite != nil || activeCallUUID != nil }

    /// Mute toggle for the in-app call bar.
    func setMuted(_ muted: Bool) {
        activeCall?.isMuted = muted
    }

    private func stopRingback() {
        ringbackPlayer?.stop()
        ringbackPlayer = nil
        outgoingRinging = false
    }

    private func playRingbackIfNeeded() {
        guard outgoingRinging, callAudioActive, ringbackPlayer == nil else { return }
        // US ringback cadence: two seconds of 440/480 Hz, four seconds of silence.
        let rate = 8000
        var pcm = Data()
        func append16(_ value: UInt16, to data: inout Data) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        for sample in 0..<(rate * 6) {
            let time = Double(sample) / Double(rate)
            let edge = min(1.0, min(time / 0.01, (2.0 - time) / 0.01))
            let signal = time < 2 ? max(0, edge) * 0.16 * (sin(2 * .pi * 440 * time) + sin(2 * .pi * 480 * time)) : 0
            append16(UInt16(bitPattern: Int16(signal * Double(Int16.max))), to: &pcm)
        }
        var wav = Data("RIFF".utf8)
        func append32(_ value: UInt32) { var little = value.littleEndian; withUnsafeBytes(of: &little) { wav.append(contentsOf: $0) } }
        append32(UInt32(pcm.count + 36)); wav.append(Data("WAVEfmt ".utf8)); append32(16)
        append16(1, to: &wav); append16(1, to: &wav); append32(UInt32(rate)); append32(UInt32(rate * 2))
        append16(2, to: &wav); append16(16, to: &wav); wav.append(Data("data".utf8)); append32(UInt32(pcm.count)); wav.append(pcm)
        do {
            let player = try AVAudioPlayer(data: wav)
            player.numberOfLoops = -1
            player.prepareToPlay()
            ringbackPlayer = player
            player.play()
        } catch { onCallFailed?("Could not play ringback: \(error.localizedDescription)") }
    }

    private func clearActiveCallState() {
        guard activeCall != nil || activeCallInvite != nil || activeCallUUID != nil else { return }
        incomingDisplayLabel = nil
        stopRingback()
        activeCallInvite = nil
        activeCall = nil
        activeCallUUID = nil
        userInitiatedEnd = false
        isOutgoingCall = false
        outgoingHandleLabel = nil
        pendingOutgoingConnect = nil
        onCallEnded?()
    }
}

// MARK: - PushKit (VoIP)

extension IncomingCallCoordinator: PKPushRegistryDelegate {
    func pushRegistry(
        _ registry: PKPushRegistry,
        didUpdate pushCredentials: PKPushCredentials,
        for type: PKPushType
    ) {
        guard type == .voIP else { return }
        let token = pushCredentials.token
        Task { @MainActor in
            self.voipDeviceToken = token
            self.queueRegistration()
        }
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        Task { @MainActor in
            self.registrationGeneration += 1
            let deviceToken = self.voipDeviceToken
            self.voipDeviceToken = nil
            await self.registrationTask?.value
            self.registrationTask = nil
            if let token = self.registeredAccessToken, let deviceToken {
                await self.unregisterFromTwilio(token: token, deviceToken: deviceToken)
            }
            self.registeredAccessToken = nil
        }
    }

    func pushRegistry(
        _ registry: PKPushRegistry,
        didReceiveIncomingPushWith payload: PKPushPayload,
        for type: PKPushType,
        completion: @escaping () -> Void
    ) {
        guard type == .voIP else {
            completion()
            return
        }
        // Twilio parses the push and calls back into our NotificationDelegate. We MUST report
        // an incoming call to CallKit before this returns, otherwise iOS terminates the app.
        TwilioVoiceSDK.handleNotification(payload.dictionaryPayload, delegate: self, delegateQueue: nil)
        completion()
    }
}

// MARK: - Twilio call-invite handling

extension IncomingCallCoordinator: NotificationDelegate {
    func callInviteReceived(callInvite: CallInvite) {
        // If we're already handling a call, reject the newcomer (single-line phone).
        if activeCallInvite != nil || activeCall != nil {
            callInvite.reject()
            return
        }
        let uuid = callInvite.uuid
        activeCallInvite = callInvite
        activeCallUUID = uuid
        let parameters = callInvite.customParameters ?? [:]
        let phone = parameters["callerPhone"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let caller = parameters["callerName"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let company = parameters["companyName"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let from = phone.flatMap { $0.isEmpty ? nil : $0 } ?? callInvite.from ?? "Unknown caller"
        let name = caller.flatMap { $0.isEmpty ? nil : $0 } ?? from
        let label = [name, company].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        incomingDisplayLabel = label
        reportIncomingCall(from: from, displayName: label, uuid: uuid)
    }

    func cancelledCallInviteReceived(cancelledCallInvite: CancelledCallInvite, error: Error) {
        guard let uuid = activeCallUUID, activeCallInvite?.callSid == cancelledCallInvite.callSid else {
            return
        }
        endCallKitCall(uuid)
    }
}

// MARK: - Twilio active-call delegate

extension IncomingCallCoordinator: CallDelegate {
    func callDidStartRinging(call: Call) {
        guard isOutgoingCall else { return }
        outgoingRinging = true
        playRingbackIfNeeded()
    }

    func callDidConnect(call: Call) {
        stopRingback()
        if isOutgoingCall, let uuid = activeCallUUID {
            callKitProvider.reportOutgoingCall(with: uuid, connectedAt: Date())
        }
        let label = isOutgoingCall ? outgoingHandleLabel : (incomingDisplayLabel ?? call.from ?? activeCallInvite?.from)
        onCallAccepted?(label, !isOutgoingCall)
    }

    func callDidFailToConnect(call: Call, error: Error) {
        stopRingback()
        print("Call failed to connect:", error.localizedDescription)
        onCallFailed?(error.localizedDescription)
        if let uuid = activeCallUUID {
            callKitProvider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
        }
        clearActiveCallState()
    }

    func callDidDisconnect(call: Call, error: Error?) {
        stopRingback()
        // Only report an out-of-band end to CallKit when the call dropped remotely; a local
        // end already went through a fulfilled CXEndCallAction.
        if !userInitiatedEnd, let uuid = activeCallUUID {
            callKitProvider.reportCall(with: uuid, endedAt: Date(), reason: error == nil ? .remoteEnded : .failed)
        }
        clearActiveCallState()
    }
}

// MARK: - CallKit provider delegate

extension IncomingCallCoordinator: CXProviderDelegate {
    func providerDidReset(_ provider: CXProvider) {
        stopRingback()
        callAudioActive = false
        audioDevice.isEnabled = false
        activeCall?.disconnect()
        activeCallInvite?.reject()
        clearActiveCallState()
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard let pending = pendingOutgoingConnect else {
            onCallFailed?("Outgoing call was not ready to connect")
            action.fail()
            return
        }
        // Keep our audio device disabled until CallKit activates the session in didActivate.
        audioDevice.isEnabled = false
        // Configure the play-and-record session before CallKit tries to activate it.
        audioDevice.block()
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())

        let options = ConnectOptions(accessToken: pending.accessToken) { builder in
            builder.params = pending.params
            builder.uuid = action.callUUID
        }
        activeCall = TwilioVoiceSDK.connect(options: options, delegate: self)
        pendingOutgoingConnect = nil
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        guard let invite = activeCallInvite else {
            action.fail()
            return
        }
        // CallKit will activate the audio session next; keep our device disabled until then.
        audioDevice.isEnabled = false
        audioDevice.block()
        let options = AcceptOptions(callInvite: invite) { _ in }
        // Accept with `self` as the delegate so we can drive CallKit + the in-app UI.
        activeCall = invite.accept(options: options, delegate: self)
        activeCallInvite = nil
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        stopRingback()
        if let call = activeCall {
            // Let the disconnect delegate perform cleanup; don't double-report to CallKit.
            userInitiatedEnd = true
            call.disconnect()
        } else {
            activeCallInvite?.reject()
            clearActiveCallState()
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        activeCall?.isMuted = action.isMuted
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        audioDevice.isEnabled = true
        callAudioActive = true
        playRingbackIfNeeded()
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        callAudioActive = false
        ringbackPlayer?.stop()
        ringbackPlayer = nil
        audioDevice.isEnabled = false
    }
}
#endif
