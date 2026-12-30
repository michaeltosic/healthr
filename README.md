# healthr

healthr is a SwiftUI app frame for iPhone and iPad that works offline. Until a Hermes is connected it shows a demo with invented numbers, a made-up host and a drawn meal. It does not yet connect to Apple Health, a real camera, food tables or widgets.

## Reading meals with your Hermes

Under the profile, **Your Hermes** takes the address and API key of a running Hermes API server. A meal photo or a typed sentence then becomes a list of foods and grams to check; nothing in that list is counted yet.

- The key opens all tools of that agent, terminal commands included. Use a Hermes profile without terminal, file and browser tools.
- A remote address needs HTTPS. Over Tailscale, use the computer's name that ends in `ts.net`. The key is kept only in the device's Keychain.
- Photos and sentences go to that Hermes and to wherever its model runs. Hermes keeps a copy of each photo for about a day.
- The model must be able to see pictures; connecting checks this with a sample photo.
- Each reading uses a chat of its own, deleted afterwards. When Hermes cannot be reached, the photo or sentence waits on the device and is read later.

Open `healthr.xcodeproj` with Xcode 27 or later. The app target supports iPhone and iPad on iOS 27. The demo keeps sample entries in the app's local storage. Meals waiting to be read and their photos are kept in the app's local storage, outside iCloud backup. Microphone and speech recognition require the person's permission; audio is used for on-device recognition rather than stored.

Run the model and demo-state tests with `swift test`. Run the same tests on the iPhone simulator with `scripts/test_simulator.sh`. Run the repository screen with `python3 -B scripts/check_content.py` and its tests with `python3 -B -m unittest discover -s scripts`. Review every change for private material as well: pattern matching cannot identify every name, credential, address or health record.

Licensed under the MIT license.

The sample photo `healthr/SampleMeal.jpg` is from Nutrition5k (Thames and others, Google, CVPR 2021), cropped, licensed CC BY 4.0.
