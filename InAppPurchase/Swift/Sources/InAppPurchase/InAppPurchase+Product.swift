//
//  InAppPurchase.swift
//  SwiftGodotIosPlugins
//
//  Created by ZT Pawer on 12/31/24.
//
import StoreKit
import SwiftGodot

extension InAppPurchase {

    internal func fetchProductsAsync(
        with identifiers: [String],
        completion: @escaping (InAppPurchaseError?) -> Void
    ) {
        Task {
            do {
                products_cached = try await Product.products(for: identifiers)
                completion(nil)
            } catch {
                completion(.failedToFetchProducts)
            }
        }

    }

    /// Transaction result containing transaction and JWS representation
    internal struct TransactionResult {
        let transaction: Transaction
        let jwsRepresentation: String
        /// Whether the plugin finished it (auto-finish mode).
        let finished: Bool
        /// Set when StoreKit could not verify the transaction (never finished).
        var verificationError: String? = nil
    }

    internal func purchaseProductAsync(
        _ productID: String,
        completion: @escaping (TransactionResult?, InAppPurchaseError?) -> Void
    ) {
        guard let product = products_cached.first(where: { $0.id == productID })
        else {
            completion(nil, .productNotFound)
            return
        }
        Task {
            do {
                let result = try await product.purchase()
                switch result {
                case .success(let verification):
                    switch verification {
                    case .verified(let transaction):
                        let finished = await self.handleTransaction(transaction)
                        let transactionResult = TransactionResult(
                            transaction: transaction,
                            jwsRepresentation: verification.jwsRepresentation,
                            finished: finished
                        )
                        completion(transactionResult, nil)
                    case .unverified(let transaction, let error):
                        // Not finished, in either mode (as before).
                        let unverified = TransactionResult(
                            transaction: transaction,
                            jwsRepresentation: verification.jwsRepresentation,
                            finished: false,
                            verificationError: String(describing: error)
                        )
                        completion(unverified, .failedToVerify)
                    }
                case .pending:
                    completion(nil, .pending)
                case .userCancelled:
                    completion(nil, .failedToPurchase)
                }
            }
            catch {
                completion(nil, .unknownError)
            }
        }
    }

    internal func fetchActiveAutoRenewableSubscriptionsAsync(
        completion: @escaping ([String]) -> Void
    ) {
        Task {
            var activeAutoRenewableSubscriptions: [String] = []
            // Fetch all current entitlements and filter valid transactions
            for await latestTransaction in Transaction
                .currentEntitlements
            {
                switch latestTransaction
                {
                case .verified(let transaction):
                    // Check for active auto-renewable subscriptions
                    if .autoRenewable == transaction.productType
                        && transaction.revocationDate == nil
                        && transaction.isUpgraded == false
                    {
                        activeAutoRenewableSubscriptions.append(transaction.productID)
                    }
                case .unverified(
                    let unverifiedTransaction, let verificationError):
                    // Handle unverified transactions based on your
                    // business model.
                    continue

                }
            }

            // Call the completion handler with active auto-renewable subscriptions
            completion(activeAutoRenewableSubscriptions)
        }
    }
    
    internal func fetchAutoRenewableTransactionsAsync(
        completion: @escaping (Set<Transaction>) -> Void
    ) {
        Task {
            var transactions = Set<Transaction>()
            // Fetch all entitlements and filter valid transactions
            for await latestTransaction in Transaction
                .all
            {
                switch latestTransaction
                {
                case .verified(let transaction):
                    // Check for auto-renewable subscriptions
                    if .autoRenewable == transaction.productType
                        && transaction.revocationDate == nil
                        && transaction.isUpgraded == false
                    {
                        transactions.insert(transaction)
                    }
                case .unverified(
                    let unverifiedTransaction, let verificationError):
                    // Handle unverified transactions based on your
                    // business model.
                    continue

                }
            }

            // Call the completion handler with auto-renewable subscription transactions
            completion(transactions)
        }
    }
    
    /// Syncs with the App Store (unless skipSync) and reads the current entitlements:
    /// every verified transaction not revoked and not upgraded, with its JWS, so a
    /// game can send each to its server (the restore of a non-consumable).
    internal func restorePurchasesAsync(
        skipSync noSync: Bool,
        completion: @escaping ([TransactionResult], InAppPurchaseError?) -> Void
    ) {
        Task {
            do {
                // Perform a sync operation
                if !noSync { try await AppStore.sync() }

                var restored: [TransactionResult] = []
                for await result in Transaction.currentEntitlements {
                    switch result {
                    case .verified(let transaction):
                        if transaction.revocationDate == nil
                            && transaction.isUpgraded == false
                        {
                            // Not finished here: an entitlement is finished already,
                            // or left to finishTransaction in manual mode.
                            restored.append(TransactionResult(
                                transaction: transaction,
                                jwsRepresentation: result.jwsRepresentation,
                                finished: false))
                        }
                    case .unverified:
                        // Never handed on as owned.
                        continue
                    }
                }
                completion(restored, nil)
            } catch {
                completion([], .failedToRestore)
            }
        }
    }
}
