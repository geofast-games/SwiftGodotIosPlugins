//
//  InAppPurchase.swift
//  SwiftGodotIosPlugins
//
//  Created by ZT Pawer on 12/30/24.
//

import Foundation
import StoreKit
import SwiftGodot

#initSwiftExtension(
    cdecl: "inapppurchase",
    types: [
        InAppPurchase.self,
        InAppPurchaseProduct.self,
    ]
)

enum InAppPurchaseError: Int, Error {
    case unknownError = 1
    case notAuthenticated = 2
    case notAvailable = 3
    case productNotFound = 4
    case failedToFetchProducts = 5
    case failedToPurchase = 6
    case failedToVerify = 7
    case failedToRestore = 8
    case pending = 9
    case transactionNotFound = 10
    case invalidTransactionId = 11

    var localizedDescription: String {
        switch self {
        case .unknownError:
            return "An unknown error occurred."
        case .notAuthenticated:
            return "The user is not authenticated."
        case .notAvailable:
            return "The feature is not available."
        case .productNotFound:
            return "The requested product was not found."
        case .failedToFetchProducts:
            return "Failed to fetch the products from the store."
        case .failedToPurchase:
            return "An error occurred during the purchase process."
        case .failedToVerify:
            return "Failed to verify purchase."
        case .failedToRestore:
            return "Failed to restore purchases."
        case .pending:
            return "The purchase is pending some user action."
        case .transactionNotFound:
            return "No unfinished transaction has this id (it may already be finished)."
        case .invalidTransactionId:
            return "The transaction id is not a valid number."
        }
    }
}

@Godot
class InAppPurchase: Object , ObservableObject {

    static var shared: InAppPurchase?

    // Static ISO8601 formatter for performance (creating formatters is expensive)
    private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    var availableProducts: [InAppPurchaseProduct] = []
    var purchasedProductIDs: Set<String> = []
    internal var products_cached: [Product] = []
    internal var allAutoRenewableSubscriptionTransactions = Set<Transaction>()

    /// When true (the default, the plugin's original behaviour) the plugin calls
    /// `Transaction.finish()` itself as soon as StoreKit verifies a transaction.
    /// When false the game must call `finishTransaction(transaction_id)` once its
    /// server has credited the purchase. Read and written on the main thread only.
    internal var autoFinish: Bool = true

    /// Manual mode: each verified transaction handed to the game, by id, until the
    /// game finishes it. `finishTransaction` finishes this object: a transaction just
    /// bought is not listed in `Transaction.unfinished` yet, so searching there alone
    /// answered "not found" and left it unfinished until the next launch. Main thread only.
    internal var handedOver: [UInt64: Transaction] = [:]

    // StoreKit's transaction listener
    private var updateListenerTask: Task<Void, Never>?

    /// @Signal
    /// Success signal during purchase process (backward compatible - emits only productID)
    @Signal var inAppPurchaseSuccess: SignalWithArguments<String>
    /// @Signal
    /// Success signal with full transaction data for server-side validation
    /// Dictionary contains: product_id (String), transaction_id (String), original_transaction_id (String),
    /// jws_representation (String), purchase_date (String ISO8601), app_account_token (String or empty)
    @Signal var inAppPurchaseSuccessWithTransaction: SignalWithArguments<GDictionary>
    /// @Signal
    /// A transaction was finished by `finishTransaction`. Argument: transaction_id.
    @Signal var inAppPurchaseTransactionFinished: SignalWithArguments<String>
    /// @Signal
    /// `finishTransaction` failed. Arguments: error code (10 not found among unfinished
    /// transactions, 11 invalid id), transaction_id.
    @Signal var inAppPurchaseFinishError: SignalWithArguments<Int, String>
    /// @Signal
    /// StoreKit delivered a transaction that failed verification (from
    /// `Transaction.updates`, `checkUnfinished`, or in manual mode `purchaseProduct`,
    /// which also still emits error 7). It is never finished by the plugin.
    /// Dictionary: the same keys as the success signal plus `error` (String).
    @Signal var inAppPurchaseUnverifiedTransaction: SignalWithArguments<GDictionary>
    /// @Signal
    /// A verified transaction that the App Store has revoked (refund, Family Sharing
    /// removed). The plugin finishes it. Dictionary: the success keys plus
    /// `revocation_date` (ISO8601).
    @Signal var inAppPurchaseTransactionRevoked: SignalWithArguments<GDictionary>
    /// @Signal
    /// `checkUnfinished` has emitted every unfinished transaction. Argument: how many.
    @Signal var inAppPurchaseCheckUnfinishedDone: SignalWithArguments<Int>
    /// @Signal
    /// Success signal during products fetch process
    @Signal var inAppPurchaseFetchSuccess:
        SignalWithArguments<ObjectCollection<InAppPurchaseProduct>>
    /// @Signal
    /// Error signal during products fetch process
    @Signal var inAppPurchaseFetchError: SignalWithArguments<Int, String>
    /// @Signal
    /// Success signal during active renewable products fetch process
    @Signal var inAppPurchaseFetchActiveAutoRenewableSubscriptions:
        SignalWithArguments<GArray>
    /// @Signal
    /// Success signal during renewable transaction counts fetch process
    @Signal var inAppPurchaseFetchAutoRenewableTransactionCounts:
        SignalWithArguments<GDictionary>
    /// @Signal
    /// Error signal during purchase process
    @Signal var inAppPurchaseError: SignalWithArguments<Int, String>
    /// @Signal
    /// Success signal during purchase restore process
    @Signal var inAppPurchaseRestoreSuccess: SignalWithArguments<GArray>
    /// @Signal
    /// Error signal during purchase restore process
    @Signal var inAppPurchaseRestoreError: SignalWithArguments<Int, String>

    required override init() {
        super.init()
        startTransactionListener()
        InAppPurchase.shared = self
    }

    required init(nativeHandle: UnsafeRawPointer) {
        super.init()
        startTransactionListener()
        InAppPurchase.shared = self
    }

    deinit {
        stopTransactionListener()
        InAppPurchase.shared = nil
    }

    // MARK: - Synchronous API Exposed to the Caller

    /// @Callable
    ///
    /// Fetch products from the App Store with listeners (completion handlers)
    @Callable
    func fetchProducts(_ products: [String]) {
        fetchProductsAsync(
            with: products,
            completion: { error in
                guard error == nil else {
                    DispatchQueue.main.async {
                        self.inAppPurchaseFetchError.emit(
                            error!.rawValue, error!.localizedDescription)
                    }
                    return
                }
                var iapProducts = ObjectCollection<InAppPurchaseProduct>()
                for product in self.products_cached {
                    iapProducts.append(InAppPurchaseProduct(product: product))
                }
                DispatchQueue.main.async {
                    self.inAppPurchaseFetchSuccess.emit(iapProducts)
                }
            })
    }

    /// @Callable
    ///
    /// Synchronously fetches active auto-renewable subscriptions (does not block UI, callback when done)
    @Callable
    func fetchActiveAutoRenewableSubscriptions() {
        fetchActiveAutoRenewableSubscriptionsAsync(completion: { products in
            var productsArray = GArray()
            products.forEach { productsArray.append(Variant($0)) }
            DispatchQueue.main.async {
                self.inAppPurchaseFetchActiveAutoRenewableSubscriptions.emit(productsArray)
            }
        })
    }

    /// @Callable
    ///
    /// Synchronously fetches all auto-renewable subscription transactions (does not block UI, callback when done)
    @Callable
    func fetchAutoRenewableTransactionCounts() {
        fetchAutoRenewableTransactionsAsync(completion: { transactions in
            
            // Tally the transaction count for each subscription.
            self.allAutoRenewableSubscriptionTransactions = self.allAutoRenewableSubscriptionTransactions.union(transactions)
            var autoRenewableTransactionCounts = [String : Int]()
            for transaction in self.allAutoRenewableSubscriptionTransactions {
                let transactionCount = autoRenewableTransactionCounts[transaction.productID] ?? 0
                autoRenewableTransactionCounts[transaction.productID] = transactionCount + transaction.purchasedQuantity
            }

            // Convert the dictionary to a GDictionary, and pass it back to Godot via the signal.
            var countGDictionary = GDictionary()
            autoRenewableTransactionCounts.forEach { countGDictionary[Variant($0.key)] = Variant($0.value) }
            DispatchQueue.main.async {
                self.inAppPurchaseFetchAutoRenewableTransactionCounts.emit(countGDictionary)
            }
        })
    }

    /// @Callable
    ///
    /// Synchronously purchase a product (does not block UI, callback when done)
    @Callable
    func purchaseProduct(_ productID: String) {
        purchaseProductAsync(
            productID,
            completion: { result, error in
                guard error == nil, let result = result else {
                    DispatchQueue.main.async {
                        // Manual mode: also say which transaction failed verification,
                        // so the game can link it (it stays unfinished).
                        if error == .failedToVerify, let result = result, !self.autoFinish {
                            var dict = self.buildTransactionDictionary(
                                transaction: result.transaction,
                                jwsRepresentation: result.jwsRepresentation,
                                source: "purchase", finished: false)
                            dict["error"] = Variant(result.verificationError ?? "")
                            self.inAppPurchaseUnverifiedTransaction.emit(dict)
                        }
                        // Kept for compatibility: games handle code 7 here.
                        self.inAppPurchaseError.emit(
                            error!.rawValue, error!.localizedDescription)
                    }
                    return
                }
                DispatchQueue.main.async {
                    // Emit backward-compatible signal with just productID
                    self.inAppPurchaseSuccess.emit(productID)

                    // Build transaction data dictionary for server-side validation
                    let transactionData = self.buildTransactionDictionary(
                        transaction: result.transaction,
                        jwsRepresentation: result.jwsRepresentation,
                        source: "purchase",
                        finished: result.finished)
                    self.inAppPurchaseSuccessWithTransaction.emit(transactionData)
                }
            })
    }

    /// Builds a GDictionary containing transaction data for server-side validation
    /// `source` is "purchase" (this app's purchaseProduct), "update" (Transaction.updates:
    /// Ask to Buy approval, another device, the App Store, an unfinished transaction
    /// replayed at launch), "unfinished" (checkUnfinished) or "restore"
    /// (restorePurchases in manual mode: a current entitlement). `finished` tells whether the
    /// plugin has finished (auto-finish mode) or will leave it to finishTransaction.
    internal func buildTransactionDictionary(
        transaction: Transaction, jwsRepresentation: String, source: String, finished: Bool
    ) -> GDictionary {
        var dict = GDictionary()

        // Product identifier
        dict["product_id"] = Variant(transaction.productID)

        // Transaction ID (UInt64 as String for cross-platform compatibility)
        dict["transaction_id"] = Variant(String(transaction.id))

        // Original transaction ID (for subscription renewals)
        dict["original_transaction_id"] = Variant(String(transaction.originalID))

        // JWS representation - cryptographic proof for server validation
        dict["jws_representation"] = Variant(jwsRepresentation)

        // Purchase date in ISO8601 format (using static formatter for performance)
        dict["purchase_date"] = Variant(Self.iso8601Formatter.string(from: transaction.purchaseDate))

        // App account token (optional UUID set during purchase)
        if let appAccountToken = transaction.appAccountToken {
            dict["app_account_token"] = Variant(appAccountToken.uuidString)
        } else {
            dict["app_account_token"] = Variant("")
        }

        dict["source"] = Variant(source)
        dict["finished"] = Variant(finished)

        return dict
    }

    /// @Callable
    ///
    /// Restore purchases (does not block UI, callback when done): AppStore.sync
    /// (unless skipSync), then the current entitlements. In manual mode
    /// (`setAutoFinish(false)`) each verified entitlement is first emitted through
    /// `in_app_purchase_success_with_transaction` with source "restore" and its JWS,
    /// for the game's server; the plugin does not finish it. Then, in both modes,
    /// `in_app_purchase_restore_success(product_ids)` as before.
    @Callable
    func restorePurchases(skipSync noSync:Bool = false) {
        restorePurchasesAsync(skipSync: noSync, completion: { restored, error in
            guard error == nil else {
                DispatchQueue.main.async {
                    self.inAppPurchaseRestoreError.emit(
                        error!.rawValue, error!.localizedDescription)
                }
                return
            }
            DispatchQueue.main.async {
                if !self.autoFinish {
                    for r in restored {
                        self.handedOver[r.transaction.id] = r.transaction
                        self.inAppPurchaseSuccessWithTransaction.emit(self.buildTransactionDictionary(
                            transaction: r.transaction, jwsRepresentation: r.jwsRepresentation,
                            source: "restore", finished: false))
                    }
                }
                var productsArray = GArray()
                restored.forEach { productsArray.append(Variant($0.transaction.productID)) }
                self.inAppPurchaseRestoreSuccess.emit(productsArray)
            }
        })
    }

    /// @Callable
    ///
    /// true (default): the plugin finishes each verified transaction itself, as before.
    /// false: verified transactions stay unfinished until the game calls
    /// `finishTransaction(transaction_id)` after its server credited them.
    /// Call it right after instantiating, in the same frame as connecting the signals.
    @Callable
    func setAutoFinish(_ enabled: Bool) {
        autoFinish = enabled
    }

    /// @Callable
    ///
    /// Whether the plugin finishes verified transactions itself.
    @Callable
    func getAutoFinish() -> Bool {
        return autoFinish
    }

    /// @Callable
    ///
    /// Finish the unfinished transaction with this id (the `transaction_id` of the
    /// success signal): the one this plugin handed over, else the one
    /// `Transaction.unfinished` lists. Emits `in_app_purchase_transaction_finished(transaction_id)`,
    /// or `in_app_purchase_finish_error(code, transaction_id)` with code 10 when no
    /// unfinished transaction has this id (already finished, or never existed) and
    /// 11 when the id is not a number.
    @Callable
    func finishTransaction(_ transactionID: String) {
        guard let id = UInt64(transactionID) else {
            DispatchQueue.main.async {
                self.inAppPurchaseFinishError.emit(
                    InAppPurchaseError.invalidTransactionId.rawValue, transactionID)
            }
            return
        }
        if let transaction = handedOver.removeValue(forKey: id) {
            Task {
                await transaction.finish()
                DispatchQueue.main.async {
                    self.inAppPurchaseTransactionFinished.emit(transactionID)
                }
            }
            return
        }
        Task {
            for await result in Transaction.unfinished {
                let transaction: Transaction
                switch result {
                case .verified(let t): transaction = t
                case .unverified(let t, _): transaction = t
                }
                if transaction.id == id {
                    await transaction.finish()
                    DispatchQueue.main.async {
                        self.inAppPurchaseTransactionFinished.emit(transactionID)
                    }
                    return
                }
            }
            DispatchQueue.main.async {
                self.inAppPurchaseFinishError.emit(
                    InAppPurchaseError.transactionNotFound.rawValue, transactionID)
            }
        }
    }

    /// @Callable
    ///
    /// Emit every unfinished transaction StoreKit holds: verified ones through
    /// `in_app_purchase_success_with_transaction` (source "unfinished"), revoked ones
    /// through `in_app_purchase_transaction_revoked`, unverified ones through
    /// `in_app_purchase_unverified_transaction`; then
    /// `in_app_purchase_check_unfinished_done(count)`. Call it at launch, once the
    /// game can reach its server. Meant for manual mode: in auto-finish mode the
    /// verified ones are finished silently, not emitted.
    @Callable
    func checkUnfinished() {
        Task {
            var count = 0
            for await result in Transaction.unfinished {
                count += 1
                await self.deliver(result, source: "unfinished")
            }
            let total = count
            DispatchQueue.main.async {
                self.inAppPurchaseCheckUnfinishedDone.emit(total)
            }
        }
    }

    // MARK: - Private Helpers
    private func startTransactionListener() {
        updateListenerTask = Task.detached(priority: .background) {
            for await result in Transaction.updates {
                if case .verified(let transaction) = result,
                    .autoRenewable == transaction.productType
                        && transaction.revocationDate == nil
                        && transaction.isUpgraded == false
                {
                    // Store any auto-renewable subscription transactions.
                    await MainActor.run {
                        _ = self.allAutoRenewableSubscriptionTransactions.insert(transaction)
                    }
                }
                await self.deliver(result, source: "update")
            }
        }
    }

    /// Hand a transaction StoreKit delivered outside purchaseProduct to the game
    /// (manual mode only for verified ones; auto-finish mode finishes them silently).
    /// Runs on the main actor: the auto-finish decision is taken there, after the
    /// game's setup code (instantiate, connect, setAutoFinish) has run in the same
    /// frame, so a transaction replayed at launch is not finished under the wrong mode.
    @MainActor
    internal func deliver(_ result: VerificationResult<Transaction>, source: String) {
        switch result {
        case .verified(let transaction):
            if transaction.revocationDate != nil {
                // Revoked (refunded): nothing to credit. Tell the game, finish it.
                self.purchasedProductIDs.remove(transaction.productID)
                var dict = buildTransactionDictionary(
                    transaction: transaction, jwsRepresentation: result.jwsRepresentation,
                    source: source, finished: true)
                dict["revocation_date"] = Variant(
                    Self.iso8601Formatter.string(from: transaction.revocationDate!))
                Task { await transaction.finish() }
                inAppPurchaseTransactionRevoked.emit(dict)
                return
            }
            self.purchasedProductIDs.insert(transaction.productID)
            if autoFinish {
                // Auto-finish (default) mode: exactly the plugin's original behaviour,
                // finish silently. Games in this mode credit only what purchaseProduct
                // reports; forwarding updates would repeat their client side effects
                // for purchases already credited elsewhere (another device, a replay).
                Task { await transaction.finish() }
                return
            }
            // Manual mode: hand it to the game, which finishes it after its server.
            handedOver[transaction.id] = transaction
            let dict = buildTransactionDictionary(
                transaction: transaction, jwsRepresentation: result.jwsRepresentation,
                source: source, finished: false)
            inAppPurchaseSuccessWithTransaction.emit(dict)
        case .unverified(let transaction, let error):
            // Never finish an unverified transaction: it stays for the game to judge.
            GD.printErr("Unverified transaction \(transaction.id): \(error)")
            var dict = buildTransactionDictionary(
                transaction: transaction, jwsRepresentation: result.jwsRepresentation,
                source: source, finished: false)
            dict["error"] = Variant(String(describing: error))
            inAppPurchaseUnverifiedTransaction.emit(dict)
        }
    }

    private func stopTransactionListener() {
        updateListenerTask?.cancel()
    }

    /// A verified transaction from purchaseProduct. Finishes it now in auto-finish
    /// mode (the original behaviour); returns whether it did.
    @MainActor
    internal func handleTransaction(_ transaction: Transaction) -> Bool {
        self.purchasedProductIDs.insert(transaction.productID)
        guard autoFinish else {
            handedOver[transaction.id] = transaction
            return false
        }
        Task {
            await transaction.finish()
        }
        return true
    }
}
