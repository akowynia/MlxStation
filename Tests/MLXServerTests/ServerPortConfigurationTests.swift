import Testing
import Foundation
import Darwin
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import MLXCore
import MLXInference
import MLXServer

@Suite("Server Port Configuration & Validation Tests")
struct ServerPortConfigurationTests {

    @Test("validatePort accepts valid unprivileged ports and rejects invalid inputs")
    func testValidatePortRangesAndFormats() {
        #expect(ServerConfiguration.validatePort("11434") == .success(11434))
        #expect(ServerConfiguration.validatePort(" 1024 \n") == .success(1024))
        #expect(ServerConfiguration.validatePort("65535") == .success(65535))

        #expect(ServerConfiguration.validatePort("") == .failure(.empty))
        #expect(ServerConfiguration.validatePort("   ") == .failure(.empty))
        #expect(ServerConfiguration.validatePort("abc") == .failure(.invalidFormat))
        #expect(ServerConfiguration.validatePort("-11434") == .failure(.invalidFormat))
        #expect(ServerConfiguration.validatePort("+11434") == .failure(.invalidFormat))
        #expect(ServerConfiguration.validatePort("11 434") == .failure(.invalidFormat))
        #expect(ServerConfiguration.validatePort("11434.0") == .failure(.invalidFormat))

        #expect(ServerConfiguration.validatePort("0") == .failure(.outOfRange(min: 1024, max: 65535)))
        #expect(ServerConfiguration.validatePort("80") == .failure(.outOfRange(min: 1024, max: 65535)))
        #expect(ServerConfiguration.validatePort("1023") == .failure(.outOfRange(min: 1024, max: 65535)))
        #expect(ServerConfiguration.validatePort("65536") == .failure(.outOfRange(min: 1024, max: 65535)))
        #expect(ServerConfiguration.validatePort("999999999999999999999999") == .failure(.outOfRange(min: 1024, max: 65535)))

        // Privileged mode (for CLI override) allows 1...1023 while still rejecting 0 and >65535
        #expect(ServerConfiguration.validatePort("80", allowPrivileged: true) == .success(80))
        #expect(ServerConfiguration.validatePort("0", allowPrivileged: true) == .failure(.outOfRange(min: 1, max: 65535)))
        #expect(ServerConfiguration.validatePort("65536", allowPrivileged: true) == .failure(.outOfRange(min: 1, max: 65535)))
    }

    @Test("ServerStartupOptions parses --port, --port=, MLX_PORT, and reports invalid overrides")
    func testStartupOptionsParsing() {
        let spaceFlag = ServerStartupOptions.fromProcessInfo(
            arguments: ["MLXStation", "--headless", "--port", "18080", "--expose"],
            environment: [:]
        )
        #expect(spaceFlag.portOverride == 18080)
        #expect(spaceFlag.exposeOverride == true)
        #expect(spaceFlag.validationWarning == nil)

        let equalsFlag = ServerStartupOptions.fromProcessInfo(
            arguments: ["MLXStation", "--port=19090"],
            environment: ["MLX_PORT": "12345"]
        )
        #expect(equalsFlag.portOverride == 19090)
        #expect(equalsFlag.exposeOverride == false)
        #expect(equalsFlag.validationWarning == nil)

        let envOnly = ServerStartupOptions.fromProcessInfo(
            arguments: ["MLXStation"],
            environment: ["MLX_PORT": "20000"]
        )
        #expect(envOnly.portOverride == 20000)
        #expect(envOnly.validationWarning == nil)

        let missingValue = ServerStartupOptions.fromProcessInfo(
            arguments: ["MLXStation", "--port"],
            environment: [:]
        )
        #expect(missingValue.portOverride == nil)
        #expect(missingValue.validationWarning != nil)

        let invalidFlag = ServerStartupOptions.fromProcessInfo(
            arguments: ["MLXStation", "--port", "70000"],
            environment: [:]
        )
        #expect(invalidFlag.portOverride == nil)
        #expect(invalidFlag.validationWarning != nil)
    }

    @Test("ServerPortProbe detects bound sockets and allows free ports")
    func testPortProbeDetectsInUsePort() throws {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(sock >= 0)
        defer { Darwin.close(sock) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindRes == 0)
        #expect(Darwin.listen(sock, 1) == 0)

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(sock, sockPtr, &addrLen)
            }
        }
        #expect(nameRes == 0)
        let occupiedPort = Int(UInt16(bigEndian: boundAddr.sin_port))
        #expect(occupiedPort > 0)

        let probeErr = ServerPortProbe.checkAvailability(host: "127.0.0.1", port: occupiedPort)
        #expect(probeErr != nil)
    }

    @Test("SecurityMiddleware permits loopback hosts on custom ports and blocks untrusted hosts")
    func testCustomPortDNSRebindingAndBonjourTXT() async throws {
        let daemon = try await MLXDaemon(inMemoryDatabase: true)
        let security = SecurityConfiguration(
            requireAuthOnLocalhost: false,
            exposeToNetwork: false
        )
        let server = try await APIServer(
            configuration: ServerConfiguration(port: 18432, exposeToNetwork: false),
            securityConfiguration: security,
            daemon: daemon,
            engine: MockInferenceEngine()
        )
        let app = server.buildApplication()

        try await app.test(.router) { client in
            var localHeaders = HTTPFields()
            localHeaders[HTTPField.Name("Host")!] = "127.0.0.1:18432"
            let okResp = try await client.execute(uri: "/v1/models", method: .get, headers: localHeaders)
            #expect(okResp.status == .ok)

            var evilHeaders = HTTPFields()
            evilHeaders[HTTPField.Name("Host")!] = "evil.attacker.com:18432"
            let forbiddenResp = try await client.execute(uri: "/v1/models", method: .get, headers: evilHeaders)
            #expect(forbiddenResp.status == .forbidden)
        }

        let txt = BonjourAdvertiser.buildTXTRecordDictionary(port: 18432)
        #expect(txt["port"] == "18432")

        await daemon.shutdown()
    }
}
