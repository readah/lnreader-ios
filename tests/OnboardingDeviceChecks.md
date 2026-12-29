# Onboarding device regression

Run on a development install with an empty library and no account cookies;
do not erase a user's ordinary app. In an existing experimental install use
More → Restart Onboarding to replay it.

- Fresh intro: tap the top Skip label, then repeat by tapping within the
  44-point control around that label. The reader opens, not Choose Icons.
  No network connection/account is required. Force-close immediately on
  tapping Skip; reopening must remember completion.
- Swipe up, Continue into the icon/account setup; use Back to go to the intro.
  Continue again, then Not now from the icons or an unsent credentials
  screen. Both enter the local reader and persist completion.
- With an authorized test account, complete the normal sign-in path and
  Continue from the signed-in screen. It should use the same durable exit.
  Close in the separately opened Settings sign-in screen should dismiss it,
  not change the library or reset onboarding.
- With VoiceOver and Reduce Motion enabled, activate Skip/Not now by their
  names and verify only the visible screen is focusable. During the ordinary
  animated exit neither hidden screen can accept taps; after it finishes
  the real Library or selected opening tab is fully interactive.

Headless presentation regression:
```
swiftc Features/Onboarding/OnboardingGeometry.swift tests/OnboardingChecks.swift -o /tmp/onboarding-checks
/tmp/onboarding-checks
```

The headless test exercises the production presentation phase and the durable
flag with isolated defaults. It cannot substitute for testing actual SwiftUI
button hit targets, VoiceOver, or the exit animation on iPhone.
