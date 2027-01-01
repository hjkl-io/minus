import XCTest
@testable import MinusEmailCore

final class GraphQLTests: XCTestCase {
    func testMailboxDeltaDecodesGeneratedTypes() async throws {
        let json = """
        {
          "data": {
            "mailboxDelta": {
              "nextCursor": "cursor-2",
              "hasMore": false,
              "resetRequired": false,
              "upserts": [{
                "id": "thread-1",
                "subject": "Quarterly budget",
                "snippet": "Numbers attached",
                "participants": [{"name": "Ada Lovelace", "email": "ada@example.com"}],
                "lastMessageAt": "2026-11-11T21:46:54.132Z",
                "unread": true,
                "starred": false,
                "labels": [{"id": "label-1", "name": "Inbox", "kind": "SYSTEM", "color": null, "unreadCount": 1}],
                "messageCount": 2,
                "hasAttachments": true
              }],
              "labels": [],
              "deletedThreadIds": ["thread-old"]
            }
          }
        }
        """
        let client = GraphQLClient(transport: StubTransport(response: json))
        let response = try await client.execute(MailboxDeltaQuery.self, variables: .init(cursor: nil))

        XCTAssertEqual(response.mailboxDelta.nextCursor, "cursor-2")
        XCTAssertEqual(response.mailboxDelta.upserts.first?.subject, "Quarterly budget")
        XCTAssertEqual(response.mailboxDelta.upserts.first?.labels.first?.kind, .system)
        XCTAssertEqual(response.mailboxDelta.upserts.first?.lastMessageAt.rawValue, "2026-11-11T21:46:54.132Z")
        XCTAssertEqual(response.mailboxDelta.deletedThreadIds, ["thread-old"])
    }

    func testSendMessageEncodesMutationVariables() async throws {
        let transport = RecordingTransport(response: """
        {"data":{"sendMessage":{"row":{
          "id":"row-1","accountId":"account-1","state":"QUEUED","idempotencyKey":"key-1",
          "clientIdempotencyKey":null,"to":["ada@example.com"],"cc":[],"bcc":[],
          "subject":"Hello","bodySha256":null,"bodyEncryption":null,"inReplyToMessageId":null,
          "sendAndArchive":true,"scheduledAt":null,"holdUntil":null,"retractUntil":null,
          "attempts":0,"leaseOwner":null,"leaseExpiresAt":null,"providerMessageId":null,
          "lastError":null,"needsAttention":false,
          "createdAt":"2026-11-11T21:46:54.132Z","updatedAt":"2026-11-11T21:46:54.132Z","audit":[]
        },"deduplicated":false}}}
        """)
        let client = GraphQLClient(transport: transport)
        let input = SendMessageInput(
            accountId: "account-1",
            to: ["ada@example.com"],
            cc: [],
            bcc: [],
            subject: "Hello",
            body: MessageBodyInput(text: "Body", html: nil),
            inReplyToMessageId: nil,
            sendAndArchive: true,
            idempotencyKey: "key-1",
            clientIdempotencyKey: "client-1",
            from: nil,
            attachmentIds: nil,
            forwardAttachmentIds: nil
        )

        let payload = try await client.execute(SendMessageMutation.self, variables: .init(input: input))
        XCTAssertEqual(payload.sendMessage.row.id, "row-1")

        let requests = await transport.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.operationName, "SendMessage")
        XCTAssertTrue(request.query.contains("sendMessage(input: $input)"))
        let body = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: request.variables) as? [String: Any]
        )
        let encoded = try XCTUnwrap(body["input"] as? [String: Any])
        XCTAssertEqual(encoded["idempotencyKey"] as? String, "key-1")
        XCTAssertEqual(encoded["accountId"] as? String, "account-1")
        XCTAssertEqual((encoded["body"] as? [String: Any])?["text"] as? String, "Body")
    }

    func testGraphQLErrorsAreSurfaced() async {
        let client = GraphQLClient(transport: StubTransport(response: """
        {"errors":[{"message":"not signed in"}]}
        """))
        do {
            _ = try await client.execute(ViewerQuery.self)
            XCTFail("expected an error")
        } catch let error as GraphQLClientError {
            XCTAssertEqual(error, .graphQL(messages: ["not signed in"]))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testHTTPStatusIsSurfaced() async {
        let client = GraphQLClient(transport: StubTransport(response: "", error: GraphQLClientError.httpStatus(401)))
        do {
            _ = try await client.execute(ViewerQuery.self)
            XCTFail("expected an error")
        } catch let error as GraphQLClientError {
            XCTAssertEqual(error, .httpStatus(401))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testGraphQLDateTimeRoundTrip() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000.123)
        let encoded = GraphQLDateTime(date)
        XCTAssertEqual(encoded.date?.timeIntervalSince1970 ?? 0, 1_700_000_000.123, accuracy: 0.001)

        let data = try JSONEncoder().encode(encoded)
        let decoded = try JSONDecoder().decode(GraphQLDateTime.self, from: data)
        XCTAssertEqual(decoded, encoded)

        let withoutFraction = GraphQLDateTime(rawValue: "2026-11-11T21:46:54Z")
        XCTAssertNotNil(withoutFraction.date)
    }

    /// A server still answers how it stores a body, to the builds that ask.
    /// What a newer build did not ask for is passed over.
    func testOutboundQueueRowPassesOverWhatItDoesNotAskFor() throws {
        let json = """
        {
          "id":"row-1","accountId":"account-1","state":"SCHEDULED","idempotencyKey":"key-1",
          "clientIdempotencyKey":"client-1","to":["ada@example.com"],"cc":[],"bcc":[],
          "subject":"Hello","bodySha256":"abc",
          "bodyEncryption":{"storage":"POSTGRES","algorithm":"AES-256-GCM","envelopeVersion":1},
          "inReplyToMessageId":null,"sendAndArchive":true,
          "scheduledAt":"2026-11-12T09:00:00.000Z","holdUntil":null,"retractUntil":null,
          "attempts":0,"leaseOwner":null,"leaseExpiresAt":null,"providerMessageId":null,
          "lastError":null,"needsAttention":false,
          "createdAt":"2026-11-11T21:46:54.132Z","updatedAt":"2026-11-11T21:46:54.132Z",
          "audit":[{"id":"audit-1","queueId":"row-1","fromState":null,"toState":"SCHEDULED","actor":"user","detail":"queued","idempotencyKey":"key-1","occurredAt":"2026-11-11T21:46:54.132Z"}]
        }
        """
        let row = try JSONDecoder().decode(OutboundQueueRow.self, from: Data(json.utf8))
        XCTAssertEqual(row.state, .scheduled)
        XCTAssertEqual(row.audit.first?.actor, "user")
        XCTAssertEqual(row.scheduledAt?.date, GraphQLDateTime(rawValue: "2026-11-12T09:00:00.000Z").date)
    }
}
