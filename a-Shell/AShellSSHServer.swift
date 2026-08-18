//
//  AShellSSHServer.swift
//  a-Shell
//
//  SSH server bridge for the local a-Shell execution runtime.
//  Supports public-key authentication, exec/SCP, and loopback-only remote
//  TCP forwarding.
//

import Foundation
import Crypto
import NIOCore
import NIOPosix
import NIOSSH
import ios_system

private enum AShellSSHServerError: Error {
    case missingAuthorizedKey
    case unsupportedChannelType
    case duplicateExecRequest
    case unableToCreatePipe
    case invalidForwardingData
    case remoteForwardingRequiresLoopback
    case remoteForwardAlreadyExists
    case remoteForwardNotFound
}

final class AShellSSHTranscript {
    static let shared = AShellSSHTranscript()

    private let queue = DispatchQueue(label: "ashell.ssh.transcript")
    private let maximumBytes = 1_048_576
    private var contents = Data()

    private init() {}

    func append(_ string: String) {
        guard let data = string.data(using: .utf8), !data.isEmpty else { return }
        queue.async { [self] in
            contents.append(data)
            if contents.count > maximumBytes {
                contents = Data(contents.suffix(maximumBytes))
            }
            NSLog("[a-Shell transcript] %@", string)
        }
    }

    func snapshot() -> Data {
        queue.sync { contents }
    }
}

private final class AShellSSHAuthenticationDelegate: NIOSSHServerUserAuthenticationDelegate {
    private let allowedUsername = "ashell"
    private let allowedKey: NIOSSHPublicKey

    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods {
        .publicKey
    }

    init() throws {
        guard let configuredKey = Bundle.main.object(
            forInfoDictionaryKey: "AShellSSHAuthorizedKey"
        ) as? String else {
            throw AShellSSHServerError.missingAuthorizedKey
        }

        let openSSHKey = configuredKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard openSSHKey.hasPrefix("ssh-"), !openSSHKey.contains("$(") else {
            throw AShellSSHServerError.missingAuthorizedKey
        }
        self.allowedKey = try NIOSSHPublicKey(openSSHPublicKey: openSSHKey)
    }

    func requestReceived(
        request: NIOSSHUserAuthenticationRequest,
        responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>
    ) {
        guard request.username == allowedUsername else {
            responsePromise.succeed(.failure)
            return
        }

        guard case .publicKey(let publicKeyRequest) = request.request,
              publicKeyRequest.publicKey == allowedKey else {
            responsePromise.succeed(.failure)
            return
        }

        responsePromise.succeed(.success)
    }
}

private final class AShellSSHErrorHandler: ChannelInboundHandler {
    typealias InboundIn = Any

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        NSLog("a-Shell SSH pipeline error: \(error)")
        context.close(promise: nil)
    }
}

/// Converts the SSH channel payload wrapper to plain ByteBuffer values so a
/// forwarded SSH channel can be joined to a TCP channel.
private final class AShellSSHForwardingCodec: ChannelDuplexHandler, Sendable {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        guard channelData.type == .channel,
              case .byteBuffer(let buffer) = channelData.data else {
            context.fireErrorCaught(AShellSSHServerError.invalidForwardingData)
            return
        }
        context.fireChannelRead(wrapInboundOut(buffer))
    }

    func write(
        context: ChannelHandlerContext,
        data: NIOAny,
        promise: EventLoopPromise<Void>?
    ) {
        let buffer = unwrapOutboundIn(data)
        context.write(
            wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(buffer))),
            promise: promise
        )
    }
}

/// A matched pair of these handlers joins two NIO channels while preserving
/// backpressure and TCP half-closure in both directions.
private final class AShellSSHForwardingGlueHandler: ChannelDuplexHandler {
    typealias InboundIn = NIOAny
    typealias OutboundIn = NIOAny
    typealias OutboundOut = NIOAny

    private var partner: AShellSSHForwardingGlueHandler?
    private var context: ChannelHandlerContext?
    private var pendingRead = false

    private init() {}

    static func matchedPair() -> (
        AShellSSHForwardingGlueHandler,
        AShellSSHForwardingGlueHandler
    ) {
        let first = AShellSSHForwardingGlueHandler()
        let second = AShellSSHForwardingGlueHandler()
        first.partner = second
        second.partner = first
        return (first, second)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        if context.channel.isWritable {
            partner?.partnerBecameWritable()
        }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        self.partner = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        partner?.context?.write(data, promise: nil)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        partner?.context?.flush()
    }

    func channelInactive(context: ChannelHandlerContext) {
        partner?.context?.close(promise: nil)
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let channelEvent = event as? ChannelEvent, channelEvent == .inputClosed {
            partner?.context?.close(mode: .output, promise: nil)
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        partner?.context?.close(promise: nil)
        context.close(promise: nil)
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable {
            partner?.partnerBecameWritable()
        }
        context.fireChannelWritabilityChanged()
    }

    func read(context: ChannelHandlerContext) {
        if partner?.context?.channel.isWritable == true {
            context.read()
        } else {
            pendingRead = true
        }
    }

    private func partnerBecameWritable() {
        guard pendingRead else { return }
        pendingRead = false
        context?.read()
    }
}

/// Handles OpenSSH tcpip-forward requests. For safety, an SSH client may only
/// create listeners on the iPhone loopback interface. This is sufficient for
/// `ssh -R 127.0.0.1:PORT:HOST:PORT` without exposing a relay on Wi-Fi.
private final class AShellSSHRemoteForwardingDelegate: GlobalRequestDelegate {
    private struct ForwardKey: Hashable {
        let host: String
        let port: Int
    }

    private var listeners: [ForwardKey: Channel] = [:]

    func tcpForwardingRequest(
        _ request: GlobalRequest.TCPForwardingRequest,
        handler: NIOSSHHandler,
        promise: EventLoopPromise<GlobalRequest.TCPForwardingResponse>
    ) {
        switch request {
        case .listen(let requestedHost, let requestedPort):
            guard let host = Self.loopbackHost(for: requestedHost) else {
                promise.fail(AShellSSHServerError.remoteForwardingRequiresLoopback)
                return
            }
            let requestedKey = ForwardKey(host: host, port: requestedPort)
            guard requestedPort == 0 || listeners[requestedKey] == nil else {
                promise.fail(AShellSSHServerError.remoteForwardAlreadyExists)
                return
            }

            beginListening(
                host: host,
                port: requestedPort,
                handler: handler,
                eventLoop: promise.futureResult.eventLoop
            ).flatMapThrowing { channel in
                guard let boundPort = channel.localAddress?.port else {
                    channel.close(promise: nil)
                    throw AShellSSHServerError.remoteForwardNotFound
                }
                self.listeners[ForwardKey(host: host, port: boundPort)] = channel
                NSLog("a-Shell SSH remote forward listening on \(host):\(boundPort)")
                return GlobalRequest.TCPForwardingResponse(
                    boundPort: requestedPort == 0 ? boundPort : nil
                )
            }.cascade(to: promise)

        case .cancel(let requestedHost, let port):
            guard let host = Self.loopbackHost(for: requestedHost),
                  let channel = listeners.removeValue(forKey: ForwardKey(host: host, port: port))
            else {
                promise.fail(AShellSSHServerError.remoteForwardNotFound)
                return
            }
            channel.close().map {
                NSLog("a-Shell SSH remote forward stopped on \(host):\(port)")
                return GlobalRequest.TCPForwardingResponse(boundPort: nil)
            }.cascade(to: promise)
        }
    }

    deinit {
        for channel in listeners.values {
            channel.close(promise: nil)
        }
    }

    private func beginListening(
        host: String,
        port: Int,
        handler: NIOSSHHandler,
        eventLoop: EventLoop
    ) -> EventLoopFuture<Channel> {
        ServerBootstrap(group: eventLoop)
            .serverChannelOption(
                ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_REUSEADDR),
                value: 1
            )
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { [weak handler] tcpChannel in
                guard let handler else {
                    return tcpChannel.eventLoop.makeFailedFuture(ChannelError.ioOnClosedChannel)
                }

                let (tcpGlue, sshGlue) = AShellSSHForwardingGlueHandler.matchedPair()
                let originator = tcpChannel.remoteAddress
                    ?? (try? SocketAddress(ipAddress: "127.0.0.1", port: 0))
                guard let originator else {
                    return tcpChannel.eventLoop.makeFailedFuture(
                        AShellSSHServerError.remoteForwardNotFound
                    )
                }

                let sshChannelPromise = tcpChannel.eventLoop.makePromise(of: Channel.self)
                handler.createChannel(
                    sshChannelPromise,
                    channelType: .forwardedTCPIP(
                        .init(
                            listeningHost: host,
                            listeningPort: tcpChannel.localAddress?.port ?? port,
                            originatorAddress: originator
                        )
                    )
                ) { sshChannel, _ in
                    sshChannel.eventLoop.makeCompletedFuture {
                        try sshChannel.pipeline.syncOperations.addHandlers([
                            AShellSSHForwardingCodec(),
                            sshGlue,
                        ])
                    }.flatMap {
                        sshChannel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
                    }
                }

                sshChannelPromise.futureResult.whenFailure { _ in
                    tcpChannel.close(promise: nil)
                }
                return tcpChannel.eventLoop.makeCompletedFuture {
                    try tcpChannel.pipeline.syncOperations.addHandler(tcpGlue)
                }
            }
            .bind(host: host, port: port)
    }

    private static func loopbackHost(for requestedHost: String) -> String? {
        switch requestedHost.lowercased() {
        case "", "localhost", "127.0.0.1":
            return "127.0.0.1"
        case "::1":
            return "::1"
        default:
            return nil
        }
    }
}

private final class AShellSSHExecHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private var commandStarted = false
    private var stdinClosed = false
    private let stdinPipe = Pipe()

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(
            ChannelOptions.allowRemoteHalfClosure,
            value: true
        ).assumeIsolated().whenFailure { error in
            context.fireErrorCaught(error)
        }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let request as SSHChannelRequestEvent.ExecRequest:
            guard !commandStarted else {
                context.fireErrorCaught(AShellSSHServerError.duplicateExecRequest)
                return
            }
            commandStarted = true

            if request.wantReply {
                context.channel.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
            }

            AShellSSHCommandExecutor.shared.execute(
                command: request.command,
                stdinPipe: stdinPipe,
                on: context.channel
            )

        case ChannelEvent.inputClosed:
            closeStdin()

        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        guard !stdinClosed, channelData.type == .channel else { return }

        switch channelData.data {
        case .byteBuffer(var buffer):
            guard let bytes = buffer.readBytes(length: buffer.readableBytes), !bytes.isEmpty else {
                return
            }
            stdinPipe.fileHandleForWriting.write(Data(bytes))
        case .fileRegion:
            // SSH child-channel inbound data is decoded into ByteBuffer by
            // NIOSSH. Keep this branch explicit in case that invariant changes.
            context.fireErrorCaught(AShellSSHServerError.unsupportedChannelType)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        closeStdin()
        context.fireChannelInactive()
    }

    private func closeStdin() {
        guard !stdinClosed else { return }
        stdinClosed = true
        try? stdinPipe.fileHandleForWriting.close()
    }
}

private final class AShellSSHCommandExecutor {
    static let shared = AShellSSHCommandExecutor()

    private let commandQueue = DispatchQueue(
        label: "ashell.ssh.command-executor",
        qos: .userInitiated
    )
    private let sessionIdentifier = strdup("ssh-server")!
    private init() {}

    deinit {
        free(sessionIdentifier)
    }

    func execute(command: String, stdinPipe: Pipe, on channel: Channel) {
        commandQueue.async { [self] in
            self.executeSynchronously(command: command, stdinPipe: stdinPipe, on: channel)
        }
    }

    private func executeSynchronously(command: String, stdinPipe: Pipe, on channel: Channel) {
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let scpProtocolCommand = isSCPProtocolCommand(command)
        let commandToExecute = scpProtocolCommand ? quietSCPCommand(command) : command
        let mirrorCommandOutput = !scpProtocolCommand

        mirrorToActiveTerminal("\n[ssh] $ \(command)\n")

        if command.trimmingCharacters(in: .whitespacesAndNewlines) == "ashell-transcript" {
            send(AShellSSHTranscript.shared.snapshot(), to: channel, stderr: false, mirror: false)
            finish(channel: channel, status: 0)
            return
        }

        guard
            let stdinFile = fdopen(dup(stdinPipe.fileHandleForReading.fileDescriptor), "r"),
            let stdoutFile = fdopen(dup(stdoutPipe.fileHandleForWriting.fileDescriptor), "w"),
            let stderrFile = fdopen(dup(stderrPipe.fileHandleForWriting.fileDescriptor), "w")
        else {
            finish(channel: channel, status: 255)
            return
        }

        let stdoutFinished = DispatchSemaphore(value: 0)
        let stderrFinished = DispatchSemaphore(value: 0)

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            self.forwardAvailableData(
                from: handle,
                to: channel,
                stderr: false,
                mirror: mirrorCommandOutput,
                finished: stdoutFinished
            )
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            self.forwardAvailableData(
                from: handle,
                to: channel,
                stderr: true,
                mirror: mirrorCommandOutput,
                finished: stderrFinished
            )
        }

        // Give this worker a dedicated ios_system session/context so it does not
        // reuse the active terminal window's thread-local streams.
        ios_switchSession(sessionIdentifier)
        ios_setContext(UnsafeMutableRawPointer(sessionIdentifier))
        thread_stdin = nil
        thread_stdout = nil
        thread_stderr = nil
        ios_setStreams(stdinFile, stdoutFile, stderrFile)

        var status: Int32 = 255
        let pid = ios_fork()
        status = ios_system(commandToExecute)
        fflush(stdoutFile)
        fflush(stderrFile)
        ios_waitpid(pid)
        ios_releaseThreadId(pid)

        if status == 0 {
            status = ios_getCommandStatus()
        }

        // Close the Foundation-owned write ends after the duplicated stdio
        // descriptors have been flushed and closed. Readers then receive a
        // real EOF. A sentinel byte is not safe here because SCP output is
        // arbitrary binary data and may legitimately contain any byte value.
        fclose(stdoutFile)
        fclose(stderrFile)
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        _ = stdoutFinished.wait(timeout: .now() + 2)
        _ = stderrFinished.wait(timeout: .now() + 2)

        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil

        fclose(stdinFile)

        try? stdinPipe.fileHandleForReading.close()
        try? stdinPipe.fileHandleForWriting.close()
        try? stdoutPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForWriting.close()

        finish(channel: channel, status: status)
    }

    private func forwardAvailableData(
        from handle: FileHandle,
        to channel: Channel,
        stderr: Bool,
        mirror: Bool,
        finished: DispatchSemaphore
    ) {
        let data = handle.availableData
        if data.isEmpty {
            handle.readabilityHandler = nil
            finished.signal()
            return
        }

        send(data, to: channel, stderr: stderr, mirror: mirror)
    }

    private func isSCPProtocolCommand(_ command: String) -> Bool {
        let arguments = command.split(whereSeparator: { $0.isWhitespace })
        guard arguments.first.map(String.init) == "scp" else { return false }

        // OpenSSH's legacy SCP protocol runs the remote command in source
        // (-f) or sink (-t) mode. Its stdout/stderr are protocol channels and
        // can contain arbitrary file bytes, so they must never be decoded as
        // text and mirrored into the visible terminal.
        return arguments.dropFirst().contains { argument in
            argument.hasPrefix("-") && (argument.contains("f") || argument.contains("t"))
        }
    }

    private func quietSCPCommand(_ command: String) -> String {
        guard command.hasPrefix("scp") else { return command }

        // a-Shell's bundled scp prints its transfer meter to stdout even in
        // remote protocol mode. That text becomes part of downloaded files.
        // Force quiet mode without reparsing/requoting the user's path.
        return "scp -q" + command.dropFirst(3)
    }

    private func send(_ data: Data, to channel: Channel, stderr: Bool, mirror: Bool = true) {
        guard !data.isEmpty else { return }

        // Keep the SSH client as the authoritative output stream, while also
        // showing the same bytes in the currently active a-Shell terminal.
        // SceneDelegate.outputToTerminalView performs the actual SwiftTerm call
        // on the main queue and preserves the terminal's existing buffering.
        if mirror {
            mirrorToActiveTerminal(String(decoding: data, as: UTF8.self))
        }

        var buffer = channel.allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)

        let channelData = SSHChannelData(
            type: stderr ? .stdErr : .channel,
            data: .byteBuffer(buffer)
        )
        channel.writeAndFlush(channelData, promise: nil)
    }

    private func mirrorToActiveTerminal(_ string: String) {
        guard !string.isEmpty else { return }
        DispatchQueue.main.async {
            currentDelegate?.outputToTerminalView(string: string)
        }
    }

    private func finish(channel: Channel, status: Int32) {
        channel.triggerUserOutboundEvent(
            SSHChannelRequestEvent.ExitStatus(exitStatus: Int(status))
        ).whenComplete { _ in
            channel.close(promise: nil)
        }
    }
}

final class AShellSSHServer {
    static let shared = AShellSSHServer()

    private static let hostKeyDefaultsKey = "ashell.ssh.host-key.ed25519"

    private let eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let serverQueue = DispatchQueue(
        label: "ashell.ssh.server-bootstrap",
        qos: .userInitiated
    )

    private var listeningChannel: Channel?
    private var bonjourService: NetService?

    private init() {}

    func start(port: Int = 2222) {
        serverQueue.async { [self] in
            guard listeningChannel == nil else { return }

            do {
                let hostKey = Self.loadOrCreateHostKey()
                let authenticationDelegate = try AShellSSHAuthenticationDelegate()

                let bootstrap = ServerBootstrap(group: eventLoopGroup)
                    .childChannelInitializer { channel in
                        channel.eventLoop.makeCompletedFuture {
                            try channel.pipeline.syncOperations.addHandlers([
                                NIOSSHHandler(
                                    role: .server(
                                        .init(
                                            hostKeys: [hostKey],
                                            userAuthDelegate: authenticationDelegate,
                                            globalRequestDelegate: AShellSSHRemoteForwardingDelegate()
                                        )
                                    ),
                                    allocator: channel.allocator,
                                    inboundChildChannelInitializer: Self.initializeSSHChildChannel
                                ),
                                AShellSSHErrorHandler(),
                            ])
                        }
                    }
                    .serverChannelOption(
                        ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_REUSEADDR),
                        value: 1
                    )
                    .serverChannelOption(
                        ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY),
                        value: 1
                    )

                // Bind the IPv6 wildcard. On Apple platforms this also gives us
                // the native Wi-Fi path when IPv4 peer traffic is filtered.
                let channel = try bootstrap.bind(host: "::", port: port).wait()
                listeningChannel = channel
                DispatchQueue.main.async { [weak self] in
                    let service = NetService(
                        domain: "local.",
                        type: "_ssh._tcp.",
                        name: "a-Shell",
                        port: Int32(port)
                    )
                    self?.bonjourService = service
                    service.publish()
                }
                NSLog("a-Shell SSH server listening on [::]:\(port) as user 'ashell'")
            } catch {
                NSLog("Unable to start a-Shell SSH server: \(error)")
            }
        }
    }

    private static func initializeSSHChildChannel(
        _ channel: Channel,
        _ channelType: SSHChannelType
    ) -> EventLoopFuture<Void> {
        switch channelType {
        case .session:
            return channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(AShellSSHExecHandler())
            }
        case .directTCPIP, .forwardedTCPIP:
            return channel.eventLoop.makeFailedFuture(
                AShellSSHServerError.unsupportedChannelType
            )
        }
    }

    private static func loadOrCreateHostKey() -> NIOSSHPrivateKey {
        if let rawKey = UserDefaults.standard.data(forKey: hostKeyDefaultsKey),
           let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawKey) {
            return NIOSSHPrivateKey(ed25519Key: privateKey)
        }

        let privateKey = Curve25519.Signing.PrivateKey()
        UserDefaults.standard.set(privateKey.rawRepresentation, forKey: hostKeyDefaultsKey)
        return NIOSSHPrivateKey(ed25519Key: privateKey)
    }
}
