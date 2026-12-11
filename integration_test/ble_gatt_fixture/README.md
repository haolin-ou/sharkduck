# Android BLE callback fixture

On Windows, first use the project Gradle wrapper to populate its cache, then run:

```powershell
./integration_test/ble_gatt_fixture/run.ps1 -OutputDirectory ./build/ble-gatt-fixture -Jdk $env:JAVA_HOME
```

The runner compiles the production Kotlin GATT owner and advertisement parser with a synthetic Android callback scheduler and a Flutter result sink. On each test, the fixture emits chosen connection, service, read, descriptor, write and notification callbacks and records outcomes. Test API signatures emulate only the methods invoked by the two production files. No test calls the phone Bluetooth stack, pairs with a device or transmits a credential.

The Android release build separately compiles against the real Android SDK and Flutter embedding. App UI and protocol behavior use Flutter tests. Permission dialogs and Bluetooth scan registration use Android runtime evidence. BLE pairing, encrypted link provenance, air-interface timing and joining Wi-Fi through a real duck require a separate physical acceptance run.
