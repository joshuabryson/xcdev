# Code adapted from idb

These files are adapted from [idb](https://github.com/facebook/idb) at
c793afad2a31092628f7013cf1aa96f266c85024 (v1.7.8), under its MIT licence, which is in
`THIRD_PARTY_NOTICES` at the root of this repository. Each one starts with Meta's copyright line and names its
upstream paths.

| File | Upstream paths |
|---|---|
| `AXChannel.swift` | `FBSimulatorBridgeProtocol/BridgeAXTranslatorAttribute.swift`, `FBSimulatorBridgeProtocol/BridgeAXTranslatorAnswer.swift` |
| `AXAttributes.swift` | `FBSimulatorBridgeProtocol/BridgeAXTranslatorAttribute.swift`, `FBSimulatorAX/Translation/AXRawTranslationReader.swift` |
| `AXReader.swift` | `FBSimulatorAX/Translation/AXRawTranslationReader.swift` |
| `HIDMessages.swift` | `FBSimulatorControl/HID/DTUHIDModels.swift` |
| `HIDConnection.swift` | `FBSimulatorControl/HID/SimulatorDTUHIDConnection.swift` |
| `TranslatorChannel.swift` | `FBSimulatorAX/Translation/AXTranslationTransport.swift`, `FBSimulatorAX/Translation/AXRawTranslationReader.swift`, `FBSimulatorBridgeProtocol/BridgeAXClientType.swift` |

To find upstream fixes worth taking, list idb's commits to those paths since the recorded one:

```sh
git -C <idb checkout> log --oneline c793afad..main -- <upstream paths>
```
