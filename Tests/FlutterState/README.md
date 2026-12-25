# Files that the Flutter SDK wrote

An app can move from the Flutter SDK to this one and keep its users. So this SDK must go on from
these files. Each folder is the `adto` folder of one install, written by flutter_adto 1.5.2 (commit
`83fbf65`) in its own test harness. All values are made up. The phone was two hours ahead of UTC.

| Folder | What happened |
|---|---|
| `registered` | A tapped link, a registered install, a customer, and three events that the server did not take |
| `saved-no` | The same, then collection was turned off |
| `waiting-install` | The server refused the install twice, so it is still open |

To make them again, copy `make_state_test.dart` into `test/` of flutter_adto and run it there:

```sh
ADTO_STATE_OUT=/tmp/state flutter test test/make_state_test.dart
```
