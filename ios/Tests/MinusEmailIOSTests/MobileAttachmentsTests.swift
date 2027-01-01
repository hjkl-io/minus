import MinusEmailCore
import Foundation
import XCTest
@testable import MinusEmailIOS
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class MobileAttachmentsTests: XCTestCase {
    // MARK: - How much fits

    func testAMessageTakesEighteenMillionBytesOfAttachments() {
        XCTAssertEqual(MobileAttachments.limitBytes, 18_000_000)
        XCTAssertTrue(MobileAttachments.fits(18_000_000, with: []))
        XCTAssertFalse(MobileAttachments.fits(18_000_001, with: []))

        let carried = [
            MobileFixtures.file(id: "local-1", sizeBytes: 10_000_000),
            MobileFixtures.file(id: "local-2", sizeBytes: 7_000_000),
        ]
        XCTAssertEqual(MobileAttachments.totalBytes(carried), 17_000_000)
        XCTAssertEqual(MobileAttachments.room(with: carried), 1_000_000)
        XCTAssertTrue(MobileAttachments.fits(1_000_000, with: carried))
        XCTAssertFalse(MobileAttachments.fits(1_000_001, with: carried))
    }

    func testForwardedAttachmentsCountTowardsTheLimitByTheirRecordedSize() {
        let forwarded = MobileAttachments.forwarded(
            from: MobileFixtures.message(attachments: [
                MobileFixtures.attachment(id: "attachment-1", sizeBytes: 17_500_000),
            ])
        )
        XCTAssertEqual(MobileAttachments.totalBytes(forwarded), 17_500_000)
        XCTAssertTrue(MobileAttachments.fits(500_000, with: forwarded))
        XCTAssertFalse(MobileAttachments.fits(500_001, with: forwarded))
    }

    func testWhatWasLeftOutIsSaidWithTheLimit() {
        XCTAssertNil(MobileAttachments.leftOutNote(tooLarge: [], unreadable: []))
        XCTAssertEqual(
            MobileAttachments.leftOutNote(tooLarge: ["Film.mov"], unreadable: []),
            "Film.mov was not added. Attachments can be 18 MB in total at most."
        )
        XCTAssertEqual(
            MobileAttachments.leftOutNote(tooLarge: ["Film.mov", "Photo 3.jpg"], unreadable: []),
            "2 files were not added. Attachments can be 18 MB in total at most."
        )
        XCTAssertEqual(
            MobileAttachments.leftOutNote(tooLarge: [], unreadable: ["Notes.txt"]),
            "Notes.txt could not be attached."
        )
        XCTAssertEqual(
            MobileAttachments.leftOutNote(tooLarge: ["Film.mov"], unreadable: ["Notes.txt", "Empty.bin"]),
            "Film.mov was not added. Attachments can be 18 MB in total at most. 2 files could not be attached."
        )
    }

    // MARK: - Photos

    func testAPhotoIsNamedByTheFirstFreeNumber() {
        XCTAssertEqual(MobileAttachments.photoName(fileExtension: "jpg", among: []), "Photo 1.jpg")
        XCTAssertEqual(MobileAttachments.photoName(fileExtension: "jpeg", among: []), "Photo 1.jpg")
        XCTAssertEqual(MobileAttachments.photoName(fileExtension: ".PNG", among: []), "Photo 1.png")
        XCTAssertEqual(MobileAttachments.photoName(fileExtension: "", among: []), "Photo 1")

        let carried = [
            MobileFixtures.file(id: "local-1", filename: "Photo 1.jpg"),
            MobileFixtures.file(id: "local-2", filename: "Report.pdf"),
            MobileFixtures.file(id: "local-3", filename: "photo 2.PNG"),
        ]
        XCTAssertEqual(MobileAttachments.photoName(fileExtension: "jpg", among: carried), "Photo 3.jpg")

        // A number freed by taking a photo off is used again.
        let gap = [MobileFixtures.file(id: "local-4", filename: "Photo 2.jpg")]
        XCTAssertEqual(MobileAttachments.photoName(fileExtension: "heic", among: gap), "Photo 1.heic")
    }

    func testAPictureIsKnownByHowItsBytesBegin() {
        func data(_ bytes: [UInt8]) -> Data {
            Data(bytes + [UInt8](repeating: 0, count: 16))
        }
        XCTAssertEqual(MobileAttachments.imageKind(of: data([0xFF, 0xD8, 0xFF, 0xE0])), .jpeg)
        XCTAssertEqual(MobileAttachments.imageKind(of: data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])), .png)
        XCTAssertEqual(MobileAttachments.imageKind(of: data(Array("GIF89a".utf8))), .gif)
        XCTAssertEqual(
            MobileAttachments.imageKind(of: data(Array("RIFF".utf8) + [1, 2, 3, 4] + Array("WEBP".utf8))),
            .webp
        )
        XCTAssertEqual(
            MobileAttachments.imageKind(of: data([0, 0, 0, 0x18] + Array("ftypheic".utf8))),
            .heic
        )
        XCTAssertEqual(
            MobileAttachments.imageKind(of: data([0, 0, 0, 0x18] + Array("ftypmif1".utf8))),
            .heic
        )
        XCTAssertNil(MobileAttachments.imageKind(of: data([0, 0, 0, 0x18] + Array("ftypisom".utf8))))
        XCTAssertNil(MobileAttachments.imageKind(of: Data([0xFF, 0xD8])))
        XCTAssertNil(MobileAttachments.imageKind(of: Data()))

        XCTAssertEqual(MobileAttachments.ImageKind.jpeg.contentType, "image/jpeg")
        XCTAssertEqual(MobileAttachments.ImageKind.jpeg.fileExtension, "jpg")
    }

    // MARK: - Kept files

    func testOnlyAFileThePhoneKeepsHasAFile() {
        let forwarded = MobileAttachments.forwarded(
            from: MobileFixtures.message(attachments: [MobileFixtures.attachment(id: "attachment-1")])
        )
        XCTAssertEqual(forwarded.map(\.id), ["forward:attachment-1"])
        XCTAssertEqual(forwarded.map(\.forwardedAttachmentId), ["attachment-1"])
        XCTAssertEqual(
            MobileAttachments.fileIDs(of: forwarded + [MobileFixtures.file(id: "local-1")]),
            ["local-1"]
        )
    }

    func testFilesAreNeededByDraftsAndByUnfinishedSends() {
        func draft(_ id: String) -> ComposeDraft {
            ComposeDraft(to: ["ada@example.com"], attachments: [MobileFixtures.file(id: id)])
        }
        func record(_ id: String, _ state: OutboxRecord.State) -> OutboxRecord {
            OutboxRecord(
                id: "outbox-\(id)",
                draft: draft(id),
                state: state,
                releaseAt: nil,
                createdAt: MobileFixtures.base,
                idempotencyKey: "send:\(id)"
            )
        }
        let saved = SavedDraft(
            id: "draft-1",
            draft: draft("in-draft"),
            kind: .new,
            opening: ComposeDraft(to: []),
            updatedAt: MobileFixtures.base
        )
        XCTAssertEqual(MobileAttachments.fileIDs(in: [saved]), ["in-draft"])
        XCTAssertEqual(
            MobileAttachments.fileIDs(inUnfinished: [
                record("held", .pendingRetract),
                record("going", .releasing),
                record("failed", .failed),
                record("sent", .sent),
                record("undone", .cancelled),
                record("later", .scheduled),
            ]),
            ["held", "going", "failed"]
        )
    }

    func testAMessageTakenBackHasNoUploadsLeft() {
        let draft = ComposeDraft(
            to: ["ada@example.com"],
            subject: "Files",
            attachments: [
                MobileFixtures.file(id: "local-1", uploadId: "upload-1"),
                MobileFixtures.file(id: "local-2", uploadId: "upload-2"),
            ]
        )
        let back = MobileAttachments.withoutUploads(draft)

        XCTAssertNil(back.attachmentUploadIds)
        XCTAssertEqual(back.attachments.map(\.id), ["local-1", "local-2"])
        XCTAssertEqual(back.subject, "Files")
    }

    // MARK: - The upload as HTTP

    func testTheUploadRequestNamesTheFileInTheQuery() throws {
        let endpoint = MobileEndpoint(rawValue: "mail.example.com")
        // Spaces, letters outside ASCII and a plus sign.
        let name = "R\u{E9}sum\u{E9} + notes v2.pdf"
        let request = try XCTUnwrap(
            MobileUpload.request(
                endpoint: endpoint,
                filename: name,
                contentType: "application/pdf",
                token: "session-token"
            )
        )

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer session-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/pdf")
        XCTAssertEqual(request.timeoutInterval, MobileUpload.timeout)
        XCTAssertGreaterThan(MobileUpload.timeout, 60)

        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(
            url.absoluteString,
            "https://mail.example.com/attachments/uploads?filename=R%C3%A9sum%C3%A9%20+%20notes%20v2.pdf"
        )
        // Read as the server reads it, the name is the name.
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.path, "/attachments/uploads")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "filename", value: name)])
    }

    func testANameCannotAddToTheQuery() throws {
        let endpoint = MobileEndpoint(rawValue: "mail.example.com")
        let name = "a&b=c#d?.txt"
        let url = try XCTUnwrap(endpoint.attachmentUploadURL(filename: name))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "filename", value: name)])
        XCTAssertNil(components.fragment)
    }

    func testAFileWithNoKnownTypeIsSentAsBytes() throws {
        let request = try XCTUnwrap(
            MobileUpload.request(
                endpoint: MobileEndpoint(rawValue: "mail.example.com"),
                filename: "data.bin",
                contentType: "",
                token: "t"
            )
        )
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
        XCTAssertNil(
            MobileUpload.request(
                endpoint: MobileEndpoint(rawValue: ""),
                filename: "data.bin",
                contentType: "",
                token: "t"
            )
        )
    }

    func testTheServersAnswerGivesTheUploadsId() throws {
        let body = Data("""
        {"id":"upload-1","filename":"Report.pdf","contentType":"application/pdf",
         "sizeBytes":1200,"sha256":"abc"}
        """.utf8)
        let file = try MobileUpload.result(status: 201, body: body)

        XCTAssertEqual(
            file,
            MobileUploadedFile(
                id: "upload-1",
                filename: "Report.pdf",
                contentType: "application/pdf",
                sizeBytes: 1_200,
                sha256: "abc"
            )
        )
        XCTAssertThrowsError(try MobileUpload.result(status: 201, body: Data("ok".utf8))) { error in
            XCTAssertEqual(error as? MobileUploadError, .unreadableAnswer)
        }
    }

    func testARefusalIsToldInTheServersWords() {
        func failure(_ status: Int, _ text: String) -> MobileUploadError? {
            do {
                _ = try MobileUpload.result(status: status, body: Data(text.utf8))
                return nil
            } catch {
                return error as? MobileUploadError
            }
        }

        XCTAssertEqual(failure(413, "The file is larger than 18 MB."), .refused("The file is larger than 18 MB."))
        XCTAssertEqual(failure(400, "The file is empty.\n"), .refused("The file is empty."))
        XCTAssertEqual(failure(500, "The file could not be stored."), .refused("The file could not be stored."))
        XCTAssertEqual(failure(401, ""), .signedOut)
        XCTAssertEqual(failure(503, ""), .server(status: 503))
        XCTAssertEqual(failure(502, "<html><body>Bad Gateway</body></html>"), .server(status: 502))

        XCTAssertEqual(
            MobileUploadError.refused("The file is larger than 18 MB.").description,
            "The file is larger than 18 MB."
        )
        XCTAssertTrue(MobileUploadError.server(status: 503).description.contains("503"))
        XCTAssertTrue(MobileUploadError.missingFile("Report.pdf").description.hasPrefix("Report.pdf"))
    }

    func testProgressSaysWhichFileOfHowMany() {
        XCTAssertEqual(MobileUploadProgress(file: 2, total: 3).label, "Uploading 2 of 3…")
        XCTAssertEqual(MobileUploadProgress(file: 1, total: 1).label, "Uploading attachment…")
    }
}
