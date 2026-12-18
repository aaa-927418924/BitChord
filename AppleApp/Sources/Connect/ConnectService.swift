import Foundation
import Network
import Observation

struct ConnectPeer: Identifiable, Equatable {
    let id: String
    var name: String
    let platform: String
    let form: String
}

struct ConnectPairingRequest: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let platform: String
    let form: String
    let code: String
}

struct ConnectHello {
    let id: String
    let name: String
    let platform: String
    let form: String
    let app: String
    let nonce: Data
}

/// One BitChord Connect session with a computer: the listener side of
/// `desktop/src/connect/link.ts`. The phone listens, the computer dials.
@MainActor
final class ConnectSession {
    enum Phase {
        case awaitingHello
        case awaitingAuth
        case pairing
        case awaitingReady
        case session
    }

    let key = UUID()
    let connection: NWConnection
    let networkQueue: DispatchQueue
    weak var service: ConnectService?
    var phase: Phase = .awaitingHello
    var clientHello: ConnectHello?
    var serverNonce: Data?
    var channel: ConnectChannel?
    var registered = false
    var closed = false

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.networkQueue = queue
    }

    var peerId: String? { clientHello?.id }

    var peerName: String {
        guard let hello = clientHello else { return "Computer" }
        return ConnectStore.find(hello.id)?.name ?? hello.name
    }

    func start(service: ConnectService) {
        self.service = service
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    self.receiveNext()
                case .failed(let error):
                    self.service?.connectionClosed(self, reason: error.localizedDescription)
                case .cancelled:
                    self.service?.connectionClosed(self, reason: "closed")
                default:
                    break
                }
            }
        }
        connection.start(queue: networkQueue)
    }

    private func receiveNext() {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            let opcode = metadata?.opcode
            let content = data ?? Data()
            Task { @MainActor in
                if let error {
                    self.service?.connectionClosed(self, reason: error.localizedDescription)
                    return
                }
                if opcode == .close {
                    self.service?.connectionClosed(self, reason: "closed")
                    return
                }
                if let opcode {
                    self.service?.receive(opcode: opcode, data: content, from: self)
                }
                if !self.closed {
                    self.receiveNext()
                }
            }
        }
    }

    func sendText(_ wire: [String: Any]) {
        guard !closed, let data = ConnectJSON.encode(wire) else { return }
        send(data, opcode: .text)
    }

    func sendBinary(_ data: Data) {
        guard !closed else { return }
        send(data, opcode: .binary)
    }

    func sendSealed(_ wire: [String: Any]) {
        guard let channel, let plain = ConnectJSON.encode(wire), let frame = channel.seal(plain) else { return }
        sendBinary(frame)
    }

    func sendSealedPayload(_ plain: Data) {
        guard let channel, let frame = channel.seal(plain) else { return }
        sendBinary(frame)
    }

    private func send(_ data: Data, opcode: NWProtocolWebSocket.Opcode) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: "connect", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    func close(_ reason: String = "bye") {
        guard !closed else { return }
        closed = true
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = .protocolCode(.normalClosure)
        let context = NWConnection.ContentContext(identifier: "connect-close", metadata: [metadata])
        let connection = self.connection
        connection.send(content: Data(reason.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

@MainActor
private final class PendingPairing {
    let session: ConnectSession
    let client: ConnectHello
    let key: Data
    let request: ConnectPairingRequest
    var timeoutTask: Task<Void, Never>?

    init(session: ConnectSession, client: ConnectHello, key: Data, request: ConnectPairingRequest) {
        self.session = session
        self.client = client
        self.key = key
        self.request = request
    }
}

/// BitChord Connect on this device: advertises over Bonjour, accepts the
/// desktop's WebSocket link, handles pairing and runs the session. While a
/// computer is connected it publishes this device's playback and obeys the
/// desktop's controls; a Load from the desktop hands playback over here.
@MainActor
@Observable
final class ConnectService {
    static let shared = ConnectService()

    private(set) var enabled: Bool
    private(set) var name: String
    private(set) var pairedComputers: [PairedComputer]
    private(set) var peers: [ConnectPeer] = []
    private(set) var pairingRequest: ConnectPairingRequest?
    private(set) var listeningPort: UInt16?
    private(set) var unavailableReason: String?
    /// The devices the hub offers in its picker, and which one is playing.
    private(set) var targets: [ConnectTarget] = []
    private(set) var activeTargetId: String?
    /// Relay mode: the configured server base URL, connection state and enrolled devices.
    private(set) var relayURL: String?
    private(set) var relayStatus: ConnectRelayStatus = .disabled
    private(set) var relayError: String?
    private(set) var relayDevices: [ConnectRelayDevice] = []

    @ObservationIgnored private weak var controller: PlaybackController?
    @ObservationIgnored private weak var toast: ToastCenter?
    @ObservationIgnored private var listening = false
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var connections: [UUID: ConnectSession] = [:]
    @ObservationIgnored private var sessions: [String: ConnectSession] = [:]
    @ObservationIgnored private var pendingPairing: PendingPairing?
    @ObservationIgnored private var publisher: Task<Void, Never>?
    @ObservationIgnored private var lastQueueKey = ""
    @ObservationIgnored private var lastReplayRevision = -1
    @ObservationIgnored private var lastReplaySentAt = Date.distantPast
    @ObservationIgnored private var windowStart = 0
    @ObservationIgnored private var listenerAttempt = 0
    @ObservationIgnored private var listenerUseAnyPort = false
    @ObservationIgnored private var listenerReady = false
    @ObservationIgnored private var listenerRetryTask: Task<Void, Never>?
    @ObservationIgnored private let networkQueue = DispatchQueue(label: "app.bitchord.connect")
    /// The desktop connection that relays the active device's state.
    @ObservationIgnored private var hubSession: ConnectSession?
    @ObservationIgnored private var remotePeerId: String?
    @ObservationIgnored private var remoteState: ConnectState?
    @ObservationIgnored private var remoteQueue: ConnectQueue?
    @ObservationIgnored private var remoteQueues: [String: ConnectQueue] = [:]
    @ObservationIgnored private var suspendedForBackground = false
    @ObservationIgnored private var pendingSelfSelection = false
    @ObservationIgnored private var selfSelectionTimeout: Task<Void, Never>?
    @ObservationIgnored private var mirrorRestoreTask: Task<Void, Never>?
    @ObservationIgnored private var relayTask: URLSessionWebSocketTask?
    @ObservationIgnored private var relaySession: URLSession?
    @ObservationIgnored private var relayReceiveTask: Task<Void, Never>?
    @ObservationIgnored private var relayReconnectTask: Task<Void, Never>?
    @ObservationIgnored private var relayConnectTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var relayReconnectAttempt = 0
    @ObservationIgnored private var relayAuthBlocked = false
    @ObservationIgnored private var relayPendingInvite: String?
    @ObservationIgnored private var relayPresence = "foreground"
    @ObservationIgnored private var relayActiveId: String?

    private init() {
        enabled = ConnectStore.enabled
        name = ConnectStore.defaultName
        pairedComputers = ConnectStore.paired()
        relayURL = ConnectStore.relayURL
        relayStatus = ConnectStore.relayURL == nil ? .disabled : (ConnectStore.enabled ? .connecting : .disabled)
        targets = [ConnectTarget(
            id: ConnectStore.deviceId,
            name: ConnectStore.defaultName,
            platform: ConnectStore.platform,
            form: ConnectStore.form
        )]
    }

    var isRelayMode: Bool { relayURL != nil }

    // MARK: - Lifecycle

    func start(controller: PlaybackController, toast: ToastCenter) {
        self.controller = controller
        self.toast = toast
        controller.connectRemote = self
        guard enabled else { return }
        if isRelayMode {
            startRelayConnection()
        } else if !listening {
            startListener()
        }
    }

    /// The listener may have been suspended by iOS while the app was in the
    /// background. If a session survived, ask the hub for one immediate full
    /// snapshot; otherwise give Bonjour/TCP a fresh start. Relay mode keeps
    /// the socket alive while playing and reconnects on return.
    func resumeAfterForeground() {
        guard enabled else { return }
        if isRelayMode {
            relayPresence = "foreground"
            if relayStatus == .connected {
                sendRelay(ConnectJSON.presence(phase: "foreground"))
                startPublisherIfNeeded()
                publish(force: true)
                sendReplaySync(to: [])
                if controller?.isConnectMirroring == true || remotePeerId != nil {
                    reconcileRelayActive(relayActiveId)
                }
            } else if !relayAuthBlocked && relayStatus != .needsSetup {
                startRelayConnection()
            }
            return
        }
        suspendedForBackground = false
        if let session = hubSession ?? sessions.values.first {
            mirrorRestoreTask?.cancel()
            mirrorRestoreTask = nil
            startPublisherIfNeeded()
            session.sendSealed(ConnectJSON.sync(active: true))
            publish(force: true)
        } else {
            restartListener()
            if controller?.isConnectMirroring == true || remotePeerId != nil {
                scheduleMirrorRestoreAfterDisconnect()
            }
        }
    }

    /// Stop app-level sync while the phone is in the background in legacy LAN
    /// mode. Relay mode continues lightweight sync while music is playing so
    /// other devices keep seeing track changes, play/pause and Replay.
    func prepareForBackground() {
        guard enabled else { return }
        if isRelayMode {
            relayPresence = "background"
            sendRelay(ConnectJSON.presence(phase: "background"))
            startPublisherIfNeeded()
            return
        }
        suspendedForBackground = true
        let message = ConnectJSON.sync(active: false)
        for session in sessions.values {
            session.sendSealed(message)
        }
        stopPublisher()
        mirrorRestoreTask?.cancel()
        mirrorRestoreTask = nil
    }

    /// Called when the Connect settings screen appears. Starts a listener if
    /// none is running, or retries one that is still waiting for the network.
    func ensureStarted() {
        guard enabled else { return }
        if isRelayMode {
            if relayTask == nil && relayReconnectTask == nil && relayStatus != .connected && !relayAuthBlocked {
                startRelayConnection()
            }
            return
        }
        if !listening || listener == nil || (!listenerReady && listenerRetryTask == nil) {
            restartListener()
        }
    }

    func setEnabled(_ on: Bool) {
        guard enabled != on else { return }
        ConnectStore.enabled = on
        enabled = on
        if isRelayMode {
            if on {
                startRelayConnection()
            } else {
                stopRelayConnection(nextStatus: .disabled, stopPublishing: true)
                targets = [ConnectTarget(
                    id: ConnectStore.deviceId, name: name,
                    platform: ConnectStore.platform, form: ConnectStore.form
                )]
                activeTargetId = nil
                remoteQueues.removeAll()
                if controller?.isConnectMirroring == true || remotePeerId != nil {
                    exitRemoteMirror(restoreLocal: true)
                }
            }
            return
        }
        if on {
            startListener()
        } else {
            stopListener()
        }
    }

    func rename(_ newName: String) {
        ConnectStore.customName = newName
        name = ConnectStore.defaultName
        let selfTarget = ConnectTarget(
            id: ConnectStore.deviceId, name: name,
            platform: ConnectStore.platform, form: ConnectStore.form
        )
        if let index = targets.firstIndex(where: { $0.id == ConnectStore.deviceId }) {
            targets[index] = selfTarget
        } else {
            targets.insert(selfTarget, at: 0)
        }
        if let index = relayDevices.firstIndex(where: { $0.id == ConnectStore.deviceId }) {
            relayDevices[index].name = name
        }
        for session in sessions.values {
            session.sendSealed(ConnectJSON.device(name: name))
        }
        if isRelayMode {
            sendRelay(ConnectJSON.device(name: name))
        }
        if listening, let listener {
            listener.service = makeService()
        }
    }

    func forget(_ id: String) {
        if isRelayMode {
            sendRelay(ConnectJSON.revoke(deviceId: id))
            return
        }
        ConnectStore.forget(id)
        pairedComputers = ConnectStore.paired()
        sessions[id]?.close("forgotten")
    }

    // MARK: - Pairing

    func acceptPairing() {
        guard let pending = pendingPairing else {
            pairingRequest = nil
            return
        }
        pending.timeoutTask?.cancel()
        pendingPairing = nil
        pairingRequest = nil
        let client = pending.client
        ConnectStore.remember(PairedComputer(
            id: client.id,
            name: client.name,
            platform: client.platform,
            form: client.form,
            key: pending.key.base64EncodedString(),
            pairedAt: Date().timeIntervalSince1970 * 1000
        ))
        pairedComputers = ConnectStore.paired()
        guard let serverNonce = pending.session.serverNonce else {
            pending.session.close("protocol")
            return
        }
        let keys = ConnectCrypto.sessionKeys(pairingKey: pending.key, clientNonce: client.nonce, serverNonce: serverNonce)
        pending.session.channel = ConnectChannel(sendKey: keys.s2c, receiveKey: keys.c2s)
        pending.session.phase = .awaitingReady
        pending.session.sendSealed(ConnectJSON.ready(name: name))
    }

    func declinePairing() {
        guard let pending = pendingPairing else {
            pairingRequest = nil
            return
        }
        pending.timeoutTask?.cancel()
        pendingPairing = nil
        pairingRequest = nil
        pending.session.sendText(ConnectJSON.error(code: "declined"))
        pending.session.close("declined")
    }

    private func timeoutPairing(_ id: UUID) {
        guard let pending = pendingPairing, pending.request.id == id else { return }
        pendingPairing = nil
        pairingRequest = nil
        pending.session.sendText(ConnectJSON.error(code: "declined"))
        pending.session.close("timeout")
    }

    // MARK: - Bonjour + WebSocket listener

    private func restartListener() {
        listenerRetryTask?.cancel()
        listenerRetryTask = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        listening = false
        listenerReady = false
        listenerAttempt = 0
        listenerUseAnyPort = false
        if enabled {
            startListener()
        }
    }

    private func startListener() {
        guard !listening else { return }
        unavailableReason = nil
        let parameters = NWParameters(tls: nil)
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = true
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        websocket.maximumMessageSize = 2 * 1024 * 1024
        websocket.setClientRequestHandler(networkQueue) { _, _ in
            NWProtocolWebSocket.Response(status: .accept, subprotocol: nil, additionalHeaders: nil)
        }
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        do {
            let listener: NWListener
            if !listenerUseAnyPort, let port = NWEndpoint.Port(rawValue: ConnectProtocol.defaultPort) {
                listener = try NWListener(using: parameters, on: port)
            } else {
                listener = try NWListener(using: parameters, on: .any)
            }
            listener.service = makeService()
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.listenerStateChanged(state) }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            self.listener = listener
            listening = true
            listener.start(queue: networkQueue)
        } catch {
            listening = false
            listenerReady = false
            unavailableReason = error.localizedDescription
            scheduleListenerRetry()
        }
    }

    private func scheduleListenerRetry() {
        listenerRetryTask?.cancel()
        listenerAttempt += 1
        if listenerAttempt > 2 {
            listenerAttempt = 0
            listenerUseAnyPort = false
            return
        }
        // Retry the advertised default port once after a short delay; only
        // then fall back to an ephemeral port.
        listenerUseAnyPort = listenerAttempt >= 2
        listenerRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, self.enabled, !self.listening else { return }
            self.listenerRetryTask = nil
            self.startListener()
        }
    }

    private func listenerStateChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            listening = true
            listenerReady = true
            listeningPort = listener?.port?.rawValue
            unavailableReason = nil
            listenerAttempt = 0
        case .waiting(let error):
            listening = true
            listenerReady = false
            listeningPort = nil
            unavailableReason = error.localizedDescription
        case .failed(let error):
            listener?.stateUpdateHandler = nil
            listener?.newConnectionHandler = nil
            listener?.cancel()
            listener = nil
            listening = false
            listenerReady = false
            listeningPort = nil
            unavailableReason = error.localizedDescription
            scheduleListenerRetry()
        case .cancelled:
            listening = false
            listenerReady = false
            listeningPort = nil
        default:
            break
        }
    }

    private func stopListener() {
        listenerRetryTask?.cancel()
        listenerRetryTask = nil
        listening = false
        listenerReady = false
        listeningPort = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        listenerAttempt = 0
        listenerUseAnyPort = false
        pendingPairing?.timeoutTask?.cancel()
        pendingPairing = nil
        pairingRequest = nil
        stopPublisher()
        mirrorRestoreTask?.cancel()
        mirrorRestoreTask = nil
        selfSelectionTimeout?.cancel()
        selfSelectionTimeout = nil
        pendingSelfSelection = false
        suspendedForBackground = false
        exitRemoteMirror(restoreLocal: true)
        hubSession = nil
        remoteQueues.removeAll()
        targets = [ConnectTarget(
            id: ConnectStore.deviceId, name: name,
            platform: ConnectStore.platform, form: ConnectStore.form
        )]
        activeTargetId = nil
        let open = Array(connections.values)
        connections.removeAll()
        sessions.removeAll()
        peers.removeAll()
        for session in open {
            session.close("off")
        }
    }

    // MARK: - Relay mode (Tailscale server)

    /// Saves a validated relay URL and connects (or reconnects). Returns an
    /// error message for the settings page when the address is invalid.
    @discardableResult
    func setRelayURL(_ raw: String) -> String? {
        let address: ConnectRelayAddress
        do {
            address = try ConnectRelayAddressParser.parse(raw)
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "That doesn’t look like a server address."
        }
        let changed = address.base != relayURL
        let wasRelay = relayURL != nil
        if changed {
            ConnectStore.relayToken = nil
            relayDevices = []
            relayActiveId = nil
            remoteQueues.removeAll()
            if controller?.isConnectMirroring == true || remotePeerId != nil {
                exitRemoteMirror(restoreLocal: true)
            }
        }
        ConnectStore.relayURL = address.base
        relayURL = address.base
        relayPendingInvite = nil
        relayAuthBlocked = false
        relayError = nil
        if !wasRelay {
            stopListener()
        }
        guard enabled else {
            stopRelayConnection(nextStatus: .disabled, stopPublishing: true)
            return nil
        }
        startRelayConnection()
        return nil
    }

    func submitRelayInvite(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        relayPendingInvite = trimmed
        relayAuthBlocked = false
        relayError = nil
        guard enabled, isRelayMode else { return }
        startRelayConnection()
    }

    func removeRelayServer() {
        stopRelayConnection(nextStatus: .disabled, stopPublishing: true)
        ConnectStore.relayURL = nil
        ConnectStore.relayToken = nil
        relayURL = nil
        relayPendingInvite = nil
        relayError = nil
        relayDevices = []
        relayActiveId = nil
        targets = [ConnectTarget(
            id: ConnectStore.deviceId, name: name,
            platform: ConnectStore.platform, form: ConnectStore.form
        )]
        activeTargetId = nil
        remoteQueues.removeAll()
        if controller?.isConnectMirroring == true || remotePeerId != nil {
            exitRemoteMirror(restoreLocal: true)
        }
        if enabled { startListener() }
    }

    /// Forget this device's relay token locally. A new setup code is required
    /// to enroll it again; other devices keep their pairing.
    func signOutRelay() {
        guard isRelayMode else { return }
        ConnectStore.relayToken = nil
        stopRelayConnection(nextStatus: .needsSetup, stopPublishing: true)
        relayAuthBlocked = true
        relayError = "Enter a new setup code to register this device again."
        relayDevices = []
        relayActiveId = nil
        targets = [ConnectTarget(
            id: ConnectStore.deviceId, name: name,
            platform: ConnectStore.platform, form: ConnectStore.form
        )]
        activeTargetId = nil
        remoteQueues.removeAll()
        if controller?.isConnectMirroring == true || remotePeerId != nil {
            exitRemoteMirror(restoreLocal: true)
        }
    }

    private func startRelayConnection() {
        guard enabled, let base = relayURL else { return }
        let address: ConnectRelayAddress
        do {
            address = try ConnectRelayAddressParser.parse(base)
        } catch {
            relayStatus = .error
            relayError = (error as? LocalizedError)?.errorDescription ?? "That doesn’t look like a server address."
            return
        }
        guard !relayAuthBlocked else { return }
        relayReconnectTask?.cancel()
        relayReconnectTask = nil
        relayConnectTimeoutTask?.cancel()
        relayConnectTimeoutTask = nil
        relayReceiveTask?.cancel()
        relayReceiveTask = nil
        let old = relayTask
        relayTask = nil
        old?.cancel(with: .goingAway, reason: nil)
        relaySession?.invalidateAndCancel()
        relaySession = nil

        relayError = nil
        relayStatus = .connecting
        let session = URLSession(configuration: .ephemeral)
        relaySession = session
        let task = session.webSocketTask(with: address.socket)
        task.maximumMessageSize = 8 * 1024 * 1024
        relayTask = task
        task.resume()

        let token = relayPendingInvite == nil ? ConnectStore.relayToken : nil
        let hello = ConnectJSON.relayHello(
            id: ConnectStore.deviceId,
            name: name,
            platform: ConnectStore.platform,
            form: ConnectStore.form,
            app: ConnectStore.appVersion,
            token: token,
            invite: relayPendingInvite
        )
        _ = sendRelayRaw(hello, requireConnected: false)

        relayConnectTimeoutTask = Task { @MainActor [weak self, weak task] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self, let task,
                  self.relayTask === task, self.relayStatus == .connecting else { return }
            self.handleRelayTransportFailure(task: task)
        }
        relayReceiveTask = Task { @MainActor [weak self, weak task] in
            guard let self, let task else { return }
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard self.relayTask === task else { return }
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: continue
                    }
                    self.handleRelayIncoming(data)
                } catch {
                    if Task.isCancelled { return }
                    self.handleRelayTransportFailure(task: task)
                    return
                }
            }
        }
    }

    private func stopRelayConnection(nextStatus: ConnectRelayStatus, stopPublishing: Bool) {
        relayReconnectTask?.cancel()
        relayReconnectTask = nil
        relayConnectTimeoutTask?.cancel()
        relayConnectTimeoutTask = nil
        relayReceiveTask?.cancel()
        relayReceiveTask = nil
        let task = relayTask
        relayTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        relaySession?.invalidateAndCancel()
        relaySession = nil
        relayReconnectAttempt = 0
        relayAuthBlocked = false
        relayPendingInvite = nil
        relayError = nil
        relayStatus = nextStatus
        relayPresence = "foreground"
        relayDevices = []
        relayActiveId = nil
        if stopPublishing { stopPublisher() }
    }

    @discardableResult
    private func sendRelayRaw(_ wire: [String: Any], requireConnected: Bool = true) -> Bool {
        if requireConnected {
            guard relayStatus == .connected else { return false }
        }
        guard let task = relayTask,
              let data = ConnectJSON.encode(wire),
              let text = String(data: data, encoding: .utf8) else { return false }
        sendRelayText(text, task: task)
        return true
    }

    @discardableResult
    private func sendRelay(_ wire: [String: Any]) -> Bool {
        sendRelayRaw(wire)
    }

    private func sendRelayTextData(_ data: Data) -> Bool {
        guard relayStatus == .connected,
              let task = relayTask,
              let text = String(data: data, encoding: .utf8) else { return false }
        sendRelayText(text, task: task)
        return true
    }

    private func sendRelayText(_ text: String, task: URLSessionWebSocketTask) {
        task.send(.string(text)) { [weak self, weak task] error in
            guard error != nil else { return }
            Task { @MainActor [weak self, weak task] in
                guard let self, let task, self.relayTask === task else { return }
                self.handleRelayTransportFailure(task: task)
            }
        }
    }

    private func handleRelayTransportFailure(task: URLSessionWebSocketTask) {
        guard relayTask === task else { return }
        let wasConnected = relayStatus == .connected
        relayTask = nil
        relayReceiveTask?.cancel()
        relayReceiveTask = nil
        relayConnectTimeoutTask?.cancel()
        relayConnectTimeoutTask = nil
        relaySession?.invalidateAndCancel()
        relaySession = nil
        guard enabled, isRelayMode, !relayAuthBlocked else {
            if !enabled || !isRelayMode { relayStatus = .disabled }
            return
        }
        relayStatus = .error
        relayError = wasConnected
            ? "Connection to the relay server was lost."
            : "Can’t reach the relay server. Check Tailscale and the server address."
        scheduleRelayReconnect()
    }

    private func scheduleRelayReconnect() {
        guard enabled, isRelayMode, !relayAuthBlocked else { return }
        guard relayReconnectTask == nil else { return }
        let attempt = relayReconnectAttempt
        relayReconnectAttempt += 1
        let delay = min(30.0, pow(2.0, Double(min(attempt, 5))))
        relayReconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.relayReconnectTask = nil
            guard self.enabled, self.isRelayMode, !self.relayAuthBlocked else { return }
            self.startRelayConnection()
        }
    }

    private func handleRelayIncoming(_ data: Data) {
        guard let message = ConnectIncoming(data: data) else { return }
        switch message.type {
        case "welcome":
            handleRelayWelcome(message)
            return
        case "error":
            if relayStatus != .connected {
                handleRelayAuthError(message)
            } else if message.code == "unplayable" {
                toast?.show("That track can’t play on this device.", kind: .failure)
            } else if message.code == "targetOffline" {
                toast?.show("That device is offline.", kind: .failure)
            }
            return
        default:
            break
        }
        guard relayStatus == .connected else { return }
        dispatchRelayMessage(message)
    }

    private func handleRelayWelcome(_ message: ConnectIncoming) {
        relayConnectTimeoutTask?.cancel()
        relayConnectTimeoutTask = nil
        if let token = message.token, !token.isEmpty {
            ConnectStore.relayToken = token
            relayPendingInvite = nil
        }
        relayStatus = .connected
        relayError = nil
        relayAuthBlocked = false
        relayReconnectAttempt = 0
        if !suspendedForBackground {
            startPublisherIfNeeded()
        }
        sendRelay(ConnectJSON.presence(phase: relayPresence))
        sendRelay(ConnectJSON.device(name: name))
        sendReplaySync(to: [])
        publish(force: true)
    }

    private func handleRelayAuthError(_ message: ConnectIncoming) {
        let code = message.code ?? "error"
        let detail = message.message
        relayAuthBlocked = true
        relayConnectTimeoutTask?.cancel()
        relayConnectTimeoutTask = nil
        relayReceiveTask?.cancel()
        relayReceiveTask = nil
        let task = relayTask
        relayTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        relaySession?.invalidateAndCancel()
        relaySession = nil
        relayPendingInvite = nil
        if code == "unauthenticated" || code == "revoked" {
            ConnectStore.relayToken = nil
        }
        switch code {
        case "setupRequired":
            relayStatus = .needsSetup
            relayError = "Enter the setup code shown on the relay server."
        case "inviteInvalid":
            relayStatus = .needsSetup
            relayError = detail ?? "That setup code is invalid or has expired."
        case "unauthenticated", "revoked":
            relayStatus = .needsSetup
            relayError = detail ?? "This device is no longer registered. Enter a new setup code."
        default:
            relayStatus = .error
            relayError = detail ?? "The relay server rejected the connection."
        }
    }

    private func dispatchRelayMessage(_ message: ConnectIncoming) {
        switch message.type {
        case "devices":
            if let devices = message.devices {
                relayDevices = devices.relayDevices
                relayActiveId = devices.activeId
                targets = devices.targets.filter { $0.connected }
                ensureSelfTarget()
                activeTargetId = devices.activeId
                pendingSelfSelection = false
                selfSelectionTimeout?.cancel()
                selfSelectionTimeout = nil
                reconcileRelayActive(devices.activeId)
            }
        case "state":
            if let state = message.state {
                handleRelayState(state, sourceId: message.sourceId ?? relayActiveId ?? "")
            }
        case "queue":
            if let queue = message.queue {
                handleRelayQueue(queue, sourceId: message.sourceId ?? relayActiveId ?? "")
            }
        case "control":
            if let control = message.control {
                handleControl(control)
            }
        case "load":
            if let load = message.load {
                let fromId = load.sourceId ?? message.sourceId ?? ""
                let fromName = load.sourceName ?? relayDeviceName(fromId)
                handleLoad(
                    load,
                    fromName: fromName,
                    fromId: fromId.isEmpty ? "relay" : fromId,
                    reply: { [weak self] wire in _ = self?.sendRelay(wire) }
                )
            }
        case "release":
            handleReleaseMessage()
        case "replaySync":
            if let payload = message.replaySync {
                let peerId = message.sourceId ?? ""
                guard !peerId.isEmpty, peerId != ConnectStore.deviceId else { return }
                let localChanged = ListeningStore.shared.receiveReplaySync(from: peerId, payload: payload)
                if localChanged { sendReplaySync(to: []) }
            }
        default:
            break
        }
    }

    private func ensureSelfTarget() {
        let selfTarget = ConnectTarget(
            id: ConnectStore.deviceId,
            name: name,
            platform: ConnectStore.platform,
            form: ConnectStore.form,
            connected: true,
            presence: relayPresence
        )
        if let index = targets.firstIndex(where: { $0.id == ConnectStore.deviceId }) {
            targets[index] = selfTarget
        } else {
            targets.insert(selfTarget, at: 0)
        }
    }

    private func reconcileRelayActive(_ activeId: String?) {
        guard isRelayMode else { return }
        let selfId = ConnectStore.deviceId
        if activeId == selfId || activeId == nil {
            if controller?.isConnectMirroring == true || remotePeerId != nil {
                exitRemoteMirror(restoreLocal: true)
            }
            return
        }
        guard let activeId, activeId != selfId else { return }
        let device = relayDevices.first { $0.id == activeId }
        let sourceName = device?.name ?? activeId
        if remotePeerId == activeId {
            if let state = device?.state {
                remoteState = state
                controller?.enterConnectMirror(
                    sourceId: activeId,
                    sourceName: sourceName,
                    state: state,
                    queue: remoteQueues[activeId]
                )
            }
            return
        }
        guard let state = device?.state, state.active else { return }
        if pendingSelfSelection || activeTargetId == selfId { return }
        remotePeerId = activeId
        remoteState = state
        activeTargetId = activeId
        controller?.enterConnectMirror(
            sourceId: activeId,
            sourceName: sourceName,
            state: state,
            queue: remoteQueues[activeId]
        )
    }

    private func handleRelayState(_ state: ConnectState, sourceId rawSourceId: String) {
        let sid = state.sourceId ?? rawSourceId
        guard !sid.isEmpty, sid != ConnectStore.deviceId else { return }
        if let index = relayDevices.firstIndex(where: { $0.id == sid }) {
            relayDevices[index].state = state
        }
        if relayActiveId == sid || state.active {
            if pendingSelfSelection || activeTargetId == ConnectStore.deviceId { return }
            remotePeerId = sid
            remoteState = state
            activeTargetId = sid
            relayActiveId = sid
            let sourceName = state.sourceName
                ?? relayDevices.first(where: { $0.id == sid })?.name
                ?? "Device"
            controller?.enterConnectMirror(
                sourceId: sid,
                sourceName: sourceName,
                state: state,
                queue: remoteQueues[sid]
            )
        } else if remotePeerId == sid {
            exitRemoteMirror(restoreLocal: true)
        }
    }

    private func handleRelayQueue(_ queue: ConnectQueue, sourceId rawSourceId: String) {
        let sid = queue.sourceId ?? rawSourceId
        guard !sid.isEmpty, sid != ConnectStore.deviceId else { return }
        remoteQueues[sid] = queue
        guard remotePeerId == sid, let state = remoteState else { return }
        let sourceName = state.sourceName
            ?? relayDevices.first(where: { $0.id == sid })?.name
            ?? "Device"
        remoteQueue = queue
        controller?.enterConnectMirror(
            sourceId: sid,
            sourceName: sourceName,
            state: state,
            queue: queue
        )
    }

    private func relayDeviceName(_ id: String) -> String {
        if id == ConnectStore.deviceId { return name }
        return relayDevices.first(where: { $0.id == id })?.name ?? "Device"
    }

    private func handleReleaseMessage() {
        guard controller?.isConnectMirroring != true else { return }
        if let controller, controller.isPlaying || controller.isBuffering {
            controller.togglePlayPause()
        }
    }

    private func makeService() -> NWListener.Service {
        var txt = Data()
        let entries = [
            "id=\(ConnectStore.deviceId)",
            "v=\(ConnectProtocol.version)",
            "platform=\(ConnectStore.platform)",
        ]
        for entry in entries {
            let bytes = Array(entry.utf8.prefix(255))
            txt.append(UInt8(bytes.count))
            txt.append(contentsOf: bytes)
        }
        return NWListener.Service(name: name, type: ConnectProtocol.serviceType, domain: nil, txtRecord: txt)
    }

    private func accept(_ connection: NWConnection) {
        let session = ConnectSession(connection: connection, queue: networkQueue)
        connections[session.key] = session
        session.start(service: self)
    }

    // MARK: - Incoming frames

    func receive(opcode: NWProtocolWebSocket.Opcode, data: Data, from session: ConnectSession) {
        switch opcode {
        case .text:
            handleText(data, from: session)
        case .binary:
            handleBinary(data, from: session)
        default:
            break
        }
    }

    private func handleText(_ data: Data, from session: ConnectSession) {
        guard let message = ConnectIncoming(data: data) else {
            session.close("protocol")
            return
        }
        switch message.type {
        case "hello":
            handleHello(message, from: session)
        case "pair":
            handlePairOffer(message, from: session)
        case "error", "ready":
            break
        default:
            break
        }
    }

    private func handleHello(_ message: ConnectIncoming, from session: ConnectSession) {
        guard session.phase == .awaitingHello else { return }
        guard message.version == ConnectProtocol.version else {
            session.sendText(ConnectJSON.error(code: "version", message: "BitChord \(ConnectStore.appVersion) speaks Connect v\(ConnectProtocol.version)"))
            session.close("version")
            return
        }
        guard let id = message.id, !id.isEmpty,
              let nonceString = message.nonce,
              let nonce = Data(base64Encoded: nonceString),
              nonce.count == ConnectCrypto.nonceBytes else {
            session.close("hello")
            return
        }
        let hello = ConnectHello(
            id: id,
            name: message.name ?? "Computer",
            platform: message.platform ?? "desktop",
            form: message.form ?? "desktop",
            app: message.app ?? "",
            nonce: nonce
        )
        let serverNonce = ConnectCrypto.nonce()
        session.clientHello = hello
        session.serverNonce = serverNonce
        session.phase = .awaitingAuth
        let known = ConnectStore.key(for: id) != nil
        session.sendText(ConnectJSON.hello(
            id: ConnectStore.deviceId,
            name: name,
            platform: ConnectStore.platform,
            form: ConnectStore.form,
            app: ConnectStore.appVersion,
            nonce: serverNonce,
            known: known
        ))
    }

    private func handlePairOffer(_ message: ConnectIncoming, from session: ConnectSession) {
        guard session.phase == .awaitingAuth,
              let client = session.clientHello,
              let serverNonce = session.serverNonce else {
            session.close("pair")
            return
        }
        guard pendingPairing == nil, pairingRequest == nil else {
            session.sendText(ConnectJSON.error(code: "busy"))
            session.close("busy")
            return
        }
        guard let pubString = message.pub, let clientPub = Data(base64Encoded: pubString) else {
            session.close("key")
            return
        }
        do {
            _ = try ConnectCrypto.decodePublic(clientPub)
            let own = ConnectCrypto.generateKeyPair()
            let ownPub = ConnectCrypto.encodePublic(own)
            session.sendText(ConnectJSON.pairOffer(pub: ownPub))
            let shared = try ConnectCrypto.agree(own, peerPub: clientPub)
            let transcript = ConnectCrypto.transcript(
                clientId: client.id,
                serverId: ConnectStore.deviceId,
                clientNonce: client.nonce,
                serverNonce: serverNonce,
                clientPub: clientPub,
                serverPub: ownPub
            )
            let code = ConnectCrypto.pairingCode(shared: shared, transcript: transcript)
            let key = ConnectCrypto.pairingKey(shared: shared, transcript: transcript)
            let request = ConnectPairingRequest(name: client.name, platform: client.platform, form: client.form, code: code)
            let pending = PendingPairing(session: session, client: client, key: key, request: request)
            session.phase = .pairing
            pendingPairing = pending
            pairingRequest = request
            pending.timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(90))
                guard !Task.isCancelled else { return }
                self?.timeoutPairing(request.id)
            }
        } catch {
            session.close("key")
        }
    }

    private func handleBinary(_ data: Data, from session: ConnectSession) {
        switch session.phase {
        case .awaitingAuth:
            guard let client = session.clientHello, let serverNonce = session.serverNonce else {
                session.close("protocol")
                return
            }
            guard let key = ConnectStore.key(for: client.id) else {
                session.sendText(ConnectJSON.error(code: "unpaired"))
                session.close("unpaired")
                return
            }
            let keys = ConnectCrypto.sessionKeys(pairingKey: key, clientNonce: client.nonce, serverNonce: serverNonce)
            let channel = ConnectChannel(sendKey: keys.s2c, receiveKey: keys.c2s)
            guard let plain = channel.open(data), let message = ConnectIncoming(data: plain), message.type == "ready" else {
                session.sendText(ConnectJSON.error(code: "unpaired"))
                session.close("unpaired")
                return
            }
            session.channel = channel
            session.phase = .awaitingReady
            session.sendSealed(ConnectJSON.ready(name: name))
            register(session)
        case .awaitingReady:
            guard let channel = session.channel,
                  let plain = channel.open(data),
                  let message = ConnectIncoming(data: plain),
                  message.type == "ready" else {
                session.close("unpaired")
                return
            }
            register(session)
        case .session:
            guard let channel = session.channel, let plain = channel.open(data), let message = ConnectIncoming(data: plain) else {
                return
            }
            dispatch(message, from: session)
        default:
            break
        }
    }

    private func register(_ session: ConnectSession) {
        guard let client = session.clientHello else { return }
        session.registered = true
        session.phase = .session
        if let existing = sessions[client.id], existing !== session {
            existing.close("replaced")
        }
        sessions[client.id] = session
        hubSession = session
        let displayName = ConnectStore.find(client.id)?.name ?? client.name
        peers.removeAll { $0.id == client.id }
        peers.append(ConnectPeer(id: client.id, name: displayName, platform: client.platform, form: client.form))
        mirrorRestoreTask?.cancel()
        mirrorRestoreTask = nil
        if !suspendedForBackground {
            startPublisherIfNeeded()
            publish(force: true)
            session.sendSealed(ConnectJSON.sync(active: true))
        }
        sendReplaySync(to: [session])
    }

    func connectionClosed(_ session: ConnectSession, reason: String) {
        _ = reason
        connections.removeValue(forKey: session.key)
        session.closed = true
        if let pending = pendingPairing, pending.session === session {
            pending.timeoutTask?.cancel()
            pendingPairing = nil
            pairingRequest = nil
        }
        if let id = session.peerId, sessions[id] === session {
            sessions.removeValue(forKey: id)
            peers.removeAll { $0.id == id }
            if sessions.isEmpty {
                stopPublisher()
                hubSession = nil
                if controller?.isConnectMirroring == true || remotePeerId != nil {
                    // Keep the last remote display intact across a transient
                    // disconnect: restoring the local snapshot here would flash
                    // a different song before the foreground sync arrives.
                    if !suspendedForBackground {
                        scheduleMirrorRestoreAfterDisconnect()
                    }
                } else {
                    exitRemoteMirror(restoreLocal: true)
                    remoteQueues.removeAll()
                    targets = [ConnectTarget(
                        id: ConnectStore.deviceId, name: name,
                        platform: ConnectStore.platform, form: ConnectStore.form
                    )]
                    activeTargetId = nil
                }
            }
        }
        if hubSession === session {
            hubSession = sessions.values.first
        }
    }

    /// If the hub never comes back while the app is active, return to local playback.
    private func scheduleMirrorRestoreAfterDisconnect() {
        mirrorRestoreTask?.cancel()
        mirrorRestoreTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self else { return }
            guard self.sessions.isEmpty, self.controller?.isConnectMirroring == true else { return }
            self.exitRemoteMirror(restoreLocal: true)
            self.remoteQueues.removeAll()
            self.targets = [ConnectTarget(
                id: ConnectStore.deviceId, name: self.name,
                platform: ConnectStore.platform, form: ConnectStore.form
            )]
            self.activeTargetId = nil
        }
    }

    // MARK: - Session messages

    private func dispatch(_ message: ConnectIncoming, from session: ConnectSession) {
        mirrorRestoreTask?.cancel()
        mirrorRestoreTask = nil
        switch message.type {
        case "control":
            if let control = message.control {
                handleControl(control)
            }
        case "load":
            if let load = message.load {
                handleLoad(
                    load,
                    fromName: session.peerName,
                    fromId: session.peerId ?? "pc",
                    reply: { session.sendSealed($0) }
                )
            }
        case "state":
            if let state = message.state {
                handleRemoteState(state, from: session)
            }
        case "queue":
            if let queue = message.queue {
                handleRemoteQueue(queue, from: session)
            }
        case "devices":
            if let devices = message.devices {
                hubSession = session
                targets = devices.targets
                activeTargetId = devices.activeId
                pendingSelfSelection = false
                selfSelectionTimeout?.cancel()
                selfSelectionTimeout = nil
                if devices.activeId == nil, controller?.isConnectMirroring == true {
                    exitRemoteMirror(restoreLocal: true)
                }
            }
        case "release":
            handleReleaseMessage()
        case "device":
            if let id = session.peerId, let newName = message.name, !newName.isEmpty {
                ConnectStore.rename(id, name: newName)
                pairedComputers = ConnectStore.paired()
                if let index = peers.firstIndex(where: { $0.id == id }) {
                    peers[index].name = newName
                }
            }
        case "replaySync":
            if let payload = message.replaySync, let peerId = session.peerId ?? session.clientHello?.id {
                let localChanged = ListeningStore.shared.receiveReplaySync(from: peerId, payload: payload)
                if localChanged { sendReplaySync(to: Array(sessions.values)) }
            }
        case "ping":
            if let at = message.at {
                session.sendSealed(ConnectJSON.pong(at: at))
            }
        case "error":
            if message.code == "unplayable" {
                toast?.show("That track can’t play on this device.", kind: .failure)
            }
        default:
            break
        }
    }

    private func handleControl(_ control: ConnectControl) {
        guard let controller, !controller.isConnectMirroring else { return }
        switch control.action {
        case "play":
            if !controller.isPlaying && !controller.isBuffering {
                controller.togglePlayPause()
            }
        case "pause", "stop":
            if controller.isPlaying || controller.isBuffering {
                controller.togglePlayPause()
            }
        case "seek":
            if let ms = control.positionMs {
                controller.seek(to: Double(max(0, ms)) / 1000)
            }
        case "next":
            controller.next()
        case "previous":
            controller.previous()
        case "jump":
            var at: Int?
            if let index = control.index {
                let candidate = windowStart + index
                if controller.queue.indices.contains(candidate),
                   trackId(controller.queue[candidate]) == control.id {
                    at = candidate
                }
            }
            if at == nil, let id = control.id {
                at = controller.queue.firstIndex { trackId($0) == id }
            }
            if let at {
                controller.playQueueItem(at: at)
            }
        case "volume":
            if let volume = control.volume {
                controller.volume = Double(min(1, max(0, volume)))
            }
        case "repeat":
            if let raw = control.repeatMode {
                let mode: PlaybackController.RepeatMode = raw == "one" ? .one : .all
                if controller.repeatMode != mode {
                    controller.repeatMode = mode
                }
            }
        case "shuffle":
            if let on = control.shuffle, controller.shuffleEnabled != on {
                controller.shuffleEnabled = on
                controller.applyListOrder()
            }
        default:
            break
        }
        publishSoon()
    }

    private func handleLoad(
        _ load: ConnectLoad,
        fromName: String,
        fromId: String,
        reply: (([String: Any]) -> Void)?
    ) {
        guard let controller else { return }
        if controller.isConnectMirroring {
            exitRemoteMirror(restoreLocal: false)
        }
        let playable = load.tracks.filter { ConnectProtocol.isPortable($0.id) }
        guard !playable.isEmpty else {
            reply?(ConnectJSON.error(code: "unplayable"))
            return
        }
        var targetIndex = 0
        if load.index >= 0, load.index < load.tracks.count {
            let wanted = load.tracks[load.index]
            targetIndex = playable.firstIndex(where: { $0.id == wanted.id }) ?? 0
        }
        let entries = playable.map { entry(for: $0) }
        if let rawRepeat = load.repeatMode {
            controller.repeatMode = rawRepeat == "one" ? .one : .all
        }
        if let shuffle = load.shuffle, controller.shuffleEnabled != shuffle {
            controller.shuffleEnabled = shuffle
            controller.applyListOrder()
        }
        let target = entries[targetIndex]
        let positionSec = Double(max(0, load.positionMs)) / 1000
        let shouldPlay = load.playing
        controller.play(entries, at: targetIndex, context: "From \(fromName)", contextID: "connect:\(fromId)")
        if !shouldPlay, controller.isPlaying || controller.isBuffering {
            controller.togglePlayPause()
        }
        Task { @MainActor [weak controller] in
            guard let controller else { return }
            if positionSec > 0 {
                let deadline = Date().addingTimeInterval(15)
                while Date() < deadline {
                    guard controller.current?.id == target.id else { return }
                    if controller.duration > 1 {
                        controller.seek(to: positionSec)
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            if !shouldPlay, controller.current?.id == target.id, controller.isPlaying {
                controller.togglePlayPause()
            }
        }
        toast?.show("Playing here, from \(fromName)", kind: .info)
        if isRelayMode {
            remotePeerId = nil
            remoteState = nil
            remoteQueue = nil
            activeTargetId = ConnectStore.deviceId
            relayActiveId = ConnectStore.deviceId
            pendingSelfSelection = false
        }
        publishSoon()
    }

    private func entry(for track: ConnectTrack) -> QueueEntry {
        var entry = QueueEntry.youtube(
            videoId: track.id,
            title: track.title,
            artist: track.artist,
            thumbnailUrl: track.thumbnail,
            durationText: track.durationMs.map { QueueEntry.formatDuration(Double($0) / 1000) },
            albumName: track.album,
            artistId: track.artistId,
            albumId: track.albumId
        )
        entry.isExplicit = track.explicit
        entry.isVideo = track.video
        return entry
    }

    // MARK: - Publishing this device's playback

    private var publisherDelayMilliseconds: Int {
        isRelayMode && relayPresence == "background" ? 3000 : 250
    }

    private func startPublisherIfNeeded() {
        guard !suspendedForBackground else { return }
        guard publisher == nil else { return }
        lastQueueKey = ""
        publisher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.publish(force: false)
                let delay = self?.publisherDelayMilliseconds ?? 250
                try? await Task.sleep(for: .milliseconds(delay))
            }
        }
    }

    private func stopPublisher() {
        publisher?.cancel()
        publisher = nil
        lastQueueKey = ""
        lastReplayRevision = -1
        lastReplaySentAt = Date.distantPast
        windowStart = 0
    }

    private func publishSoon() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            self?.publish(force: true)
        }
    }

    private func publish(force: Bool) {
        guard !suspendedForBackground, let controller else { return }
        guard !controller.isConnectMirroring else { return }
        if isRelayMode {
            guard relayStatus == .connected else { return }
            let state = snapshotState(controller)
            _ = sendRelay(state.wire())

            let queue = snapshotQueue(controller)
            let key = queue.tracks.map { $0.id }.joined(separator: ",") + "@\(queue.index)"
            if force || key != lastQueueKey {
                lastQueueKey = key
                _ = sendRelay(queue.wire())
            }

            let replayRevision = ListeningStore.shared.localRevision
            let interval: TimeInterval = relayPresence == "background" ? 10 : 3
            if replayRevision != lastReplayRevision, Date().timeIntervalSince(lastReplaySentAt) >= interval {
                sendReplaySync(to: [])
            }
            return
        }
        guard !sessions.isEmpty else { return }
        let state = snapshotState(controller)
        let stateWire = state.wire()
        for session in sessions.values {
            session.sendSealed(stateWire)
        }

        let queue = snapshotQueue(controller)
        let key = queue.tracks.map { $0.id }.joined(separator: ",") + "@\(queue.index)"
        if force || key != lastQueueKey {
            lastQueueKey = key
            let queueWire = queue.wire()
            for session in sessions.values {
                session.sendSealed(queueWire)
            }
        }

        // Listening changes are sent at most every few seconds, like the PC.
        let replayRevision = ListeningStore.shared.localRevision
        if replayRevision != lastReplayRevision, Date().timeIntervalSince(lastReplaySentAt) >= 3 {
            sendReplaySync(to: Array(sessions.values))
        }
    }

    private func sendReplaySync(to targets: [ConnectSession]) {
        guard let data = try? JSONEncoder().encode(ListeningStore.shared.replaySyncPayload()) else { return }
        if isRelayMode {
            guard relayStatus == .connected, sendRelayTextData(data) else { return }
        } else {
            guard !targets.isEmpty else { return }
            for session in targets {
                session.sendSealedPayload(data)
            }
        }
        lastReplayRevision = ListeningStore.shared.localRevision
        lastReplaySentAt = Date()
    }

    private func snapshotState(_ controller: PlaybackController) -> ConnectState {
        let current = controller.current
        let playing = controller.state == .playing || controller.state == .buffering
        let buffering = controller.state == .buffering
        let ended = controller.state == .stopped && current != nil
        let durationMs: Int = {
            if controller.duration > 0 { return Int((controller.duration * 1000).rounded()) }
            guard let current, let seconds = QueueEntry.seconds(fromDurationText: current.durationText) else { return 0 }
            return Int((seconds * 1000).rounded())
        }()
        return ConnectState(
            active: current != nil,
            playing: playing,
            buffering: buffering,
            ended: ended,
            track: current.map { track(for: $0, controller: controller) },
            positionMs: Int((max(0, controller.position) * 1000).rounded()),
            durationMs: max(0, durationMs),
            volume: Float(min(1, max(0, controller.volume))),
            repeatMode: repeatString(controller.repeatMode),
            shuffle: controller.shuffleEnabled,
            rate: Float(controller.effectivePlaybackRate),
            sourceId: ConnectStore.deviceId,
            sourceName: name,
            sourcePlatform: ConnectStore.platform,
            sourceForm: ConnectStore.form
        )
    }

    private func snapshotQueue(_ controller: PlaybackController) -> ConnectQueue {
        let queue = controller.queue
        let index = controller.playingIndex
        guard !queue.isEmpty, index >= 0, index < queue.count else {
            windowStart = 0
            return ConnectQueue(tracks: [], index: 0, sourceId: ConnectStore.deviceId)
        }
        let start = max(0, index - ConnectProtocol.queueBehind)
        let end = min(queue.count, index + ConnectProtocol.queueAhead + 1)
        windowStart = start
        var tracks: [ConnectTrack] = []
        tracks.reserveCapacity(end - start)
        for position in start..<end {
            let entry = queue[position]
            tracks.append(track(for: entry, controller: position == index ? controller : nil))
        }
        return ConnectQueue(tracks: tracks, index: index - start, sourceId: ConnectStore.deviceId)
    }

    private func track(for entry: QueueEntry, controller: PlaybackController? = nil) -> ConnectTrack {
        let id = trackId(entry)
        let durationMs: Int?
        if let controller, controller.duration > 0 {
            durationMs = Int((controller.duration * 1000).rounded())
        } else if let seconds = QueueEntry.seconds(fromDurationText: entry.durationText) {
            durationMs = Int((seconds * 1000).rounded())
        } else {
            durationMs = nil
        }
        return ConnectTrack(
            id: id,
            title: entry.title,
            artist: entry.artist,
            artistId: entry.artistId,
            album: entry.albumName,
            albumId: entry.albumId,
            durationMs: durationMs,
            thumbnail: entry.thumbnailUrl,
            explicit: entry.isExplicit ?? false,
            video: entry.isVideo
        )
    }

    private func trackId(_ entry: QueueEntry) -> String {
        if let videoId = entry.videoId, !videoId.isEmpty { return videoId }
        return entry.id
    }

    private func repeatString(_ mode: PlaybackController.RepeatMode) -> String {
        mode == .one ? "one" : "all"
    }
}

// MARK: - Hub playback mirror and the device picker

extension ConnectService: ConnectRemoteControlling {
    /// This device is showing another device's playback rather than its own.
    var active: Bool { controller?.isConnectMirroring == true }

    /// Pick a device from the player's picker and let the desktop hub move
    /// playback there (including back to this device).
    func selectDevice(_ targetId: String) {
        if isRelayMode {
            guard relayStatus == .connected else { return }
            selfSelectionTimeout?.cancel()
            selfSelectionTimeout = nil
            if targetId == ConnectStore.deviceId {
                pendingSelfSelection = true
                selfSelectionTimeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled else { return }
                    self?.pendingSelfSelection = false
                }
            } else {
                pendingSelfSelection = false
            }
            _ = sendRelay(ConnectJSON.select(targetId: targetId))
            return
        }
        guard let session = hubSession ?? sessions.values.first else { return }
        selfSelectionTimeout?.cancel()
        selfSelectionTimeout = nil
        if targetId == ConnectStore.deviceId {
            pendingSelfSelection = true
            selfSelectionTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.pendingSelfSelection = false
            }
        } else {
            pendingSelfSelection = false
        }
        session.sendSealed(ConnectJSON.select(targetId: targetId))
    }

    func handleRemoteState(_ state: ConnectState, from session: ConnectSession) {
        hubSession = session
        let sourceId = state.sourceId ?? session.peerId ?? ""
        guard !sourceId.isEmpty, sourceId != ConnectStore.deviceId else { return }
        let sourceName = state.sourceName
            ?? targets.first(where: { $0.id == sourceId })?.name
            ?? session.peerName
        if state.active {
            // Ignore stale active frames from the old source while we are
            // switching playback to this device, or after the hub already
            // named this device as the active one.
            if pendingSelfSelection || activeTargetId == ConnectStore.deviceId { return }
            remotePeerId = sourceId
            remoteState = state
            activeTargetId = sourceId
            controller?.enterConnectMirror(
                sourceId: sourceId,
                sourceName: sourceName,
                state: state,
                queue: remoteQueues[sourceId]
            )
        } else if remotePeerId == sourceId {
            exitRemoteMirror(restoreLocal: true)
        }
    }

    func handleRemoteQueue(_ queue: ConnectQueue, from session: ConnectSession) {
        hubSession = session
        let sourceId = queue.sourceId ?? session.peerId ?? ""
        guard !sourceId.isEmpty, sourceId != ConnectStore.deviceId else { return }
        remoteQueues[sourceId] = queue
        guard remotePeerId == sourceId, let state = remoteState else { return }
        let sourceName = state.sourceName
            ?? targets.first(where: { $0.id == sourceId })?.name
            ?? session.peerName
        remoteQueue = queue
        controller?.enterConnectMirror(sourceId: sourceId, sourceName: sourceName, state: state, queue: queue)
    }

    func exitRemoteMirror(restoreLocal: Bool) {
        remotePeerId = nil
        remoteState = nil
        remoteQueue = nil
        controller?.leaveConnectMirror(restoreLocal: restoreLocal)
    }

    private func sendControl(_ wire: [String: Any]) {
        if isRelayMode {
            _ = sendRelay(wire)
            return
        }
        (hubSession ?? sessions.values.first)?.sendSealed(wire)
    }

    func play(_ entries: [QueueEntry], at index: Int, shuffleRequested: Bool?) -> Bool {
        guard let controller, controller.isConnectMirroring else { return false }
        guard entries.indices.contains(index) else { return true }
        let start = max(0, index - ConnectProtocol.queueBehind)
        let end = min(entries.count, index + ConnectProtocol.queueAhead + 1)
        let window = Array(entries[start..<end])
        let wantedId = entries[index].id
        var playable: [ConnectTrack] = []
        var targetIndex = -1
        for entry in window {
            let track = self.track(for: entry)
            guard ConnectProtocol.isPortable(track.id) else { continue }
            if entry.id == wantedId { targetIndex = playable.count }
            playable.append(track)
        }
        if playable.isEmpty || targetIndex < 0 {
            exitRemoteMirror(restoreLocal: false)
            return false
        }
        let shuffle = shuffleRequested ?? controller.shuffleEnabled
        let message = ConnectJSON.load(
            tracks: playable,
            index: targetIndex,
            positionMs: 0,
            playing: true,
            repeatMode: repeatString(controller.repeatMode),
            shuffle: shuffle
        )
        if isRelayMode {
            _ = sendRelay(message)
            return true
        }
        guard let session = hubSession ?? sessions.values.first else { return true }
        session.sendSealed(message)
        return true
    }

    func togglePlay() {
        guard let state = remoteState else { return }
        sendControl(ConnectJSON.control(action: state.playing ? "pause" : "play"))
    }

    func next() {
        sendControl(ConnectJSON.control(action: "next"))
    }

    func previous() {
        sendControl(ConnectJSON.control(action: "previous"))
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        sendControl(ConnectJSON.control(action: "seek", positionMs: Int((max(0, seconds) * 1000).rounded())))
    }

    func playQueueItem(at index: Int) {
        guard let controller, controller.queue.indices.contains(index) else { return }
        let entry = controller.queue[index]
        sendControl(ConnectJSON.control(action: "jump", id: trackId(entry), index: index))
    }

    func setVolume(_ volume: Double) {
        sendControl(ConnectJSON.control(action: "volume", volume: Float(min(1, max(0, volume)))))
    }

    func cycleRepeat() {
        let current = remoteState?.repeatMode ?? repeatString(controller?.repeatMode ?? .all)
        let next = current == "one" ? "all" : "one"
        sendControl(ConnectJSON.control(action: "repeat", repeatMode: next))
    }

    func toggleShuffle() {
        let current = remoteState?.shuffle ?? controller?.shuffleEnabled ?? false
        sendControl(ConnectJSON.control(action: "shuffle", shuffle: !current))
    }
}
