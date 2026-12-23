<div align="center">
  <br>
  <img src="PancakeRestore/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="App Icon" width="175">
  <br>
  <h1>PancakeRestore</h1>
  <p>Jailed iOS app downgrader built on <a href="https://github.com/majd/ipatool">ipatool</a>, in the spirit of <a href="https://github.com/jailbreakdotparty/PancakeStore">PancakeStore</a>.</p>
  <p>Supports iOS 16.0 and later. No jailbreak, JIT or computer needed once installed.</p>
  <p><a href="https://github.com/alishat0/PancakeRestore/releases">Releases</a> • <a href="https://github.com/alishat0/PancakeRestore/issues">Issues</a></p>
</div>

## How it works
In August 2026 Apple started requiring App Store sign-ins to be signed by its own FairPlay code, and in November it added device checks on top of that.

ipatool got around it by downloading Apple's signing code from a macOS restore image and running it in an emulator. PancakeRestore does the same thing on your iPhone. The emulator (Unicorn) runs in interpreter mode, so there's no JIT or jailbreak involved.

Once you're signed in, it lists an app's old versions, downloads the one you pick straight from Apple and writes the licence into the IPA. Then it serves the IPA from inside the app and opens an `itms-services` link, so iOS installs it like any other App Store download.

>[!WARNING]
> **Logging in may break at random due to Apple's constant server-side changes.** If login fails, make sure that you're on the latest version of PancakeRestore. If sign-in fails with **HTTP 503**, Apple is limiting sign-in from your network: wait a while, or switch between Wi-Fi and mobile data, and try again.

>[!NOTE]
> PancakeRestore is an independent project. It is not affiliated with PancakeStore or jailbreak.party and contains none of PancakeStore's code.

## Before you continue...
- Sign-in depends on Apple's servers and can stop working whenever Apple changes them.
- There is no guarantee that app data will be kept when downgrading. Use this tool at your own risk.
- Using a secondary Apple ID is recommended.

## Installation
Please make sure that the following requirements are met:
- Your device is running iOS 16.0 or later.
- You have an Apple ID. Two-factor authentication works but isn't required.
- You have a sideloading method of your choice. (LiveContainer works!)

Download `PancakeRestore.ipa` from [Releases](https://github.com/alishat0/PancakeRestore/releases) and install it with your sideloading method.

### Source
Add the PancakeRestore source to get updates in AltStore, SideStore or any app that reads AltStore sources:

```
https://raw.githubusercontent.com/alishat0/PancakeRestore/main/apps.json
```

[Add to AltStore](altstore://source?url=https://raw.githubusercontent.com/alishat0/PancakeRestore/main/apps.json) • [Add to SideStore](sidestore://source?url=https://raw.githubusercontent.com/alishat0/PancakeRestore/main/apps.json)

### Building from source
You need a Mac with Xcode 26 or later, [Go](https://go.dev/dl/) and CMake (`brew install go cmake`).

```bash
git clone https://github.com/alishat0/PancakeRestore.git
cd PancakeRestore
Scripts/make-ipa.sh
```

This writes an unsigned `PancakeRestore.ipa`. The first build fetches ipatool and Unicorn at pinned commits and takes about 5–10 minutes. You can also open `PancakeRestore.xcodeproj` and run it in the Simulator.

## Usage
The target app must meet the following requirements:
- The app has been downloaded from the App Store with the same Apple ID you're using to log in. For free apps, turn on **Get licence for free apps** on the Downgrade screen instead.
- The app isn't installed on your device (offloading works).
- The app actually has valid versions to downgrade to (some don't, so keep this in mind).

Then:
1. Sign in. The first sign-in downloads about 242 MB of Apple components straight from Apple and can take a few minutes.
2. Search for an app by name, or paste an App Store link, app ID or bundle ID. You can change the store region for searching, and star apps to keep them in Favourites.
3. Its versions load straight away from the version server and are then checked with Apple. To use only one of them, change **Load versions from** in Settings. You can also tap **Enter a version ID manually**.
4. Pick a version, download it, then tap **Install** and accept the iOS prompt.
5. Turn off **Settings › App Store › App Updates**, or iOS may update the app back to the latest version.

### Keeping an app's data
Offloading removes an app but keeps its data, so you can put an older version back on top of it. Back up anything important first, and remember that an older version may not be able to read data saved by a newer one.

**If the App Store version is installed:**
1. Download the version you want in PancakeRestore, but don't install it yet.
2. Go to **Settings › General › iPhone Storage** (or **iPad Storage**), pick the app and tap **Offload App**.
3. Go back to PancakeRestore and tap **Install**. Don't tap the offloaded icon on the Home Screen, as that downloads the latest version.

**If you already downgraded it,** iOS only shows **Delete App**, which removes the data too. To get **Offload App** back:
1. Update the app from the App Store, but don't open it.
2. Offload it, then install the version you want from PancakeRestore as above.

### Purchased and removed apps
**Purchased apps** on the Downgrade screen lists everything your Apple ID already has, including apps that are no longer on the App Store. Tap **Removed** to see only those. A removed app can be downloaded for as long as Apple keeps its files, and only if your Apple ID got it before it was removed.

### More
Apps you install are listed under **Installed with PancakeRestore** in Downloads. **Reinstall** puts the same version back, downloading it again if you deleted the IPA.

PancakeRestore remembers your password, encrypted on your device, so it can sign you back in when Apple asks. If you'd rather it never stored your password, turn off **Remember password**. You'll then need to sign in again whenever Apple ends your session.

You can pick more versions while one is downloading; they're added to a queue. Downloads can be paused and continue from where they stopped, including after PancakeRestore was in the background. To use more than one Apple ID, tap **Add Another Apple ID** in Settings and switch between them there. **Settings › Storage** shows what PancakeRestore is using and lets you clear it.

You can also share an IPA from Files, Safari or AirDrop to PancakeRestore to add it to **Downloads** and install it from there. Only App Store IPAs that still have their licence will install, like the ones PancakeRestore downloads.

PancakeRestore checks GitHub for new releases when it opens and shows a banner when one is out.

> Some apps refuse to run old versions and ask you to update when opened. There is nothing PancakeRestore can do about this.

## Troubleshooting
- **"anisette provisioning returned HTTP 503":** Apple is limiting sign-in attempts from your network. Wait a while, or switch between Wi-Fi and mobile data, and try again.
- **No 2FA code arrives, or it doesn't work:** Check your password first. In testing, a wrong password shows the code screen but no code is sent. Tap **Send a New Code** to ask again, or get one from **Settings › [your name] › Sign-In & Security › Two-Factor Authentication › Get Verification Code**.
- **App went back to the latest version:** iOS updated it automatically. Turn off **Settings › App Store › App Updates** and install the old version again.
- **Install doesn't start:** The install link needs an online manifest service (default `api.palera.in`). If it's down, change it in Settings.
- **App crashes on launch:** Only install downgraded apps with the **Install** button. Re-signing App Store IPAs with SideStore, AltStore or LiveContainer breaks them.
- **Download stopped part-way:** Tap **Resume** on the Downgrade screen. It continues from where it stopped.
- **Anything else:** Open the **Console** tab, copy the log and include it in your issue. It never contains passwords, tokens or 2FA codes.

## Credits
- [alishat0](https://github.com/alishat0): Created PancakeRestore.
- [majd](https://github.com/majd): [ipatool](https://github.com/majd/ipatool), which does all of the App Store work: sign-in, device proofs, version lists and downloads. MIT.
- [Lakr233](https://github.com/Lakr233) and [maxduke](https://github.com/maxduke): [Asspp](https://github.com/Lakr233/Asspp) and its fork, which first ran ipatool's signing code on iOS with Unicorn's interpreter. PancakeRestore's static Unicorn binding and Unicorn source preparation follow its approach. MIT.
- [1rhino2](https://github.com/1rhino2): [unicorn-tci](https://github.com/1rhino2/unicorn-tci), the interpreter build of the [Unicorn Engine](https://github.com/unicorn-engine/unicorn) CPU emulator. GPL-2.0.
- [jailbreak.party](https://github.com/jailbreakdotparty) and [Mineek](https://github.com/mineek): [PancakeStore](https://github.com/jailbreakdotparty/PancakeStore) and [MuffinStore Jailed](https://github.com/mineek/MuffinStoreJailed-Public), which inspired this project and showed the install method (local server and `itms-services`). No code from them is included.
- [palera.in](https://palera.in): the manifest service used for installs.
- [bilin.eu.org](https://apis.bilin.eu.org): the version server. You can turn it off in Settings.

The licences of ipatool, Asspp and Unicorn are in [`Licenses/`](Licenses). No Apple code is included in this repository or the app; it is downloaded from Apple on first sign-in.

## Support
If PancakeRestore helped you, please ⭐ star the repo. It helps other people find it.

