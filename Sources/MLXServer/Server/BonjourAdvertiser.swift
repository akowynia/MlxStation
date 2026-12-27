import Foundation
import Network

public actor BonjourAdvertiser {
    public static let serviceType = "_mlxstation._tcp"
    public static let apiVersion = "1"
    public static let supportedProtocols = "openai,anthropic,ollama"

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.mlxstation.bonjour")
    public private(set) var isAdvertising: Bool = false

    public init() {}

    /// Security invariant: Bonjour advertisement is ONLY permitted when network exposure
    /// AND authentication (with an active token validator) are both explicitly enabled.
    public static func shouldAdvertise(securityConfiguration: SecurityConfiguration) -> Bool {
        securityConfiguration.exposeToNetwork
            && securityConfiguration.isAuthRequired
            && securityConfiguration.tokenValidator != nil
    }

    /// Minimal TXT record containing only API version, protocol names, and HTTP port.
    /// Never exposes credentials, tokens, user identifiers, or filesystem paths.
    public static func buildTXTRecordDictionary(port: Int) -> [String: String] {
        [
            "api_version": apiVersion,
            "protocols": supportedProtocols,
            "port": String(port)
        ]
    }

    @discardableResult
    public func start(
        serviceName: String = Host.current().localizedName ?? "MLXStation",
        port: Int,
        securityConfiguration: SecurityConfiguration
    ) -> Bool {
        stop()

        guard Self.shouldAdvertise(securityConfiguration: securityConfiguration) else {
            return false
        }

        do {
            let params = NWParameters.tcp
            let newListener = try NWListener(using: params, on: .any)
            let txtDict = Self.buildTXTRecordDictionary(port: port)
            let txtRecord = NWTXTRecord(txtDict)
            let safeName = String(serviceName.prefix(63))

            newListener.service = NWListener.Service(
                name: safeName,
                type: Self.serviceType,
                domain: nil,
                txtRecord: txtRecord
            )
            newListener.newConnectionHandler = { connection in
                connection.cancel()
            }
            newListener.start(queue: queue)
            self.listener = newListener
            self.isAdvertising = true
            return true
        } catch {
            self.listener = nil
            self.isAdvertising = false
            return false
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isAdvertising = false
    }
}
