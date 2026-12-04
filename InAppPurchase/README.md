[![Godot](https://img.shields.io/badge/Godot%20Engine-4.3-blue.svg)](https://github.com/godotengine/godot/)
[![SwiftGodot](https://img.shields.io/badge/SwiftGodot-main-blue.svg)](https://github.com/migueldeicaza/SwiftGodot/)
![Platforms](https://img.shields.io/badge/platforms-iOS-333333.svg?style=flat)
![iOS](https://img.shields.io/badge/iOS-17+-green.svg?style=flat)
[![License](https://img.shields.io/badge/license-MIT-lightgrey.svg?maxAge=2592000)](https://github.com/zt-pawer/SwiftGodotGameCenter/blob/main/LICENSE)

# Development status
Initial effort focused on bringing this GDExtension implementation to parity with [Godot InAppStore Ios Plugin](https://github.com/godot-sdk-integrations/godot-ios-plugins/tree/master/plugins/inappstore).
More functionality may be added based on needs.

# How to use it
See Godot demo project for an end to end implementation.
Register all the signals required, this can be done in the ``_ready()`` method and connect each signal to the relative method.

```
func _ready() -> void:
	if _inapppurchase == null && ClassDB.class_exists("InAppPurchase"):
		_inapppurchase = ClassDB.instantiate("InAppPurchase")
		_inapppurchase.in_app_purchase_fetch_success.connect(_on_in_app_purchase_fetch_success)
		_inapppurchase.in_app_purchase_fetch_error.connect(_on_in_app_purchase_fetch_error)
		_inapppurchase.in_app_purchase_fetch_active_auto_renewable_subscriptions.connect(_on_in_app_purchase_fetch_active_auto_renewable_subscriptions)
		_inapppurchase.in_app_purchase_fetch_auto_renewable_transaction_counts.connect(_on_in_app_purchase_fetch_auto_renewable_transaction_counts)
		_inapppurchase.in_app_purchase_success.connect(_on_in_app_purchase_success)
		_inapppurchase.in_app_purchase_success_with_transaction.connect(_on_in_app_purchase_success_with_transaction)
		_inapppurchase.in_app_purchase_error.connect(_on_in_app_purchase_error)
		_inapppurchase.in_app_purchase_restore_success.connect(_on_in_app_purchase_restore_success)
		_inapppurchase.in_app_purchase_restore_error.connect(_on_in_app_purchase_restore_error)
		# Optional (finish-after-server flow, see below)
		_inapppurchase.in_app_purchase_transaction_finished.connect(_on_in_app_purchase_transaction_finished)
		_inapppurchase.in_app_purchase_finish_error.connect(_on_in_app_purchase_finish_error)
		_inapppurchase.in_app_purchase_unverified_transaction.connect(_on_in_app_purchase_unverified_transaction)
		_inapppurchase.in_app_purchase_transaction_revoked.connect(_on_in_app_purchase_transaction_revoked)
		_inapppurchase.in_app_purchase_check_unfinished_done.connect(_on_in_app_purchase_check_unfinished_done)

```

The Godot method signature required

```
func _on_in_app_purchase_fetch_error(error: int, message: String) -> void:
func _on_in_app_purchase_fetch_success(products: Array[InAppPurchaseProduct]) -> void:
func _on_in_app_purchase_fetch_active_auto_renewable_subscriptions(product_ids: Array[Variant]) -> void:
func _on_in_app_purchase_fetch_auto_renewable_transaction_counts(counts: Dictionary) -> void:
func _on_in_app_purchase_success(message: String) -> void:
func _on_in_app_purchase_success_with_transaction(result: Dictionary) -> void:
func _on_in_app_purchase_error(error: int, message: String) -> void:
func _on_in_app_purchase_restore_success(product_ids: Array[Variant]) -> void:
func _on_in_app_purchase_restore_error(error: int, message: String) -> void:
func _on_in_app_purchase_transaction_finished(transaction_id: String) -> void:
func _on_in_app_purchase_finish_error(error: int, transaction_id: String) -> void:
func _on_in_app_purchase_unverified_transaction(transaction: Dictionary) -> void:
func _on_in_app_purchase_transaction_revoked(transaction: Dictionary) -> void:
func _on_in_app_purchase_check_unfinished_done(count: int) -> void:
```

# Finishing transactions after your server credits them (recommended)

By default the plugin calls StoreKit's `Transaction.finish()` the moment a purchase
is verified, before your game has sent the receipt to its server. If the app is killed
in between, the purchase is paid but never credited, and StoreKit will not hand a
finished transaction back.

**In auto-finish mode the transaction is already finished when
`in_app_purchase_success_with_transaction` reaches your handler.** Your game must credit
the purchase, or persist it (to disk, so a retry survives a kill), synchronously inside
that handler; anything it defers can be lost. Auto-finish mode also never reports
transactions that arrive outside `purchaseProduct` (see below).

The recommended mode is manual: `setAutoFinish(false)`, `finishTransaction` after your
server credited the purchase, and `checkUnfinished()` at launch and whenever the game
comes back online:

```
func _ready() -> void:
	_iap = ClassDB.instantiate("InAppPurchase")
	_iap.setAutoFinish(false)          # same frame as instantiate + connect
	_iap.in_app_purchase_success_with_transaction.connect(_on_transaction)
	_iap.in_app_purchase_transaction_finished.connect(_on_finished)
	_iap.in_app_purchase_finish_error.connect(_on_finish_error)
	_iap.in_app_purchase_unverified_transaction.connect(_on_unverified)
	_iap.in_app_purchase_check_unfinished_done.connect(_on_check_done)
	_iap.fetchProducts(PRODUCT_IDS)

func _on_logged_in() -> void:
	_iap.checkUnfinished()             # anything paid but not yet credited

func _on_transaction(t: Dictionary) -> void:
	if _in_flight.has(t.transaction_id):   # the same transaction can arrive more than once
		return
	_in_flight[t.transaction_id] = true
	var ok := await my_server.validate(t.jws_representation)   # server credits once per transaction_id
	_in_flight.erase(t.transaction_id)
	if ok:
		_iap.finishTransaction(t.transaction_id)
	# not ok (offline, server error): do NOT finish; checkUnfinished() at the next
	# launch or login hands it back.
```

1. `setAutoFinish(false)` right after instantiating.
2. On `in_app_purchase_success_with_transaction`, send `jws_representation` to your server.
3. When the server confirms it credited the purchase, call `finishTransaction(transaction_id)`.
4. At launch (once the server is reachable) call `checkUnfinished()`.

Rules that keep this safe:
- **Deduplicate by `transaction_id`, on the server.** The same transaction can be
  emitted more than once: StoreKit replays unfinished transactions on
  `Transaction.updates` once at launch, `checkUnfinished()` emits them again, and a
  purchase may also show up on `Transaction.updates`. The server must credit each
  transaction id once (Nakama's `seen_before` does this).
- Finish only after the server has the purchase. A transaction you never finish stays
  in `Transaction.unfinished` for good, so it is safe to retry later.
- Unverified transactions are never finished by the plugin and never sent on the
  success signal; they go to `in_app_purchase_unverified_transaction`. From
  `purchaseProduct` they also still emit `in_app_purchase_error(7, ...)`; the
  unverified signal is added there in manual mode only.
- Revoked (refunded) transactions are never sent on the success signal; they go to
  `in_app_purchase_transaction_revoked` and the plugin finishes them.

## Transactions from `Transaction.updates`
StoreKit delivers some transactions outside `purchaseProduct`: Ask to Buy approvals,
purchases made on another device or in the App Store, offer codes, subscription
renewals, and unfinished transactions replayed once at launch.

- **Manual mode** (`setAutoFinish(false)`): the plugin forwards every verified,
  non-revoked one through `in_app_purchase_success_with_transaction` with
  `source = "update"` and leaves it unfinished. A purchase you made with
  `purchaseProduct` may arrive here too, after (or, rarely, before) its `"purchase"`
  emit: both are unfinished, so deduplicate by `transaction_id` and finish once.
- **Auto-finish mode** (default): unchanged from earlier versions. The plugin finishes
  them silently and does not emit them, so a game in this mode never credits an Ask to
  Buy approval or a purchase made elsewhere. `checkUnfinished()` in this mode also
  finishes silently. Use manual mode to receive them.

In both modes revoked transactions go to `in_app_purchase_transaction_revoked` and
unverified ones to `in_app_purchase_unverified_transaction`; a game that does not
connect these signals is unaffected (emitting an unconnected signal does nothing).
The old `in_app_purchase_success(product_id)` signal is only emitted for `purchaseProduct`.

# Technical details

## Signals
- `in_app_purchase_fetch_success` SignalWithArguments\<ObjectCollection\<InAppPurchaseProduct>>
- `in_app_purchase_fetch_error` SignalWithArguments\<Int,Dictionary>
- `in_app_purchase_fetch_active_auto_renewable_subscriptions` SignalWithArguments\<GArray>
- `in_app_purchase_fetch_auto_renewable_transaction_counts` SignalWithArguments\<GDictionary>
- `in_app_purchase_success` SignalWithArguments\<String>
- `in_app_purchase_success_with_transaction` SignalWithArguments\<GDictionary>
- `in_app_purchase_error` SignalWithArguments\<Int,Dictionary>
- `in_app_purchase_restore_success` SignalWithArguments\<GArray>
- `in_app_purchase_restore_error` SignalWithArguments\<Int,Dictionary>
- `in_app_purchase_transaction_finished` SignalWithArguments\<String> (transaction_id)
- `in_app_purchase_finish_error` SignalWithArguments\<Int,String> (error code, transaction_id)
- `in_app_purchase_unverified_transaction` SignalWithArguments\<GDictionary>
- `in_app_purchase_transaction_revoked` SignalWithArguments\<GDictionary>
- `in_app_purchase_check_unfinished_done` SignalWithArguments\<Int> (number of unfinished transactions emitted)

### Transaction Data Exposed in `in_app_purchase_success_with_transaction`
| Key                       | Type   | Description                               |
| ------------------------- | ------ | ----------------------------------------- |
| `product_id`              | String | Product identifier                        |
| `transaction_id`          | String | Unique transaction ID (UInt64 as String)  |
| `original_transaction_id` | String | For subscription renewals                 |
| `jws_representation`      | String | Cryptographic proof for server validation |
| `purchase_date`           | String | ISO8601 formatted timestamp               |
| `app_account_token`       | String | Optional UUID (empty string if not set)   |
| `source`                  | String | `purchase`, `update` (Transaction.updates, manual mode) or `unfinished` (checkUnfinished, manual mode) |
| `finished`                | bool   | true if the plugin already finished it (auto-finish mode) |

The unverified and revoked signals carry the same dictionary, plus `error` (String) or
`revocation_date` (ISO8601) respectively.

### Error codes
| Code | Meaning |
| ---- | ------- |
| 1 | unknown error |
| 2 | not authenticated |
| 3 | not available |
| 4 | product not found (call `fetchProducts` first) |
| 5 | failed to fetch products |
| 6 | purchase not completed (user cancelled, or failed in the sheet) |
| 7 | failed to verify |
| 8 | failed to restore |
| 9 | pending (Ask to Buy); in manual mode the approved transaction later arrives with `source = "update"` |
| 10 | `finishTransaction`: neither handed over by this plugin nor unfinished (already finished, or never existed) |
| 11 | `finishTransaction`: the id is not a number |

## Methods

- `fetchProducts(products: [String])` - Fetch all products given in input, this method **must** be called once before any purchase.
- `fetchActiveAutoRenewableSubscriptions()` - Fetch all active auto-renewable subscriptions, returning a list of product ids.
- `fetchAutoRenewableTransactionCounts()` - Fetch all auto-renewable subscription transaction counts. Returns a dictionary, with product ids as the key, and the number of transactions as the value.  Useful for tracking monthly awards, etc.
- `purchaseProduct(productID: String)` - Purchase a given pruduct.
- `restorePurchases()` - Restore all the previous purchased products, returning a list of product ids. In manual mode (`setAutoFinish(false)`) each current entitlement is first emitted through `in_app_purchase_success_with_transaction` with source `"restore"` and its JWS, unfinished by the plugin, for the game's server.
- `setAutoFinish(enabled: bool)` - true (default): the plugin finishes verified transactions itself. false: they stay unfinished until `finishTransaction`.
- `getAutoFinish() -> bool` - The current mode.
- `finishTransaction(transaction_id: String)` - Finish the unfinished transaction with this id; emits `in_app_purchase_transaction_finished` or `in_app_purchase_finish_error`.
- `checkUnfinished()` - Emit every unfinished transaction (verified ones on the success signal with `source = "unfinished"`), then `in_app_purchase_check_unfinished_done`.
