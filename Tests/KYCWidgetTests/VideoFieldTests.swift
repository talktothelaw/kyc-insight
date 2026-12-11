import XCTest
@testable import KYCWidget

final class VideoFieldTests: XCTestCase {

    private let statement = "I agree to open this account."

    private func provider(fields: String, data: String = "null") throws -> RawProvider {
        let json = """
        { "_id": "p1", "service": "video_consent", "type": "video_consent_x", "fields": [\(fields)], "data": \(data) }
        """
        return try JSONDecoder().decode(RawProvider.self, from: Data(json.utf8))
    }

    private var videoJSON: String {
        """
        { "_id": "f1", "name": "consentVideo", "title": "Consent Video", "inputType": "video", "required": true, "description": "\(statement)" }
        """
    }

    private func field(required: Bool = true) -> WidgetField {
        WidgetField(id: "f1", name: "consentVideo", label: "Consent Video", kind: .video, required: required)
    }

    private func build(_ field: WidgetField, value: AnyCodable) -> BuildSubmission.BuiltPayload {
        let section = WidgetSection(id: "s", name: "s", status: .initialized, providerId: "p1", providerType: "video_consent_x", fields: [field])
        let step = WidgetStep(id: "t", name: "t", slug: "tier_1", status: .initialized, sections: [section])
        return BuildSubmission.build(processToken: "tok", step: step, section: section, values: [field.id: value])
    }

    func test_normalizesVideoWithStatementAndUploadType() throws {
        let field = try XCTUnwrap(SchemaNormalizer.normalizeProviderFields(provider: provider(fields: videoJSON)).first)
        XCTAssertEqual(field.kind, .video)
        XCTAssertEqual(field.description, statement)
        XCTAssertEqual(field.kycType, "video_consent_x")
        XCTAssertTrue(field.required)
    }

    func test_normalizesVideoInsideAPickedOption() throws {
        let wrapper = """
        { "_id": "w1", "name": "method", "title": "Method", "inputType": "sysSelect", "options": [
          { "_id": "o1", "service": "Video", "type": "option_video", "fields": [\(videoJSON)] }
        ] }
        """
        let field = try XCTUnwrap(SchemaNormalizer.normalizeProviderFields(provider: provider(fields: wrapper)).first)
        let nested = try XCTUnwrap(field.sysSelectOptions?.first?.fields.first)
        XCTAssertEqual(nested.kind, .video)
        XCTAssertEqual(nested.description, statement)
        XCTAssertEqual(nested.kycType, "option_video")
    }

    func test_priorVideoIsNotRestored() throws {
        let raw = try provider(
            fields: videoJSON,
            data: #"{ "kycPayload": [{ "field": "consentVideo", "value": "65f000000000000000000001.mp4", "type": "video" }] }"#
        )
        let fields = SchemaNormalizer.normalizeProviderFields(provider: raw)
        XCTAssertTrue(SchemaNormalizer.extractSubmittedValues(provider: raw, fields: fields).isEmpty)
    }

    func test_submitsTheFileId() {
        let payload = build(field(), value: .object(["fileId": .string("file-1"), "uploaded": .bool(true)])).kycPayload
        XCTAssertEqual(payload.map(\.field), ["consentVideo"])
        XCTAssertEqual(payload.map(\.value), ["file-1"])
    }

    func test_submitsTheFileIdFromAPickedOption() {
        let option = SysSelectOption(providerId: "o1", providerType: "option_video", label: "Video", fields: [field()])
        let wrapper = WidgetField(id: "w1", name: "method", label: "Method", kind: .sysSelect, required: true, sysSelectOptions: [option])
        let built = build(wrapper, value: .object([
            "selectedType": .string("option_video"),
            "values": .object(["consentVideo": .object(["fileId": .string("file-1")])]),
        ]))
        XCTAssertEqual(built.optionalType, "option_video")
        XCTAssertEqual(built.kycPayload.map(\.field), ["consentVideo"])
        XCTAssertEqual(built.kycPayload.map(\.value), ["file-1"])
    }

    func test_requiredVideoNeedsAnUpload() {
        XCTAssertEqual(SectionValidator.validate(field: field(), value: nil), "Consent Video is required.")
        XCTAssertEqual(SectionValidator.validate(field: field(), value: .object(["name": .string("clip.mp4")])), "Consent Video is required.")
        XCTAssertNil(SectionValidator.validate(field: field(), value: .object(["fileId": .string("file-1")])))
        XCTAssertNil(SectionValidator.validate(field: field(required: false), value: nil))
    }
}

@MainActor
final class FileUploadContentTypeTests: XCTestCase {

    final class UploadStub: URLProtocol, @unchecked Sendable {
        static var multipartBody = ""
        static var requestedFile: String?
        static var uploadStatus = 200

        override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "upload.test" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let body = Self.read(request)
            var status = 200
            var reply: [String: Any] = ["key": "file-1.mp4"]
            if request.url!.path.contains("/file/upload/") {
                Self.multipartBody = String(decoding: body, as: UTF8.self)
                status = Self.uploadStatus
            } else if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let query = json["query"] as? String {
                if query.contains("completeFileUploadTwo") {
                    reply = ["data": ["completeFileUploadTwo": ["error": false, "message": "ok"]]]
                } else {
                    Self.requestedFile = (json["variables"] as? [String: Any])?["file"] as? String
                    reply = ["data": ["RequestFileUploadTwo": "file-1"]]
                }
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: reply))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        private static func read(_ request: URLRequest) -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
            return data
        }
    }

    override func setUp() {
        super.setUp()
        URLProtocol.registerClass(UploadStub.self)
        UploadStub.multipartBody = ""
        UploadStub.requestedFile = nil
        UploadStub.uploadStatus = 200
    }

    override func tearDown() {
        URLProtocol.unregisterClass(UploadStub.self)
        super.tearDown()
    }

    static func api() -> FileUploadAPI {
        FileUploadAPI(client: GraphQLClient(endpoint: URL(string: "https://upload.test/graphql")!, publicKey: "pk", session: .shared))
    }

    private func upload(name: String, mime: String?, fileType: FileUploadAPI.FileEnum? = nil) async throws {
        _ = try await Self.api().upload(
            data: Data("bytes".utf8), fileName: name, mimeType: mime,
            processToken: "tok", kycType: "video_consent_x", fieldName: "consentVideo", fileType: fileType
        )
    }

    func test_videoPartCarriesItsMimeType() async throws {
        try await upload(name: "clip.mp4", mime: "video/mp4", fileType: .mp4)
        XCTAssertEqual(UploadStub.requestedFile, "mp4")
        XCTAssertTrue(UploadStub.multipartBody.contains("\r\nContent-Type: video/mp4\r\n\r\nbytes"), UploadStub.multipartBody)
        XCTAssertFalse(UploadStub.multipartBody.contains("octet-stream"))
    }

    func test_imagePartCarriesItsMimeType() async throws {
        try await upload(name: "photo.jpg", mime: "image/jpeg")
        XCTAssertEqual(UploadStub.requestedFile, "jpg")
        XCTAssertTrue(UploadStub.multipartBody.contains("\r\nContent-Type: image/jpeg\r\n\r\nbytes"), UploadStub.multipartBody)
    }

    func test_unknownMimeTypeFallsBackToOctetStream() async throws {
        for mime in [nil, ""] {
            try await upload(name: "scan.pdf", mime: mime)
            XCTAssertTrue(UploadStub.multipartBody.contains("\r\nContent-Type: application/octet-stream\r\n\r\nbytes"), UploadStub.multipartBody)
        }
    }

    func test_documentFieldsStillRefuseAVideo() {
        XCTAssertNil(FileUploadAPI.detect(mime: "video/mp4", name: "clip.mp4"))
    }
}
