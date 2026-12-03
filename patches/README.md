# Patches to dependencies

`build.sh` applies each `swiftgodot-*.patch` here to the package's SwiftGodot checkout
(`<Package>/Swift/.build/checkouts/SwiftGodot`) after the packages are fetched, before the
iOS build. A patch already in place is skipped.

| Patch | Why |
|---|---|
| `swiftgodot-register-general-classes-once.patch` | An app with two SwiftGodot GDExtensions on one `SwiftGodot.framework` (InAppPurchase and AppleSignIn) crashed at launch: each extension's scene-level init calls `initClasses()`, which registers `SignalProxy`; the second registration hits the duplicate-class `preconditionFailure` in `register()`. The patch registers it once per process. |
