import Foundation

// Selection sets mirror `schema/schema.graphql`. The generated models in
// GraphQLTypes.generated.swift decode these responses, so a contract change
// that renames or removes a field fails loudly at decode time (and the
// contract-freeze check in CI catches drift before release).

private enum Fragments {
    static let participant = """
    fragment ParticipantFields on Participant {
      name
      email
    }
    """

    static let label = """
    fragment LabelFields on Label {
      id
      name
      kind
      color
      unreadCount
    }
    """

    static let threadSummary = """
    fragment ThreadSummaryFields on ThreadSummary {
      id
      subject
      snippet
      participants { ...ParticipantFields }
      lastMessageAt
      unread
      starred
      labels { ...LabelFields }
      messageCount
      hasAttachments
      snoozedUntil
    }
    """

    static let attachment = """
    fragment AttachmentFields on Attachment {
      id
      filename
      contentType
      sizeBytes
      sha256
    }
    """

    static let message = """
    fragment MessageFields on Message {
      id
      threadId
      from { ...ParticipantFields }
      to { ...ParticipantFields }
      cc { ...ParticipantFields }
      subject
      snippet
      bodyText
      bodyHtml
      bodySha256
      receivedAt
      unread
      hasAttachments
      attachments { ...AttachmentFields }
    }
    """

    static let thread = """
    fragment ThreadFields on Thread {
      id
      subject
      participants { ...ParticipantFields }
      labels { ...LabelFields }
      lastMessageAt
      unread
      starred
      messages { ...MessageFields }
    }
    """

    static let audit = """
    fragment QueueAuditFields on QueueAuditEntry {
      id
      queueId
      fromState
      toState
      actor
      detail
      idempotencyKey
      occurredAt
    }
    """

    static let outboundRow = """
    fragment OutboundQueueRowFields on OutboundQueueRow {
      id
      accountId
      state
      idempotencyKey
      clientIdempotencyKey
      to
      cc
      bcc
      subject
      bodySha256
      inReplyToMessageId
      sendAndArchive
      scheduledAt
      holdUntil
      retractUntil
      attempts
      providerMessageId
      lastError
      needsAttention
      createdAt
      updatedAt
      audit { ...QueueAuditFields }
    }
    """

    // GraphQL validation rejects unused fragments, so each operation includes
    // only its dependency closure.
    static let summarySet = [participant, label, threadSummary].joined(separator: "\n\n")
    static let threadSet = [participant, label, attachment, message, thread]
        .joined(separator: "\n\n")
    static let outboundSet = [audit, outboundRow].joined(separator: "\n\n")

    static let calendarEvent = """
    fragment CalendarEventFields on CalendarEvent {
      id
      calendarId
      recurringEventId
      title
      start
      end
      allDay
      timeZone
      isOrganizer
      canEdit
      location
      notes
      attendees {
        name
        email
        response
        isSelf
        organizer
      }
      myResponse
      webUrl
      meetingUrl
      reminderMinutes
    }
    """
}

public enum ViewerQuery: GraphQLOperation {
    public typealias Variables = EmptyVariables

    public struct Response: Decodable, Sendable {
        public let viewer: Viewer
    }

    public static let operationName = "Viewer"
    public static let document = """
    query Viewer {
      viewer {
        accountId
        email
        provider
        syncCursor
        sendAs {
          email
          name
          isDefault
          signature
        }
        needsReconnect
        pictureUrl
      }
    }
    """
}

/// The people the account has exchanged mail with, best first.
public enum ContactsQuery: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let limit: Int?

        public init(limit: Int? = nil) {
            self.limit = limit
        }
    }

    public struct Response: Decodable, Sendable {
        public let contacts: [Contact]
    }

    public static let operationName = "Contacts"
    public static let document = """
    query Contacts($limit: Int) {
      contacts(limit: $limit) {
        name
        email
      }
    }
    """
}

public enum CalendarEventsQuery: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let from: GraphQLDateTime
        public let to: GraphQLDateTime

        public init(from: GraphQLDateTime, to: GraphQLDateTime) {
            self.from = from
            self.to = to
        }
    }

    public struct Response: Decodable, Sendable {
        public let calendarEvents: CalendarEvents
    }

    public static let operationName = "CalendarEvents"
    public static let document = """
    query CalendarEvents($from: DateTime!, $to: DateTime!) {
      calendarEvents(from: $from, to: $to) {
        hasAccess
        canWrite
        calendars {
          id
          name
          color
          primary
          canEdit
        }
        events { ...CalendarEventFields }
      }
    }

    \(Fragments.calendarEvent)
    """
}

public enum CreateCalendarEventMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let input: CalendarEventInput

        public init(input: CalendarEventInput) {
            self.input = input
        }
    }

    public struct Response: Decodable, Sendable {
        public let createCalendarEvent: CalendarEvent
    }

    public static let operationName = "CreateCalendarEvent"
    public static let document = """
    mutation CreateCalendarEvent($input: CalendarEventInput!) {
      createCalendarEvent(input: $input) { ...CalendarEventFields }
    }

    \(Fragments.calendarEvent)
    """
}

public enum UpdateCalendarEventMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let id: String
        public let input: CalendarEventInput

        public init(id: String, input: CalendarEventInput) {
            self.id = id
            self.input = input
        }
    }

    public struct Response: Decodable, Sendable {
        public let updateCalendarEvent: CalendarEvent
    }

    public static let operationName = "UpdateCalendarEvent"
    public static let document = """
    mutation UpdateCalendarEvent($id: ID!, $input: CalendarEventInput!) {
      updateCalendarEvent(id: $id, input: $input) { ...CalendarEventFields }
    }

    \(Fragments.calendarEvent)
    """
}

public enum DeleteCalendarEventMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let id: String

        public init(id: String) {
            self.id = id
        }
    }

    public struct Response: Decodable, Sendable {
        public let deleteCalendarEvent: Bool
    }

    public static let operationName = "DeleteCalendarEvent"
    public static let document = """
    mutation DeleteCalendarEvent($id: ID!) {
      deleteCalendarEvent(id: $id)
    }
    """
}

public enum RespondToCalendarEventMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let id: String
        public let response: CalendarResponse

        public init(id: String, response: CalendarResponse) {
            self.id = id
            self.response = response
        }
    }

    public struct Response: Decodable, Sendable {
        public let respondToCalendarEvent: CalendarEvent
    }

    public static let operationName = "RespondToCalendarEvent"
    public static let document = """
    mutation RespondToCalendarEvent($id: ID!, $response: CalendarResponse!) {
      respondToCalendarEvent(id: $id, response: $response) { ...CalendarEventFields }
    }

    \(Fragments.calendarEvent)
    """
}

public enum MailboxDeltaQuery: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let cursor: String?

        public init(cursor: String? = nil) {
            self.cursor = cursor
        }
    }

    public struct Response: Decodable, Sendable {
        public let mailboxDelta: MailboxDelta
    }

    public static let operationName = "MailboxDelta"
    public static let document = """
    query MailboxDelta($cursor: String) {
      mailboxDelta(cursor: $cursor) {
        nextCursor
        hasMore
        resetRequired
        upserts { ...ThreadSummaryFields }
        labels { ...LabelFields }
        deletedThreadIds
      }
    }

    \(Fragments.summarySet)
    """
}

public enum ThreadQuery: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let id: String

        public init(id: String) {
            self.id = id
        }
    }

    public struct Response: Decodable, Sendable {
        public let thread: MailThread?
    }

    public static let operationName = "Thread"
    public static let document = """
    query Thread($id: ID!) {
      thread(id: $id) { ...ThreadFields }
    }

    \(Fragments.threadSet)
    """
}

public enum SearchQuery: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let query: String
        public let limit: Int?
        public let cursor: String?
        public let scope: SearchScope?
        public let labelId: String?

        public init(
            query: String,
            limit: Int? = nil,
            cursor: String? = nil,
            scope: SearchScope? = nil,
            labelId: String? = nil
        ) {
            self.query = query
            self.limit = limit
            self.cursor = cursor
            self.scope = scope
            self.labelId = labelId
        }
    }

    public struct Response: Decodable, Sendable {
        public let search: SearchConnection
    }

    public static let operationName = "Search"
    public static let document = """
    query Search($query: String!, $limit: Int, $cursor: String, $scope: SearchScope, $labelId: ID) {
      search(query: $query, limit: $limit, cursor: $cursor, scope: $scope, labelId: $labelId) {
        threads { ...ThreadSummaryFields }
        nextCursor
        totalEstimate
      }
    }

    \(Fragments.summarySet)
    """
}

public enum OutboundQueueQuery: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let states: [OutboundQueueState]?
        public let limit: Int?

        public init(states: [OutboundQueueState]? = nil, limit: Int? = nil) {
            self.states = states
            self.limit = limit
        }
    }

    public struct Response: Decodable, Sendable {
        public let outboundQueue: [OutboundQueueRow]
    }

    public static let operationName = "OutboundQueue"
    public static let document = """
    query OutboundQueue($states: [OutboundQueueState!], $limit: Int) {
      outboundQueue(states: $states, limit: $limit) { ...OutboundQueueRowFields }
    }

    \(Fragments.outboundSet)
    """
}

public enum TriageMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let input: TriageInput

        public init(input: TriageInput) {
            self.input = input
        }
    }

    public struct Response: Decodable, Sendable {
        public let triage: TriagePayload
    }

    public static let operationName = "Triage"
    public static let document = """
    mutation Triage($input: TriageInput!) {
      triage(input: $input) {
        threadIds
        action
        appliedAt
        undoToken
      }
    }
    """
}

public enum SendMessageMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let input: SendMessageInput

        public init(input: SendMessageInput) {
            self.input = input
        }
    }

    public struct Response: Decodable, Sendable {
        public let sendMessage: SendMessagePayload
    }

    public static let operationName = "SendMessage"
    public static let document = """
    mutation SendMessage($input: SendMessageInput!) {
      sendMessage(input: $input) {
        row { ...OutboundQueueRowFields }
        deduplicated
      }
    }

    \(Fragments.outboundSet)
    """
}

public enum ScheduleSendMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let input: ScheduleSendInput

        public init(input: ScheduleSendInput) {
            self.input = input
        }
    }

    public struct Response: Decodable, Sendable {
        public let scheduleSend: SendMessagePayload
    }

    public static let operationName = "ScheduleSend"
    public static let document = """
    mutation ScheduleSend($input: ScheduleSendInput!) {
      scheduleSend(input: $input) {
        row { ...OutboundQueueRowFields }
        deduplicated
      }
    }

    \(Fragments.outboundSet)
    """
}

public enum CancelScheduledSendMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let id: String
        public let idempotencyKey: String

        public init(id: String, idempotencyKey: String) {
            self.id = id
            self.idempotencyKey = idempotencyKey
        }
    }

    public struct Response: Decodable, Sendable {
        public let cancelScheduledSend: OutboundQueueRow
    }

    public static let operationName = "CancelScheduledSend"
    public static let document = """
    mutation CancelScheduledSend($id: ID!, $idempotencyKey: String!) {
      cancelScheduledSend(id: $id, idempotencyKey: $idempotencyKey) { ...OutboundQueueRowFields }
    }

    \(Fragments.outboundSet)
    """
}

public enum RetractSendMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let id: String
        public let idempotencyKey: String

        public init(id: String, idempotencyKey: String) {
            self.id = id
            self.idempotencyKey = idempotencyKey
        }
    }

    public struct Response: Decodable, Sendable {
        public let retractSend: OutboundQueueRow
    }

    public static let operationName = "RetractSend"
    public static let document = """
    mutation RetractSend($id: ID!, $idempotencyKey: String!) {
      retractSend(id: $id, idempotencyKey: $idempotencyKey) { ...OutboundQueueRowFields }
    }

    \(Fragments.outboundSet)
    """
}

public enum RegisterDeviceMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let input: RegisterDeviceInput

        public init(input: RegisterDeviceInput) {
            self.input = input
        }
    }

    public struct Response: Decodable, Sendable {
        public let registerDevice: DeviceRegistration
    }

    public static let operationName = "RegisterDevice"
    public static let document = """
    mutation RegisterDevice($input: RegisterDeviceInput!) {
      registerDevice(input: $input) {
        id
        platform
        environment
        topic
        viaRelay
        createdAt
        lastSeenAt
      }
    }
    """
}

public enum UnregisterDeviceMutation: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let token: String

        public init(token: String) {
            self.token = token
        }
    }

    public struct Response: Decodable, Sendable {
        public let unregisterDevice: Bool
    }

    public static let operationName = "UnregisterDevice"
    public static let document = """
    mutation UnregisterDevice($token: String!) {
      unregisterDevice(token: $token)
    }
    """
}

public enum PushDeliveryStatsQuery: GraphQLOperation {
    public struct Variables: Encodable, Sendable {
        public let windowSeconds: Int?

        public init(windowSeconds: Int? = nil) {
            self.windowSeconds = windowSeconds
        }
    }

    public struct Response: Decodable, Sendable {
        public let pushDeliveryStats: PushDeliveryStats
    }

    public static let operationName = "PushDeliveryStats"
    public static let document = """
    query PushDeliveryStats($windowSeconds: Int) {
      pushDeliveryStats(windowSeconds: $windowSeconds) {
        windowSeconds
        total
        accepted
        failed
        unregistered
        p50Milliseconds
        p95Milliseconds
        lastSentAt
      }
    }
    """
}
