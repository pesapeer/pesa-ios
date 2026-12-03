#if canImport(UIKit) && canImport(PassKit)
import PassKit
import SwiftUI
import UIKit

private func paymentNetworks(for session: CheckoutSession) -> [PKPaymentNetwork] {
    let known: [String: PKPaymentNetwork] = ["visa": .visa, "mastercard": .masterCard, "amex": .amex,
                                             "discover": .discover, "maestro": .maestro]
    return (session.wallets.applePay?.supportedNetworks ?? []).compactMap { known[$0.lowercased()] }
}

extension PesaCheckout {
    /// True when the session offers Apple Pay, `merchantId` is set and the
    /// device has a card in Wallet on one of the session's networks. Show
    /// `PesaApplePayButton` only then.
    public func canPayWithApplePay(session: CheckoutSession, merchantId: String) -> Bool {
        guard session.offers(.applePay), !merchantId.isEmpty else { return false }
        let networks = paymentNetworks(for: session)
        return !networks.isEmpty && PKPaymentAuthorizationController.canMakePayments(usingNetworks: networks)
    }

    /// Shows the Apple Pay sheet for the intent, charges the token the payer
    /// authorises and follows it to an outcome, as `pay` does (3-D Secure
    /// included, over `presenter`). `merchantId` is your Apple merchant ID
    /// (`merchant.…`).
    ///
    /// Throws `walletCancelled` when the payer closes the sheet (nothing is
    /// sent) and `walletUnavailable` when the session does not offer Apple
    /// Pay, the sheet cannot open, or another Apple Pay payment is running.
    ///
    /// The sheet closes once the payer authorises, before the charge: show
    /// your own progress and the outcome.
    public func payWithApplePay(intentId: String,
                                clientSecret: String,
                                merchantId: String,
                                email: String? = nil,
                                from presenter: UIViewController? = nil) async throws -> CheckoutResult {
        guard !walletInFlight else {
            throw PesaCheckoutError(.walletUnavailable, PesaStrings.resolve(client.configuration.locale).errorWalletUnavailable)
        }
        walletInFlight = true
        defer { walletInFlight = false }

        let session = try await client.session(intentId: intentId, clientSecret: clientSecret)
        let strings = PesaStrings.resolve(client.configuration.locale, session: session.locale)
        let unavailable = PesaCheckoutError(.walletUnavailable, strings.errorWalletUnavailable)
        guard session.offers(.applePay), !merchantId.isEmpty, let config = session.wallets.applePay,
              let amount = Decimal(string: session.amount, locale: Locale(identifier: "en_US_POSIX")) else { throw unavailable }
        let networks = paymentNetworks(for: session)
        guard !networks.isEmpty else { throw unavailable }

        let request = PKPaymentRequest()
        request.merchantIdentifier = merchantId
        request.countryCode = config.countryCode
        request.currencyCode = session.currency
        request.supportedNetworks = networks
        request.merchantCapabilities = .threeDSecure
        request.requiredBillingContactFields = [.name, .postalAddress]
        let label = [session.merchant.displayName, session.descriptor].first { !$0.isEmpty } ?? "Pesa"
        request.paymentSummaryItems = [PKPaymentSummaryItem(label: label, amount: NSDecimalNumber(decimal: amount))]

        let payment = try await ApplePaySheet().authorize(request, unavailable: unavailable,
                                                          cancelled: PesaCheckoutError(.walletCancelled, strings.errorWalletCancelled))
        let billing = payment.billingContact
        // Given name then family name, as the web checkout and the Flutter
        // plugin send it. Core collapses whitespace and cuts to 26.
        let payerName = [billing?.name?.givenName, billing?.name?.familyName].compactMap { $0 }.joined(separator: " ")
        let authorization = WalletAuthorization(
            token: payment.token.paymentData.base64EncodedString(),
            payerName: payerName,
            payerCountry: ([billing?.postalAddress?.isoCountryCode, config.countryCode].compactMap { $0 }.first { !$0.isEmpty } ?? "").uppercased(),
            cardBrand: payment.token.paymentMethod.network?.rawValue.lowercased(),
            cardLast4: WalletAuthorization.lastFour(inDisplayName: payment.token.paymentMethod.displayName))
        challenge.presenter = presenter
        return try await client.payWithWallet(intentId: intentId, clientSecret: clientSecret, wallet: .applePay,
                                              authorization: authorization, email: email, challenge: challenge)
    }
}

/// One Apple Pay sheet as an async call: the authorised payment, or an
/// error when the payer closed it or it could not open.
@MainActor
private final class ApplePaySheet: NSObject, PKPaymentAuthorizationControllerDelegate {
    private var controller: PKPaymentAuthorizationController?
    private var payment: PKPayment?
    private var finished: CheckedContinuation<Void, Never>?
    private var didFinish = false

    func authorize(_ request: PKPaymentRequest, unavailable: PesaCheckoutError, cancelled: PesaCheckoutError) async throws -> PKPayment {
        let controller = PKPaymentAuthorizationController(paymentRequest: request)
        controller.delegate = self
        self.controller = controller
        guard await controller.present() else {
            self.controller = nil
            throw unavailable
        }
        if !didFinish { await withCheckedContinuation { finished = $0 } }
        self.controller = nil
        guard let payment else { throw cancelled }
        return payment
    }

    nonisolated func paymentAuthorizationController(_ controller: PKPaymentAuthorizationController,
                                                    didAuthorizePayment payment: PKPayment,
                                                    handler completion: @escaping (PKPaymentAuthorizationResult) -> Void) {
        Task { @MainActor in self.payment = payment }
        completion(PKPaymentAuthorizationResult(status: .success, errors: nil))
    }

    nonisolated func paymentAuthorizationControllerDidFinish(_ controller: PKPaymentAuthorizationController) {
        controller.dismiss {
            Task { @MainActor in
                self.didFinish = true
                self.finished?.resume()
                self.finished = nil
            }
        }
    }
}

/// The Apple Pay button, with Apple's artwork. Show it when
/// `canPayWithApplePay` is true.
public struct PesaApplePayButton: UIViewRepresentable {
    private let style: PKPaymentButtonStyle
    private let action: () -> Void

    public init(style: PKPaymentButtonStyle = .black, action: @escaping () -> Void) {
        self.style = style
        self.action = action
    }

    public func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    public func makeUIView(context: Context) -> PKPaymentButton {
        let button = PKPaymentButton(paymentButtonType: .plain, paymentButtonStyle: style)
        button.addTarget(context.coordinator, action: #selector(Coordinator.tapped), for: .touchUpInside)
        return button
    }

    public func updateUIView(_ button: PKPaymentButton, context: Context) {
        context.coordinator.action = action
    }

    public final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func tapped() { action() }
    }
}
#endif
