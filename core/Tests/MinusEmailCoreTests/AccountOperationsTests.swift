import XCTest
@testable import MinusEmailCore

final class AccountOperationsTests: XCTestCase {
    func testDeletingTheAccountAsksTheServerForIt() async throws {
        let transport = RecordingTransport(response: """
        {"data":{"deleteAccount":true}}
        """)

        try await GraphQLClient(transport: transport).deleteAccount()

        let requests = await transport.requests
        XCTAssertEqual(requests.first?.operationName, "DeleteAccount")
        XCTAssertEqual(requests.count, 1)
    }

    func testAServerThatRefusesIsNotTakenForDone() async {
        let client = GraphQLClient(transport: StubTransport(response: """
        {"errors":[{"message":"unauthenticated"}]}
        """))

        do {
            try await client.deleteAccount()
            XCTFail("a refusal has to be thrown")
        } catch {}
    }
}
