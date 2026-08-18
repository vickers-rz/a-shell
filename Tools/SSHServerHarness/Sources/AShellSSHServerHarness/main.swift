import Crypto
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

private enum HarnessError: Error, CustomStringConvertible {
    case missingAuthorizedKey(String)
    case unsupportedChannelType
    case duplicateExecRequest

    var description: String {
        switch self {
        case .missingAuthorizedKey(let path):
            return "unable to read an OpenSSH public key from \(path)"
        case .unsupportedChannelType:
            return "unsupported SSH channel type"
        case .duplicateExecRequest:
            return "duplicate SSH exec request"
        }
    }
}

private final class PublicKeyAuthenticationDelegate: NIOSSHServerUserAuthenticationDelegate {
    private let allowedUsername: String
    private let allowedKey: NIOSSHPublicKey

    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods {
        .publicKey
    }

    init(username: String, openSSHKey: String) throws {
        self.allowedUsername = username
        self.allowedKey = try NIOSSHPublicKey(openSSHPublicKey: openSSHKey)
    }

    func requestReceived(
        request: NIOSSHUserAuthenticationRequest,
        responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>
    ) {
        guard request.username == allowedUsername,
              case .publicKey(let publicKeyRequest) = request.request,
              publicKeyRequest.publicKey == allowedKey else {
            responsePromise.succeed(.failure)
            return
        }

        responsePromise.succeed(.success)
    }
}

private final class ErrorHandler: ChannelInboundHandler, Sendable {
    typealias InboundIn = Any

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        fputs("SSH pipeline error: \(error)\n", stderr)
        context.close(promise: nil)
    }
}

private final class ExecHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let queue = DispatchQueue(label: "ashell.ssh.harness.exec")
    private var commandStarted = false
    private var process: Process?

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(
            ChannelOptions.allowRemoteHalfClosure,
            value: true
        ).assumeIsolated().whenFailure { error in
            context.fireErrorCaught(error)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        fputs("SSH exec channel became inactive\n", stderr)
        if process?.isRunning == true {
            process?.terminate()
        }
        process = nil
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard let request = event as? SSHChannelRequestEvent.ExecRequest else {
            context.fireUserInboundEventTriggered(event)
            return
        }

        guard !commandStarted else {
            context.fireErrorCaught(HarnessError.duplicateExecRequest)
            return
        }
        commandStarted = true
        fputs("SSH exec request: \(request.command)\n", stderr)

        let channel = context.channel
        queue.async {
            self.start(request: request, channel: channel)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        _ = unwrapInboundIn(data)
    }

    private func start(request: SSHChannelRequestEvent.ExecRequest, channel: Channel) {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", request.command]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        self.process = process

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            Self.forward(handle.availableData, to: channel, type: .channel)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            Self.forward(handle.availableData, to: channel, type: .stdErr)
        }

        process.terminationHandler = { process in
            fputs("SSH command exited with status \(process.terminationStatus)\n", stderr)
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil

            Self.forward(stdoutPipe.fileHandleForReading.readDataToEndOfFile(), to: channel, type: .channel)
            Self.forward(stderrPipe.fileHandleForReading.readDataToEndOfFile(), to: channel, type: .stdErr)

            channel.triggerUserOutboundEvent(
                SSHChannelRequestEvent.ExitStatus(exitStatus: Int(process.terminationStatus))
            ).whenComplete { _ in
                channel.close(promise: nil)
            }
        }

        do {
            try process.run()
            if request.wantReply {
                channel.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
            }
        } catch {
            fputs("Unable to run command: \(error)\n", stderr)
            if request.wantReply {
                channel.triggerUserOutboundEvent(ChannelFailureEvent(), promise: nil)
            }
            channel.close(promise: nil)
        }
    }

    private static func forward(_ data: Data, to channel: Channel, type: SSHChannelData.DataType) {
        guard !data.isEmpty else { return }

        var buffer = channel.allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)
        channel.writeAndFlush(
            SSHChannelData(type: type, data: .byteBuffer(buffer)),
            promise: nil
        )
    }
}

private func initializeChildChannel(
    _ channel: Channel,
    _ channelType: SSHChannelType
) -> EventLoopFuture<Void> {
    switch channelType {
    case .session:
        return channel.eventLoop.makeCompletedFuture {
            try channel.pipeline.syncOperations.addHandler(ExecHandler())
        }
    case .directTCPIP, .forwardedTCPIP:
        return channel.eventLoop.makeFailedFuture(HarnessError.unsupportedChannelType)
    }
}

private func loadAuthorizedKey(at path: String) throws -> String {
    guard let key = try? String(contentsOfFile: path, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
        !key.isEmpty else {
        throw HarnessError.missingAuthorizedKey(path)
    }
    return key
}

private func loadOrCreateHostKey(at path: String) throws -> NIOSSHPrivateKey {
    let keyURL = URL(fileURLWithPath: path)
    if let data = try? Data(contentsOf: keyURL),
       let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) {
        return NIOSSHPrivateKey(ed25519Key: key)
    }

    try FileManager.default.createDirectory(
        at: keyURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    let key = Curve25519.Signing.PrivateKey()
    try key.rawRepresentation.write(to: keyURL, options: .atomic)
    return NIOSSHPrivateKey(ed25519Key: key)
}

let environment = ProcessInfo.processInfo.environment
let username = environment["ASHELL_SSH_USERNAME"] ?? "ashell"
let port = Int(environment["ASHELL_SSH_PORT"] ?? "2222") ?? 2222
let home = FileManager.default.homeDirectoryForCurrentUser.path
let authorizedKeyPath = environment["ASHELL_AUTHORIZED_KEY"] ?? "\(home)/.ssh/id_ed25519.pub"
let hostKeyPath = environment["ASHELL_HOST_KEY"] ?? "\(FileManager.default.currentDirectoryPath)/.build/host-key.ed25519"

let authorizedKey = try loadAuthorizedKey(at: authorizedKeyPath)
private let authenticationDelegate = try PublicKeyAuthenticationDelegate(
    username: username,
    openSSHKey: authorizedKey
)
let hostKey = try loadOrCreateHostKey(at: hostKeyPath)
let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

defer {
    try? group.syncShutdownGracefully()
}

let bootstrap = ServerBootstrap(group: group)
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
                    inboundChildChannelInitializer: initializeChildChannel
                ),
                ErrorHandler(),
            ])
        }
    }
    .serverChannelOption(
        ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_REUSEADDR),
        value: 1
    )
    .childChannelOption(
        ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY),
        value: 1
    )

let channel = try bootstrap.bind(host: "127.0.0.1", port: port).wait()
print("a-Shell SSH harness listening on 127.0.0.1:\(port) as '\(username)'")
print("authorized key: \(authorizedKeyPath)")
try channel.closeFuture.wait()
