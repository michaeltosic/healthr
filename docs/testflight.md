# Sending healthr to TestFlight

What Apple asks of a first TestFlight build, read from Apple's pages on 31 December 2026.

## In the project already

- Version 1.0, build 1, a generated launch screen, all orientations on iPad and a 1024 pixel icon without transparency.
- `ITSAppUsesNonExemptEncryption` is No: healthr uses only the encryption built into iOS (HTTPS and the Keychain), so no export documents are needed.
- `healthr/PrivacyInfo.xcprivacy`: no tracking, no collected data, and UserDefaults with reason CA92.1.
- A purpose text for Apple Health reading and writing, camera, microphone, speech recognition and the local network.
- The `fetch` background mode and its task identifier, which meal reminders use to reschedule. Local notifications need no purpose text.
- [PRIVACY.md](../PRIVACY.md), which the app also shows.
- Built with the iOS 27 SDK. Apple's minimum for uploads is Xcode 26.

## Needs the membership, signing or an iPhone

1. An active Apple Developer Program membership, added to Xcode.
2. Register the bundle identifier. If `org.healthr.app` is taken, set `HEALTHR_BUNDLE_ID` to another. Turn on HealthKit with background delivery for it. Register the widgets’ identifier, the same with `.widgets`, and the App Group, the same with `group.` in front, and give both identifiers that group.
3. Create the app record in App Store Connect: name, primary language, bundle identifier and SKU. The name must not be in use by another app.
4. Archive with your team and upload. Each further upload needs a higher build number (`CURRENT_PROJECT_VERSION`).
5. Create an internal testing group and add yourself. Internal testers need no Beta App Review. A build runs for 90 days.
6. On the iPhone, check what the simulator cannot: Apple Health reading, writing and background delivery, the camera and barcodes, speaking, meal reminders with the app closed, placing a widget, picking its block with Edit Widget, its Grab button and what it shows while the iPhone is locked, and exporting and importing the diary through Files.

## Before testers outside your own team, or the App Store

- Beta App Review for the first build, with test information: description, feedback email, contact details and what to test.
- A privacy policy address in App Store Connect. `PRIVACY.md` on the main branch of the public repository can serve.
- Review notes: the app opens as a demo without any account, and a Hermes is the tester's own server.
- A reason for the App Transport Security exception for `ts.net` names, which allows plain HTTP inside a person's own Tailscale network.
- Guideline 5.1.3 says apps may not store personal health information in iCloud. The diary, without its photos, is part of the device's iCloud Backup. Decide whether to keep it out of backups, which would leave Export diary as the only copy.
- The age rating, the declaration that healthr is not a regulated medical device, the app privacy answers, and the EU trader status if it is asked.
- A health and fitness description that says healthr reads and writes Apple Health.
