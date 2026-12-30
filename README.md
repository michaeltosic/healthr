# healthr

healthr is an offline SwiftUI app frame for iPhone and iPad. Its current demo uses invented numbers, a made-up host and a drawn meal. It does not yet connect to Apple Health, Hermes, a real camera, food tables or widgets.

Open `healthr.xcodeproj` with Xcode 27 or later. The app target supports iPhone and iPad on iOS 27. The demo keeps sample entries in the app's local storage. Microphone and speech recognition require the person's permission; audio is used for on-device recognition rather than stored.

Run the model and demo-state tests with `swift test`. Run the same tests on the iPhone simulator with `scripts/test_simulator.sh`. Run the repository screen with `python3 -B scripts/check_content.py` and its tests with `python3 -B -m unittest discover -s scripts`. Review every change for private material as well: pattern matching cannot identify every name, credential, address or health record.

Licensed under the MIT license.
