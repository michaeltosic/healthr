# healthr

The app is named healthr, in lower case. Grab is the name of the logging button.

The project must work offline and remain independent of any person's setup. Use invented data in examples and tests. Never commit credentials, private addresses, personal names, or real health data. Run the repository content check before committing and review the change for private material; automated checks cannot identify every disclosure.

Use SwiftUI and system accessibility settings. Keep the dock in the same position throughout the app, with one card above it and Home behind it. The iPad layout places Home beside the card.

Run the tests on macOS with `swift test` and on the iPhone simulator with `scripts/test_simulator.sh`. `xcodebuild test` waits forever while the Mac's screen is at the login window.
