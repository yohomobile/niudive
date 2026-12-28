# Control Center

A button that starts a call from any app and ends it. The app stays in the background, so the call begins on the screen you were on.

## Set it up

Finish setup in Mobile Dive first. Then open Control Center, tap **+**, **Add a Control** and choose **Mobile Dive**.

1. Press the button and close Control Center if it stays open.
2. Turn on the microphone and choose **Share Entire Screen**. Cancel leaves your VPN and everything else as it was.
3. Talk once the timer runs in the Live Activity.
4. End the call with the button, the Live Activity or iOS’s own sharing indicator.

The same button works on the Lock Screen and on the Action button, under Settings → Action Button → Controls. The shortcut **Start a Call** and “Hey Siri, start Mobile Dive” start a call the same way, and open the app only if setup isn’t finished or there is no Wi-Fi.

If setup isn’t finished, a notification says so. If Mobile Dive is already on screen, it starts the call as usual.

**Replace another VPN** in Settings → Connection is on by default. A VPN that can’t carry the local connection is replaced once you have approved sharing, as in the app, and you reconnect it afterward. Turned off, the call ends with MD-32 instead.

## Use it in a shortcut

**Memories only.** Use **Ask NiuMemo** from NiuDive's home screen, or add the **Ask NiuMemo** action to Shortcuts. This works on cellular without screen sharing or starting the control VPN. It opens NiuDive in the foreground. Connect and select an authorized workspace first. After setup, tap again to ask a question.

**Screen control without Wi-Fi.** Start online and wait. The app tries the paired connection first. If iOS refuses controls on cellular alone, join a trusted Wi-Fi network and return to NiuDive. It resumes automatically. Otherwise, follow the Airplane Mode steps on screen. To switch to a memory question before changing the network, tap **Ask NiuMemo instead**. This cancels startup and waits for local control to close.

For regular cellular use you can build a shortcut to handle the network change. Airplane Mode briefly disconnects cellular service, including calls. Only use this when a brief interruption is safe.

1. **Check Wi-Fi for a Call**. If the result is `yes`, run **Start a Call** and stop there.
2. Otherwise run **Start a Call** with Open When Run on.
3. **Wait for Airplane Mode**, On. If the result is `no`, stop the shortcut without changing any settings.
4. In the `yes` branch only, **Set Airplane Mode** on, then **Wait for Airplane Mode**, Off. Set Airplane Mode off again even when the wait returns `no`, so a failed start does not leave you offline.

If you cancel this shortcut after it turns Airplane Mode on, check Control Center and turn it off yourself. NiuDive does not change this system setting.

**With another VPN.** A call can replace your VPN, and iOS doesn’t always bring it back. If your VPN app has a shortcut action that connects it, run **Check for a Call** first and connect only if the result is `no`. Connecting during a call can end the call.

## How it works

- `DiveControls` is a WidgetKit extension with the button and the Live Activity. The intent needs an unlocked iPhone and always runs in the app, never in the extension.
- Order: sharing panel, screen and microphone samples, local route, controls, service. Nothing touches the VPN or the service before the owner approves. The microphone comes only from the approved share.
- Input starts after the same app has been in front for 280 ms without a gap, checked again right before the first command. Port searches, network changes and repairs still need the app.
- The button reads one Keychain item with the state of the call and its time. The group can’t reach the pairing or sign-in. A second item with one byte tells the app whether the button has seen the call end, so it can ask again. A state expires by itself if the app is gone.
- The Live Activity shows the state and the time, nothing from the call. With the AI on this iPhone it also shows the request, the step and what it does. iOS hides those words while the iPhone is locked, and nothing leaves the phone. Calls started in the app have one too with that AI.
- iOS ignores updates from an app that only plays audio in the background. Mobile Dive records during a call, so its updates arrive.
- With Speak replies on, the voice gets its audio session before the panel appears. If iOS refuses, the system voice reads instead.
- The symbol needs the three glyphs `Ultralight-S`, `Regular-S` and `Black-S`. With only `Regular-M` the button stayed blank on iOS 27.2.

For a fork, give `DiveControls` your bundle identifier with the suffix `.Controls`.
