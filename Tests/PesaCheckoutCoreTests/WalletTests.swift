import XCTest
@testable import PesaCheckoutCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class WalletTests: XCTestCase {
    private let wallets = """
    ,"methods":["card","apple_pay","google_pay"],"wallets":{
      "applePay":{"countryCode":"GB","supportedNetworks":["visa","masterCard"],"merchantCapabilities":["3DS"]},
      "googlePay":{"environment":"TEST","countryCode":"GB","merchantName":"Shop","gatewayId":"g","gatewayMerchantId":"m","allowedCardNetworks":["VISA"]}}
    """

    private func client(_ edge: FakeEdge, deviceId: String? = nil) -> PesaCheckoutClient {
        PesaCheckoutClient(configuration: .init(checkoutURL: URL(string: "https://checkout.test")!),
                           transport: edge, sleep: { _ in }, deviceId: deviceId)
    }

    private func authorization(name: String = "Ada Lovelace", brand: String? = "visa", last4: String? = "1111") -> WalletAuthorization {
        WalletAuthorization(token: "dG9rZW4=", payerName: name, payerCountry: "GB", cardBrand: brand, cardLast4: last4)
    }

    private final class Presenter: PesaChallengePresenter, @unchecked Sendable {
        var opened: [URL] = []
        func open(_ url: URL, onCancelled: @escaping @Sendable () -> Void) async -> Bool { opened.append(url); return true }
        func close() async {}
    }

    func testSessionDecodesWalletsAndOffers() throws {
        let s = try JSONDecoder().decode(CheckoutSession.self, from: Data(session(extra: wallets).replacingOccurrences(of: "\"methods\":[\"card\"],", with: "").utf8))
        XCTAssertEqual(s.wallets.applePay, ApplePayConfig(countryCode: "GB", supportedNetworks: ["visa", "masterCard"], merchantCapabilities: ["3DS"]))
        XCTAssertTrue(s.offers(.applePay))
        XCTAssertFalse(s.offers(.googlePay))
    }

    func testSessionWithoutWalletsOffersNone() throws {
        let s = try JSONDecoder().decode(CheckoutSession.self, from: Data(session().utf8))
        XCTAssertNil(s.wallets.applePay)
        XCTAssertFalse(s.offers(.applePay))
    }

    func testApplePayNeedsBothTheMethodAndItsConfig() throws {
        let noMethod = session(extra: ",\"wallets\":{\"applePay\":{\"countryCode\":\"GB\",\"supportedNetworks\":[\"visa\"],\"merchantCapabilities\":[\"3DS\"]}}")
        XCTAssertFalse(try JSONDecoder().decode(CheckoutSession.self, from: Data(noMethod.utf8)).offers(.applePay))
        let noConfig = session().replacingOccurrences(of: "[\"card\"]", with: "[\"card\",\"apple_pay\"]")
        XCTAssertFalse(try JSONDecoder().decode(CheckoutSession.self, from: Data(noConfig.utf8)).offers(.applePay))
    }

    func testWalletPostsTheExactBodyAndFollows() async throws {
        let edge = FakeEdge()
        edge.wallet = [.init(status: 202, body: session(attempt: attempt("pending")))]
        edge.sessions = [.init(status: 200, body: session(state: "settled", attempt: attempt("captured")))]
        let result = try await client(edge, deviceId: "dev-1").payWithWallet(
            intentId: "int_1", clientSecret: "sec", wallet: .applePay, authorization: authorization(),
            email: " ada@example.com ", challenge: Presenter())
        XCTAssertTrue(result.isSuccess)
        let req = edge.requests[0]
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.path, "/c/int_1/wallet")
        XCTAssertEqual(req.value(forHTTPHeaderField: "X-Client-Secret"), "sec")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = edge.bodies[0]
        XCTAssertEqual(Set(body.keys), ["clientSecret", "wallet", "token", "payer", "card", "deviceId"])
        XCTAssertEqual(body["clientSecret"] as? String, "sec")
        XCTAssertEqual(body["wallet"] as? String, "apple_pay")
        XCTAssertEqual(body["token"] as? String, "dG9rZW4=")
        XCTAssertEqual(body["deviceId"] as? String, "dev-1")
        XCTAssertEqual(body["payer"] as? [String: String], ["name": "Ada Lovelace", "country": "GB", "email": "ada@example.com"])
        XCTAssertEqual(body["card"] as? [String: String], ["brand": "visa", "last4": "1111"])
        XCTAssertEqual(edge.requests.filter { $0.url!.path.hasSuffix("/session") }.count, 1)
    }

    func testOptionalFieldsAreLeftOut() async throws {
        let edge = FakeEdge()
        edge.wallet = [.init(status: 202, body: session(state: "settled", attempt: attempt("captured")))]
        _ = try await client(edge).payWithWallet(intentId: "int_1", clientSecret: "sec", wallet: .applePay,
                                                 authorization: authorization(brand: nil, last4: nil), challenge: Presenter())
        let body = edge.bodies[0]
        XCTAssertEqual(Set(body.keys), ["clientSecret", "wallet", "token", "payer"])
        XCTAssertEqual(body["payer"] as? [String: String], ["name": "Ada Lovelace", "country": "GB"])
    }

    func testPayerNameIsCollapsedAndCutTo26() async throws {
        let edge = FakeEdge()
        edge.wallet = [.init(status: 202, body: session(state: "settled", attempt: attempt("captured")))]
        _ = try await client(edge).payWithWallet(
            intentId: "int_1", clientSecret: "sec", wallet: .applePay,
            authorization: authorization(name: "  Ada \n  Augusta   King Lovelace, Countess of Lovelace "), challenge: Presenter())
        let name = (edge.bodies[0]["payer"] as? [String: String])?["name"]
        XCTAssertEqual(name, "Ada Augusta King Lovelace,")
        XCTAssertEqual(name?.count, 26)
    }

    func testThreeDSChallengeOpensForAWallet() async throws {
        let edge = FakeEdge()
        edge.wallet = [.init(status: 202, body: session(attempt: attempt("requires_3ds", challenge: true)))]
        edge.sessions = [.init(status: 200, body: session(state: "settled", attempt: attempt("captured")))]
        let presenter = Presenter()
        let result = try await client(edge).payWithWallet(intentId: "int_1", clientSecret: "sec", wallet: .applePay,
                                                          authorization: authorization(), challenge: presenter)
        XCTAssertTrue(result.isSuccess)
        XCTAssertEqual(presenter.opened.count, 1)
    }

    func testGatewayPayerNameErrorSurfacesWithItsField() async {
        let edge = FakeEdge()
        edge.wallet = [.init(status: 422, body: #"{"error":{"code":"invalid_request","message":"payer.name must be 3 to 26 characters","field":"payer.name"}}"#)]
        do {
            _ = try await client(edge).payWithWallet(intentId: "int_1", clientSecret: "sec", wallet: .applePay,
                                                     authorization: authorization(name: "Al"), challenge: Presenter())
            XCTFail("expected error")
        } catch let e as PesaCheckoutError {
            XCTAssertEqual(e.code, .invalidRequest)
            XCTAssertEqual(e.field, "payer.name")
            XCTAssertEqual(e.status, 422)
        } catch { XCTFail("\(error)") }
    }

    func testTheOldThreeArgumentCallIsUnavailable() async {
        let edge = FakeEdge()
        do {
            _ = try await client(edge).payWithWallet(intentId: "int_1", clientSecret: "sec", wallet: .applePay)
            XCTFail("expected error")
        } catch let e as PesaCheckoutError {
            XCTAssertEqual(e.code, .walletUnavailable)
        } catch { XCTFail("\(error)") }
        XCTAssertTrue(edge.requests.isEmpty)
    }

    func testGooglePayIsUnavailableOnIOS() async {
        let edge = FakeEdge()
        do {
            _ = try await client(edge).payWithWallet(intentId: "int_1", clientSecret: "sec", wallet: .googlePay,
                                                     authorization: authorization(), challenge: Presenter())
            XCTFail("expected error")
        } catch let e as PesaCheckoutError {
            XCTAssertEqual(e.code, .walletUnavailable)
            XCTAssertEqual(e.message, PesaStrings.resolve(nil).errorWalletUnavailable)
        } catch { XCTFail("\(error)") }
        XCTAssertTrue(edge.requests.isEmpty)
    }

    func testWalletErrorCodesAndMessages() {
        XCTAssertEqual(PesaCheckoutError.Code.walletCancelled.rawValue, "wallet_cancelled")
        XCTAssertEqual(PesaCheckoutError.Code.walletUnavailable.rawValue, "wallet_unavailable")
        for s in PesaStrings.all {
            XCTAssertEqual(s.message(for: .walletCancelled), s.errorWalletCancelled)
            XCTAssertEqual(s.message(for: .walletUnavailable), s.errorWalletUnavailable)
        }
    }

    func testAuthorizationNeverPrintsTheToken() {
        let text = "\(authorization()) \(String(reflecting: authorization()))"
        XCTAssertFalse(text.contains("dG9rZW4="))
    }

    func testLastFourIsReadFromTheCardName() {
        XCTAssertEqual(WalletAuthorization.lastFour(inDisplayName: "Visa 1111"), "1111")
        XCTAssertEqual(WalletAuthorization.lastFour(inDisplayName: "Mastercard Debit 0492"), "0492")
        XCTAssertNil(WalletAuthorization.lastFour(inDisplayName: "Apple Cash"))
        XCTAssertNil(WalletAuthorization.lastFour(inDisplayName: nil))
    }
}
