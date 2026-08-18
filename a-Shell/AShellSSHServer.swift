//
//  AShellSSHServer.swift
//  a-Shell
//
//  Experimental SSH server bridge for the local a-Shell execution runtime.
//  MVP scope: public-key authentication + SSH exec requests.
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

private final class AShellSSHExecHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private var commandStarted = false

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
                on: context.channel
            )

        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        // The first MVP intentionally does not support interactive stdin.
        // `ssh host 'command'` remains fully usable for commands that do not
        // require input. ShellRequest/PTY support comes in the next stage.
        _ = unwrapInboundIn(data)
    }
}

private final class AShellSSHCommandExecutor {
    static let shared = AShellSSHCommandExecutor()

    private let commandQueue = DispatchQueue(
        label: "ashell.ssh.command-executor",
        qos: .userInitiated
    )
    private let sessionIdentifier = strdup("ssh-server")!
    private let endOfTransmission: UInt8 = 0x04

    private init() {}

    deinit {
        free(sessionIdentifier)
    }

    func execute(command: String, on channel: Channel) {
        commandQueue.async { [self] in
            self.executeSynchronously(command: command, on: channel)
        }
    }

    private func executeSynchronously(command: String, on channel: Channel) {
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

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
                finished: stdoutFinished
            )
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            self.forwardAvailableData(
                from: handle,
                to: channel,
                stderr: true,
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
        status = ios_system(command)
        fflush(stdoutFile)
        fflush(stderrFile)
        ios_waitpid(pid)
        ios_releaseThreadId(pid)

        if status == 0 {
            status = ios_getCommandStatus()
        }

        // Use the same EOT mechanism already used elsewhere in a-Shell to tell
        // asynchronous pipe readers that all command output has been flushed.
        stdoutPipe.fileHandleForWriting.write(Data([endOfTransmission]))
        stderrPipe.fileHandleForWriting.write(Data([endOfTransmission]))

        _ = stdoutFinished.wait(timeout: .now() + 2)
        _ = stderrFinished.wait(timeout: .now() + 2)

        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil

        fclose(stdinFile)
        fclose(stdoutFile)
        fclose(stderrFile)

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
        finished: DispatchSemaphore
    ) {
        let data = handle.availableData
        guard !data.isEmpty else { return }

        if let eotIndex = data.firstIndex(of: endOfTransmission) {
            let payload = data.prefix(upTo: eotIndex)
            if !payload.isEmpty {
                send(Data(payload), to: channel, stderr: stderr)
            }
            finished.signal()
            return
        }

        send(data, to: channel, stderr: stderr)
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
                                            userAuthDelegate: authenticationDelegate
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
