// Re-exports every SwilChain target, so `import StudioCore` (studio, StudioApp, tests) keeps seeing every public symbol, and keeps
// the studio's old names for types that moved there (studio/FRAMEWORK.md).
@_exported @_spi(Internal) import SwilChainCore
@_exported @_spi(Internal) import SwilChainStore
@_exported @_spi(Internal) import SwilChainTrace
@_exported @_spi(Internal) import SwilChainBackends
@_exported @_spi(Internal) import SwilChainTools
@_exported @_spi(Internal) import SwilChainHTTP
@_exported @_spi(Internal) import SwilChainMCP
@_exported @_spi(Internal) import SwilChainEmbed
@_exported @_spi(Internal) import SwilChainRAG
@_exported @_spi(Internal) import SwilChainMemory
@_exported @_spi(Internal) import SwilChainAgents
@_exported @_spi(Internal) import SwilChainA2A
import Foundation

public typealias StudioError = SwilError
public typealias Provider = SyncAgentBackend
public typealias FieldType = OutputType
public typealias Field = OutputField
public typealias Model = OutputModel
/// Plain-thread facade used by the Studio bridges.
public final class StdioMCP: Sendable {
    private let client: MCPClient
    public init(_ label: String, client name: String, launch: @escaping MCPClient.Launch) {
        client = MCPClient(label, client: name) {
            // A stub is not enough: test code also runs before the first `setUp` and on threads that outlive their test.
            guard NSClassFromString("XCTestCase") == nil else { throw StudioError.value("tests start no real \(label) server: set its `transport`") }
            return try launch()
        }
    }
    public var label: String { client.label }
    public var clientName: String { client.clientName }
    public var transport: MCPClient.Transport? {
        get { try! Blocking.wait { await self.client.transport } }
        set { try! Blocking.wait { await self.client.setTransport(newValue) } }
    }
    public var cache: [String: String] {
        get { try! Blocking.wait { await self.client.cache } }
        set { try! Blocking.wait { await self.client.setCache(newValue) } }
    }
    func remember(_ value: String, for key: String) { try! Blocking.wait { await self.client.remember(value, for: key) } }
    public func reset() { try! Blocking.wait { await self.client.reset() } }
    /// Ends the server. `reset` only forgets what it listed.
    public func close() { try! Blocking.wait { await self.client.close() } }
    public func tools() throws -> [JSON] { try Blocking.wait { try await self.client.tools() } }
    public func request(_ method: String, _ params: JSON = [:], timeout: Double = 120) throws -> JSON {
        try Blocking.wait { try await self.client.request(method, params, timeout: timeout) }
    }
    public func call(_ name: String, _ args: JSON, timeout: Double) throws -> (String, Bool) {
        try Blocking.wait { try await self.client.call(name, args, timeout: timeout) }
    }
    public func remoteTools(prefix: String = "", timeout: Double = 120) throws -> [MCPRemoteTool] {
        try Blocking.wait { try await self.client.remoteTools(prefix: prefix, timeout: timeout) }
    }
}
