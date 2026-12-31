# Install healthr from your Mac

This builds healthr from its source and puts it on your own iPhone or iPad with your own Apple Account. A free account works. It costs nothing and has the limits listed below.

## You need

- A Mac with Xcode 27 or later.
- An iPhone or iPad on iOS 27 or later, and a cable for the first connection.
- An Apple Account with two-factor authentication.

## Build and install

1. Get the source:

       git clone https://github.com/michaeltosic/healthr.git

2. Open `healthr.xcodeproj` in Xcode.
3. In Xcode, open Settings, then Apple Accounts, and add your account.
4. Select the project, then the `healthr` target, then Signing & Capabilities. Turn on "Automatically manage signing" and choose your team. A free account shows as "Personal Team". Do the same for the `healthrWidgets` target.
5. Select the project itself, then Build Settings, and change `HEALTHR_BUNDLE_ID` from `org.healthr.app` to an identifier of your own, such as your name in reverse domain form followed by `.healthr`. The widgets' identifier and the storage the app shares with them follow it. Apple registers each identifier to one team.
6. Connect the iPhone and confirm that it may trust the Mac. On the iPhone, open Settings, then Privacy & Security, then Developer Mode, switch it on and restart. The switch appears once the Mac and the iPhone have been connected.
7. In Xcode, choose your iPhone as the run destination and press Run.
8. If iOS says the developer is not trusted, open Settings, then General, then VPN & Device Management, tap your account and choose Trust. Then open healthr again.

Xcode writes your team and identifier into `healthr.xcodeproj/project.pbxproj`. Keep that change on your Mac: do not commit it or send it in a pull request.

## With a free account

- The app stops opening 7 days after you install it. Press Run again to renew it.
- At most 3 devices, 3 apps on each device and 10 new identifiers in 7 days. healthr takes two: the app and its widgets.
- No TestFlight.

Apple's capability list gives free accounts HealthKit, which healthr uses. If Xcode still refuses the signing because of HealthKit background delivery, remove `com.apple.developer.healthkit.background-delivery` from `healthr/healthr.entitlements`. Apple Health is then read when you open the app.

## With a paid membership

The Apple Developer Program costs 99 USD a year. The steps above are the same with your paid team, and the installed app lasts much longer than 7 days. You can also send builds to your own devices with TestFlight, without a cable: create an app record with your identifier in App Store Connect, then in Xcode choose Product, Archive, then Distribute App. A TestFlight build runs for 90 days.

## Keep your diary

Installing again over the app keeps your diary. Deleting the app deletes it. Before you delete the app, change its identifier or move to another device, open Diary and tap Export diary, and in the new copy tap Import diary. A diary kept with a Hermes or a home store is imported after you connect yours. Drafts you have not logged, settings, Apple Health switches and the keys are not in the file.
