# Changelog

## v0.8.0

### Breaking Changes
- deprecate the `nvim-cmp`, `coq_nvim`, and `null-ls` sources (#172)

### Bug Fixes
- crate name completion errors (#179)
- missing crates in completion (#170)
- prevent lsp request from being endlessly pending (#167)
- fix comparison of pre-release versions (#169)
- handle `winborder:get()` return correctly (#165)
- handle unset global `winborder` (#173)

### Features
- support nvim 0.11 `winborder` as `popup.border` (#163)
- prepare for upcoming [crates.io API changes] (#182)

## v0.7.1

### Bug Fixes
- api: make crate id lowercase (#164)

## v0.7.0

### Features
- custom custom `blink.cmp` kind name, highlight, and icon
- update `blink.cmp` kind icons
- add `remove_enabled_default_features` config option
- add `remove_empty_features` config option

### Bug Fixes
- sort fetched crate versions (#156)
- invalid dependency section warnings (#160)
- set edit range completing crate versions (#161)
- prevent update diagnostics from showing for matching pre-releases (#162)

[crates.io API changes]: https://blog.rust-lang.org/2026/12/18/crates-io-api-crate-versions/
